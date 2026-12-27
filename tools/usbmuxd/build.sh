#!/bin/bash
# Build a patched usbmuxd for installing over USB from WSL2 (see patch.py). Run as root in WSL:
#   wsl.exe -d Ubuntu -u root -- bash <repo>/tools/usbmuxd/build.sh
# Ubuntu's package is left alone: the binary goes to /usr/local/sbin and a systemd drop-in selects it.
# Undo: rm -r /etc/systemd/system/usbmuxd.service.d && systemctl daemon-reload && systemctl restart usbmuxd
set -euo pipefail
[[ $EUID == 0 ]] || { echo "run as root" >&2; exit 1; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export DEBIAN_FRONTEND=noninteractive
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
apt-get update -qq
apt-get install -y -qq usbmuxd dpkg-dev build-essential pkg-config autoconf automake libtool \
  libusb-1.0-0-dev libplist-dev libimobiledevice-dev systemd-dev >/dev/null
# deb-src through a private list, so the system's apt sources don't change
. /etc/os-release
mkdir -p "$work/lists/partial"
cat > "$work/src.sources" <<S
Types: deb-src
URIs: http://archive.ubuntu.com/ubuntu
Suites: $VERSION_CODENAME $VERSION_CODENAME-updates
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
S
apt=(apt-get -qq -o Dir::Etc::sourcelist="$work/src.sources" -o Dir::Etc::sourceparts=/dev/null
     -o Dir::State::lists="$work/lists" -o APT::Sandbox::User=root)
cd "$work"; "${apt[@]}" update; "${apt[@]}" source usbmuxd >/dev/null
cd "$work"/usbmuxd-*/
python3 "$here/patch.py" src/device.c
{ [[ -x configure ]] || autoreconf -fi; ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var; make -j2; } > "$work/build.log" 2>&1 \
  || { tail -30 "$work/build.log" >&2; exit 1; }
install -m755 src/usbmuxd /usr/local/sbin/usbmuxd-rnios
exec_line="$(sed -n 's/^ExecStart=//p' /usr/lib/systemd/system/usbmuxd.service)"
mkdir -p /etc/systemd/system/usbmuxd.service.d
printf '[Service]\nExecStart=\nExecStart=/usr/local/sbin/usbmuxd-rnios %s\n' "${exec_line#* }" > /etc/systemd/system/usbmuxd.service.d/rnios.conf
systemctl daemon-reload
systemctl restart usbmuxd
sleep 3
systemctl show usbmuxd -p ActiveState -p ExecStart | cut -c1-200
