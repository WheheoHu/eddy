#!/usr/bin/env bash
# Downloads the pdfium library that eddy-pdf uses.
#
# Prebuilt by https://github.com/paulocoutinhox/pdfium-lib (pdfium is
# BSD-3-Clause). The archive is pinned by release tag and sha256 and unpacked
# under build/pdfium/<platform>/. On macOS eddy-pdf links the static
# libpdfium.a: .cargo/config.toml points PDFIUM_STATIC_LIB_PATH_* at the
# unpacked lib directory, so every cargo command finds it without extra
# flags. On Windows eddy-pdf loads pdfium.dll from next to the executable at
# runtime: copy build/pdfium/windows/release/lib/x64/pdfium.dll there (the
# import library in the archive is not needed).
#
# Usage: scripts/fetch-pdfium.sh [macos|ios|windows]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLATFORM="${1:-macos}"
RELEASE="8046d"

case "$PLATFORM" in
  ios) SHA256="311714974d8c3f2338eebfdf527565ef7c40043c7386207106f3efd1c15708eb" ;;
  macos) SHA256="1f718f8aeee279c8021de5d61ea9a604613fbfa2d83d79172d9086d711778554" ;;
  windows) SHA256="14d4a3e2bb90b6346877a26aeaac412401f16c5210d890f4f5819ec82903cc56" ;;
  *) echo "unknown platform: $PLATFORM" >&2; exit 1 ;;
esac

DEST="$ROOT/build/pdfium/$PLATFORM"
case "$PLATFORM" in
  ios) LIB="$DEST/arm64-device/libpdfium.a" ;;
  macos) LIB="$DEST/release/lib/libpdfium.a" ;;
  windows) LIB="$DEST/release/lib/x64/pdfium.dll" ;;
esac
STAMP="$DEST/.release"

has_library() {
  [[ -f "$LIB" ]] && { [[ "$PLATFORM" != ios ]] || [[ -f "$DEST/arm64-simulator/libpdfium.a" ]]; }
}

if has_library && [[ -f "$STAMP" && "$(cat "$STAMP")" == "$RELEASE" ]]; then
  echo "pdfium $RELEASE ($PLATFORM) already at $DEST"
  exit 0
fi

mkdir -p "$ROOT/build/pdfium"
ZIP="$ROOT/build/pdfium/$PLATFORM-$RELEASE.zip"
URL="https://github.com/paulocoutinhox/pdfium-lib/releases/download/$RELEASE/$PLATFORM.zip"

# macOS has shasum; Git Bash on Windows (GitHub's runners included) only has
# sha256sum on its PATH. The hash is compared here instead of with --check,
# which the two tools and their BSD and GNU versions do not agree on.
checksum_ok() {
  local actual
  if command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "$ZIP")"
  else
    actual="$(sha256sum "$ZIP")"
  fi
  # GNU sha256sum puts a backslash first when it had to escape the file name.
  actual="${actual#\\}"
  [[ "${actual%% *}" == "$SHA256" ]]
}

# macOS has unzip (and bsdtar as tar); Git for Windows dropped unzip from Git
# Bash, where tar on PATH is GNU tar (which cannot read .zip), while Windows
# 10+ ships bsdtar as System32\tar.exe. Running from build/pdfium with plain
# relative names keeps drive letters and MSYS path conversion out of the way.
unpack_zip() {
  local zip_name="${ZIP##*/}"
  local dest_name="${DEST##*/}"
  if command -v unzip >/dev/null 2>&1; then
    unzip -q "$ZIP" -d "$DEST"
    return
  fi
  local win_root="${SystemRoot:-${SYSTEMROOT:-}}"
  local win_tar=""
  if [[ -n "$win_root" ]]; then
    if command -v cygpath >/dev/null 2>&1; then
      win_tar="$(cygpath -u "$win_root")/System32/tar.exe"
    else
      win_tar="$win_root/System32/tar.exe"
    fi
  elif [[ -f /c/Windows/System32/tar.exe ]]; then
    win_tar="/c/Windows/System32/tar.exe"
  elif [[ -f /mnt/c/Windows/System32/tar.exe ]]; then
    win_tar="/mnt/c/Windows/System32/tar.exe"
  fi
  if [[ -n "$win_tar" && -f "$win_tar" ]]; then
    (cd "$ROOT/build/pdfium" && "$win_tar" -xf "$zip_name" -C "$dest_name")
  elif command -v bsdtar >/dev/null 2>&1; then
    (cd "$ROOT/build/pdfium" && bsdtar -xf "$zip_name" -C "$dest_name")
  elif [[ "$(tar --version 2>/dev/null || true)" == *bsdtar* ]]; then
    (cd "$ROOT/build/pdfium" && tar -xf "$zip_name" -C "$dest_name")
  elif command -v powershell.exe >/dev/null 2>&1; then
    (cd "$ROOT/build/pdfium" && powershell.exe -NoProfile -NonInteractive -Command \
      "\$ErrorActionPreference = 'Stop'; \$ProgressPreference = 'SilentlyContinue'; Expand-Archive -LiteralPath '$zip_name' -DestinationPath '$dest_name' -Force")
  elif command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -e "$ZIP" "$DEST"
  else
    echo "need unzip or bsdtar to unpack $ZIP" >&2
    return 1
  fi
}

if [[ ! -f "$ZIP" ]] || ! checksum_ok; then
  echo "downloading $URL"
  curl -fL --retry 3 -o "$ZIP.part" "$URL"
  mv "$ZIP.part" "$ZIP"
fi
checksum_ok || {
  echo "checksum mismatch for $ZIP" >&2
  rm -f "$ZIP"
  exit 1
}

rm -rf "$DEST"
mkdir -p "$DEST"
unpack_zip
# rustc needs ar archives, not the universal Mach-O containers in device/
# and simulator/. The same release includes both individual arm64 slices.
if [[ "$PLATFORM" == ios ]]; then
  for slice in arm64-device arm64-simulator; do
    mkdir -p "$DEST/$slice"
    cp "$DEST/release/lib/libpdfium_$slice.a" "$DEST/$slice/libpdfium.a"
  done
fi
if ! has_library; then
  echo "expected $LIB after unpacking $ZIP" >&2
  exit 1
fi
echo "$RELEASE" >"$STAMP"
rm -f "$ZIP"
echo "pdfium $RELEASE ($PLATFORM) ready at $DEST"
