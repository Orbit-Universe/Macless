# Sourced. Sets TS (the Tailscale CLI) and TS_HOST (this PC's HTTPS name on the tailnet).
# WSL has no Tailscale of its own here: the one on Windows forwards to localhost, which WSL shares.
APPS_DIR="${RNIOS_APPS_DIR:-$HOME/.local/share/rnios/apps}"
APPS_PORT=8090; APPS_HTTPS=8444; METRO_HTTPS=8445      # not 8443: Windows refused connections to it on the test PC
TS="$(command -v tailscale || true)"
[[ -n "$TS" ]] || TS="/mnt/c/Program Files/Tailscale/tailscale.exe"
[[ -x "$TS" ]] || { echo "Tailscale not found: install it on Windows and on the iPhone" >&2; exit 1; }
TS_HOST="$("$TS" status --json </dev/null | python3 -c 'import json,sys; print((json.load(sys.stdin).get("CertDomains") or [""])[0])')"
[[ -n "$TS_HOST" ]] || { echo "Tailscale HTTPS is off or Tailscale isn't connected: enable HTTPS at https://login.tailscale.com/admin/dns" >&2; exit 1; }
