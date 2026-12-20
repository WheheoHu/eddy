#!/usr/bin/env bash
# Unmodified fonts under the SIL Open Font License 1.1. Keep the notices
# under apple/EddyMobile/Fonts in sync when updating either release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/apple/EddyMobile/Fonts"
WENKAI="https://github.com/lxgw/LxgwWenKai-Lite/releases/download/v1.530"
SERIF="https://raw.githubusercontent.com/adobe-fonts/source-han-serif/2.003R/Variable/OTF/Subset"
mkdir -p "$ROOT/build" "$DEST"

fetch_font() (
    local url="$1" sha="$2" name="${1##*/}" tmp
    if [[ -f "$DEST/$name" ]] && echo "$sha  $DEST/$name" | shasum -a 256 --check --status; then
        exit 0
    fi
    tmp="$(mktemp "$ROOT/build/$name.XXXXXX")"
    trap 'rm -f "$tmp"' EXIT
    if ! curl --fail --location --connect-timeout 10 --speed-limit 1024 --speed-time 30 --retry 1 --output "$tmp" "$url"; then
        # The same Git blob is available via the GitHub API if the raw CDN stalls.
        [[ -n "${3:-}" ]] || exit 1
        curl --fail --location --retry 2 --header 'Accept: application/vnd.github.raw+json' --output "$tmp" "$3"
    fi
    echo "$sha  $tmp" | shasum -a 256 --check
    mv "$tmp" "$DEST/$name"
)

fetch_font "$WENKAI/LXGWWenKaiLite-Light.ttf"   36aea9aea4d6029d89ba7665e147bdc78a7485088c03e6dd300055256ce99563
fetch_font "$WENKAI/LXGWWenKaiLite-Regular.ttf" f799a538a3355877e597a0ae04050e897932c9ae7689eb9227c2953c5dd549ea
fetch_font "$WENKAI/LXGWWenKaiLite-Medium.ttf"  9282063131640c9558a102560cf6d6f8ecc4bb441e74f2bcff032ce4786238d0
fetch_font "$SERIF/SourceHanSerifCN-VF.otf" 0926369670e4b18b63ae2642ac5b57c2e03343c2f3083c4ec98e8c0117edea4f \
    "https://api.github.com/repos/adobe-fonts/source-han-serif/git/blobs/9c9fafe48cca7c60742b9e29370c9ba44ecebe53"
