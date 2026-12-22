#!/usr/bin/env bash
# Build one EddyKit for both Xcode projects. The iOS entry point requires
# both mobile targets. Mac-only toolchains (including CI) need neither.
# Usage: scripts/build-apple.sh [debug|release] [auto|ios]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source scripts/env.sh
PROFILE="${1:-debug}"
PLATFORMS="${2:-auto}"
case "$PROFILE" in
  debug) RUST_PROFILE=dev ;;
  release) RUST_PROFILE=release ;;
  *) echo "expected debug or release" >&2; exit 1 ;;
esac
case "$PLATFORMS" in
  auto|ios) ;;
  *) echo "expected auto or ios" >&2; exit 1 ;;
esac

MAC=aarch64-apple-darwin
DEVICE=aarch64-apple-ios
SIM=aarch64-apple-ios-sim
has_target() {
  local libdir
  libdir="$(rustc --target "$1" --print target-libdir)" && [[ -d "$libdir" ]]
}
if has_target "$DEVICE" && has_target "$SIM"; then
  TARGETS=("$MAC" "$DEVICE" "$SIM")
elif [[ "$PLATFORMS" == ios ]]; then
  echo "Install the iOS targets with: rustup target add $DEVICE $SIM" >&2
  exit 1
else
  TARGETS=("$MAC")
fi

# Both app scripts can run together. Serialize only the shared build, then
# let Xcode use each project's own DerivedData in parallel.
mkdir -p build
exec 9>build/eddy-apple.lock
lockf 9

scripts/fetch-pdfium.sh macos
MACOSX_DEPLOYMENT_TARGET=15.0 cargo build --locked --profile "$RUST_PROFILE" \
  --target "$MAC" -p eddy-ffi -p eddy-capture-host -p eddy-cli
if [[ "${#TARGETS[@]}" -gt 1 ]]; then
  scripts/fetch-pdfium.sh ios
  IPHONEOS_DEPLOYMENT_TARGET=18.0 CARGO_PROFILE_DEV_DEBUG="${CARGO_PROFILE_DEV_DEBUG:-0}" \
    cargo build --locked --profile "$RUST_PROFILE" --target "$DEVICE" --target "$SIM" -p eddy-ffi
fi

# All slices expose the same UniFFI API. Generate its Swift source and
# headers once from the host library, then stage the complete framework.
OUT="target/$MAC/$PROFILE"
STAGE="$(mktemp -d "$ROOT/build/eddy-apple.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
cargo run --locked -q -p uniffi-bindgen -- generate \
  --library "$OUT/libeddy_ffi.dylib" --language swift --out-dir "$STAGE"
mkdir "$STAGE/headers"
mv "$STAGE/EddyFFI.h" "$STAGE/headers/"
mv "$STAGE/EddyFFI.modulemap" "$STAGE/headers/module.modulemap"

LIBRARIES=()
for target in "${TARGETS[@]}"; do
  LIBRARIES+=(-library "target/$target/$PROFILE/libeddy_ffi.a" -headers "$STAGE/headers")
done
xcodebuild -create-xcframework "${LIBRARIES[@]}" -output "$STAGE/EddyFFI.xcframework"

# Xcode lists the slices in a different order across identical builds.
xcrun python3 - "$STAGE/EddyFFI.xcframework/Info.plist" <<'PY'
import pathlib, plistlib, sys

path = pathlib.Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info["AvailableLibraries"].sort(key=lambda lib: lib["LibraryIdentifier"])
path.write_bytes(plistlib.dumps(info))
PY

# Never remove the framework from under an open project. Publish only
# changed files so the second build leaves the first one's inputs alone.
KIT=apple/EddyKit
mkdir -p "$KIT/Sources/EddyKit/Generated" build/helpers
rsync -rc --delay-updates --delete-after "$STAGE/EddyFFI.xcframework/" "$KIT/EddyFFI.xcframework/"
rsync -c "$STAGE/EddyKit.swift" "$KIT/Sources/EddyKit/Generated/"
rsync -c "$OUT/eddy-capture-host" build/helpers/
rsync -c "$OUT/eddy-cli" build/helpers/eddy

echo "EddyFFI.xcframework ($PROFILE) ready for ${TARGETS[*]}"
