#!/usr/bin/env bash
# gen-appicon.sh <source.png> <out/AppIcon.appiconset>
# Builds a classic (all-sizes) iPhone + iPad + marketing AppIcon set from one square PNG.
# Used when the project's icon is an Icon Composer `.icon` (no Linux compiler exists) or a
# single-size appiconset. Alpha is flattened onto white: App Store rejects transparent icons.
set -euo pipefail
src="$1"; out="$2"
command -v magick >/dev/null && IM=magick || IM=convert
mkdir -p "$out"
# idiom size(points) scale
specs="iphone 20 2
iphone 20 3
iphone 29 2
iphone 29 3
iphone 38 2
iphone 38 3
iphone 40 2
iphone 40 3
iphone 60 2
iphone 60 3
iphone 64 2
iphone 64 3
iphone 68 2
iphone 76 2
ipad 20 1
ipad 20 2
ipad 29 1
ipad 29 2
ipad 40 1
ipad 40 2
ipad 76 1
ipad 76 2
ipad 83.5 2
ios-marketing 1024 1"
images="[]"
while read -r idiom pts scale; do
  px=$(awk "BEGIN{printf \"%d\", $pts*$scale}")
  name="icon-${idiom}-${pts}@${scale}x.png"
  [[ -f "$out/$name" ]] || $IM "$src" -background white -alpha remove -alpha off \
      -resize "${px}x${px}!" -strip "PNG24:$out/$name"
  images=$(jq --arg i "$idiom" --arg s "${pts}x${pts}" --arg sc "${scale}x" --arg f "$name" \
      '. + [{idiom:$i, size:$s, scale:$sc, filename:$f}]' <<<"$images")
done <<<"$specs"
jq -n --argjson images "$images" '{images:$images, info:{author:"xcode", version:1}}' > "$out/Contents.json"
