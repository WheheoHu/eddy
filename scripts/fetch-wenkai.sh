#!/usr/bin/env bash
# Unmodified LXGW WenKai Lite, released under the SIL Open Font License 1.1.
# Keep apple/EddyMobile/Fonts/OFL.txt in sync when changing the release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/apple/EddyMobile/Fonts"
URL="https://github.com/lxgw/LxgwWenKai-Lite/releases/download/v1.530"

fetch_face() {
    local name="LXGWWenKaiLite-$1.ttf" sha="$2"
    if [[ -f "$DEST/$name" ]] && echo "$sha  $DEST/$name" | shasum -a 256 --check --status; then
        return
    fi
    local tmp
    tmp="$(mktemp "$ROOT/build/$name.XXXXXX")"
    curl --fail --location --retry 3 --output "$tmp" "$URL/$name"
    echo "$sha  $tmp" | shasum -a 256 --check
    mv "$tmp" "$DEST/$name"
}

mkdir -p "$ROOT/build" "$DEST"
fetch_face Light   36aea9aea4d6029d89ba7665e147bdc78a7485088c03e6dd300055256ce99563
fetch_face Regular f799a538a3355877e597a0ae04050e897932c9ae7689eb9227c2953c5dd549ea
fetch_face Medium  9282063131640c9558a102560cf6d6f8ecc4bb441e74f2bcff032ce4786238d0
