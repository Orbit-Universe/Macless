#!/usr/bin/env bash
# setup.sh — provision a clean WSL2 Ubuntu (24.04) for building iOS .ipa files from Expo projects.
#
# Usage:
#   ./setup.sh                      # install toolchains (needs sudo once for apt)
#   ./setup.sh --sdk /path/Xcode_26.x.xip   # also extract the iOS SDK from an Xcode .xip
#
# Everything except apt packages lands in $IOSBUILD_HOME (default ~/.iosbuild). Re-running is safe.
set -euo pipefail

IOSBUILD_HOME="${IOSBUILD_HOME:-$HOME/.iosbuild}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$IOSBUILD_HOME/bin"
NODE_VERSION="${NODE_VERSION:-v26.15.0}"
# Must match the Swift compiler inside the Xcode the SDK came from (Xcode 26.6 = Swift 6.3.2): RN/Expo
# sources pick APIs by compiler version (`#if compiler(>=6.4) // Xcode 27`), so a newer compiler with an
# older SDK reaches for APIs the SDK doesn't have. build-ipa checks this.
SWIFT_VERSION="${SWIFT_VERSION:-6.3.2}"
XTOOL_VERSION="${XTOOL_VERSION:-2.0.0-beta.2}"
RCODESIGN_VERSION="${RCODESIGN_VERSION:-0.29.0}"
ASC_VERSION="${ASC_VERSION:-7.17.0}"
XIP=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sdk) XIP="$2"; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

log() { printf '\033[1;34m[setup]\033[0m %s\n' "$*"; }
mkdir -p "$BIN" "$IOSBUILD_HOME/dl"
cd "$IOSBUILD_HOME/dl"

ARCH="$(uname -m)"   # x86_64 | aarch64
[[ "$ARCH" == x86_64 || "$ARCH" == aarch64 ]] || { echo "unsupported arch $ARCH"; exit 1; }

# ---------------------------------------------------------------- apt
APT_PKGS=(build-essential clang lld llvm cmake ninja-build unzip p7zip-full cpio curl git jq rsync file
  python3 python3-pip libxml2-dev libssl-dev zlib1g-dev libbz2-dev liblzma-dev uuid-dev pkg-config
  ruby-full libcurl4-openssl-dev libsqlite3-dev libncurses-dev libfuse2t64 usbmuxd
  libimobiledevice-utils libplist-utils imagemagick gnupg2 libedit2 libpython3-dev libz3-dev
  libarchive-tools librsvg2-bin)
missing=()
for p in "${APT_PKGS[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if ((${#missing[@]})); then
  log "apt install: ${missing[*]}"
  if [[ $EUID -eq 0 ]]; then SUDO=""; else SUDO="sudo"; fi
  $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
  $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
fi

# ---------------------------------------------------------------- node
if [[ ! -x "$IOSBUILD_HOME/node/bin/node" ]] || [[ "$("$IOSBUILD_HOME/node/bin/node" --version)" != "$NODE_VERSION" ]]; then
  log "node $NODE_VERSION"
  na=x64; [[ $ARCH == aarch64 ]] && na=arm64
  curl -fsSLO "https://nodejs.org/dist/$NODE_VERSION/node-$NODE_VERSION-linux-$na.tar.xz"
  rm -rf "$IOSBUILD_HOME/node" && mkdir -p "$IOSBUILD_HOME/node"
  tar -xJf "node-$NODE_VERSION-linux-$na.tar.xz" -C "$IOSBUILD_HOME/node" --strip-components=1
fi

# ---------------------------------------------------------------- swift (open-source toolchain; cross-compiles to Darwin with the extracted SDK)
if [[ ! -x "$IOSBUILD_HOME/swift/usr/bin/swiftc" ]] || [[ "$(cat "$IOSBUILD_HOME/swift/.version" 2>/dev/null)" != "$SWIFT_VERSION" ]]; then
  log "swift $SWIFT_VERSION"
  sa=""; [[ $ARCH == aarch64 ]] && sa="-aarch64"
  url="https://download.swift.org/swift-$SWIFT_VERSION-release/ubuntu2404$sa/swift-$SWIFT_VERSION-RELEASE/swift-$SWIFT_VERSION-RELEASE-ubuntu24.04$sa.tar.gz"
  curl -fsSL -o swift.tgz "$url"
  rm -rf "$IOSBUILD_HOME/swift" && mkdir -p "$IOSBUILD_HOME/swift"
  tar -xzf swift.tgz -C "$IOSBUILD_HOME/swift" --strip-components=1
  echo "$SWIFT_VERSION" > "$IOSBUILD_HOME/swift/.version"
  rm -rf "$ROOT/tools/rnios-actool/.build"   # rebuilt by build-ipa with the new compiler
fi

# ---------------------------------------------------------------- xtool (SDK extraction, SwiftBuild driver, device install)
if [[ ! -x "$IOSBUILD_HOME/xtool/AppRun" ]] || [[ "$(cat "$IOSBUILD_HOME/xtool/.version" 2>/dev/null)" != "$XTOOL_VERSION" ]]; then
  log "xtool $XTOOL_VERSION"
  curl -fsSL -o xtool.AppImage "https://github.com/xtool-org/xtool/releases/download/$XTOOL_VERSION/xtool-$ARCH.AppImage"
  chmod +x xtool.AppImage
  rm -rf squashfs-root "$IOSBUILD_HOME/xtool"
  ./xtool.AppImage --appimage-extract >/dev/null    # avoids FUSE requirement inside WSL
  mv squashfs-root "$IOSBUILD_HOME/xtool"
  echo "$XTOOL_VERSION" > "$IOSBUILD_HOME/xtool/.version"
fi
ln -sf "$IOSBUILD_HOME/xtool/AppRun" "$BIN/xtool"

# ---------------------------------------------------------------- rcodesign (apple-codesign)
if [[ ! -x "$BIN/rcodesign" ]] || ! "$BIN/rcodesign" --version 2>/dev/null | grep -q "$RCODESIGN_VERSION"; then
  log "rcodesign $RCODESIGN_VERSION"
  t="apple-codesign-$RCODESIGN_VERSION-$ARCH-unknown-linux-musl"
  curl -fsSLO "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F$RCODESIGN_VERSION/$t.tar.gz"
  tar -xzf "$t.tar.gz" && install -m755 "$t/rcodesign" "$BIN/rcodesign"
fi

# ---------------------------------------------------------------- asc (App Store Connect CLI)
if [[ ! -x "$BIN/asc" ]]; then
  log "asc $ASC_VERSION"
  aa=amd64; [[ $ARCH == aarch64 ]] && aa=arm64
  curl -fsSL -o "$BIN/asc" "https://github.com/rudrankriyam/App-Store-Connect-CLI/releases/download/$ASC_VERSION/asc_${ASC_VERSION}_linux_$aa"
  chmod +x "$BIN/asc"
fi

# ---------------------------------------------------------------- cocoapods (pure Ruby; runs on Linux with an xcodebuild shim)
export GEM_HOME="$IOSBUILD_HOME/gems"
if [[ ! -x "$GEM_HOME/bin/pod" ]]; then
  log "cocoapods"
  gem install --no-document cocoapods
fi

# ---------------------------------------------------------------- env file
cat > "$IOSBUILD_HOME/env.sh" <<EOF
export IOSBUILD_HOME="$IOSBUILD_HOME"
export GEM_HOME="$IOSBUILD_HOME/gems"
export PATH="$ROOT/bin:$BIN:$IOSBUILD_HOME/node/bin:$IOSBUILD_HOME/swift/usr/bin:\$GEM_HOME/bin:\$PATH"
EOF
# shellcheck disable=SC1091
source "$IOSBUILD_HOME/env.sh"

# ---------------------------------------------------------------- iOS SDK from Xcode .xip
if [[ -n "$XIP" ]]; then
  [[ -f "$XIP" ]] || { echo "xip not found: $XIP" >&2; exit 1; }
  log "extracting Darwin SDK from $XIP (takes a while, needs ~25 GB scratch)"
  xtool sdk install "$XIP"
fi
# Record the Xcode version the SDK came from (Info.plist DTXcode / DTXcodeBuild need it).
XC_PLIST="${XDG_CONFIG_HOME:-$HOME/.config}/xtool/darwin.xtoolsdk/Xcode.app/Contents/version.plist"
if [[ -f "$XC_PLIST" ]]; then
  python3 - "$XC_PLIST" > "$IOSBUILD_HOME/xcode-info.json" <<'PY'
import json, plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
print(json.dumps({"xcode_version": d["CFBundleShortVersionString"], "xcode_build": d["ProductBuildVersion"]}))
PY
  log "Xcode $(jq -r '.xcode_version + " (" + .xcode_build + ")"' "$IOSBUILD_HOME/xcode-info.json")"
fi

log "done. Add to your shell:  source $IOSBUILD_HOME/env.sh   (this also makes the macless command available)"
for t in node swiftc xtool rcodesign asc pod clang ld64.lld; do printf '  %-10s %s\n' "$t" "$(command -v $t || command -v ${t}-18 || echo MISSING)"; done
