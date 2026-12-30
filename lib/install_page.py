#!/usr/bin/env python3
"""Install-from-a-link pages for iPhones and Android phones, like EAS internal distribution.

  install_page.py publish <app.ipa|app.apk> <apps dir> <https base url> [<dev server url>]
  install_page.py serve <apps dir> <port>          (localhost only; `tailscale serve` adds HTTPS)

iOS installs from a link when a page opens itms-services:// with an HTTPS manifest. The .ipa must be signed
with an ad hoc profile that lists the iPhone. Android downloads the .apk and asks before installing it.
"""
import html
import http.server
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from urllib.parse import quote

PAGE = """<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Install apps</title><style>
:root{color-scheme:light dark}
body{font:17px/1.45 -apple-system,system-ui,sans-serif;margin:0 auto;max-width:34rem;padding:2rem 1.25rem}
h1{font-size:1.6rem;margin:0 0 1.5rem}
section{padding:1.25rem 0;border-top:1px solid color-mix(in srgb,currentColor 18%%,transparent)}
.app{display:flex;gap:1rem;align-items:center}
img{width:60px;height:60px;border-radius:14px}
h2{font-size:1.1rem;margin:0}p{margin:.15rem 0 0;opacity:.7;font-size:.9rem;overflow-wrap:anywhere}
a{display:block;text-align:center;padding:.8rem;margin-top:.9rem;border-radius:12px;text-decoration:none;font-weight:600;
background:#0a63d8;color:#fff}a.android{background:#1b7a43}.get{display:flex;flex-wrap:wrap;gap:0 .75rem}.get a{flex:1 1 11rem}a.second{background:none;color:inherit;box-shadow:inset 0 0 0 1px color-mix(in srgb,currentColor 35%%,transparent)}
</style><h1>Install apps</h1>%s</html>"""


def read_ipa(ipa):
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        app = next(re.match(r"Payload/[^/]+\.app/", n)[0] for n in names if re.match(r"Payload/[^/]+\.app/Info\.plist$", n))
        info = plistlib.loads(z.read(app + "Info.plist"))
        if app + "embedded.mobileprovision" not in names:
            sys.exit("the .ipa has no provisioning profile, so it can't be installed from a link")
        icon = next((z.read(app + n) for n in ("AppIcon60x60@3x.png", "AppIcon60x60@2x.png") if app + n in names), None)
    bundle = info["CFBundleIdentifier"]
    return {"bundle": bundle, "title": info.get("CFBundleDisplayName") or info.get("CFBundleName") or bundle,
            "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"], "icon": icon,
            "schemes": [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]}


def read_apk(apk):
    """An .apk's details, read with the Android SDK's aapt2 (RNIOS_AAPT2, or aapt2 on the PATH)."""
    tool = os.environ.get("RNIOS_AAPT2", "aapt2")
    with tempfile.TemporaryDirectory() as tmp:
        # Only the two files that hold the details: Windows' aapt2 takes over 10 s per run to read a whole .apk from WSL.
        slim = os.path.join(tmp, "slim.apk")
        with zipfile.ZipFile(apk) as z, zipfile.ZipFile(slim, "w") as out:
            for n in ("AndroidManifest.xml", "resources.arsc"):
                out.writestr(n, z.read(n))
        if tool.endswith(".exe"):                      # Windows' copy, run from WSL
            slim = subprocess.run(["wslpath", "-w", slim], check=True, capture_output=True, text=True).stdout.strip()

        def dump(*args):
            p = subprocess.run([tool, "dump", *args, slim], capture_output=True)   # it warns about each file left out
            return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else sys.exit(f"aapt2 can't read {apk}: {p.stderr.decode(errors='replace')[-500:]}")
        badging, resources, manifest = dump("badging"), dump("resources"), dump("xmltree", "--file", "AndroidManifest.xml")
    bundle, build, version = re.search(r"^package: name='([^']*)' versionCode='([^']*)' versionName='([^']*)'", badging, re.M).groups()
    title = re.search(r"^application-label:'(.*)'\s*$", badging, re.M)
    icon = re.search(r"^\s+resource \S+ mipmap/ic_launcher\r?\n((?:\s+\(.*\n)+)", resources, re.M)
    files = re.findall(r"\(file\) (\S+\.(?:png|webp))", icon[1]) if icon else []      # smallest to largest
    with zipfile.ZipFile(apk) as z:
        icon = z.read(files[-1]) if files else None
    return {"bundle": bundle, "title": title[1] if title else bundle, "version": version, "build": build, "icon": icon,
            "schemes": re.findall(r'scheme\(0x\w+\)="([^"]*)"', manifest)}


# Each app has one folder, named by its bundle ID / package name, and one card on the page. The iPhone build is described by
# app.json and the Android build by android.json, so one platform's build never removes the other's.
PLATFORMS = {
    ".ipa": {"read": read_ipa, "json": "app.json", "icon": "icon.png", "old": ("*.ipa", "*.plist")},
    ".apk": {"read": read_apk, "json": "android.json", "icon": "icon-android", "old": ("*.apk",)},
}


def publish(file, root, base, dev_url=None):
    file, root, base = Path(file), Path(root), base.rstrip("/")
    kind = PLATFORMS.get(file.suffix) or sys.exit(f"{file.name}: only .ipa and .apk files can go on the install page")
    app = kind["read"](file)
    bundle, icon, schemes = app["bundle"], app.pop("icon"), app.pop("schemes")
    d = root / bundle
    d.mkdir(parents=True, exist_ok=True)
    stamp = str(int(time.time()))                      # new names each time, so nothing stale is cached
    old = [f for pat in kind["old"] for f in d.glob(pat) if f.stem != stamp]
    shutil.copyfile(file, d / f"{stamp}{file.suffix}")
    if icon:
        (d / kind["icon"]).write_bytes(icon)
    if file.suffix == ".ipa":
        with open(d / f"{stamp}.plist", "wb") as f:
            plistlib.dump({"items": [{
                "assets": [{"kind": "software-package", "url": f"{base}/{bundle}/{stamp}.ipa"}],
                "metadata": {"bundle-identifier": bundle, "bundle-version": app["version"], "kind": "software", "title": app["title"]},
            }]}, f)
    scheme = next((s for s in schemes if s.startswith("exp+")), None)     # added by expo-dev-client
    (d / kind["json"]).write_text(json.dumps({**app, "stamp": stamp, "icon": bool(icon),
        "connect": f"{scheme}://expo-development-client/?url={quote(dev_url, safe='')}" if scheme and dev_url else None}))
    for f in old:
        f.unlink()
    write_page(root, base)


def write_page(root, base):
    e = html.escape

    def details(a, label):
        when = time.strftime("%d %b %Y, %H:%M", time.localtime(int(a["stamp"])))
        return f'<p>{label}: {e(a["version"])} ({e(a["build"])}), {when}</p>'
    cards = []
    for d in {p.parent for k in PLATFORMS.values() for p in root.glob("*/" + k["json"])}:
        ios, android = (json.loads((d / k["json"]).read_text()) if (d / k["json"]).exists() else None for k in PLATFORMS.values())
        builds = [a for a in (ios, android) if a]
        img = next((f'<img alt="" src="{e(d.name)}/{k["icon"]}?{a["stamp"]}">'
                    for a, k in zip((ios, android), PLATFORMS.values()) if a and a["icon"]), "")
        buttons = ""
        if ios:
            manifest = quote(f"{base}/{d.name}/{ios['stamp']}.plist", safe="")
            buttons += f'<a href="itms-services://?action=download-manifest&amp;url={manifest}">Install on iPhone</a>'
        if android:
            name = re.sub(r"[^\w.-]+", "-", f"{android['title']}-{android['version']}") + ".apk"
            buttons += f'<a class="android" href="{e(d.name)}/{android["stamp"]}.apk" download="{e(name)}">Download for Android</a>'
        connect = "".join(f'<a class="second" href="{e(c)}">Open and connect to the dev server</a>'
                          for c in dict.fromkeys(a["connect"] for a in builds if a["connect"]))
        cards.append((max(int(a["stamp"]) for a in builds),
                      f'<section><div class="app">{img}<div><h2>{e(builds[0]["title"])}</h2>'
                      + (details(ios, "iPhone") if ios else "") + (details(android, "Android") if android else "")
                      + f'<p>{e(d.name)}</p></div></div><div class="get">{buttons}</div>{connect}</section>'))
    (root / "index.html").write_text(PAGE % "".join(c for _, c in sorted(cards, reverse=True)), encoding="utf-8")
    print(base + "/")


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map,
                      ".ipa": "application/octet-stream", ".plist": "text/xml", ".apk": "application/vnd.android.package-archive",
                      "": "image/webp"}      # icon-android

    def list_directory(self, path):
        self.send_error(404)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()


def serve(root, port):
    Path(root).mkdir(parents=True, exist_ok=True)
    http.server.ThreadingHTTPServer(
        ("127.0.0.1", int(port)), lambda *a: Handler(*a, directory=root)).serve_forever()


if __name__ == "__main__":
    {"publish": publish, "serve": serve}[sys.argv[1]](*sys.argv[2:])
