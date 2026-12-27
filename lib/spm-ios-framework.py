#!/usr/bin/env python3
"""spm-ios-framework.py — build a SwiftPM package's dynamic library product as an iOS .framework,
laid out the way `xcodebuild build -scheme <Product> -sdk iphoneos` lays it out. No Xcode.

Called by lib/shims/bin/xcodebuild when a pod's build script runs a nested `xcodebuild build -scheme X`
in a directory holding Package.swift (Expo's ExpoModulesJSI does this on every build).

Scope, deliberately narrow: one dynamic library product; regular Swift and C/C++/ObjC targets; the target
settings SwiftPM's manifest API offers that RN/Expo packages use (unsafeFlags, headerSearchPath, define,
interoperabilityMode, enableUpcomingFeature/ExperimentalFeature, linkedLibrary/linkedFramework).
No package dependencies, resources, plugins or macros: those fail loudly.

Outputs (xcodebuild's layout, SYMROOT/OBJROOT as given on the command line):
  $SYMROOT/<Config>-<sdk>/PackageFrameworks/<Product>.framework/{<Product>,Info.plist}
  $SYMROOT/<Config>-<sdk>/<Module>.swiftmodule/<triple>.{swiftmodule,swiftinterface,swiftdoc,abi.json}
  $OBJROOT/GeneratedModuleMaps-<sdk>/<Module>-Swift.h
"""
import argparse
import glob
import json
import os
import plistlib
import shlex
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))


def log(msg):
    print(f"[spm-ios-framework] {msg}", file=sys.stderr, flush=True)


def run(cmd, **kw):
    if os.environ.get("RNIOS_VERBOSE"):
        log("+ " + " ".join(shlex.quote(c) for c in cmd))
    r = subprocess.run(cmd, **kw)
    if r.returncode != 0:
        log("command failed: " + " ".join(shlex.quote(c) for c in cmd)[:4000])
        sys.exit(r.returncode)


def parse_cli(argv):
    """Parse the xcodebuild-style command line the shim forwards."""
    opts = {"scheme": None, "sdk": "iphoneos", "configuration": "Release", "derivedDataPath": None,
            "settings": {}}
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-scheme", "-sdk", "-configuration", "-derivedDataPath", "-destination",
                 "-project", "-workspace", "-target", "-arch"):
            opts[a[1:]] = argv[i + 1]
            i += 2
            continue
        if "=" in a and not a.startswith("-"):
            k, v = a.split("=", 1)
            opts["settings"][k] = v
        i += 1
    return opts


def main():
    opts = parse_cli(sys.argv[1:])
    pkg_dir = os.getcwd()
    product_name = opts["scheme"]
    sdk_name = opts["sdk"]
    cfg = opts["configuration"]
    st = opts["settings"]
    dd = opts["derivedDataPath"] or os.path.join(pkg_dir, ".DerivedData")
    symroot = st.get("SYMROOT", os.path.join(dd, "Build", "Products"))
    objroot = st.get("OBJROOT", os.path.join(dd, "Build", "Intermediates.noindex"))

    dev = subprocess.check_output(["bash", os.path.join(HERE, "find-sdk.sh")], text=True).strip()
    plat = {"iphoneos": "iPhoneOS", "iphonesimulator": "iPhoneSimulator",
            "appletvos": "AppleTVOS"}.get(sdk_name)
    if not plat:
        log(f"unsupported -sdk {sdk_name} (only iphoneos / iphonesimulator / appletvos)")
        sys.exit(64)
    sdk = os.path.join(dev, "Platforms", f"{plat}.platform", "Developer", "SDKs", f"{plat}.sdk")
    tc = os.path.join(dev, "Toolchains", "XcodeDefault.xctoolchain", "usr", "lib")
    swift_rd = os.path.join(tc, "swift")
    clang_rd = sorted(glob.glob(os.path.join(tc, "clang", "*")))[-1]
    ld = os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")),
                      "xtool", "darwin.xtoolsdk", "toolset", "bin", "ld64.lld")

    import re as _re
    _v = _re.search(r"Swift version (\d+)\.(\d+)", subprocess.check_output(["swiftc", "--version"], text=True))
    swift_ver = (int(_v.group(1)), int(_v.group(2))) if _v else (0, 0)

    pkg = json.loads(subprocess.check_output(["swift", "package", "dump-package"], cwd=pkg_dir, text=True))
    if pkg.get("dependencies"):
        log("package dependencies are not supported")
        sys.exit(65)
    osname = "tvos" if sdk_name == "appletvos" else "ios"
    ios_min = next((p["version"] for p in pkg.get("platforms", []) if p["platformName"] == osname), "15.1")
    sim = "-simulator" if sdk_name == "iphonesimulator" else ""
    triple = f"arm64-apple-{osname}{ios_min}{sim}"
    triple_noversion = f"arm64-apple-{osname}{sim}"
    swift_mode = (pkg.get("swiftLanguageModes") or pkg.get("swiftLanguageVersions") or ["5"])[-1]
    cxx_std = pkg.get("cxxLanguageStandard")
    c_std = pkg.get("cLanguageStandard")

    product = next((p for p in pkg["products"] if p["name"] == product_name), None)
    if not product:
        log(f"no product named {product_name}")
        sys.exit(65)
    targets = {t["name"]: t for t in pkg["targets"]}

    # Every target the product needs, dependencies first.
    order, seen = [], set()

    def visit(name):
        if name in seen:
            return
        seen.add(name)
        t = targets[name]
        for d in t.get("dependencies", []):
            dn = (d.get("byName") or d.get("target") or [None])[0]
            if dn in targets:
                visit(dn)
        order.append(name)

    for tn in product["targets"]:
        visit(tn)

    build = os.path.join(objroot, "rnios-spm", f"{cfg}-{sdk_name}")
    os.makedirs(build, exist_ok=True)
    products = os.path.join(symroot, f"{cfg}-{sdk_name}")
    os.makedirs(products, exist_ok=True)

    def c99(name):
        return "".join(ch if ch.isalnum() else "_" for ch in name)

    def tdir(t):
        return os.path.join(pkg_dir, t.get("path") or os.path.join("Sources", t["name"]))

    def settings(t, tool, kind):
        out = []
        for s in t.get("settings", []):
            if s["tool"] != tool or kind not in s["kind"]:
                continue
            v = s["kind"][kind]
            out.append(v.get("_0") if isinstance(v, dict) else v)
        return out

    objects, link_flags, swift_module_maps, swift_includes = [], [], [], []
    swift_module = None
    # Xcode's clang finds the toolchain's own headers (e.g. <swift/bridging> for C++ interop) next to
    # itself; ours lives elsewhere, so name the Xcode toolchain's include dir explicitly.
    common_c = ["-target", triple, "-isysroot", sdk, "-resource-dir", clang_rd, "-fPIC",
                "-isystem", os.path.join(os.path.dirname(tc), "include"),
                "-O2" if cfg == "Release" else "-O0", "-g", "-fobjc-arc", "-fmodules", "-fcxx-modules"]

    for name in order:
        t = targets[name]
        if t["type"] != "regular":
            continue
        if t.get("resources"):
            log(f"target {name}: resources are not supported")
            sys.exit(65)
        src = tdir(t)
        files = [f for f in glob.glob(os.path.join(src, "**", "*"), recursive=True) if os.path.isfile(f)]
        excl = [os.path.join(src, e) for e in t.get("exclude", [])]
        files = [f for f in files if not any(f == e or f.startswith(e + os.sep) for e in excl)]
        swift_files = sorted(f for f in files if f.endswith(".swift"))
        c_files = sorted(f for f in files if f.endswith((".c", ".cc", ".cpp", ".cxx", ".m", ".mm")))
        for ls in settings(t, "linker", "linkedLibrary"):
            link_flags.append(f"-l{ls}")
        for lf in settings(t, "linker", "linkedFramework"):
            link_flags += ["-framework", lf]
        for uf in settings(t, "linker", "unsafeFlags"):
            link_flags += uf

        if c_files and not swift_files:
            inc = os.path.join(src, t.get("publicHeadersPath") or "include")
            hdr_paths = [os.path.join(src, p) for p in settings(t, "cxx", "headerSearchPath") + settings(t, "c", "headerSearchPath")]
            defines = [f"-D{d}" for d in settings(t, "cxx", "define") + settings(t, "c", "define")]
            unsafe = [f for u in settings(t, "cxx", "unsafeFlags") + settings(t, "c", "unsafeFlags") for f in u]
            flags = common_c + [f"-I{inc}"] + [f"-I{p}" for p in hdr_paths] + defines + unsafe

            def compile_one(f):
                o = os.path.join(build, name, os.path.relpath(f, src) + ".o")
                os.makedirs(os.path.dirname(o), exist_ok=True)
                is_cxx = f.endswith((".cc", ".cpp", ".cxx", ".mm"))
                std = [f"-std={cxx_std}"] if is_cxx and cxx_std else ([f"-std={c_std}"] if not is_cxx and c_std else [])
                run(["clang++" if is_cxx else "clang"] + flags + std + ["-c", f, "-o", o])
                return o

            with ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as ex:
                objects += list(ex.map(compile_one, c_files))

            # SwiftPM's generated module map for a C-family target (umbrella directory).
            mm_existing = os.path.join(inc, "module.modulemap")
            if os.path.exists(mm_existing):
                mm = mm_existing
            else:
                mm = os.path.join(build, name, "module.modulemap")
                os.makedirs(os.path.dirname(mm), exist_ok=True)
                umbrella = os.path.join(inc, f"{c99(name)}.h")
                body = f'umbrella header "{umbrella}"' if os.path.exists(umbrella) else f'umbrella "{inc}"'
                with open(mm, "w") as fh:
                    fh.write(f"module {c99(name)} {{\n    {body}\n    export *\n}}\n")
            swift_module_maps.append(mm)
            swift_includes += [inc] + hdr_paths
        elif swift_files:
            if c_files:
                log(f"target {name}: mixed Swift and C sources are not supported")
                sys.exit(65)
            if swift_module:
                log("more than one Swift target in the product is not supported")
                sys.exit(65)
            swift_module = c99(name)
            gen = os.path.join(objroot, f"GeneratedModuleMaps-{sdk_name}")
            os.makedirs(gen, exist_ok=True)
            smod = os.path.join(products, f"{swift_module}.swiftmodule")
            os.makedirs(smod, exist_ok=True)
            obj = os.path.join(build, name, f"{swift_module}.o")
            os.makedirs(os.path.dirname(obj), exist_ok=True)
            cmd = ["swiftc", "-module-name", swift_module, "-target", triple, "-sdk", sdk,
                    "-resource-dir", swift_rd, "-Xcc", "-resource-dir", "-Xcc", clang_rd,
                    "-Xcc", "-isystem", "-Xcc", os.path.join(os.path.dirname(tc), "include"),
                    "-swift-version", swift_mode, "-parse-as-library", "-wmo", "-num-threads", "0",
                    "-O" if cfg == "Release" else "-Onone", "-g",
                    "-enable-library-evolution",
                    "-emit-module", "-emit-module-path", os.path.join(smod, f"{triple_noversion}.swiftmodule"),
                    "-emit-module-interface-path", os.path.join(smod, f"{triple_noversion}.swiftinterface"),
                    "-emit-private-module-interface-path", os.path.join(smod, f"{triple_noversion}.private.swiftinterface"),
                    "-emit-objc-header-path", os.path.join(gen, f"{swift_module}-Swift.h"),
                    "-c", "-o", obj]
            for v in settings(t, "swift", "interoperabilityMode"):
                if v == "Cxx":
                    cmd += ["-cxx-interoperability-mode=default"]
                    # The swift.org compiler rejects C++ types in public extensions of a library-evolution
                    # module ("C++ types ... do not support library evolution"); Xcode's builds of the same
                    # package accept them (Expo strips those extensions from the .swiftinterface after the
                    # build). This feature relaxes the check the same way.
                    cmd += ["-enable-experimental-feature", "AssumeResilientCxxTypes"]
                    if cxx_std:
                        cmd += ["-Xcc", f"-std={cxx_std}"]
            for f in settings(t, "swift", "enableUpcomingFeature"):
                cmd += ["-enable-upcoming-feature", f]
            for f in settings(t, "swift", "enableExperimentalFeature"):
                cmd += ["-enable-experimental-feature", f]
            for d in settings(t, "swift", "define"):
                cmd += ["-D", d]
            for mm in swift_module_maps:
                cmd += ["-Xcc", f"-fmodule-map-file={mm}"]
            for p in swift_includes:
                cmd += ["-Xcc", f"-I{p}"]
            for u in settings(t, "swift", "unsafeFlags"):
                cmd += u
            run(cmd + swift_files)
            objects.append(obj)

    # Link the framework binary.
    fw = os.path.join(products, "PackageFrameworks", f"{product_name}.framework")
    os.makedirs(fw, exist_ok=True)
    binary = os.path.join(fw, product_name)
    extra_ld = shlex.split(st.get("OTHER_LDFLAGS", "").replace("$(inherited)", ""))
    clang_rt = os.path.join(clang_rd, f"lib/darwin/libclang_rt.{osname}.a")
    if not os.path.isfile(clang_rt):
        sys.exit(f"error: {clang_rt} not found")
    link = ["swiftc", "-target", triple, "-sdk", sdk, "-resource-dir", swift_rd, "-emit-library",
            "-o", binary, "-use-ld=lld", "-Xclang-linker", f"--ld-path={ld}",
            "-Xlinker", "-install_name", "-Xlinker", f"@rpath/{product_name}.framework/{product_name}",
            "-Xlinker", "-rpath", "-Xlinker", "/usr/lib/swift",
            "-Xlinker", "-rpath", "-Xlinker", "@executable_path/Frameworks",
            "-Xlinker", "-rpath", "-Xlinker", "@loader_path/Frameworks",
            # clang's runtime (___isPlatformVersionAtLeast, behind #available). Xcode links it implicitly; here
            # OTHER_LDFLAGS' -undefined dynamic_lookup would hide its absence until dyld aborts at launch.
            "-lc++", clang_rt] + objects + link_flags + extra_ld
    run(link)
    with open(os.path.join(fw, "Info.plist"), "wb") as fh:
        plistlib.dump({
            "CFBundleDevelopmentRegion": "en", "CFBundleExecutable": product_name,
            "CFBundleIdentifier": product_name, "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": product_name, "CFBundlePackageType": "FMWK",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": [plat], "MinimumOSVersion": ios_min,
            "UIDeviceFamily": [3] if osname == "tvos" else [1, 2],
        }, fh, fmt=plistlib.FMT_BINARY)
    log(f"built {fw}")


if __name__ == "__main__":
    main()
