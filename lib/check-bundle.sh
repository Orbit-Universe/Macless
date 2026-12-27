#!/usr/bin/env bash
# check-bundle.sh <App.app> — static checks App Store Connect would otherwise fail on later.
set -euo pipefail
app="$1"; fail=0
err() { printf '\033[1;31m[check]\033[0m %s\n' "$*" >&2; fail=1; }
ok()  { printf '\033[1;32m[check]\033[0m %s\n' "$*" >&2; }
pl()  { python3 -c 'import plistlib,sys;d=plistlib.load(open(sys.argv[1],"rb"));v=d.get(sys.argv[2]);print("" if v is None else v)' "$1" "$2"; }

exe="$(pl "$app/Info.plist" CFBundleExecutable)"
[[ -f "$app/$exe" ]] || err "main executable $exe missing"
file "$app/$exe" | grep -q 'Mach-O 64-bit.*arm64' && ok "executable is arm64 Mach-O" || err "executable is not arm64 Mach-O: $(file -b "$app/$exe")"

# Every Mach-O must target the app's platform (LC_BUILD_VERSION: 2 is iOS, 3 is tvOS) and carry no simulator/macOS slices.
if [[ "$(pl "$app/Info.plist" DTPlatformName)" == appletvos ]]; then want=tvos; wantnum=3; else want=ios; wantnum=2; fi
while IFS= read -r -d '' f; do
  file -b "$f" | grep -q Mach-O || continue
  plat="$(llvm-objdump --macho --all-headers "$f" 2>/dev/null | awk '/cmd LC_BUILD_VERSION/{b=1} b&&/platform/&&!p{print $2; p=1}')"
  case "${plat,,}" in $wantnum|$want|"") : ;; *) err "$(realpath --relative-to="$app" "$f"): platform $plat is not $want" ;; esac
  if llvm-lipo -archs "$f" 2>/dev/null | grep -qw x86_64; then err "$f has an x86_64 slice"; fi
done < <(find "$app" -type f -print0)
[[ $fail == 1 ]] || ok "all binaries target $want"

# Frameworks: each needs Info.plist with matching CFBundleExecutable and MinimumOSVersion.
for fw in "$app"/Frameworks/*.framework; do
  [[ -d "$fw" ]] || continue
  [[ -f "$fw/Info.plist" ]] || { err "$(basename "$fw") has no Info.plist"; continue; }
  fexe="$(pl "$fw/Info.plist" CFBundleExecutable)"
  [[ -f "$fw/$fexe" ]] || err "$(basename "$fw"): executable $fexe missing"
  [[ -n "$(pl "$fw/Info.plist" MinimumOSVersion)" ]] || err "$(basename "$fw"): MinimumOSVersion missing (ITMS-90530)"
done
# iOS finds a widget's `@main` through __swift5_entry; without it the extension crashes as soon as it starts.
for ex in "$app"/PlugIns/*.appex; do
  [[ -d "$ex" ]] || continue
  eexe="$ex/$(pl "$ex/Info.plist" CFBundleExecutable)"
  [[ -f "$eexe" ]] || { err "$(basename "$ex"): executable missing"; continue; }
  [[ "$(pl "$ex/Info.plist" NSExtension)" == *com.apple.widgetkit-extension* ]] || continue
  if grep -q '__swift5_entry' < <(llvm-objdump --macho --private-headers "$eexe"); then ok "$(basename "$ex") has its Swift entry point"
  else err "$(basename "$ex") has no Swift entry point: its @main file was not compiled"; fi
done
# Symbols deferred to launch must be provided by something in the bundle.
python3 "$(dirname "${BASH_SOURCE[0]}")/check-flat-symbols.py" "$app" && ok "launch-time symbols resolve" || err "unresolved launch-time symbols"
# Static libraries or headers must not ship inside the app.
find "$app" -name '*.a' | grep -q . && err "static libraries (.a) inside the bundle"
[[ -f "$app/Assets.car" ]] && ok "Assets.car present" || { [[ $want == tvos ]] || err "Assets.car missing (app icon will be rejected)"; }
if [[ "${RNIOS_DEV:-0}" == 1 ]]; then ok "development build: JavaScript comes from the dev server"
elif [[ -f "$app/main.jsbundle" ]]; then ok "main.jsbundle present ($(file -b "$app/main.jsbundle" | cut -c1-40))"; else err "main.jsbundle missing"; fi
[[ -f "$app/PrivacyInfo.xcprivacy" ]] && ok "PrivacyInfo.xcprivacy present" || err "PrivacyInfo.xcprivacy missing (ITMS-91053 risk)"
exit $fail
