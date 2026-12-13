#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
project="$PWD"
cache="$project/build"
downloads="$cache/downloads"
vendor="$cache/vendor"
channels="$vendor/x-channel-manager-wii-main"
wit="$vendor/wit-v3.05a-r8638-mac"
node_deps="$vendor/node"
product="$project/dist/Wii WBFS.app"

for command in swiftc lipo codesign sips iconutil node npm curl shasum unzip patch; do
    if ! command -v "$command" >/dev/null; then
        printf 'Required build tool missing: %s\n' "$command" >&2
        exit 1
    fi
done

mkdir -p "$downloads" "$channels" "$node_deps" "$project/dist"
stage="$(mktemp -d "$cache/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

fetch() {
    local name="$1" hash="$2" url="$3" archive
    archive="$downloads/$name"
    if [[ ! -f "$archive" ]] || ! printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c --status; then
        curl -fLsS --retry 2 "$url" -o "$stage/$name"
        printf '%s  %s\n' "$hash" "$stage/$name" | shasum -a 256 -c
        mv -f "$stage/$name" "$archive"
    fi
}

fetch x-channel-manager.tar.gz a4819b08ef0e03983860379b4b67980541947ae1a95ef7f5dc805a8de9a56649 \
    https://codeload.github.com/Hackerman696/x-channel-manager-wii/tar.gz/405d74457684bac8194179b2c88f6eeb6a1ced78
fetch usbloadergx-uneo.wad 17fed08e433b4baccf020fbf73aa28c8b7a21426d82f909ecb1281410521b3cb \
    'https://raw.githubusercontent.com/wiidev/usbloadergx/0eb2244f711e6ab5eab78518ba236306c362c753/USBLoaderGX_forwarder%5BUNEO%5D.wad'
fetch wiigsc-1.1.zip 1da88f26ae48afad0815c4399190d92a2941d44cada3566dd026749d76672e82 \
    https://github.com/modmii/WiiGSC/releases/download/1.1/WiiGSC.zip
fetch wit.tar.gz 670fd1920eb0390ecdc2553942df71f0ced43c63c8e83588a23705b569d25213 \
    https://wit.wiimm.de/download/wit-v3.05a-r8638-mac.tar.gz
nod_version=v2.0.0-alpha.12
nod_release="https://github.com/encounter/nod/releases/download/$nod_version"
fetch nodtool-macos-arm64 524c0b27c0c4289e435df4474d288ea7e63d6a34814cc7c650231688dd1e53b4 \
    "$nod_release/nodtool-macos-arm64"
fetch nodtool-macos-x86_64 d1e7ba904c2e557fafbd3bf2d9b75a7901a2bf1568c0fb3a505fca0f30b0a833 \
    "$nod_release/nodtool-macos-x86_64"
fetch "nod-$nod_version.tar.gz" e696c90d37cbf9f1daf9edafca021c2a4006a9b9d7261af6f573f602522aa5cc \
    "https://codeload.github.com/encounter/nod/tar.gz/refs/tags/$nod_version"

tar -xzf "$downloads/x-channel-manager.tar.gz" --strip-components 1 -C "$channels"
patch -s "$channels/src/lib/wad/modern-generator.ts" < scripts/wiigsc-usb.patch
tar -xzf "$downloads/wit.tar.gz" -C "$vendor"
cp scripts/package.json scripts/package-lock.json "$node_deps/"
npm ci --prefix "$node_deps" --cache "$cache/npm-cache" --prefer-offline --ignore-scripts --no-audit --no-fund --userconfig /dev/null --registry https://registry.npmjs.org

app="$stage/Wii WBFS.app"
macos="$app/Contents/MacOS"
resources="$app/Contents/Resources"
tiles="$resources/Wii Tiles"
notices="$resources/Source"
wit_notes="$resources/Wiimms ISO Tools"
nod_notes="$resources/nodtool"
mkdir -p "$macos" "$tiles" "$notices" "$wit_notes" "$nod_notes" "$resources/Console Art"
cp Assets/Consoles/*.png "$resources/Console Art/"
cp Info.plist "$app/Contents/"
cp "$wit/bin/wit" "$macos/wit"
cp "$wit/gpl-2.0.txt" "$wit_notes/GPL-2.0.txt"
cp "$wit/doc/wit-source.txt" "$wit_notes/Source.txt"
lipo -create "$downloads/nodtool-macos-arm64" "$downloads/nodtool-macos-x86_64" -output "$macos/nodtool"
chmod +x "$macos/nodtool"
for license in LICENSE-MIT LICENSE-APACHE; do
    tar -xOf "$downloads/nod-$nod_version.tar.gz" "nod-${nod_version#v}/$license" > "$nod_notes/$license"
done
cp "$channels/assets/wiigsc-v1.1/"{universal-base.wxd,USBLoaderGXForwarderSD.dol} "$tiles/"
unzip -p "$downloads/wiigsc-1.1.zip" 'Loaders/USBLoaderGXForwarder.dol' > "$tiles/USBLoaderGXForwarder.dol"
printf '%s  %s\n' ff31340547ddf9eaad6ccc10491333fe59770d0fe978fc233e504c0399d7d671 \
    "$tiles/USBLoaderGXForwarder.dol" | shasum -a 256 -c --status
unzip -p "$downloads/wiigsc-1.1.zip" 'Loaders/CFGUSBForwarder.dol' > "$tiles/CFGUSBForwarder.dol"
printf '%s  %s\n' 7080f8e904c597cb63f647bacfb86a9545b2b131e42b2712a9304a0f6b0a422e \
    "$tiles/CFGUSBForwarder.dol" | shasum -a 256 -c --status
cp "$downloads/usbloadergx-uneo.wad" "$tiles/loader-banner.wad"
cp "$channels/THIRD_PARTY_NOTICES.md" "$notices/X-Channel Manager Wii notices.md"
cp "$downloads/x-channel-manager.tar.gz" "$notices/x-channel-manager-wii-source.tar.gz"
cp "$node_deps/node_modules/aes-js/LICENSE.txt" "$notices/aes-js license.txt"
cp LICENSE THIRD_PARTY_NOTICES.md "$notices/"
tar --exclude=node_modules -czf "$notices/Wii WBFS source.tar.gz" Info.plist Icon.swift LibraryWindow.swift InstalledCardView.swift DiscWriter.swift WBFSApp.swift ConverterModel.swift \
    Batch.swift GameCubeBanner.swift GameCubeMemoryCards.swift RussianPatches.swift WiiTiles.swift AppearanceMaterials.swift Tutorial.swift TileEngine.ts LICENSE THIRD_PARTY_NOTICES.md README.md Assets docs scripts desk windows

NODE_PATH="$node_deps/node_modules" "$node_deps/node_modules/.bin/esbuild" TileEngine.ts \
    --bundle --platform=browser --format=iife --target=safari16 --minify --legal-comments=eof \
    --outfile="$tiles/tile-engine.js"

swiftc -module-cache-path "$cache/SwiftModuleCache" Icon.swift -o "$stage/render-icon"
"$stage/render-icon" "$stage/AppIcon.png"
iconset="$stage/WiiWBFSIcon.iconset"
mkdir "$iconset"
for points in 16 32 128 256 512; do
    doubled=$((points * 2))
    sips -z "$points" "$points" "$stage/AppIcon.png" --out "$iconset/icon_${points}x${points}.png" >/dev/null
    sips -z "$doubled" "$doubled" "$stage/AppIcon.png" --out "$iconset/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/WiiWBFSIcon.icns"

for arch in arm64 x86_64; do
    swiftc -swift-version 6 -warnings-as-errors -O -target "${arch}-apple-macosx13.0" \
        -module-cache-path "$cache/SwiftModuleCache" \
        Batch.swift GameCubeBanner.swift GameCubeMemoryCards.swift RussianPatches.swift ConverterModel.swift WiiTiles.swift AppearanceMaterials.swift Tutorial.swift LibraryWindow.swift InstalledCardView.swift DiscWriter.swift WBFSApp.swift -o "$stage/WiiWBFS-$arch"
done
lipo -create "$stage/WiiWBFS-arm64" "$stage/WiiWBFS-x86_64" -output "$macos/WiiWBFS"
codesign --force --sign - "$macos/wit"
codesign --force --sign - "$macos/nodtool"
bash scripts/desk-runtime.sh "$stage" "$resources"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

if [[ -e "$product" ]]; then
    mv "$product" "$stage/previous.app"
fi
if ! mv "$app" "$product"; then
    if [[ -e "$stage/previous.app" ]]; then
        mv "$stage/previous.app" "$product"
    fi
    exit 1
fi
printf 'Built %s\n' "$product"
