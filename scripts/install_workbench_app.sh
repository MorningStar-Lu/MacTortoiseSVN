#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
APP_SOURCE="$ROOT_DIR/dist/MacTortoiseSVN.app"
APP_TARGET="/Applications/MacTortoiseSVN.app"
APP_ID="com.morningstar.MacTortoiseSVN"
FINDER_ID="$APP_ID.FinderSync"
FINDER_PLUGIN="Contents/PlugIns/$FINDER_ID.appex"

"$ROOT_DIR/scripts/build_workbench_app.sh"

staging="$(mktemp -d /Applications/.MacTortoiseSVN.XXXXXXXX)"
cleanup_install() {
    if [[ -d "$staging/previous.app" && ! -e "$APP_TARGET" ]]; then
        mv "$staging/previous.app" "$APP_TARGET" || return
    fi
    rm -rf "$staging"
}
trap cleanup_install EXIT

ditto "$APP_SOURCE" "$staging/new.app"
codesign --verify --deep --strict "$staging/new.app"
if [[ -e "$APP_TARGET" && "$(plutil -extract CFBundleIdentifier raw "$APP_TARGET/Contents/Info.plist")" != "$APP_ID" ]]; then
    echo "Another application occupies $APP_TARGET" >&2
    exit 1
fi

if pgrep -x MacTortoiseSVN >/dev/null; then
    osascript -e "tell application id \"$APP_ID\" to quit"
    for attempt in {1..30}; do
        if ! pgrep -x MacTortoiseSVN >/dev/null; then
            break
        fi
        sleep 0.2
    done
    if pgrep -x MacTortoiseSVN >/dev/null; then
        echo "Please finish the current operation and quit MacTortoiseSVN." >&2
        exit 1
    fi
fi

# Register a single extension, keeping the signature produced by the build.
pluginkit -r "$APP_SOURCE/$FINDER_PLUGIN" 2>/dev/null || true
if [[ -d "$APP_TARGET" ]]; then
    pluginkit -r "$APP_TARGET/$FINDER_PLUGIN" 2>/dev/null || true
    mv "$APP_TARGET" "$staging/previous.app"
fi
mv "$staging/new.app" "$APP_TARGET"
pluginkit -a "$APP_TARGET/$FINDER_PLUGIN"
pluginkit -e use -i "$FINDER_ID"
open "$APP_TARGET"
echo "Installed $APP_TARGET"
