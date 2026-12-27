#!/usr/bin/env bash
# gen-tvicon.sh <icon.png> <out/Name.brandassets>
# Makes a complete Apple TV icon (layered icon, App Store icon, top shelf images) from a square app icon, for projects
# without TV artwork of their own: the icon in the middle, on a background continued from its left edge (so plain and top-to-bottom gradient icons have no seam).
set -euo pipefail
src="$1"; out="$2"
command -v magick >/dev/null && IM=magick || IM=convert
info='"info":{"version":1,"author":"rnios"}'
mkdir -p "$out"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; flat="$tmp/icon.png"; edge="$tmp/edge.png"
$IM "$src" -background white -alpha remove -alpha off -resize 1440x1440! -strip "PNG24:$flat"
$IM "$flat" -crop 4x1440+2+0 +repage -scale 1x1440! "PNG24:$edge"

stack() {   # stack <name> <width> <height> <scales...>
  local name="$1" w="$2" h="$3" s images; shift 3
  for layer in Front Back; do
    local dir="$out/$name.imagestack/$layer.imagestacklayer"; mkdir -p "$dir/Content.imageset"; images=""
    for s in "$@"; do
      local size="$((w * s))x$((h * s))"
      if [[ $layer == Back ]]; then $IM "$edge" -resize "$size!" "PNG24:$dir/Content.imageset/$layer$s.png"
      else $IM "$flat" -resize "x$((h * s))" -background none -gravity center -extent "$size" "PNG32:$dir/Content.imageset/$layer$s.png"; fi
      images+="${images:+,}{\"filename\":\"$layer$s.png\",\"idiom\":\"tv\",\"scale\":\"${s}x\"}"
    done
    echo "{\"images\":[$images],$info}" > "$dir/Content.imageset/Contents.json"
    echo "{$info}" > "$dir/Contents.json"
  done
  echo "{\"layers\":[{\"filename\":\"Front.imagestacklayer\"},{\"filename\":\"Back.imagestacklayer\"}],$info}" > "$out/$name.imagestack/Contents.json"
}
shelf() {   # shelf <name> <width> <height>
  local dir="$out/$1.imageset" s; mkdir -p "$dir"
  for s in 1 2; do
    $IM "$edge" -resize "$(($2 * s))x$(($3 * s))!" \( "$flat" -resize "x$(($3 * s))" \) -gravity center -composite "PNG24:$dir/$s.png"
  done
  echo "{\"images\":[{\"filename\":\"1.png\",\"idiom\":\"tv\",\"scale\":\"1x\"},{\"filename\":\"2.png\",\"idiom\":\"tv\",\"scale\":\"2x\"}],$info}" > "$dir/Contents.json"
}
stack "App Icon" 400 240 1 2
stack "App Icon - App Store" 1280 768 1
shelf "Top Shelf Image" 1920 720
shelf "Top Shelf Image Wide" 2320 720
cat > "$out/Contents.json" <<JSON
{"assets":[
{"filename":"App Icon.imagestack","idiom":"tv","role":"primary-app-icon","size":"400x240"},
{"filename":"App Icon - App Store.imagestack","idiom":"tv","role":"primary-app-icon","size":"1280x768"},
{"filename":"Top Shelf Image.imageset","idiom":"tv","role":"top-shelf-image","size":"1920x720"},
{"filename":"Top Shelf Image Wide.imageset","idiom":"tv","role":"top-shelf-image-wide","size":"2320x720"}],$info}
JSON
