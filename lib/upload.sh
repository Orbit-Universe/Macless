#!/usr/bin/env bash
# upload.sh <App.ipa> — upload a build to App Store Connect with the `asc` CLI (buildUploads API).
# Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_PATH (the AuthKey_XXXX.p8).
#      ASC_APP_ID optional: numeric app id; defaults to the ipa's bundle id (asc resolves it).
# Nothing secret is written to disk or printed.
set -euo pipefail
ipa="$1"
: "${ASC_KEY_ID:?set ASC_KEY_ID}" "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}" "${ASC_PRIVATE_KEY_PATH:?set ASC_PRIVATE_KEY_PATH}"
export ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY_PATH

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
unzip -q -o "$ipa" 'Payload/*.app/Info.plist' -d "$tmp"
bid="$(python3 -c 'import plistlib,sys,glob;print(plistlib.load(open(glob.glob(sys.argv[1]+"/Payload/*.app/Info.plist")[0],"rb"))["CFBundleIdentifier"])' "$tmp")"
app="${ASC_APP_ID:-$bid}"
echo "[upload] $(basename "$ipa") -> App Store Connect app $app" >&2
# --verify-timeout surfaces immediate processing rejections (bad signature, missing icon, ...) here
# instead of only by email; --wait is opt-in because processing can take 10-60 minutes.
asc builds upload --app "$app" --ipa "$ipa" --if-exists skip --verify-timeout "${ASC_VERIFY_TIMEOUT:-3m}" \
  $([[ "${ASC_WAIT:-0}" == 1 ]] && echo --wait) --pretty
