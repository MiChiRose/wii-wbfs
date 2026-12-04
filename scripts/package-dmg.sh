#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/dist/Wii WBFS.app}"
output="${2:-$root/dist}"
python="${DMGBUILD_PYTHON:-python3}"
app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
plist="$app/Contents/Info.plist"

if [[ ! -x "$app/Contents/MacOS/WiiWBFS" ]]; then
    printf 'Build Wii WBFS first: %s\n' "$app" >&2
    exit 1
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    printf 'Invalid application version: %s\n' "$version" >&2
    exit 1
fi
architectures="$(lipo -archs "$app/Contents/MacOS/WiiWBFS")"
case "$architectures" in
    'arm64 x86_64'|'x86_64 arm64') ;;
    *) printf 'Expected Apple Silicon and Intel, found: %s\n' "$architectures" >&2; exit 1 ;;
esac
codesign --verify --deep --strict --all-architectures "$app"
if ! "$python" -c 'import dmgbuild'; then
    printf 'Install scripts/requirements-dmg.txt and point DMGBUILD_PYTHON at that environment.\n' >&2
    exit 1
fi

mkdir -p "$output"
output="$(cd "$output" && pwd)"
stage="$(mktemp -d "$output/.wii-wbfs-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
name="Wii-WBFS-v$version-installer.dmg"

swiftc -module-cache-path "$stage/SwiftModuleCache" "$root/scripts/InstallerArtwork.swift" -o "$stage/installer-artwork"
"$stage/installer-artwork" "$stage/InstallerBackground.png" 1
"$stage/installer-artwork" "$stage/InstallerBackground@2x.png" 2
"$python" -m dmgbuild -s "$root/scripts/dmg-settings.py" -D "app=$app" -D "artwork=$stage/InstallerBackground.png" \
    "Wii WBFS $version" "$stage/$name"
hdiutil verify "$stage/$name"
(cd "$stage" && shasum -a 256 "$name" > "$name.sha256")
mv "$stage/$name" "$stage/$name.sha256" "$output/"
printf 'Created %s\n' "$output/$name"
