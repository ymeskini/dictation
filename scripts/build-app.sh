#!/bin/zsh
# Builds build/Dictation.app: release binary + models + icon, signed with the local
# Apple Development certificate (a stable signature keeps the Microphone and
# Accessibility grants across rebuilds). Falls back to ad-hoc signing.
set -euo pipefail
cd "${0:A:h}/.."

if [[ ! -f Vendor/tinyasr/target/release/libtinyasr.a || ! -f Resources/Models/en-ru-uk.tzf ]]; then
  scripts/build-engine.sh
fi

swift build -c release --product Dictation
bin="$(swift build -c release --show-bin-path)/Dictation"

app=build/Dictation.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Models"
cp "$bin" "$app/Contents/MacOS/Dictation"
cp Resources/Info.plist "$app/Contents/Info.plist"
# -c clones on APFS, so the ~130 MB of models cost no extra disk or time.
for m in en-ru-uk.tzf fr-de.tzf ar.tzf silero_vad.onnx tinylid.bin tinypar.tpar; do
  cp -c "Resources/Models/$m" "$app/Contents/Resources/Models/$m"
done

if [[ ! -f Resources/AppIcon.icns || scripts/make-icon.swift -nt Resources/AppIcon.icns ]]; then
  swift scripts/make-icon.swift Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

identity="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
if [[ -z $identity ]]; then
  echo "No Apple Development certificate found; signing ad hoc (permissions reset on every rebuild)."
  identity="-"
fi
codesign --force --options runtime --entitlements Resources/Dictation.entitlements \
  --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app (signed: $identity)"
