#!/bin/bash
set -e

CACHE_DIR="/vercel/cache"
FLUTTER_DIR="$CACHE_DIR/flutter_sdk"
PUB_CACHE="$CACHE_DIR/pub_cache"

# Usar pub cache cacheado
export PUB_CACHE="$PUB_CACHE"
mkdir -p "$PUB_CACHE"

if [ -d "$FLUTTER_DIR/bin/flutter" ]; then
  echo "Reusing cached Flutter SDK..."
else
  echo "Cloning Flutter stable..."
  mkdir -p "$CACHE_DIR"
  git clone https://github.com/flutter/flutter.git --depth 1 -b stable "$FLUTTER_DIR"
fi

export PATH="$PATH:$FLUTTER_DIR/bin"

echo "Flutter version: $(flutter --version --machine 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get(\"frameworkVersion\",\"unknown\"))' 2>/dev/null || echo 'stable')"

echo "Getting dependencies..."
flutter pub get

echo "Building web..."
flutter build web --release

echo "Build completed!"
