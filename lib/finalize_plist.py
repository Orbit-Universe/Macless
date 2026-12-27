#!/usr/bin/env python3
"""Finalize an app's Info.plist for App Store submission.

Fills the keys Xcode's ProcessInfoPlistFile step adds (DT*, platform, device family, minimum OS),
merges partial plists (actool icon keys, launch screen), and validates the result.

Values come from the extracted SDK (SDKSettings.plist / System/Library/CoreServices/SystemVersion.plist)
and from the Xcode version.plist captured during `setup.sh --sdk`, never invented.

usage: finalize_plist.py --plist App.app/Info.plist --sdk <iPhoneOS.sdk> --xcode-info <xcode.json>
                         [--min-os 16.4] [--merge partial.plist ...] [--device-family 1,2]
                         [--launch-screen-color NAME --launch-screen-image NAME] [--check-only]
"""
import argparse
import json
import os
import plistlib
import sys
from pathlib import Path


def load(p):
    with open(p, "rb") as f:
        return plistlib.load(f)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--plist", required=True)
    ap.add_argument("--sdk", required=True, help="path to iPhoneOS.sdk")
    ap.add_argument("--xcode-info", required=True, help="json with xcode_version (e.g. 26.4) and xcode_build")
    ap.add_argument("--min-os")
    ap.add_argument("--versions", help="json with version and buildNumber, applied to the app and its extensions")
    ap.add_argument("--merge", action="append", default=[])
    ap.add_argument("--device-family", default=None)
    ap.add_argument("--launch-screen-color")
    ap.add_argument("--launch-screen-image")
    ap.add_argument("--check-only", action="store_true")
    a = ap.parse_args()

    info = load(a.plist)
    sdk = Path(a.sdk)
    sdk_settings = load(sdk / "SDKSettings.plist")
    sysver = sdk / "System/Library/CoreServices/SystemVersion.plist"
    sdk_build = load(sysver).get("ProductBuildVersion") if sysver.exists() else None
    xcode = json.loads(Path(a.xcode_info).read_text())
    sdk_version = sdk_settings["Version"]                    # e.g. "26.4"
    tv = sdk_settings["CanonicalName"].startswith("appletvos")
    platform = "appletvos" if tv else "iphoneos"
    xc_ver = xcode["xcode_version"]                         # e.g. "26.4" or "26.4.1"
    parts = (xc_ver.split(".") + ["0", "0"])[:3]
    dtxcode = f"{int(parts[0]):02d}{int(parts[1])}{int(parts[2])}"  # 26.4 -> "2640"

    errors = []
    if not a.check_only:
        for m in a.merge:
            for k, v in load(m).items():
                info[k] = v
        if a.versions:
            v = json.loads(Path(a.versions).read_text())
            versions = {"CFBundleShortVersionString": v["version"], "CFBundleVersion": v["buildNumber"]}
            info.update(versions)
        if a.min_os:
            info["MinimumOSVersion"] = a.min_os
        info.setdefault("MinimumOSVersion", sdk_settings.get("DefaultDeploymentTarget", "16.4"))
        info["CFBundleSupportedPlatforms"] = ["AppleTVOS" if tv else "iPhoneOS"]
        info["DTPlatformName"] = platform
        info["DTPlatformVersion"] = sdk_version
        info["DTSDKName"] = f"{platform}{sdk_version}"
        if sdk_build:
            info["DTSDKBuild"] = sdk_build
            info["DTPlatformBuild"] = sdk_build
        info["DTCompiler"] = "com.apple.compilers.llvm.clang.1_0"
        info["DTXcode"] = dtxcode
        info["DTXcodeBuild"] = xcode["xcode_build"]
        if tv:
            info["UIDeviceFamily"] = [3]
        elif a.device_family:
            info["UIDeviceFamily"] = [int(x) for x in a.device_family.split(",")]
        info.setdefault("UIDeviceFamily", [1])
        # "" means "plain launch screen" (no splash assets), so test for None, not truthiness.
        if a.launch_screen_color is not None or a.launch_screen_image is not None:
            info.pop("UILaunchStoryboardName", None)
            ls = {}
            if a.launch_screen_color:
                ls["UIColorName"] = a.launch_screen_color
            if a.launch_screen_image:
                ls["UIImageName"] = a.launch_screen_image
                ls["UIImageRespectsSafeAreaInsets"] = True
            info["UILaunchScreen"] = ls
        # macOS-only keys some templates carry; harmless but flagged by validators.
        info.pop("LSMinimumSystemVersion", None)
        # Extensions carry the same version as the app (App Store Connect requires it) and the same build tool
        # keys (xtool writes placeholders there: DTXcodeBuild 99T999).
        same = ["CFBundleShortVersionString", "CFBundleVersion", "CFBundleSupportedPlatforms"]
        same += [k for k in info if k.startswith("DT")]
        for ext in Path(a.plist).parent.glob("*/*.appex/Info.plist"):
            e = load(ext)
            e.update({k: info[k] for k in same if k in info})
            e.setdefault("MinimumOSVersion", info["MinimumOSVersion"])
            with open(ext, "wb") as f:
                plistlib.dump(e, f, fmt=plistlib.FMT_BINARY)

    # ---- validation (mirrors App Store Connect's common rejections)
    required = ["CFBundleIdentifier", "CFBundleExecutable", "CFBundleShortVersionString", "CFBundleVersion",
                "CFBundlePackageType", "MinimumOSVersion", "DTSDKName", "DTPlatformVersion", "DTXcode",
                "DTXcodeBuild", "DTPlatformName", "CFBundleSupportedPlatforms", "UIDeviceFamily"]
    for k in required:
        if k not in info:
            errors.append(f"missing {k}")
    for k, v in info.items():
        if isinstance(v, str) and "$(" in v:
            errors.append(f"unexpanded build variable in {k}: {v}")
    sb = info.get("UILaunchStoryboardName")
    if sb and not os.path.isdir(os.path.join(os.path.dirname(a.plist), sb + ".storyboardc")):
        errors.append(f"UILaunchStoryboardName '{sb}' is not compiled into the bundle (no ibtool on Linux); "
                      "it must be replaced by UILaunchScreen")
    if "UILaunchStoryboardName" not in info and "UILaunchScreen" not in info:
        errors.append("no launch screen (UILaunchStoryboardName or UILaunchScreen) — App Store requires one")
    if not tv and "CFBundleIconName" not in info:   # tvOS uses CFBundleIcons; see docs/TVOS.md for its icons
        errors.append("missing CFBundleIconName (ITMS-90713); compile an AppIcon asset catalog")
    if 2 in info.get("UIDeviceFamily", []):
        orients = info.get("UISupportedInterfaceOrientations~ipad") or info.get("UISupportedInterfaceOrientations", [])
        if len(orients) < 4 and not info.get("UIRequiresFullScreen"):
            errors.append("iPad multitasking requires all 4 orientations or UIRequiresFullScreen=YES (ITMS-90474)")

    if not a.check_only:
        with open(a.plist, "wb") as f:
            plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
    for e in errors:
        print(f"finalize_plist: error: {e}", file=sys.stderr)
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
