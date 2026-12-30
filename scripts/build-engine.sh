#!/bin/zsh
# Builds libtinyasr.a from the vendored Rust source and unpacks the three language
# packs (English, French, Arabic) plus the VAD, language-ID and paragraph models.
set -euo pipefail
cd "${0:A:h}/.."

export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
if ! command -v cargo >/dev/null; then
  echo "cargo not found. Install Rust: brew install rustup && rustup default stable" >&2
  exit 1
fi

( cd Vendor/tinyasr && cargo build --release --features c-api )

models=(en-ru-uk.tzf fr-de.tzf ar.tzf silero_vad.onnx tinylid.bin tinypar.tpar)
hf="https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
mkdir -p Vendor/tinyasr/models Resources/Models
for m in $models; do
  gz="Vendor/tinyasr/models/$m.gz"
  if [[ ! -f $gz ]]; then
    echo "Downloading $m.gz"
    curl -fL --progress-bar -o "$gz" "$hf/$m.gz"
  fi
  if [[ ! -f Resources/Models/$m || $gz -nt Resources/Models/$m ]]; then
    gunzip -c "$gz" > "Resources/Models/$m"
  fi
done
echo "Engine ready: Vendor/tinyasr/target/release/libtinyasr.a + Resources/Models"
