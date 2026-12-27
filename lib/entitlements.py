#!/usr/bin/env python3
"""Build the signing entitlements for an App Store build.

Takes the provisioning profile's Entitlements (the allowed set), resolves wildcards against the bundle
id, merges in the project's .entitlements (expanding $(AppIdentifierPrefix)/$(TeamIdentifierPrefix)),
forces get-task-allow=false, and refuses keys the profile does not grant (the App Store would reject
them with ITMS-90164/90046).
"""
import argparse
import plistlib
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--profile", required=True, help="decoded profile plist")
    ap.add_argument("--project", default="-", help="project .entitlements or -")
    ap.add_argument("--bundle-id", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--platform", default="iphoneos", help="DTPlatformName of the bundle")
    ap.add_argument("--adhoc", action="store_true", help="expect an ad hoc profile (install from a link)")
    a = ap.parse_args()

    profile = plistlib.load(open(a.profile, "rb"))
    allowed = profile["Entitlements"]
    want = "tvOS" if a.platform == "appletvos" else "iOS"
    if want not in (profile.get("Platform") or [want]):
        sys.exit(f"profile {profile.get('Name')} is for {', '.join(profile['Platform'])}, but this is a {want} app")
    team = profile["TeamIdentifier"][0]
    prefix = (profile.get("ApplicationIdentifierPrefix") or [team])[0]
    app_id = allowed["application-identifier"]
    want_app_id = f"{prefix}.{a.bundle_id}"
    if app_id.endswith("*"):
        if not want_app_id.startswith(app_id[:-1]):
            sys.exit(f"profile app id {app_id} does not cover {want_app_id}")
    elif app_id != want_app_id:
        sys.exit(f"profile is for {app_id}, app bundle id is {a.bundle_id}")
    if allowed.get("get-task-allow"):
        sys.exit("profile has get-task-allow=true: that is a development profile, use an App Store profile")
    if a.adhoc and not profile.get("ProvisionedDevices"):
        sys.exit("profile lists no devices: installing from a link needs an ad hoc profile")
    if profile.get("ProvisionedDevices") and not a.adhoc:
        sys.exit("profile lists ProvisionedDevices: that is an ad-hoc/development profile, use an App Store profile")

    ent = {
        "application-identifier": want_app_id,
        "com.apple.developer.team-identifier": team,
        "get-task-allow": False,
    }
    if "beta-reports-active" in allowed:
        ent["beta-reports-active"] = True
    if "keychain-access-groups" in allowed:
        ent["keychain-access-groups"] = [f"{prefix}.{a.bundle_id}"]

    def expand(v):
        if isinstance(v, str):
            return (v.replace("$(AppIdentifierPrefix)", prefix + ".")
                     .replace("$(TeamIdentifierPrefix)", team + ".")
                     .replace("$(PRODUCT_BUNDLE_IDENTIFIER)", a.bundle_id)
                     .replace("$(CFBundleIdentifier)", a.bundle_id))
        if isinstance(v, list):
            return [expand(x) for x in v]
        if isinstance(v, dict):
            return {k: expand(x) for k, x in v.items()}
        return v

    if a.project != "-":
        proj = expand(plistlib.load(open(a.project, "rb")))
        for k, v in proj.items():
            if k not in allowed:
                sys.exit(f"entitlement {k} is in the project but not granted by the provisioning profile")
            if k == "aps-environment":
                v = allowed[k]  # production for App Store profiles
            ent[k] = v

    plistlib.dump(ent, open(a.out, "wb"), fmt=plistlib.FMT_XML)


if __name__ == "__main__":
    main()
