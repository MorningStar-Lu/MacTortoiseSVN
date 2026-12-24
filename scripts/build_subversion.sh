#!/bin/zsh
set -euo pipefail

# Print just the tool directory on stdout so build and test entry points share it.
cache="${0:A:h:h}/.build/subversion"
arch="$(uname -m)"
key="$(shasum -a 256 "$0" | cut -c1-16)"
output="$cache/$arch-$key"
if [[ -x "$output/svn" && -x "$output/svnadmin" ]]; then
    echo "$output"
    exit 0
fi

case "$arch" in
    x86_64|arm64) ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac

mkdir -p "$cache/downloads"
# libtool cannot handle spaces in the path to its build tree.
work="$(mktemp -d /private/tmp/mactortoisesvn.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
cd "$work"

extract_source() {
    local url="$1" checksum="$2" archive="$cache/downloads/${3:-${1:t}}"
    if [[ ! -f "$archive" || "$(shasum -a 256 < "$archive")" != "$checksum  -" ]]; then
        curl -fLsS --retry 3 --proto '=https' --proto-redir '=https' "$url" -o source.tmp
        echo "$checksum  source.tmp" | shasum -a 256 -c - >&2
        mv source.tmp "$archive"
    fi
    case "$archive" in
        *.whl) unzip -q "$archive" 'cmake/data/*' ;;
        *) tar -xf "$archive" ;;
    esac
}

echo "Building Apache Subversion for $arch..." >&2
extract_source https://downloads.apache.org/subversion/subversion-1.14.5.tar.bz2 \
    e78a29e7766b8b7b354497d08f71a55641abc53675ce1875584781aae35644a1
extract_source https://downloads.apache.org/serf/serf-1.3.10.tar.bz2 \
    be81ef08baa2516ecda76a77adf7def7bc3227eeb578b9a33b45f7b41dc064e6
# Use Serf's OpenSSL API with AWS-LC's standard TLS negotiation and certificate checks.
extract_source https://codeload.github.com/aws/aws-lc/tar.gz/refs/tags/v5.19.0 \
    c11806b5b53c781916d31e1e966ba68ee76d5c3ec30e0b11fab25702736a2929 aws-lc-5.19.0.tar.gz
# Command Line Tools do not include CMake. Unpack its universal build only for this build.
extract_source https://files.pythonhosted.org/packages/99/3b/6ed408a99709808df4014bead522e075f0e8d1100e6d886eb5bc30fee04e/cmake-3.31.10-py3-none-macosx_10_10_universal2.whl \
    ad697643a00d9ba85179590a383c4f7401169b55ebf4b8b2938daf28c6bdeb6d

jobs="$(sysctl -n hw.ncpu)"
log="$cache/build-$arch.log"
trap 'tail -n 30 "$log" >&2' ZERR
{
export MACOSX_DEPLOYMENT_TARGET=14.0
export APR_INCLUDE="$(xcrun --sdk macosx --show-sdk-path)/usr/include/apr-1"
prefix="$PWD/prefix"
ssl="$PWD/aws-lc-5.19.0"
ssl_build="$PWD/aws-build"
mkdir -p "$prefix/bin" "$prefix/lib" "$prefix/include/serf-1"
cat > "$prefix/bin/apr-1-config" <<'CONFIG'
#!/bin/sh
# The macOS SDK ships APR headers and libraries without apr-1-config or apu-1-config.
case "$0" in
    *apu-1-config) component=apu; library=aprutil ;;
    *) component=apr; library=apr ;;
esac
case "$1" in
    --version)
        awk '/^#define AP[RU]_(MAJOR|MINOR|PATCH)_VERSION / { v[++n]=$3 }
             END { print v[1] "." v[2] "." v[3] }' "$APR_INCLUDE/${component}_version.h"
        ;;
    --includes) echo "-I$APR_INCLUDE" ;;
    --link-ld) echo "-l$library-1" ;;
    --shlib-path-var) echo DYLD_LIBRARY_PATH ;;
    --old-expat) echo no ;;
    --help|--cppflags|--cflags|--ldflags) ;;
    *) exit 1 ;;
esac
CONFIG
chmod +x "$prefix/bin/apr-1-config"
ln -sf apr-1-config "$prefix/bin/apu-1-config"
cmake/data/bin/cmake -S "$ssl" -B "$ssl_build" -DBUILD_TESTING=OFF -DBUILD_TOOL=OFF \
    -DDISABLE_GO=ON -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
cmake/data/bin/cmake --build "$ssl_build" --parallel "$jobs" --target ssl
(
    cd serf-1.3.10
    clang -O2 -DNDEBUG -DOPENSSL_NO_STDIO -DSERF_HAVE_GSSAPI -Wno-deprecated-declarations \
        -I. -I"$APR_INCLUDE" -I"$ssl/include" -c *.c buckets/*.c auth/*.c
    ar rcs "$prefix/lib/libserf-1.a" *.o
    cp serf*.h "$prefix/include/serf-1/"
)
(
    cd subversion-1.14.5
    CFLAGS="-DDARWIN -O2 -Wno-deprecated-declarations" \
        LDFLAGS="-L$ssl_build/ssl -L$ssl_build/crypto" LIBS="-lssl -lcrypto -lc++ -lgssapi_krb5" \
        ./configure --prefix="$prefix" --disable-shared --enable-static --disable-nls \
        --with-apr="$prefix" --with-apr-util="$prefix" --with-serf="$prefix" \
        --with-lz4=internal --with-utf8proc=internal --with-sasl \
        --without-berkeley-db --without-apxs --without-gpg-agent --without-gnome-keyring \
        --without-kwallet --without-swig --without-jdk --without-libmagic
    make -j"$jobs" svn svnadmin
)
} > "$log" 2>&1
trap - ZERR

mkdir -p result/Licenses
for tool in svn svnadmin; do
    cp "subversion-1.14.5/subversion/$tool/$tool" result/
    lipo "result/$tool" -verify_arch "$arch"
    otool -L "result/$tool" | awk 'NR > 1 && $1 !~ /^\/(usr\/lib|System\/Library)\// {
        print "Unexpected dependency: " $1 > "/dev/stderr"
        exit 1
    }'
    "result/$tool" --version --quiet >&2
done

for package in subversion-1.14.5 serf-1.3.10 aws-lc-5.19.0; do
    cp "$package/LICENSE" "result/Licenses/$package-LICENSE.txt"
    cp "$package/NOTICE" "result/Licenses/$package-NOTICE.txt"
done
mv result "$output"
echo "$output"
