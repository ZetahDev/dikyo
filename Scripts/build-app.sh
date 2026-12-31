#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/bootstrap.sh
swift build -c release
./Scripts/make-icons.sh
APP="dist/Dikyo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp .build/release/Dikyo "$APP/Contents/MacOS/Dikyo"
cp .assets/en-es-it-pt.tzf .assets/silero_vad.onnx .assets/tinypar.tpar "$APP/Contents/Resources/"
cp .build/brand/AppIcon.icns .build/brand/DikyoMark.png "$APP/Contents/Resources/"
cp Vendor/tinyasr/LICENSE "$APP/Contents/Resources/TinyASR-LICENSE.txt"
cp Resources/Unicode-LICENSE.txt "$APP/Contents/Resources/Unicode-LICENSE.txt"
codesign --force --sign "${SIGNING_IDENTITY:--}" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Aplicación creada en $APP"
