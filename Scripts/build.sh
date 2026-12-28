#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$PWD/dist/MyAlbums.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/MyAlbums.iconset
cp "$bin/MyAlbums" "$app/Contents/MacOS/MyAlbums"
cp Resources/Info.plist "$app/Contents/Info.plist"
model="$app/Contents/Resources/SFace.mlmodelc"
if [[ -d "$model" ]]; then rm -rf "$model"; fi
xcrun coremlcompiler compile Resources/SFace.mlmodel "$app/Contents/Resources" > /dev/null
cp Resources/SFace-LICENSE.txt Resources/SFace-NOTICE.txt "$app/Contents/Resources/"
swiftc -parse-as-library Sources/MyAlbums/Scenery.swift Scripts/MakeIcon.swift -o .build/MakeIcon
.build/MakeIcon "$PWD/.build/MyAlbums.iconset"
iconutil -c icns .build/MyAlbums.iconset -o "$app/Contents/Resources/MyAlbums.icns"
codesign --force --sign - --identifier local.myalbums.frame --timestamp=none "$app"
codesign --verify --strict "$app"
"$app/Contents/MacOS/MyAlbums" --check-model
echo "$app"
