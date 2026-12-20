#!/usr/bin/env bash
# Usage: scripts/build-ios-app.sh [debug|release] [simulator|device]
# Build both arm64 slices so the generated project can switch destinations.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source scripts/env.sh
PROFILE="${1:-debug}"
case "$PROFILE" in
  debug) CONFIG=Debug; RUST_PROFILE=dev ;;
  release) CONFIG=Release; RUST_PROFILE=release ;;
  *) echo "expected debug or release" >&2; exit 1 ;;
esac
case "${2:-simulator}" in
  simulator) DEST="generic/platform=iOS Simulator" ;;
  device) DEST="generic/platform=iOS" ;;
  *) echo "expected simulator or device" >&2; exit 1 ;;
esac

scripts/fetch-pdfium.sh ios
scripts/fetch-mobile-fonts.sh
export IPHONEOS_DEPLOYMENT_TARGET=18.0
export CARGO_PROFILE_DEV_DEBUG="${CARGO_PROFILE_DEV_DEBUG:-0}"
DEVICE=aarch64-apple-ios
SIM=aarch64-apple-ios-sim
cargo build --locked -p eddy-ffi --target "$SIM" --target "$DEVICE" --profile "$RUST_PROFILE"
OUT=build/ios
GEN="$OUT/uniffi"
HEADERS="$OUT/headers"
KIT=apple/EddyKit
mkdir -p "$GEN" "$HEADERS"
cargo run --locked -q -p uniffi-bindgen -- generate \
  --metadata-no-deps "target/$SIM/$PROFILE/libeddy_ffi.dylib" --language swift --out-dir "$GEN"
cp "$GEN/EddyFFI.h" "$HEADERS/"
cp "$GEN/EddyFFI.modulemap" "$HEADERS/module.modulemap"
rm -rf "$OUT/EddyFFI.xcframework"
xcodebuild -create-xcframework \
  -library "target/$SIM/$PROFILE/libeddy_ffi.a" -headers "$HEADERS" \
  -library "target/$DEVICE/$PROFILE/libeddy_ffi.a" -headers "$HEADERS" \
  -output "$OUT/EddyFFI.xcframework"
rm -rf "$KIT/EddyFFI.xcframework"
mv "$OUT/EddyFFI.xcframework" "$KIT/"
mkdir -p "$KIT/Sources/EddyKit/Generated"
cp "$GEN/EddyKit.swift" "$KIT/Sources/EddyKit/Generated/"

xcodegen generate --spec apple/project-ios.yml
# Installation uses the development team you select in Xcode.
xcodebuild -project apple/EddyMobile.xcodeproj -scheme EddyMobile \
  -configuration "$CONFIG" -destination "$DEST" -derivedDataPath "$OUT/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build
