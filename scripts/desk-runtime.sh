#!/bin/bash
# Build the isolated, universal runtime for the library window.
set -euo pipefail
stage="$1"
resources="$2"
version=v22.23.5
mkdir -p "$stage" "$resources/Library" build/downloads
for arch in arm64 x64; do
  name="node-$version-darwin-$arch"
  archive="build/downloads/$name.tar.gz"
  if [[ "$arch" == arm64 ]]; then
    digest=e7131995759b61a0170b646010d2ad35a5d37b4cb0d471f3e8317eac6f742f3d
  else
    digest=c53383238206b9ae4db23c5d8a63645e2e753bec8ab51a49cc81939aa64e9422
  fi
  if ! printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c --status; then
    curl -fLsS --retry 2 "https://nodejs.org/dist/$version/$name.tar.gz" -o "$archive"
    printf '%s  %s\n' "$digest" "$archive" | shasum -a 256 -c
  fi
  tar -xzf "$archive" -C "$stage" "$name/bin/node" "$name/LICENSE"
done
lipo -create "$stage/node-$version-darwin-arm64/bin/node" "$stage/node-$version-darwin-x64/bin/node" -output "$resources/../MacOS/library-node"
codesign --force --sign - "$resources/../MacOS/library-node"
cp "$stage/node-$version-darwin-arm64/LICENSE" "$resources/Library/Node-LICENSE"
cp -R desk "$resources/Library/"
mkdir -p "$resources/Library/windows"
cp windows/{images,saves,tiles,gamecube-banner,library}.cjs "$resources/Library/windows/"

