#!/usr/bin/env bash
# Usage: scripts/build-ios-app.sh [debug|release] [simulator|device]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source scripts/env.sh
PROFILE="${1:-debug}"
case "$PROFILE" in
  debug) CONFIG=Debug ;;
  release) CONFIG=Release ;;
  *) echo "expected debug or release" >&2; exit 1 ;;
esac
case "${2:-simulator}" in
  simulator) DEST="generic/platform=iOS Simulator" ;;
  device) DEST="generic/platform=iOS" ;;
  *) echo "expected simulator or device" >&2; exit 1 ;;
esac

scripts/build-apple.sh "$PROFILE" ios
scripts/fetch-mobile-fonts.sh
OUT=build/ios

xcodegen generate --spec apple/project-ios.yml
# Installation uses the development team you select in Xcode.
xcodebuild -project apple/EddyMobile.xcodeproj -scheme EddyMobile \
  -configuration "$CONFIG" -destination "$DEST" -derivedDataPath "$OUT/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build
