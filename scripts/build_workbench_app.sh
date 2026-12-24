#!/bin/zsh

set -euo pipefail

ROOT_DIR="${0:A:h:h}"
cd "$ROOT_DIR"

# Finder and non-login shells may not load the user's shell profile.
path+=("${CARGO_HOME:-$HOME/.cargo}/bin" /usr/local/bin /opt/homebrew/bin /opt/local/bin)
if ! command -v cargo >/dev/null; then
    echo "找不到 Cargo。请安装 Rust 或将 Cargo 加入 PATH。" >&2
    exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
APP_NAME="MacTortoiseSVN"
mkdir -p "$DIST_DIR"
STAGING_DIR="$(mktemp -d "$DIST_DIR/.build.XXXXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT
APP_BUNDLE="$STAGING_DIR/$APP_NAME.app"
APP_INFO_PLIST="$ROOT_DIR/Apps/MacSVNApp/Info.plist"
APP_ENTITLEMENTS="$ROOT_DIR/Apps/MacSVNApp/MacSVNWorkbench.entitlements"
XPC_INFO_PLIST="$ROOT_DIR/Apps/MacSVNStatusService/Info.plist"
XPC_ENTITLEMENTS="$ROOT_DIR/Apps/MacSVNStatusService/MacSVNStatusService.entitlements"
XPC_BUNDLE_ID="com.morningstar.MacTortoiseSVN.StatusService"
XPC_BUNDLE="$APP_BUNDLE/Contents/XPCServices/$XPC_BUNDLE_ID.xpc"
FINDER_INFO_PLIST="$ROOT_DIR/Apps/MacSVNFinderSync/Info.plist"
FINDER_ENTITLEMENTS="$ROOT_DIR/Apps/MacSVNFinderSync/MacSVNFinderSync.entitlements"
FINDER_BUNDLE_ID="com.morningstar.MacTortoiseSVN.FinderSync"
FINDER_BUNDLE="$APP_BUNDLE/Contents/PlugIns/$FINDER_BUNDLE_ID.appex"
ICONSET_DIR="$STAGING_DIR/$APP_NAME.iconset"
ICON_FILE="$STAGING_DIR/$APP_NAME.icns"
ICON_SOURCE="$ROOT_DIR/Sources/MacSVNWorkbench/Resources/MacTortoiseSVNIcon.png"

if [[ -n "${MACSVN_CODESIGN_IDENTITY:-}" ]]; then
    CODESIGN_IDENTITY="$MACSVN_CODESIGN_IDENTITY"
else
    CODESIGN_IDENTITY="$(
        security find-identity -v -p codesigning 2>/dev/null \
            | awk -F'"' '/Apple Development:/ { print $2; exit }'
    )"
    if [[ -z "$CODESIGN_IDENTITY" ]]; then
        CODESIGN_IDENTITY="-"
    fi
fi

if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    echo "warning: 使用 ad-hoc 签名（-）。每次重新构建后 macOS 会把它当成新应用，" >&2
    echo "warning: 桌面/文稿等文件夹的访问权限（TCC）会重新弹框。" >&2
    echo "warning: 建议安装 Apple Development 证书，或设置 MACSVN_CODESIGN_IDENTITY 指定稳定的签名身份。" >&2
fi

# Strip get-task-allow from entitlements for codesigning.
strip_get_task_allow() {
    local src="$1" dst="$2"
    cp "$src" "$dst"
    /usr/libexec/PlistBuddy -c "Delete :com.apple.security.get-task-allow" "$dst" 2>/dev/null || true
}

strip_get_task_allow "$APP_ENTITLEMENTS"    "$STAGING_DIR/App.entitlements"
strip_get_task_allow "$FINDER_ENTITLEMENTS" "$STAGING_DIR/Finder.entitlements"
strip_get_task_allow "$XPC_ENTITLEMENTS"    "$STAGING_DIR/XPC.entitlements"

swift_flags=()
if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
    # Ad-hoc signatures cannot establish App Group membership. Limit the
    # sandboxed Finder extension to the local build's exchange directory.
    swift_flags=(-Xswiftc -DMACSVN_LOCAL_BUILD)
    for component in App Finder XPC; do
        /usr/libexec/PlistBuddy -c "Delete :com.apple.security.application-groups" "$STAGING_DIR/$component.entitlements"
    done
    finder_access="com.apple.security.temporary-exception.files.home-relative-path.read-write"
    /usr/libexec/PlistBuddy -c "Add :$finder_access array" \
        -c "Add :$finder_access:0 string /Library/Application Support/MacTortoiseSVN/FinderSync/" \
        "$STAGING_DIR/Finder.entitlements"
fi

if [[ ! -f "$ICON_SOURCE" ]]; then
    swift "$ROOT_DIR/scripts/generate_app_icon.swift" "$ICON_SOURCE"
fi

SVN_TOOLS="$("$ROOT_DIR/scripts/build_subversion.sh")"
swift build "${swift_flags[@]}"
SWIFT_BUILD_DIR="$(swift build --show-bin-path)"
WORKBENCH_EXECUTABLE="$SWIFT_BUILD_DIR/$APP_NAME"
WORKBENCH_RESOURCE_BUNDLE="$SWIFT_BUILD_DIR/MacTortoiseSVN_MacSVNWorkbench.bundle"
XPC_EXECUTABLE="$SWIFT_BUILD_DIR/MacSVNStatusXPCService"
FINDER_EXECUTABLE="$SWIFT_BUILD_DIR/MacSVNFinderSync"
QUICK_ACTIONS_EXECUTABLE="$SWIFT_BUILD_DIR/MacSVNQuickActions"

cargo build --locked --manifest-path rust/Cargo.toml --target-dir rust/target -p mtsvn-rs
RUST_EXECUTABLE="$ROOT_DIR/rust/target/debug/mtsvn-rs"
BUILD_ARCH="$(uname -m)"
for binary in "$WORKBENCH_EXECUTABLE" "$XPC_EXECUTABLE" "$FINDER_EXECUTABLE" "$QUICK_ACTIONS_EXECUTABLE" "$RUST_EXECUTABLE" "$SVN_TOOLS/svn"; do
    if ! lipo "$binary" -verify_arch "$BUILD_ARCH"; then
        echo "缺少 $BUILD_ARCH 架构的可执行文件 $binary" >&2
        exit 1
    fi
done

mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Resources/bin" \
    "$APP_BUNDLE/Contents/PlugIns" \
    "$APP_BUNDLE/Contents/XPCServices" \
    "$FINDER_BUNDLE/Contents/MacOS" \
    "$XPC_BUNDLE/Contents/MacOS" \
    "$XPC_BUNDLE/Contents/Resources/bin"

cp "$APP_INFO_PLIST" "$APP_BUNDLE/Contents/Info.plist"
cp "$WORKBENCH_EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp -R "$WORKBENCH_RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
cp "$SVN_TOOLS/svn" "$APP_BUNDLE/Contents/Resources/bin/"
cp -R "$SVN_TOOLS/Licenses" "$APP_BUNDLE/Contents/Resources/"
cp "$RUST_EXECUTABLE" "$APP_BUNDLE/Contents/Resources/bin/mtsvn-rs"
cp "$QUICK_ACTIONS_EXECUTABLE" "$APP_BUNDLE/Contents/Resources/bin/MacSVNQuickActions"
chmod +x \
    "$APP_BUNDLE/Contents/MacOS/$APP_NAME" \
    "$APP_BUNDLE/Contents/Resources/bin/mtsvn-rs" \
    "$APP_BUNDLE/Contents/Resources/bin/MacSVNQuickActions"

mkdir -p "$ICONSET_DIR"
for size in 16 32 128 256 512; do
    retina_size=$((size * 2))
    sips -s format png -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    sips -s format png -z "$retina_size" "$retina_size" "$ICON_SOURCE" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$ICON_FILE"
cp "$ICON_FILE" "$APP_BUNDLE/Contents/Resources/$APP_NAME.icns"

cp "$FINDER_INFO_PLIST" "$FINDER_BUNDLE/Contents/Info.plist"
cp "$FINDER_EXECUTABLE" "$FINDER_BUNDLE/Contents/MacOS/MacSVNFinderSync"
chmod +x "$FINDER_BUNDLE/Contents/MacOS/MacSVNFinderSync"

cp "$XPC_INFO_PLIST" "$XPC_BUNDLE/Contents/Info.plist"
cp "$XPC_EXECUTABLE" "$XPC_BUNDLE/Contents/MacOS/MacSVNStatusXPCService"
cp "$RUST_EXECUTABLE" "$XPC_BUNDLE/Contents/Resources/bin/mtsvn-rs"
chmod +x \
    "$XPC_BUNDLE/Contents/MacOS/MacSVNStatusXPCService" \
    "$XPC_BUNDLE/Contents/Resources/bin/mtsvn-rs"

/usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE/Contents/Resources/bin/svn"
/usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE/Contents/Resources/bin/mtsvn-rs"
/usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE/Contents/Resources/bin/MacSVNQuickActions"
/usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" "$XPC_BUNDLE/Contents/Resources/bin/mtsvn-rs"
sign_bundle() {
    /usr/bin/codesign --force --sign "$CODESIGN_IDENTITY" --generate-entitlement-der \
        --entitlements "$STAGING_DIR/$1.entitlements" "$2"
}

sign_bundle Finder "$FINDER_BUNDLE"
sign_bundle XPC "$XPC_BUNDLE"
sign_bundle App "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

# Only replace the previous build once every nested component has been signed.
rm -rf "$DIST_DIR/$APP_NAME.app"
mv "$APP_BUNDLE" "$DIST_DIR/"
echo "Built $BUILD_ARCH app bundle: $DIST_DIR/$APP_NAME.app"
