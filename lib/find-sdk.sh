#!/usr/bin/env bash
# find-sdk.sh — print the Darwin "Developer" directory installed by `xtool sdk install`.
# Honors RNIOS_DEVELOPER_DIR. Exits 1 if nothing is installed.
set -euo pipefail
if [[ -n "${RNIOS_DEVELOPER_DIR:-}" && -d "$RNIOS_DEVELOPER_DIR/Platforms/iPhoneOS.platform" ]]; then
  echo "$RNIOS_DEVELOPER_DIR"; exit 0
fi
x="${XDG_CONFIG_HOME:-$HOME/.config}/xtool/darwin.xtoolsdk/Xcode.app/Contents/Developer"
[[ -d "$x/Platforms/iPhoneOS.platform" ]] && { echo "$x"; exit 0; }
for base in "$HOME/.swiftpm/swift-sdks" "${XDG_CONFIG_HOME:-$HOME/.config}/swiftpm/swift-sdks" "$HOME/.local/share/xtool"; do
  [[ -d "$base" ]] || continue
  d="$(find -L "$base" -maxdepth 5 -type d -name iPhoneOS.platform -path '*/Platforms/*' 2>/dev/null | head -1)"
  [[ -n "$d" ]] && { dirname "$(dirname "$d")"; exit 0; }
done
exit 1
