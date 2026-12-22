#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/Sift.app"
PROFILE=debug
INSTALL=1
UNIVERSAL=0

for arg in "$@"; do
  case "$arg" in
    --release) PROFILE=release ;;
    --no-install) INSTALL=0 ;;
    --universal) UNIVERSAL=1 ;;
  esac
done

source "$HOME/.cargo/env" 2>/dev/null || true

RELEASE_ARG=""
if [ "$PROFILE" = "release" ]; then
  RELEASE_ARG="--release"
fi

generate_bindings() {
  local metadata_lib="$1"
  rm -rf "$ROOT/bindings"
  mkdir -p "$ROOT/bindings/include"
  CARGO_NET_OFFLINE=true "$ROOT/target/$PROFILE/uniffi-bindgen" generate \
    --library "$metadata_lib" \
    --language swift \
    --metadata-no-deps \
    --out-dir "$ROOT/bindings"
  mv "$ROOT/bindings/sift_engineFFI.h" "$ROOT/bindings/include/"
  mv "$ROOT/bindings/sift_engineFFI.modulemap" "$ROOT/bindings/include/module.modulemap"
}

if [ "$UNIVERSAL" = "1" ]; then
  for t in x86_64-apple-darwin aarch64-apple-darwin; do
    if ! rustup target list --installed | grep -qx "$t"; then
      echo "Нет Rust target $t. Установи: rustup target add $t" >&2
      exit 1
    fi
  done
  cargo build -p sift-engine --lib --target x86_64-apple-darwin $RELEASE_ARG
  cargo build -p sift-engine --lib --target aarch64-apple-darwin $RELEASE_ARG
  cargo build -p sift-engine --bin uniffi-bindgen $RELEASE_ARG
  HOSTLIB="$ROOT/target/x86_64-apple-darwin/$PROFILE/libsift_engine.dylib"
  LIBDIR="$ROOT/target/universal/$PROFILE"
  mkdir -p "$LIBDIR"
  lipo -create "$HOSTLIB" "$ROOT/target/aarch64-apple-darwin/$PROFILE/libsift_engine.dylib" -output "$LIBDIR/libsift_engine.dylib"
  generate_bindings "$HOSTLIB"
else
  cargo build -p sift-engine $RELEASE_ARG
  cargo build -p sift-engine --bin uniffi-bindgen $RELEASE_ARG
  LIBDIR="$ROOT/target/$PROFILE"
  generate_bindings "$LIBDIR/libsift_engine.dylib"
fi

mkdir -p "$ROOT/build"
: > "$ROOT/build/.metadata_never_index"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"

SWIFT_FLAGS=(
  -O -swift-version 5 -parse-as-library
  -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers -framework Quartz -framework AVFoundation -framework WebKit
  -I "$ROOT/bindings/include"
  -L "$LIBDIR" -lsift_engine
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks
)

if [ "$UNIVERSAL" = "1" ]; then
  TMP="$ROOT/build/obj"
  rm -rf "$TMP"
  mkdir -p "$TMP"
  for ARCH in x86_64 aarch64; do
    swiftc "${SWIFT_FLAGS[@]}" \
      -target "$ARCH-apple-macos14.0" \
      "$ROOT"/app/Sources/*.swift \
      "$ROOT/bindings/sift_engine.swift" \
      -o "$TMP/Sift-$ARCH"
  done
  lipo -create "$TMP/Sift-x86_64" "$TMP/Sift-aarch64" -output "$APP/Contents/MacOS/Sift"
  rm -rf "$TMP"
else
  swiftc "${SWIFT_FLAGS[@]}" \
    -target "$(uname -m)-apple-macos14.0" \
    "$ROOT"/app/Sources/*.swift \
    "$ROOT/bindings/sift_engine.swift" \
    -o "$APP/Contents/MacOS/Sift"
fi

cp "$LIBDIR/libsift_engine.dylib" "$APP/Contents/Frameworks/libsift_engine.dylib"
OLD_ID="$(otool -D "$APP/Contents/Frameworks/libsift_engine.dylib" | tail -1)"
if [ "$OLD_ID" != "@rpath/libsift_engine.dylib" ]; then
  install_name_tool -id "@rpath/libsift_engine.dylib" "$APP/Contents/Frameworks/libsift_engine.dylib"
  install_name_tool -change "$OLD_ID" "@rpath/libsift_engine.dylib" "$APP/Contents/MacOS/Sift"
fi
cp "$ROOT/app/Resources/Info.plist" "$APP/Contents/Info.plist"
cp -R "$ROOT"/app/Resources/*.lproj "$APP/Contents/Resources/"
cp "$ROOT/app/Resources/AppIcon.icns" "$APP/Contents/Resources/"
cp "$ROOT/app/Resources/Assets.car" "$APP/Contents/Resources/"
cp "$ROOT/app/Resources/world-land.json" "$APP/Contents/Resources/"
cp "$ROOT/app/Resources/ip-country.bin" "$APP/Contents/Resources/"
cp "$ROOT/app/Resources/ip-country-v6.bin" "$APP/Contents/Resources/"
if [ ! -f "$ROOT/app/Resources/ThirdPartyLicenses.json" ] \
   || [ "$ROOT/Cargo.lock" -nt "$ROOT/app/Resources/ThirdPartyLicenses.json" ] \
   || [ "$ROOT/LICENSE" -nt "$ROOT/app/Resources/ThirdPartyLicenses.json" ]; then
  python3 "$ROOT/scripts/generate-licenses.py"
fi
cp "$ROOT/app/Resources/ThirdPartyLicenses.json" "$APP/Contents/Resources/"
cp "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES" "$APP/Contents/Resources/"

codesign --force --sign - "$APP/Contents/Frameworks/libsift_engine.dylib"
codesign --force --sign - "$APP"

if [ "$INSTALL" = "0" ]; then
  echo "built: $APP"
  exit 0
fi

DEST="$HOME/Applications/Sift.app"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
rm -rf "$APP"
echo "Установлено: $DEST"
