#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/bootstrap.sh
swift build -c release
APP="dist/Zetah Dictate.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp .build/release/ZetahDictate "$APP/Contents/MacOS/ZetahDictate"
cp .assets/en-es-it-pt.tzf .assets/silero_vad.onnx .assets/tinypar.tpar "$APP/Contents/Resources/"
cp Vendor/tinyasr/LICENSE "$APP/Contents/Resources/TinyASR-LICENSE.txt"
codesign --force --sign "${SIGNING_IDENTITY:--}" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Aplicación creada en $APP"
