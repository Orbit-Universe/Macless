#!/usr/bin/env bash
# android-build.sh — runs inside the rnios-android container for bin/build-apk-remote: expo prebuild + Gradle for one
# app already synced to ~/rnios/apps/<name>. Builds a release APK or AAB signed with the project's debug key; the PC
# re-signs it with the real key, which never reaches the server.
#
# usage: android-build.sh <name> <out-file>
# env:   RNIOS_FORMAT apk|aab (default apk); RNIOS_ABIS (default arm64-v8a); RNIOS_EAS_PROFILE; RNIOS_VERSION_CODE;
#        RNIOS_DEV=1 (the debug variant: a development build with expo-dev-client, no JavaScript inside);
#        RNIOS_CLEAN=1 (regenerate android/ and drop compiled files); RNIOS_JOBS (Gradle workers, default 3);
#        RNIOS_NINJA_JOBS (C++ jobs per native module, default 2); RNIOS_CCACHE_SIZE (default 10G); RNIOS_NO_CACHE=1
set -euo pipefail
log() { printf '\033[1;32m[android-build]\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[android-build] error:\033[0m %s\n' "$*" >&2; exit 1; }
step() { log "$*"; STEP_T=$SECONDS; }

NAME="$1"; OUT="$2"
FORMAT="${RNIOS_FORMAT:-apk}"; ABIS="${RNIOS_ABIS:-arm64-v8a}"; EASPROFILE="${RNIOS_EAS_PROFILE:-}"
JOBS="${RNIOS_JOBS:-3}"; NINJA_JOBS="${RNIOS_NINJA_JOBS:-2}"
export ANDROID_HOME="$HOME/android-sdk"; export ANDROID_SDK_ROOT="$ANDROID_HOME" GRADLE_USER_HOME="$HOME/.gradle"
export PATH="$HOME/.iosbuild/node/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export CI=1 EXPO_NO_TELEMETRY=1
SRC="$HOME/rnios/apps/$NAME"; STAGE="$HOME/rnios/android/$NAME"
[[ -f "$SRC/package.json" ]] || die "$SRC has no package.json"
command -v node >/dev/null || die "no node in ~/.iosbuild/node (the iOS toolchain's copy; run setup.sh there)"
t0=$SECONDS

# SDK: only the command-line tools are installed here. Gradle fetches the platform, build tools, NDK and CMake the
# project asks for, which needs the licences the PC's Android Studio already accepted (copied by build-apk-remote).
[[ -f "$ANDROID_HOME/licenses/android-sdk-license" ]] || die "no SDK licences in $ANDROID_HOME/licenses"
if [[ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]]; then
  step "installing the Android command-line tools"
  tmp="$(mktemp -d)"
  curl -fsSL -o "$tmp/tools.zip" https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip
  unzip -q "$tmp/tools.zip" -d "$tmp"
  mkdir -p "$ANDROID_HOME/cmdline-tools"; mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"; rm -rf "$tmp"
fi

# Stage: a copy of the synced app that keeps android/ (and its compiled files) between builds. node_modules is a
# hard-link copy, refreshed when the install changes.
mkdir -p "$STAGE"
rsync -a --delete --exclude /android/ --exclude /node_modules/ --exclude '/.env*' --exclude '/.rnios-*' "$SRC/" "$STAGE/"
cd "$STAGE"
lockkey() {   # missing lock files are fine (cat's error would stop the script)
  { cat "$SRC"/package-lock.json "$SRC"/yarn.lock "$SRC"/pnpm-lock.yaml "$SRC"/bun.lock \
    "$SRC"/node_modules/.package-lock.json 2>/dev/null || true; } | sha256sum | cut -c1-64
}
if [[ ! -d node_modules || "$(cat .rnios-modules 2>/dev/null)" != "$(lockkey)" ]]; then
  log "linking node_modules"
  rm -rf node_modules; cp -al "$SRC/node_modules" node_modules; lockkey > .rnios-modules
fi

# An eas.json build profile: its env goes into .env.production.local and the environment, its channel into the
# manifest (as EAS does). Profiles can inherit with "extends".
rm -f .env.production.local; CHANNEL=""
if [[ -n "$EASPROFILE" ]]; then
  EAS_JSON="$(jq -ce --arg p "$EASPROFILE" 'def prof($n): (.build[$n] // error("no build profile \($n)")) as $b
      | if $b.extends then (prof($b.extends) * $b) else $b end; prof($p)' eas.json)" \
    || die "eas.json has no build profile '$EASPROFILE'"
  CHANNEL="$(jq -r '.channel // empty' <<<"$EAS_JSON")"
  while IFS= read -r -d '' kv; do
    printf '%s=%s\n' "${kv%%=*}" "$(jq -n --arg v "${kv#*=}" '$v')" >> .env.production.local; export "$kv"
  done < <(jq -j '(.env // {}) | to_entries[] | "\(.key)=\(.value)\u0000"' <<<"$EAS_JSON")
  log "eas.json profile $EASPROFILE: channel ${CHANNEL:-none}, env $(jq -r '(.env // {}) | keys | join(" ")' <<<"$EAS_JSON")"
fi

# android/ is regenerated when what it is made from changes: the Expo config, the installed packages, local plugins.
step "reading the Expo config"
npx expo config --json --type prebuild > .rnios-config.json || die "could not read the Expo config (npx expo config)"
KEY="$( { cat .rnios-config.json; lockkey; { find plugins modules -type f -print0 2>/dev/null || true; } | sort -z \
  | xargs -0r sha256sum; } | sha256sum | cut -c1-64)"
if [[ "${RNIOS_CLEAN:-0}" == 1 || ! -d android || "$(cat .rnios-prebuild 2>/dev/null)" != "$KEY" ]]; then
  step "expo prebuild"
  rm -f .rnios-prebuild
  npx expo prebuild -p android --no-install --clean >&2
  echo "$KEY" > .rnios-prebuild
  log "prebuild done in $((SECONDS - STEP_T)) s"
else
  log "android/ unchanged (cached)"
fi

# The update channel, as EAS writes it: expo-updates sends it with every update request.
MANIFEST=android/app/src/main/AndroidManifest.xml
python3 - "$MANIFEST" "$CHANNEL" <<'PY'
import json, re, sys
path, channel = sys.argv[1:]
s = open(path).read()
name = "expo.modules.updates.UPDATES_CONFIGURATION_REQUEST_HEADERS_KEY"
s = re.sub(r'\s*<meta-data android:name="%s"[^>]*/>' % re.escape(name), "", s)
if channel:
    value = json.dumps({"expo-channel-name": channel}).replace('"', "&quot;")
    s = re.sub(r"(<application\b[^>]*>)", r'\1\n    <meta-data android:name="%s" android:value="%s"/>' % (name, value), s, 1)
open(path, "w").write(s)
PY
if [[ -n "${RNIOS_VERSION_CODE:-}" ]]; then
  sed -i -E "s/^(\s*versionCode\s+)[0-9]+/\1${RNIOS_VERSION_CODE}/" android/app/build.gradle
fi
log "version $(grep -oP 'versionName\s+"\K[^"]+' android/app/build.gradle) ($(grep -oP 'versionCode\s+\K[0-9]+' android/app/build.gradle))"

# AGP runs one ninja per native module with as many jobs as the machine has cores (16 on the server), whatever the
# container's CPU cap: several at once would blow the memory cap. A wrapper holds each ninja to RNIOS_NINJA_JOBS.
wrap_ninja() {
  local n
  for n in "$ANDROID_HOME"/cmake/*/bin/ninja; do
    [[ -f "$n" ]] || continue
    if ! grep -q rnios "$n" 2>/dev/null; then mv "$n" "$n.real"; fi
    printf '#!/bin/sh\n# rnios: cap the jobs (lib/android-build.sh)\nexec "$0.real" -j "${RNIOS_NINJA_JOBS:-2}" "$@"\n' > "$n"
    chmod +x "$n"
  done
}
[[ -d "$ANDROID_HOME/cmake" ]] || { log "installing CMake"; sdkmanager --install "cmake;3.22.1" >/dev/null; }
wrap_ninja; export RNIOS_NINJA_JOBS="$NINJA_JOBS"

# Compile caches, so a build after a native change (new package, prebuild --clean) reuses what didn't change:
# ccache for the C++ (CMake picks up the launcher variables) and Gradle's build cache for Java/Kotlin and other tasks.
# Both live in the shared home and survive the container. The staging path is the same every time, so hits are exact.
CACHE_FLAGS=()
if [[ "${RNIOS_NO_CACHE:-0}" != 1 ]]; then
  CACHE_FLAGS=(--build-cache)
  if command -v ccache >/dev/null; then
    export CCACHE_DIR="$HOME/.cache/ccache-android" CCACHE_MAXSIZE="${RNIOS_CCACHE_SIZE:-10G}" CCACHE_BASEDIR="$PWD" \
      CCACHE_NOHASHDIR=1 CCACHE_COMPILERCHECK=content CCACHE_SLOPPINESS=pch_defines,time_macros,include_file_mtime,include_file_ctime \
      CMAKE_C_COMPILER_LAUNCHER=ccache CMAKE_CXX_COMPILER_LAUNCHER=ccache
    ccache -z >/dev/null
  else log "ccache isn't in the image (rebuild rnios-android): C++ is compiled without a cache"; fi
fi

VARIANT=release; TASK=assembleRelease; [[ $FORMAT == aab ]] && TASK=bundleRelease
[[ "${RNIOS_DEV:-0}" == 1 ]] && { VARIANT=debug; TASK=assembleDebug; }
[[ "${RNIOS_CLEAN:-0}" == 1 ]] && rm -rf android/app/build android/app/.cxx
gradle() {
  (cd android && ./gradlew "$@" "${CACHE_FLAGS[@]}" --no-daemon --console=plain --max-workers="$JOBS" -PreactNativeArchitectures="$ABIS" \
    -Dorg.gradle.jvmargs="-Xmx3g -XX:MaxMetaspaceSize=1g -Dfile.encoding=UTF-8" -Pkotlin.daemon.jvmargs=-Xmx1536m) >&2 \
    || { wrap_ninja; die "gradle $* failed (log above; if it says the daemon disappeared, it hit the memory cap)"; }
}
# Two runs: the JavaScript steps (Metro bundle + Hermes, the expo-updates fingerprint) are Node processes of 2–3 GB, and
# alongside the Gradle and Kotlin JVMs and the C++ jobs they pushed a large app past the 7 GB cap. Run alone first, they
# are up to date in the second run.
if [[ $VARIANT == release ]]; then   # a development build loads its JavaScript from the dev server
  step "gradle: JavaScript bundle"
  gradle :app:createBundleReleaseJsAndAssets :app:createReleaseUpdatesResources
  log "bundle done in $((SECONDS - STEP_T)) s"
fi
step "gradle $TASK ($ABIS, $JOBS workers, $NINJA_JOBS C++ jobs each)"
gradle "$TASK"
wrap_ninja   # CMake versions Gradle downloaded during this build get the wrapper next time
log "gradle done in $((SECONDS - STEP_T)) s"
if [[ -n "${CCACHE_DIR:-}" ]]; then
  log "ccache: $(ccache --print-stats 2>/dev/null | awk -F'\t' '$1=="direct_cache_hit"||$1=="preprocessed_cache_hit"{h+=$2} $1=="cache_miss"{m=$2} END{printf "%d hits, %d compiled", h, m}'), $(du -sh "$CCACHE_DIR" | cut -f1) cached"
fi

if [[ $FORMAT == aab ]]; then BUILT=android/app/build/outputs/bundle/release/app-release.aab
else BUILT=android/app/build/outputs/apk/$VARIANT/app-$VARIANT.apk; fi
[[ -f "$BUILT" ]] || die "no $BUILT after the build"
mkdir -p "$(dirname "$OUT")"; cp "$BUILT" "$OUT"
log "built $(basename "$OUT") ($(du -h "$OUT" | cut -f1)) in $((SECONDS - t0)) s"
