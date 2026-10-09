#!/bin/sh
# Builds Xtream TV in release mode and wraps it in a double-clickable .app.
#
#   Scripts/make-xtreamtv-app.sh            # -> build/Xtream TV.app
#   Scripts/make-xtreamtv-app.sh ~/Applications
set -eu

cd "$(dirname "$0")/.."
destination="${1:-build}"
app="$destination/Xtream TV.app"

swift build -c release --product XtreamTVApp
bin="$(swift build -c release --show-bin-path)"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/XtreamTVApp" "$app/Contents/MacOS/XtreamTVApp"
cp Support/XtreamTV-Info.plist "$app/Contents/Info.plist"

# Ad-hoc sign so Gatekeeper and the keychain treat it as one stable app.
codesign --force --sign - "$app" >/dev/null 2>&1 || true

echo "Built $app"
