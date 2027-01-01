#!/bin/bash
# Run the actual SwiftUI app with a test-only startup hook and isolated bundle ID.
# Default mode reads controls directly and doesn't use screen capture or a global input device.
set -euo pipefail
cd "$(dirname "$0")/.."
live=0
capture=0
render=0
for option in "$@"; do
    case "$option" in
        --capture) capture=1 ;;
        --render) render=1 ;;
        --pointer|--buttons) ;;
        --live) live=1 ;;
        *) echo "Usage: macOS/test-window.sh [--capture|--render] [--pointer] [--buttons] [--live]" >&2; exit 64 ;;
    esac
done
if [[ "$capture" == 1 && "$render" == 1 ]]; then
    echo "Choose a single evidence mode" >&2
    exit 64
fi
if [[ "$live" == 1 && "$PWD" != "$HOME/workspace/SweepPkg-unified" ]]; then
    echo "Live check requires the approved worktree" >&2
    exit 64
fi
args=(--package-path macOS --scratch-path .build/macOS --configuration debug --disable-automatic-resolution)
swift build "${args[@]}" --product SweepPkg -j 4 -Xswiftc -warnings-as-errors >&2
bin="$(swift build "${args[@]}" --show-bin-path)"
scratch="$(mktemp -d "$PWD/.build/window-check.XXXXXX")"
app="$scratch/WindowCheck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 644 macOS/Resources/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.jadesnow7.sweeppkg.windowcheck "$app/Contents/Info.plist"
install -m 644 macOS/Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
if [[ -f "$bin/SweepPkgCore.o" ]]; then
    objects=("$bin/SweepPkgCore.o" "$bin/SweepPkgPresentation.o")
else
    objects=("$bin"/SweepPkgCore.build/*.swift.o "$bin"/SweepPkgPresentation.build/*.swift.o)
fi
swiftc -j 4 -swift-version 6 -warnings-as-errors -parse-as-library -D SWEEPPKG_WINDOW_TEST \
    -target "$(uname -m)-apple-macosx14.0" -I "$bin" -I "$bin/Modules" \
    macOS/Sources/SweepPkgMac/*.swift macOS/Tests/Window/WindowTest.swift \
    "${objects[@]}" -o "$app/Contents/MacOS/SweepPkg"
codesign --force --sign - --timestamp=none "${app#"$PWD"/}"
if [[ "$live" == 1 ]]; then
    set -- "$@" --folder "$PWD/macOS"
fi
cd "$scratch"
printf 'Evidence in .build/%s\n' "${scratch##*/}"
"$app/Contents/MacOS/SweepPkg" "$@" | tee window-test.log
grep -qx 'PASS SweepPkg native window' window-test.log
