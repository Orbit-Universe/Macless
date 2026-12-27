#!/usr/bin/env python3
"""Install-from-a-link pages for iPhones, like EAS internal distribution.

  install_page.py publish <app.ipa> <apps dir> <https base url> [<dev server url>]
  install_page.py serve <apps dir> <port>          (localhost only; `tailscale serve` adds HTTPS)

iOS installs from a link when a page opens itms-services:// with an HTTPS manifest. The .ipa must be signed
with an ad hoc profile that lists the iPhone.
"""
import html
import http.server
import json
import plistlib
import re
import shutil
import sys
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
background:#0a63d8;color:#fff}a.second{background:none;color:inherit;box-shadow:inset 0 0 0 1px color-mix(in srgb,currentColor 35%%,transparent)}
</style><h1>Install apps</h1>%s</html>"""


def publish(ipa, root, base, dev_url=None):
    ipa, root, base = Path(ipa), Path(root), base.rstrip("/")
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        app = next(re.match(r"Payload/[^/]+\.app/", n)[0] for n in names if re.match(r"Payload/[^/]+\.app/Info\.plist$", n))
        info = plistlib.loads(z.read(app + "Info.plist"))
        if app + "embedded.mobileprovision" not in names:
            sys.exit("the .ipa has no provisioning profile, so it can't be installed from a link")
        icon = next((z.read(app + n) for n in ("AppIcon60x60@3x.png", "AppIcon60x60@2x.png") if app + n in names), None)
    bundle = info["CFBundleIdentifier"]
    d = root / bundle
    d.mkdir(parents=True, exist_ok=True)
    stamp = str(int(time.time()))                      # new names each time, so nothing stale is cached
    old = [f for pat in ("*.ipa", "*.plist") for f in d.glob(pat)]
    shutil.copyfile(ipa, d / f"{stamp}.ipa")
    if icon:
        (d / "icon.png").write_bytes(icon)
    title = info.get("CFBundleDisplayName") or info.get("CFBundleName") or bundle
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    with open(d / f"{stamp}.plist", "wb") as f:
        plistlib.dump({"items": [{
            "assets": [{"kind": "software-package", "url": f"{base}/{bundle}/{stamp}.ipa"}],
            "metadata": {"bundle-identifier": bundle, "bundle-version": version, "kind": "software", "title": title},
        }]}, f)
    schemes = [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
    scheme = next((s for s in schemes if s.startswith("exp+")), None)     # added by expo-dev-client
    (d / "app.json").write_text(json.dumps({
        "title": title, "version": version, "build": build, "bundle": bundle, "stamp": stamp, "icon": bool(icon),
        "connect": f"{scheme}://expo-development-client/?url={quote(dev_url, safe='')}" if scheme and dev_url else None}))
    for f in old:
        f.unlink()

    apps = sorted((json.loads(p.read_text()) for p in root.glob("*/app.json")), key=lambda a: -int(a["stamp"]))
    e = html.escape
    rows = []
    for a in apps:
        when = time.strftime("%d %b %Y, %H:%M", time.localtime(int(a["stamp"])))
        manifest = quote(f"{base}/{a['bundle']}/{a['stamp']}.plist", safe="")
        img = f'<img alt="" src="{e(a["bundle"])}/icon.png?{a["stamp"]}">' if a["icon"] else ""
        rows.append(f'<section><div class="app">{img}<div><h2>{e(a["title"])}</h2>'
                    f'<p>{e(a["version"])} ({e(a["build"])}), {when}</p><p>{e(a["bundle"])}</p></div></div>'
                    f'<a href="itms-services://?action=download-manifest&amp;url={manifest}">Install</a>'
                    + (f'<a class="second" href="{e(a["connect"])}">Open and connect to the dev server</a>' if a["connect"] else "")
                    + "</section>")
    (root / "index.html").write_text(PAGE % "".join(rows), encoding="utf-8")
    print(base + "/")


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map,
                      ".ipa": "application/octet-stream", ".plist": "text/xml"}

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
