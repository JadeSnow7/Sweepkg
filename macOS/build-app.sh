#!/bin/bash
# Create a local development bundle only. No install, identity lookup or distribution.
set -euo pipefail
cd "$(dirname "$0")/.."
configuration=${1:-release}
case "$configuration" in
    debug|release) ;;
    *) echo "Usage: macOS/build-app.sh [debug|release]" >&2; exit 64 ;;
esac
options=(--package-path macOS --scratch-path .build/macOS --configuration "$configuration" --disable-automatic-resolution)
# SwiftBuild can tag the linked app with the minimum OS as its SDK. AppKit
# uses that tag to choose window and toolbar behavior. Match our actual SDK.
deployment="$(plutil -extract LSMinimumSystemVersion raw macOS/Resources/Info.plist)"
sdk="$(xcrun --sdk macosx --show-sdk-version)"
swift build "${options[@]}" --product SweepPkg -j 4 -Xswiftc -warnings-as-errors \
    -Xlinker -platform_version -Xlinker macos -Xlinker "$deployment" -Xlinker "$sdk" >&2
bin="$(swift build "${options[@]}" --show-bin-path)"
parent=".build/apps/$configuration"
app="$parent/SweepPkg.app"
bundle="$app/Contents"
for path in .build .build/apps "$parent" "$app" "$bundle" "$bundle/MacOS" "$bundle/Resources" "$bundle/_CodeSignature"; do
    if [[ -L "$path" ]]; then echo "Unexpected symbolic link at $path" >&2; exit 1; fi
done
if [[ -e "$app" ]]; then
    id="$(plutil -extract CFBundleIdentifier raw "$bundle/Info.plist")"
    [[ "$id" == com.jadesnow7.sweeppkg.development ]] || { echo "Unexpected bundle at $app" >&2; exit 1; }
fi
mkdir -p "$bundle/MacOS" "$bundle/Resources"
install -m 755 "$bin/SweepPkg" "$bundle/MacOS/SweepPkg"
install -m 644 macOS/Resources/Info.plist "$bundle/Info.plist"
install -m 644 macOS/Resources/AppIcon.icns "$bundle/Resources/AppIcon.icns"
install -m 644 LICENSE NOTICE "$bundle/Resources/"
cp -R LICENSES "$bundle/Resources/"
plutil -lint "$bundle/Info.plist" >&2
codesign --force --sign - --timestamp=none "$app" >&2
codesign --verify --strict "$app" >&2
printf '%s/%s\n' "$PWD" "$app"
