#!/bin/sh
# Builds build/Panelpair.app from the Swift package and signs it ad hoc.
# With --install, also replaces /Applications/Panelpair.app and restarts the app.
set -eu
cd "$(dirname "$0")"

install=false
case "${1:-}" in
    --install) install=true ;;
    "") ;;
    *)
        echo "usage: ./build.sh [--install]" >&2
        exit 2
        ;;
esac

swift build -c release
binary="$(swift build -c release --show-bin-path)/Panelpair"

mkdir -p build
work=$(mktemp -d "$PWD/build/stage.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Panelpair.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Panelpair"
cp Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/"
# Compile the Icon Composer document into Assets.car (light, dark, tinted and clear
# renditions for macOS 26 and later) and AppIcon.icns for older systems.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --app-icon AppIcon \
    --output-partial-info-plist "$work/icon.plist" >/dev/null
# English is the source language. Compile the String Catalog into sv.lproj and add the
# Swedish Info.plist strings, such as the local network permission text.
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$app/Contents/Resources" >/dev/null
cp Resources/sv.lproj/InfoPlist.strings "$app/Contents/Resources/sv.lproj/InfoPlist.strings"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
if [ -e build/Panelpair.app ]; then
    mv build/Panelpair.app "$work/previous-build.app"
fi
mv "$app" build/Panelpair.app
app=build/Panelpair.app
echo "$app"

if [ "$install" = true ]; then
    target=/Applications/Panelpair.app
    if [ -L "$target" ] || { [ -e "$target" ] &&
        [ "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" != io.github.uxsmedjan.panelpair ]; }; then
        echo "Unexpected app at $target. Installation stopped." >&2
        exit 1
    fi
    # Stage on the destination volume before quitting the running copy.
    stage=$(mktemp -d /Applications/.panelpair.XXXXXXXX)
    ditto "$app" "$stage/Panelpair.app"
    codesign --verify --deep --strict "$stage/Panelpair.app"
    old="$stage/previous.app"
    if [ -d "$target" ]; then
        ditto -c -k --keepParent "$target" "$work/previous.zip"
        mv "$work/previous.zip" build/Panelpair-previous.zip
        # Terminate only the installed bundle. A normal quit lets it restore its gamma table.
        xcrun swift - <<'SWIFT'
import AppKit
let installed = URL(fileURLWithPath: "/Applications/Panelpair.app", isDirectory: true)
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.uxsmedjan.panelpair")
for app in apps where app.bundleURL?.path == installed.path {
    guard app.terminate() else { exit(1) }
    let deadline = Date().addingTimeInterval(5)
    while !app.isTerminated && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    guard app.isTerminated else { exit(1) }
}
SWIFT
        mv "$target" "$old"
    fi
    if ! mv "$stage/Panelpair.app" "$target" || ! codesign --verify --strict "$target" || ! open "$target"; then
        if [ -e "$target" ]; then mv "$target" "$stage/failed.app"; fi
        if [ -e "$old" ]; then mv "$old" "$target"; open "$target"; fi
        exit 1
    fi
    if [ -d "$old" ]; then rm -rf "$old"; fi
    rmdir "$stage"
    echo "installed $target"
fi
