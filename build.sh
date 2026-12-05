#!/bin/bash
# Arma «Neo Launcher.app» con los archivos de este repositorio.
# Builds "Neo Launcher.app" from the files in this repository.
#
# Uso / usage:  bash build.sh
# Necesita / needs: Xcode Command Line Tools (xcode-select --install)
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/Neo Launcher.app"

for f in NeoLauncher.swift neo-launcher Info.plist cs2_launcher.py neo_engine.sh; do
    [ -f "$DIR/$f" ] || { echo "✗ Falta / missing: $f"; exit 1; }
done
if ! xcrun --sdk macosx --find swiftc >/dev/null 2>&1; then
    echo "✗ No encuentro el compilador de Swift / Swift compiler not found."
    echo "  xcode-select --install   (y/and: sudo xcodebuild -license accept)"
    exit 1
fi

EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DIR/Info.plist")"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Compilando la interfaz / building the interface (SwiftUI)…"
xcrun --sdk macosx swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos13.0 \
    "$DIR/NeoLauncher.swift" -o "$TMP/NeoLauncherUI"

echo "==> Armando la app / assembling the app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/motor"
cp "$DIR/Info.plist" "$APP/Contents/Info.plist"
[ -f "$DIR/AppIcon.icns" ] && cp "$DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# La interfaz compilada; el arranque (neo-launcher) abre la más nueva que encuentre.
# The compiled interface; the startup script (neo-launcher) opens the newest one it finds.
cp "$TMP/NeoLauncherUI" "$APP/Contents/MacOS/NeoLauncherUI-local"
cp "$DIR/neo-launcher" "$APP/Contents/MacOS/$EXE"
chmod +x "$APP/Contents/MacOS/$EXE" "$APP/Contents/MacOS/NeoLauncherUI-local"
# Al abrirse, la app copia estos scripts a ~/NeoEngine si son más nuevos que los instalados.
# On launch, the app copies these scripts to ~/NeoEngine if they're newer than the installed ones.
cp "$DIR/cs2_launcher.py" "$DIR/neo_engine.sh" "$APP/Contents/Resources/motor/"

# Firma local (ad-hoc): Apple Silicon no abre programas sin firmar.
# Local ad-hoc signature: Apple Silicon won't run unsigned code.
codesign --force --deep --sign - "$APP"

echo "✓ Listo / done: $APP"
echo "  El motor se compila aparte / the engine is built separately: bash neo_engine.sh build"
