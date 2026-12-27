#!/usr/bin/env bash
# sign.sh <App.app> <project.entitlements|-> [rnios-extensions.json] — distribution-sign an iOS app bundle with rcodesign.
#
# Secrets come only from the environment (never the repo):
#   IOS_P12_PATH            path to the Apple Distribution certificate+key (.p12)
#   IOS_P12_PASSWORD        its password (or IOS_P12_PASSWORD_FILE)
#   IOS_PROFILE_PATH        App Store provisioning profile (.mobileprovision)
#   IOS_EXTENSION_PROFILE_PATHS  one profile per app extension (widgets...), separated by ":"; matched by bundle ID
# Optional:
#   IOS_SIGN_LINK=1         IOS_PROFILE_PATH is an ad hoc profile (build-ipa --link)
#   IOS_SIGN_ADHOC=1        ad-hoc signature only (structure test, not installable on stock iOS)
#
# Steps: embed profile -> build entitlements (profile ∩ project, get-task-allow=false)
#        -> sign nested frameworks/dylibs (no entitlements) -> sign app with entitlements -> verify.
set -euo pipefail
app="$1"; proj_ent="${2:--}"; ext_map="${3:-}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
log() { printf '\033[1;35m[sign]\033[0m %s\n' "$*"; }

if [[ "${IOS_SIGN_ADHOC:-0}" == 1 ]]; then
  log "ad-hoc signing $app"
  rcodesign sign "$app" >/dev/null
  exit 0
fi

: "${IOS_P12_PATH:?set IOS_P12_PATH to your Apple Distribution .p12}"
: "${IOS_PROFILE_PATH:?set IOS_PROFILE_PATH to your App Store .mobileprovision}"
if [[ -n "${IOS_P12_PASSWORD_FILE:-}" ]]; then pwfile="$IOS_P12_PASSWORD_FILE"
else : "${IOS_P12_PASSWORD:?set IOS_P12_PASSWORD or IOS_P12_PASSWORD_FILE}"
     pwfile="$work/pw"; umask 077; printf '%s' "$IOS_P12_PASSWORD" > "$pwfile"; fi

# --- decode a provisioning profile (CMS-signed plist) without macOS `security`
decode_profile() {
  openssl smime -inform der -verify -noverify -in "$1" -out "$2" 2>/dev/null \
    || openssl cms -inform der -verify -noverify -in "$1" -out "$2" 2>/dev/null \
    || { echo "cannot decode provisioning profile $1" >&2; exit 1; }
}
bundle_id_of() { python3 -c 'import plistlib,sys;print(plistlib.load(open(sys.argv[1],"rb"))["CFBundleIdentifier"])' "$1/Info.plist"; }
platform="$(python3 -c 'import plistlib,sys;print(plistlib.load(open(sys.argv[1],"rb")).get("DTPlatformName") or "iphoneos")' "$app/Info.plist")"
# make_entitlements <bundle> <profile> <project entitlements|-> <out>: embeds the profile and writes the entitlements
make_entitlements() {
  decode_profile "$2" "$4.profile"
  python3 "$here/entitlements.py" --profile "$4.profile" --project "$3" \
    --bundle-id "$(bundle_id_of "$1")" --platform "$platform" --out "$4" $([[ "${IOS_SIGN_LINK:-0}" == 1 ]] && echo --adhoc)
  cp "$2" "$1/embedded.mobileprovision"
}
# Prints the profile from IOS_EXTENSION_PROFILE_PATHS that is for this bundle ID.
extension_profile() {
  local p ps; IFS=: read -ra ps <<<"${IOS_EXTENSION_PROFILE_PATHS:-}"
  for p in "${ps[@]}"; do
    [[ -n "$p" ]] || continue
    decode_profile "$p" "$work/candidate.plist"
    python3 - "$work/candidate.plist" "$1" <<'PY' && { echo "$p"; return 0; }
import plistlib, sys
pid = plistlib.load(open(sys.argv[1], "rb"))["Entitlements"]["application-identifier"].split(".", 1)[1]
sys.exit(0 if pid == sys.argv[2] or (pid.endswith("*") and sys.argv[2].startswith(pid[:-1])) else 1)
PY
  done
  return 1
}

bundle_id="$(bundle_id_of "$app")"
make_entitlements "$app" "$IOS_PROFILE_PATH" "$proj_ent" "$work/entitlements.plist"

# Nested code first, deepest first. Frameworks get no entitlements (matches Xcode's CodeSign for embedded
# frameworks); an app extension is signed like an app, with its own profile and entitlements.
mapfile -t nested < <(find "$app" -mindepth 2 \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' \) -print | awk '{print length, $0}' | sort -rn | cut -d' ' -f2-)
for n in "${nested[@]}"; do
  log "sign $(basename "$n")"
  rm -rf "$n/_CodeSignature"
  ent_args=()
  if [[ "$n" == *.appex ]]; then
    ext_id="$(bundle_id_of "$n")"
    ext_profile="$(extension_profile "$ext_id")" \
      || { echo "no profile for the extension $(basename "$n") ($ext_id): add one to IOS_EXTENSION_PROFILE_PATHS" >&2; exit 1; }
    ext_ent="$([[ -f "$ext_map" ]] && jq -r --arg n "$(basename "$n")" '.[$n] // "-"' "$ext_map" || echo -)"
    make_entitlements "$n" "$ext_profile" "$ext_ent" "$work/$(basename "$n").plist"
    ent_args=(--entitlements-xml-file "$work/$(basename "$n").plist")
  fi
  rcodesign sign --p12-file "$IOS_P12_PATH" --p12-password-file "$pwfile" \
    --timestamp-url none --exclude '**' "${ent_args[@]}" "$n" >/dev/null
done

log "sign $(basename "$app") ($bundle_id)"
rm -rf "$app/_CodeSignature"
rcodesign sign --p12-file "$IOS_P12_PATH" --p12-password-file "$pwfile" --timestamp-url none \
  --exclude '**' --entitlements-xml-file "$work/entitlements.plist" "$app" >/dev/null

# `verify` takes single Mach-O files, not bundles.
for b in "$app" "${nested[@]}"; do
  [[ -d "$b" ]] || { rcodesign verify "$b" >/dev/null 2>&1 || log "note: rcodesign verify reported issues in $b"; continue; }
  exe="$b/$(python3 -c 'import plistlib,sys;print(plistlib.load(open(sys.argv[1],"rb"))["CFBundleExecutable"])' "$b/Info.plist")"
  rcodesign verify "$exe" >/dev/null 2>&1 || log "note: rcodesign verify reported issues in $exe"
done
log "signed"
