#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ENGINE_REV=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
MODEL_REV=0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239
mkdir -p Vendor .assets
if [ ! -d Vendor/tinyasr/.git ]; then
  git init Vendor/tinyasr
  git -C Vendor/tinyasr remote add origin https://github.com/dkaraush/tinyasr.git
  git -C Vendor/tinyasr sparse-checkout init --cone
  git -C Vendor/tinyasr sparse-checkout set src include
  git -C Vendor/tinyasr fetch --depth 1 --filter=blob:none origin "$ENGINE_REV"
  git -C Vendor/tinyasr checkout --detach FETCH_HEAD
fi
test "$(git -C Vendor/tinyasr rev-parse HEAD)" = "$ENGINE_REV"
test -z "$(git -C Vendor/tinyasr status --porcelain --untracked-files=no)"
(cd Vendor/tinyasr && cargo build --release --offline --features c-api)
download_model() {
  local file="$1" hash="$2"
  if ! printf '%s  %s\n' "$hash" ".assets/$file" | shasum -a 256 -c --status; then
    curl --fail --location --retry 2 "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$MODEL_REV/models/$file" -o ".assets/$file.part"
    printf '%s  %s\n' "$hash" ".assets/$file.part" | shasum -a 256 -c
    mv ".assets/$file.part" ".assets/$file"
  fi
  printf '%s  %s\n' "$hash" ".assets/$file" | shasum -a 256 -c
  gzip -dc ".assets/$file" > ".assets/${file%.gz}.part"
  mv ".assets/${file%.gz}.part" ".assets/${file%.gz}"
}
download_model en-es-it-pt.tzf.gz 7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20
download_model silero_vad.onnx.gz 4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13
download_model tinypar.tpar.gz cc84c450dd4e4fd84932e09f1e4154cced22ce2026a2e949d26ceeca072a4d50
