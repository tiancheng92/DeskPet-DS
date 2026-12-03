#!/bin/sh
set -eu

source_png=$1
output=$2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
iconset="$tmp/AppIcon.iconset"
mkdir -p "$iconset" "$(dirname "$output")"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$source_png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$source_png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
OXIPNG=$(command -v oxipng || ([ -x /opt/homebrew/bin/oxipng ] && echo /opt/homebrew/bin/oxipng) || true)
if [ -n "$OXIPNG" ]; then
    "$OXIPNG" -q -o 4 --nc --nb --strip safe "$iconset"/*.png || true
fi
iconutil -c icns "$iconset" -o "$output"
