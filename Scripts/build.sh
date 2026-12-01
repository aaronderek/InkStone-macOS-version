#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
sources=(Sources/*.swift)
flags=(-O -whole-module-optimization -swift-version 5 -target arm64-apple-macos13.0)
test_dir=
executable=Inkstone
if [[ "${1:-}" == "--test" ]]; then
    shift
    test_dir="$(mktemp -d "${TMPDIR:-/tmp}/inkstone-check.XXXXXX")"
    trap 'rm -rf -- "$test_dir"' EXIT
    executable=InkstoneVerification
    bundle="$test_dir/$executable.app"
    sources+=(Tests/*.swift)
    flags+=(-D INKSTONE_VERIFICATION)
else
    bundle="$PWD/Inkstone.app"
fi
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "${TMPDIR:-/tmp}/inkstone-swift-cache"
cp Resources/Info.plist "$app/Info.plist"
if [[ -n "$test_dir" ]]; then
    # Native window tests register with Launch Services when they run.
    /usr/libexec/PlistBuddy \
        -c 'Set :CFBundleIdentifier studio.inkstone.verification' \
        -c 'Set :CFBundleName InkStone Verification' \
        -c 'Set :CFBundleDisplayName InkStone Verification' \
        -c "Set :CFBundleExecutable $executable" \
        -c 'Delete :CFBundleDocumentTypes' \
        -c 'Delete :UTExportedTypeDeclarations' "$app/Info.plist"
fi
cp Resources/*.metal Resources/Spectral-LICENSE.txt Resources/Assets.car Resources/Inkstone.icns "$app/Resources/"
if [[ -d Resources/WhatsNew ]]; then
    rm -rf "$app/Resources/WhatsNew"
    cp -R Resources/WhatsNew "$app/Resources/WhatsNew"
fi
binary="$app/MacOS/$executable"
swiftc "${flags[@]}" -lsqlite3 -module-cache-path "${TMPDIR:-/tmp}/inkstone-swift-cache" "${sources[@]}" -o "$binary"
codesign --force --sign - "$bundle"
if [[ -z "$test_dir" ]]; then
    # Launch Services uses the application bundle's modification date when refreshing registration.
    touch "$bundle"
else
    "$binary" --self-test "$@"
fi
