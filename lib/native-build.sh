#!/usr/bin/env bash
# native-build.sh <ios dir> <workspace> <scheme> <Release|Debug> <outdir> [iphoneos|appletvos]
# Builds the app target with xtool (Apple's open-source SwiftBuild engine reading the .xcworkspace),
# unsigned. Prints the path of the built .app on stdout; build logs go to stderr.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ios="$1"; ws="$2"; scheme="$3"; cfg="$4"; out="$5"; platform="${6:-iphoneos}"
cd "$ios"
cat > xtool.yml <<EOF2
version: 1
project: $(basename "$ws")
scheme: $scheme
skipLSP: true
EOF2
lc="$(tr '[:upper:]' '[:lower:]' <<<"$cfg")"
# SwiftBuild runs clang's dependency scanner inside xtool's process and keeps thousands of module
# files open on large workspaces (Expo: ~110 pods). Linux's default soft limit of 1024 makes the scans
# fail with "Too many open files" and then crashes xtool (SIGILL/SIGSEGV). macOS allows far more.
ulimit -n 65536 2>/dev/null || ulimit -n "$(ulimit -Hn)" 2>/dev/null || true
[[ "$(ulimit -n)" -ge 8192 ]] || echo "warning: open-file limit is $(ulimit -n); large projects may fail (raise it in /etc/security/limits.conf)" >&2
triple=(); [[ "$platform" != appletvos ]] || triple=(--triple arm64-apple-tvos)   # xtool builds for iOS by default
mkdir -p "$out"
log="$out/xtool-build.log"
# --verbose is the only way to see a failing task's output; keep it in the log, show progress lines.
set +e
# Cap parallelism by memory. SwiftBuild sizes its job pool from the CPUs the process may use, and on an
# 8 GB WSL box 12 parallel clang/swift jobs (~1-1.5 GB each on Expo's C++/Swift) thrash swap until the
# machine stops responding. taskset limits both the pool size and the CPUs. RNIOS_JOBS overrides.
avail_mb="$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)"
jobs="${RNIOS_JOBS:-$(( avail_mb / 1500 ))}"
(( jobs < 2 )) && jobs=2
(( jobs > $(nproc) )) && jobs=$(nproc)
echo "native build: $jobs parallel jobs (${avail_mb} MB available; set RNIOS_JOBS to override)" >&2
# WSL's memory is Windows' memory. When Windows runs short it pages the VM out: nothing looks wrong inside WSL, but every
# compile stalls, and a 15-minute build takes an hour. So check Windows itself.
ps_exe=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
if [[ -x "$ps_exe" && "${RNIOS_SKIP_MEMCHECK:-0}" != 1 ]]; then
  win="$(timeout 90 "$ps_exe" -NoProfile -Command '[math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB, 1).ToString([cultureinfo]::InvariantCulture)
    Get-Process | Group-Object Name | ForEach-Object { [pscustomobject]@{n=$_.Name; m=($_.Group | Measure-Object WorkingSet64 -Sum).Sum} } |
      Sort-Object m -Descending | Select-Object -First 5 | ForEach-Object { "{0} {1} GB" -f $_.n, [math]::Round($_.m/1GB, 1) }' \
    </dev/null 2>/dev/null | tr -d '\r' || true)"
  free_gb="$(head -1 <<<"$win")"
  if [[ "$free_gb" =~ ^[0-9.]+$ ]] && awk "BEGIN{exit !($free_gb < ${RNIOS_MIN_WINDOWS_GB:-3})}"; then
    echo "WARNING: Windows has only $free_gb GB of memory free, so this build may run several times slower." >&2
    echo "  Close heavy apps (largest now: $(tail -n +2 <<<"$win" | paste -sd, | sed 's/,/, /g')) and build again for a normal time." >&2
  elif ! [[ "$free_gb" =~ ^[0-9.]+$ ]]; then
    # Windows took over 90 s to answer, which itself usually means it is short of memory.
    echo "WARNING: couldn't read Windows' free memory (no answer in 90 s); if this build is slow, close heavy apps and retry." >&2
  fi
fi
# RNIOS_MEMLOG=<file>: record the peak memory of each compile job by kind (tunes the job limit above).
if [[ -n "${RNIOS_MEMLOG:-}" ]]; then
  python3 "$here/memlog.py" "$RNIOS_MEMLOG" &
  memlog_pid=$!
fi
build() { taskset -c "0-$((jobs - 1))" xtool dev build --configuration "$lc" --scheme "$scheme" "${triple[@]}" --verbose > "$log" 2>&1; }
build; rc=$?
# llbuild (inside xtool) can abort when a file disappears while it is listing a folder. That's a matter of timing, not of
# the project, and finished work is kept, so try once more. Any other failure is reported as it is.
if [[ $rc == 134 ]] && grep -aq 'ErrorOr.h.*Cannot get value when an error exists' "$log"; then
  echo "xtool's build engine aborted on a file that disappeared while it was reading a folder; trying once more" >&2
  mv "$log" "$log.aborted"; build; rc=$?
fi
[[ -z "${memlog_pid:-}" ]] || kill "$memlog_pid" 2>/dev/null || true
set -e
if [[ $rc != 0 ]]; then
  python3 "$here/swb-failures.py" "$log" 5 >&2 || true
  echo "xtool build failed (exit $rc); full log: $log" >&2
  exit $rc
fi
# Icon and asset warnings (a missing size, a see-through layer) don't fail the build, so show them. The log holds each
# task's output as one escaped string, with \n between lines. Only appears when the asset catalog was compiled this time.
{ grep -aoE 'actool: warning: ([^\\"]|\\[^n])*' "$log" | grep -v 'ignoring unknown flag' | sort -u | sed "s/^actool: warning:/WARNING:/; s/\\\\'/'/g" >&2; } || true
# xtool copies the finished app to xtool/<name>.app, for Debug and Release, and prints where.
app="$(sed -n 's/^Wrote to \(.*\.app\)$/\1/p' "$log" | tail -1)"
[[ -n "$app" && -x "$app/$(basename "$app" .app)" ]] || { echo "could not locate built .app (with executable)" >&2; exit 1; }
rm -rf "$out/$(basename "$app")"
cp -a "$app" "$out/"
echo "$out/$(basename "$app")"
