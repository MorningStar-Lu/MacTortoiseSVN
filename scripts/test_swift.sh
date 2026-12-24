#!/bin/zsh

set -euo pipefail

cd "${0:A:h:h}"
svn_tools="$(./scripts/build_subversion.sh)"
export MACSVN_SVN_BINARY="${MACSVN_SVN_BINARY:-$svn_tools/svn}"
path+=("$svn_tools")
developer_dir="${DEVELOPER_DIR:-$(xcode-select --print-path)}"
frameworks="$developer_dir/Library/Developer/Frameworks"

# The standalone Command Line Tools ship Swift Testing outside SwiftPM's search paths.
if [[ -d "$frameworks/Testing.framework" && ! -d "$frameworks/XCTest.framework" ]]; then
    exec swift test --disable-xctest \
        -Xswiftc "-F$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/usr/lib" "$@"
fi

exec swift test "$@"
