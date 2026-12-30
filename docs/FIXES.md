# Problems found and fixed

The engineering log from building this pipeline: what was tried, what worked and what blocked, in order. Code comments refer
to the IDs here (A1, T2, ...). Dates are 2026-12-12 unless noted.
Environment: Windows 11, WSL2 Ubuntu 24.04 (x86_64, 12 cores, 7 GB RAM).

## Versions in play

| Component | Version | Source |
|---|---|---|
| Expo SDK (create-expo-app default) | 58.1.3, React Native 0.88.2 | npm |
| React Native (community CLI template) | 0.89.0 | npm |
| Swift (Linux, cross-compiles to Darwin) | 6.4.3 | swift.org; ships clang + `ld64.lld` |
| xtool | 2.0.0-beta.2 (2026-11-25) | builds `.xcodeproj/.xcworkspace` via SwiftBuild |
| rcodesign (apple-codesign) | 0.29.0 | |
| asc (App Store Connect CLI) | 7.17.0 | |
| CocoaPods | 1.17.0 | |
| hermes-compiler / hermes-ios | 260318099.0.5 (Expo 58) / .0.9 (RN 0.89) | npm / Maven |

## Verified working on Linux (no SDK needed)

1. **Toolchain install** — `setup.sh` installs Node, Swift, xtool (AppImage extracted, no FUSE), rcodesign, asc, CocoaPods
   into `~/.iosbuild`. Re-runnable.
2. **CocoaPods `pod install`** — works on Linux for both RN 0.89 and Expo 58 with three shims (`lib/shims`):
   - `xcodebuild -version` stub (RN's Podfile checks the Xcode version).
   - `command` binary (Ruby backticks `` `command -v ccache` `` exec it directly; macOS ships `/usr/bin/command`).
   - Ruby preload `pod_linux_shim.rb`: Expo's precompiled-modules code hard-codes `/usr/bin/tar` expecting bsdtar
     member globbing; GNU tar matches nothing → every pod silently falls back to source. Shim reroutes to `bsdtar`.
   - Pods project, xcconfigs, privacy-manifest aggregation and prebuilt xcframework downloads (React core,
     ReactNativeDependencies, hermes-engine from repo.reactnative.dev Maven) all complete.
3. **JS bundle** — `npx expo export:embed` (Metro) works unchanged; 2.4 MB bundle in ~21 s.
4. **Hermes bytecode** — `node_modules/hermes-compiler/hermesc/linux64-bin/hermesc` with the same flags as
   `react-native-xcode.sh` (`-emit-binary -max-diagnostic-width=80 -O -output-source-map`) → bytecode v99.
   Compiler version matches the prebuilt `hermes-ios` runtime version.
5. **Asset catalog → Assets.car** — `tools/rnios-actool` (actool-compatible CLI over xtool-org/AssetKit 1.0.0,
   MIT, CoreUI 970). Produces Assets.car, loose AppIcon PNGs and the `CFBundleIcons` partial plist.
   *Not yet verified on device or by App Store processing.*

## Size of the native build (RNHello, RN 0.89 with prebuilt core)

Only ~34 source files compile from source (app: 2 Swift; Pods: 16 ObjC, 9 ObjC++, 7 C++). Everything else
is prebuilt xcframeworks. All Pods script phases are portable bash + node.

## SDK extraction (Xcode 26.6 Apple silicon .xip, 2.16 GB)

`xtool sdk install` took ~2 h on this 7.9 GB WSL box (XIP read ~70 min, then writing the 7 GB tree
under memory pressure; WSL briefly stopped answering). Result: `~/.config/xtool/darwin.xtoolsdk/Xcode.app/Contents/Developer`.
Xcode 26.6 (17F113) ships **iPhoneOS26.5.sdk**: Info.plist will say DTSDKName=iphoneos26.5. That satisfies
Apple's "built with the iOS 26 SDK" rule. `xtool sdk install --slim` should be tried to cut disk/RAM.

## Prototype A (xtool 2.0.0-beta.2 + SwiftBuild) on RNHello — issues found and fixed

| # | Symptom | Cause | Fix (all in `lib/patch_project.rb` / `rnios-actool`, staging copy only) |
|---|---|---|---|
| A1 | `The build file attribute 'Project' is not a known ATTRIBUTES value` | CocoaPods writes `ATTRIBUTES = (Project, )` on headers; xtool's pbxproj reader only accepts Public/Private | strip `Project` (it is Xcode's default visibility). Worth reporting upstream. |
| A2 | `failed to read asset tags` | SwiftBuild runs `actool --print-asset-tag-combinations --output-format xml1` during planning | rnios-actool answers with an empty `com.apple.actool.asset-tag-combinations` plist |
| A3 | `with-environment.sh: source: not found`, `set: Illegal option -o pipefail` | Script phases run `/bin/sh` = dash on Ubuntu (bash on macOS) | every script phase `shellPath=/bin/bash`; `#!/bin/sh` → `#!/bin/bash` in `Pods/Target Support Files/*.sh` |
| A4 | `AppIcon 'AppIcon' declares size 20x20 but no source file matched` | bare RN template ships an empty AppIcon set | `build-ipa` generates the icon set (`--icon`, app.json, or a warned placeholder) |
| A5 | actool crash in `GenerateAssetSymbols` | SwiftBuild calls actool with `--generate-swift-asset-symbols` etc.; unknown flags' values were read as catalogs | rnios-actool writes empty symbol files in that mode and skips unknown flags' values |
| A6 | `ld64.lld: This version of lld does not support linking for platform iOS` (direct links only) | swift.org's lld is built without iOS support; SwiftBuild already uses xtool's `toolset/bin/ld64.lld` | xcrun shim passes `--ld-path` to xtool's ld64.lld |

## First end-to-end `build-ipa` (RNHello, ad-hoc)

`bin/build-ipa ~/rnios/apps/RNHello --adhoc` → `RNHello.ipa` (5.5 MB): Payload/RNHello.app with React,
ReactNativeDependencies and hermesvm frameworks, all 10 nested bundles signed by rcodesign.
Info.plist: DTSDKName iphoneos26.5, DTPlatformBuild 23F81a, DTXcode 2660, DTXcodeBuild 17F113.
Times on this box (12 threads, 7.9 GB): first run 18m20s (pod install 161 s); second run 6m59s.
`sys` time was 2–4× `user` time, a sign of memory pressure rather than CPU limits.

Bugs found and fixed by this run:
* check-bundle: llvm-objdump prints `platform ios` (lowercase). Also, `awk … exit` inside a pipeline
  under `pipefail` gave SIGPIPE (rc 141) and killed build-ipa silently.
* finalize_plist: `--launch-screen-color ""` (plain launch screen, used when an app has no splash assets) was
  treated as "not given". The storyboard reference stayed while the storyboard itself had been removed.
  It now writes `UILaunchScreen = {}`, and validation rejects a `UILaunchStoryboardName` whose `.storyboardc`
  isn't in the bundle. The 5.5 MB .ipa above predates this fix.

**Result: RNHello.app built on Linux** (arm64, LC_BUILD_VERSION ios / sdk 26.5, 3 embedded frameworks,
Assets.car, Hermes bytecode v99 main.jsbundle). Full build ~10 min on this box; rebuilds ~3 min.

After A1–A3, SwiftBuild planned 1505 tasks, ran all Pods script phases (Hermes/RN core xcframework
selection, codegen) and compiled the 32 C/ObjC/C++ files without errors.


## Milestone 2: default create-expo-app (Expo SDK 58, RN 0.88.2, 114 pods)

| # | Symptom | Cause | Fix |
|---|---|---|---|
| E1 | Nested `xcodebuild build -scheme ExpoModulesJSI` (SwiftPM package) | Expo builds ExpoModulesJSI from source on every build; it has no precompiled build | `lib/spm-ios-framework.py`, called by the xcodebuild shim. It reads `swift package dump-package`, compiles with clang/swiftc and links with xtool's ld64.lld into xcodebuild's output layout. ExpoModulesJSI builds in 17 s |
| E2 | `'swift/bridging' file not found` | Xcode's clang finds toolchain headers next to itself | `-isystem <Xcode toolchain>/usr/include` |
| E3 | "Scanning for @ExpoModule classes didn't complete" | expo-modules-autolinking skips the scan when `process.platform !== 'darwin'`, though expo-modules-macros ships Linux scanner binaries | `lib/patch_node_modules.sh` allows linux in the staged copy only (writes a new file, since node_modules is hard-linked) |
| E4 | xtool dies with SIGILL, then SIGSEGV, ~86% in, no failed task | 1024 open-file soft limit; SwiftBuild's in-process clang dependency scans hit "Too many open files" | `ulimit -n 65536` in native-build.sh (hard limit is 1048576) |
| E5 | ExpoUI: no `topBarPinnedTrailing` / `visibilityPriority`; also "C++ types do not support library evolution" in ExpoModulesJSI | We used Swift 6.4.3, but Xcode 26.6 ships Swift 6.3.2. Expo picks iOS 27 APIs with `#if compiler(>=6.4) // Xcode 27`, and 6.4 is stricter about C++ in resilient modules | Pin Swift **6.3.2** (setup.sh). build-ipa refuses a compiler that doesn't match the SDK's `swift-compiler-version` |

## Open problems / blockers

| # | Problem | Status | Evidence / what was tried |
|---|---|---|---|
| B1 | iOS SDK needed for every compile/link step | **Solved:** each user extracts it from their own Xcode .xip (`setup.sh --sdk`) | Apple doesn't allow the SDK to be redistributed, and downloading Xcode needs an Apple ID. |
| B2 | `ExpoModulesJSI` pod's `prepare_command` runs `xcrun --sdk macosx clang` and its build phase runs a nested `xcodebuild` of a SwiftPM package | Shimmed `xcrun`; the nested `xcodebuild` build still needs a plan (build the SwiftPM package with `swift build --swift-sdk` or via xtool) | `expo-modules-jsi/apple/scripts/build-xcframework.sh` |
| B3 | Icon Composer `.icon` (Expo 58 default `ios.icon`) has no Linux compiler | Workaround: generate a classic `AppIcon.appiconset` from the flat PNG (`expo.icon` in app.json) | Loses Liquid Glass layering/tinting on iOS 26. |
| B4 | `ibtool` (SplashScreen.storyboard → .storyboardc) has no Linux implementation | Workaround: replace with `UILaunchScreen` Info.plist dict (color + logo from the asset catalog) | expo-splash-screen guards on a missing `.storyboardc` (`SplashScreenManager.swift:68`) so no crash; its in-app overlay after launch is skipped. |
| B5 | AssetKit-written Assets.car: one unverified report (xtool PR #219 thread) of an App Store build stuck in PROCESSING | Must verify at milestone 4 | If it reproduces, fallback is the loose-PNG CFBundleIconFiles path plus a minimal car. |

## Build cache + Expo default template builds (2026-12-13)

`build-ipa` now keeps a per-project work dir (`~/.cache/rnios/projects/<name>-<hash>`); see README "Build cache".
expo-default (create-expo-app, SDK 58), ad-hoc signed, WSL2 12 threads / 7.9 GB:

| run | what changed | total | native build |
|---|---|---|---|
| cold (cache empty) | — | ~15 min to the last failure below | 842 s wall |
| rebuild | ios/ re-synced, pod install, fixes below | 421 s | 386 s |
| warm | nothing | **48 s** | 40 s |

The .ipa is 15 MB. Before the cache, every build was 21–26 min.

Blockers hit and fixed on the way:

| # | symptom | cause | fix |
|---|---|---|---|
| C1 | WSL stopped responding mid-build; `wsl --shutdown` hung for minutes | after raising the open-file limit, SwiftBuild ran 12 parallel clang/swift jobs (~1–1.5 GB each) on 7.9 GB, so it thrashed swap | `native-build.sh` caps jobs at available-MB / 1500 via `taskset` (`RNIOS_JOBS` overrides) |
| C2 | build-ipa exited silently after "linking node_modules" | `stamp_hash` loop returned 1 when the last lockfile was absent (`set -e -o pipefail`) | `if` instead of `&&`; an ERR trap now prints the failing line |
| C3 | `no module named 'Expo' found, parent module must be defined before the submodule` in Pods-expodefault ScanDependencies | CocoaPods' "Copy generated compatibility header" phase uses `ditto`, which Linux lacks, so `<Pod>.modulemap` held only the `.Swift` submodule | `lib/shims/bin/ditto` |
| C4 | `Could not find project 'expodefault.xcworkspace'` on rebuild | a checked-in ios/ was re-synced on every run, wiping pod install's workspace and project edits | re-sync ios/ only when its contents hash changes, and force pod install then |
| C5 | `Scanning for @ExpoModule classes didn't complete … timed out after 5000 ms` | the scan's 5 s limit is hard-coded; it overran on a loaded machine | staged `moduleScanner.js` patched to 120 s (`RNIOS_EXPO_SCAN_TIMEOUT_MS`) |

Installed on an iPhone later the same day: see the next section.

## Installing on an iPhone over USB from WSL2 (2026-12-13)

Path: iPhone (iOS 27.3) -> usbipd-win 5.3.0 -> WSL2 -> usbmuxd -> `xtool install` (re-signs the ad-hoc .ipa with an Apple ID).

| # | symptom | cause | fix |
|---|---|---|---|
| D1 | "Device Descriptor Request Failed" in Windows | bad or charge-only cable | another cable |
| D2 | `usbipd attach`: "Device busy (exported)" | Windows held the phone | `usbipd bind --busid <id> --force` (admin) |
| D3 | attach hangs, device listed as 0000:0000 | USBPcap filter driver (usbipd warns about it) | uninstalled USBPcap, rebooted |
| D4 | `xtool install` stalls after "Connecting 100%"; usbmuxd logs `message was too large (65536 bytes, max = 65535)` | fits a zero-length USB packet lost in passthrough, so messages of a multiple of 512 bytes merge | `tools/usbmuxd/build.sh` (patched usbmuxd; the install succeeded right after) |
| D5 | app installed but crashed at launch: dyld `symbol not found in flat namespace '___isPlatformVersionAtLeast'` | `lib/spm-ios-framework.py` linked ExpoModulesJSI without `libclang_rt.ios.a`; Expo's `-undefined dynamic_lookup` hid it at link time | link the runtime; `lib/check-flat-symbols.py` now fails the build for such symbols. Rebuilt .ipa installed, and it opens (2026-12-13) |

Open: `xtool launch` fails with `DebugserverClient.Error.unknown` even though the app opens by tapping it.

## TestFlight upload (2026-12-13)

Test app (`expo-m3`): expo-router, expo-image, one runtime and one
embedded font. Signed with a certificate and App Store profile created through the App Store Connect API (`asc`), uploaded with `asc`.
The app record had to be created on the App Store Connect website.

| # | symptom | cause | fix |
|---|---|---|---|
| T1 | upload 1 rejected, 90022: no 120x120 icon, although AppIcon60x60@2x.png was in the bundle | AssetKit 1.0.0 gives every icon size the same "icon index", so same-scale sizes shared one key in Assets.car | `rnios-actool` keeps one size per idiom (iPhone 60pt, iPad 76pt, plus the 1024) |

Upload 2 was accepted: build 1 (1.0.0) is VALID, and it has the 120x120 icon under a unique key.
Limitation: iPad icons haven't been tested with an iPad app; 83.5pt ships only as a loose PNG.

Confirmed on the iPhone: installed from TestFlight, opens, and all four font/image checks show OK.

## Build number bumps recompiled everything (2026-12-13)

Cause: any `app.json` edit reran `expo prebuild --clean`, which deletes `ios/`, including Pods and DerivedData.
Fix: `lib/prebuild_key.py` hashes the resolved config without the versions, `finalize_plist.py --versions` writes them into the
built app, and `build-ipa` keeps Pods and compiled files when it does regenerate. Measured on expo-m3: version 1.0.1 (2) in 37 s with
the right numbers in Info.plist and in the JS-visible app.config; an infoPlist change in 290 s. Not tested: an app with extensions,
and a version bump in a project with its own `ios/`.

## Dev builds and link installs (2026-12-13)

Test app `expo-dev` (expo-m3 plus expo-dev-client). Debug compiled on the first try; warm rebuild 37 s.

| # | symptom | cause | fix |
|---|---|---|---|
| V1 | Debug build succeeded but the .app wasn't found | Debug has no `Install/` directory | use the path xtool prints ("Wrote to ...") |
| V2 | other devices can't reach Metro in WSL | Hyper-V firewall blocks inbound in mirrored mode | Tailscale Serve forwards to localhost. (Firewall rule `rnios-metro-8081` was added first and isn't needed for this.) |
| V3 | `tailscale serve <folder>`: 401, needs a Windows admin | Tailscale restriction on paths | serve from a localhost web server in WSL |
| V4 | Tailscale port 8443 refused on the PC ("Bad access") | not found; 8444 and 8445 work | dev server on 8445 |

Checked from the PC over the Tailscale address: certificate chain, page, manifest, .ipa download, Expo manifest, JavaScript bundle.
Confirmed installing from the link and connecting on the iPhone. Fast Refresh not separately checked.

## First production app (2026-12-14)

A production Expo app, called "the large app" below (Expo 58, RN 0.88.1, 145 module entries, WebRTC/LiveKit, Lottie, SQLite, two local Swift
modules, and an `expo-widgets` extension for Live Activities). Built with `--adhoc --eas-profile production`: 27 MB .ipa,
all bundle checks pass. Rebuild 101 s. No clean cold time (the first build took several attempts). Build cache 8.3 GB.
**Not signed for a phone, not run on a phone.**

| # | symptom | cause | fix |
|---|---|---|---|
| W1 | `ExpoModulesMacros ... Exec format error` | CocoaPods always loads the macOS macro plugin; the test apps had no module compiled from source that uses the macros | `patch_node_modules.sh` puts the Linux binary from `@expo/modules-macros-linux-*` in its place |
| W2 | `cannot find 'exsqlite3_*' in scope` | our bug: refreshing node_modules wiped sources that expo-sqlite's podspec copies there, and pod install was skipped; clang then fell back to the SDK's sqlite3.h and cached that module | a node_modules refresh reruns pod install (the cached ExpoSQLite .pcm was deleted by hand) |
| W3 | `AppIcon declares size 1024x1024 but no source file matched` | AssetKit can't compile single-size icon sets | `build-ipa` expands them with `gen-appicon.sh`. Dark/tinted variants are dropped with a warning |
| W4 | llvm-objcopy crashes copying the .appex into the app | strip on a linked extension; crash cause not investigated | `COPY_PHASE_STRIP=NO` (only 398 symbols left to strip) |
| W5 | DTXcodeBuild 99T999 in the extension | xtool placeholder | `finalize_plist.py` copies the app's values |
| W6 | app would never get EAS Updates | EAS sets the channel at build time | `--eas-profile` sets env and channel from eas.json |
| W7 | UIDeviceFamily forced to iPhone only | old default | follows the project; `RNIOS_DEVICE_FAMILY` still overrides |

The EAS Update fingerprint in the app equals the one computed from the original project on Windows.
Extension signing (own profile and entitlements, `IOS_EXTENSION_PROFILE_PATHS`) was first run with real profiles on 2026-12-14:
two ad hoc profiles (app and extension), `--link --eas-profile production`, 102 s. Page hashes, resource
hashes, entitlements and certificate all check out for the app, the extension and 13 frameworks. Installed over USB the same day with `ideviceinstaller -i` (iOS 27.3, ProfileValidated true); the app opens, but see W10.

| # | Found while signing the large app | Cause | Fix |
|---|---|---|---|
| W8 | "rcodesign verify reported issues" on every signed build | `verify` was given the bundle; it only takes Mach-O files | verify each executable |
| W9 | Install page offered "connect to the dev server" for a release build | the `exp+` URL scheme is there in release builds too | the dev server URL is passed for `--dev` builds only |
| W10 | No Live Activity / Dynamic Island on the phone; the extension crashed 0.1 s after launch in `_EXConnectionHandlerExtension willFinishLaunching` | `index.swift` (the widget's `@main`) was never compiled: expo-widgets writes `explicitFileType = undefined` in the project and SwiftBuild takes it literally, with no warning | patch_project.rb drops the bogus type; check-bundle.sh fails a WidgetKit extension that has no `__swift5_entry` |

After W10 (rebuilt and reinstalled 2026-12-14) the extension stays running and iOS lists its 1 activity type. Rebuilt and reinstalled; confirmed on the phone that the Dynamic Island works, 2026-12-14.

## Build speed work (2026-12-16)

See `docs/BUILD-SPEED-PLAN.md` for the full results. In short:

- New: a warning before the native build when Windows has under 3 GB free, naming the largest apps. Both slow builds looked
  at (a workspace app's dev build, 50+ min; the Expo template trial, 2 h 13 min) ran with Windows at about 1 GB free and paging heavily, while WSL
  itself still had memory spare.
- New: `RNIOS_MEMLOG=<file>` records the peak memory of each kind of compile job. Clang compiles stay under 600 MB, Swift
  compiles reach 1.3 GB, and xtool itself takes 2.6 GB.
- Tried and reverted: one shared folder for Apple's compiled SDK modules. SwiftBuild rebuilt them anyway.
- Expo's own modules already come precompiled (SDK 58 ships xcframeworks in its npm packages).

## Building on the server (2026-12-16)

New: `bin/build-ipa-remote` compiles on a Linux build server in a capped Docker container (`rnios-builder`) and signs here.
build-ipa gained `--unsigned` and `--sign-only <bundle.tar>` for it. Setup and results are in `docs/REMOTE-BUILD.md`.

| # | Problem | Fix |
|---|---|---|
| R1 | rsync with its far end in the container: pulls always failed ("unexpected tag", protocol incompatibility); one 6 GB push failed partway, then worked on a retry. | The bundle comes back through `ssh cat` with a sha256 comparison. |
| R2 | The large app at 3 jobs in a 5 GB + 2 GB container: xtool was killed at 88% (the log just stops, no failed task). | Defaults: 2 jobs, 3 GB of swap. Finished; 31 min for the rest. |
| R3 | `build-ipa -o build/x.ipa` (a relative path) failed at packaging: zip runs after a `cd`. | `-o` is resolved to an absolute path when parsed. |
| R4 | The 5 GB cap made the large app swap (30+ min). | Defaults raised to 7 GB + 2 GB swap, 3 jobs: the large app, cold, in 1,337 s on the server, 1,700 s to a signed .ipa. Live services on the same server answered every request at their normal speed during the build. |

## Android builds on the server (2026-12-16)

New: `bin/build-apk-remote` builds an Expo app for Android on the server (image `rnios-android`, script
`lib/android-build.sh`) and re-signs it here when a release key is set. Details in `docs/REMOTE-BUILD.md`.

| # | Problem | Fix |
|---|---|---|
| A1 | The script stopped silently after "linking node_modules": `cat` of the lock files the project doesn't have failed, and `set -e` ended the script. | Missing lock files are ignored. |
| A2 | `node: error while loading shared libraries: libatomic.so.1`: the iOS toolchain's Node needs it and the slim image lacked it. | `libatomic1` added to the image. |
| A3 | The large app, first build: "Gradle build daemon disappeared unexpectedly" at `createReleaseUpdatesResources`, with the container at its 7 GB cap. The JavaScript steps (Metro + Hermes, the expo-updates fingerprint; Node, 2–3 GB) ran next to the Gradle JVM (3.7 GB) and Kotlin (1.3 GB). | Gradle runs twice: the JavaScript tasks alone, then the rest. Peak about 5.7 GB. |
| A4 | Every build ran `expo prebuild --clean` again (and so recompiled everything): the staging `rsync --delete` removed the script's own marker files. | `/.rnios-*` excluded from that rsync. |
| A5 | The signature check reported a failure on a good APK: `grep -m1` closed the pipe and `apksigner` exited with an error under `pipefail`. | Output captured first, then searched. |

## Blank icon in App Store Connect and TestFlight (2026-12-18)

Builds of the large app made with this pipeline showed a grey placeholder icon in App Store Connect and TestFlight, while the
app's home screen icon was fine. Builds made by EAS (Xcode) showed the icon. The App Store listing would have been blank too.

| # | symptom | cause | fix |
|---|---|---|---|
| T2 | blank icon in App Store Connect and TestFlight (the build's `iconAssetToken` image, from a loose PNG, was fine) | AssetKit 1.0.0 put the 1024 under the "ios-marketing" idiom and wrote no MultiSized Image (CoreUI layout 1010, element 85 part 218), the size table Xcode writes per idiom. Found by comparing with the Assets.car of an Xcode-built (EAS) build of the same app. | AssetKit is vendored in `tools/rnios-actool/Vendor/AssetKit` with the change marked "rnios": the car now holds the 1024 under iPhone and iPad at icon index 1 plus one size table per idiom ("SISM", version 1, count, width, height, index), byte for byte as Xcode writes a single-size icon. Smaller sizes stay loose PNGs. `build-ipa` rebuilds `rnios-actool` when anything under it changes. |

Checked by dumping both cars (`RENDITIONS`, `FACETKEYS`, `BITMAPKEYS`): the app icon renditions now match Xcode's apart from the
name hash and pixel format. B5 (above) is likely the same gap.


### Compile caches (2026-12-18)

| # | Problem | Fix |
|---|---|---|
| A6 | Any native change (new package, Expo upgrade, `--clean`) recompiled all C++ and Java/Kotlin: about 6 min for the large app. | ccache in the `rnios-android` image (CMake launcher variables) and Gradle `--build-cache`, both in the shared home. A from-nothing the large app build went from 402 s to 145 s with warm caches (364 of 364 C++ compiles from cache). `--no-cache` bypasses them. |

## Apple TV (tvOS) builds (2026-12-26)

`build-ipa` builds tvOS apps too; usage and limits in `docs/TVOS.md`. Test app: the Expo SDK 58 default
template (`react-native-tvos@0.88.2-0`, `config-tv` 0.1.7).

- The tvOS SDK, Swift libraries and compiler runtime are already in the extracted Xcode, and xtool
  2.0.0-beta.2 accepts `--triple arm64-apple-tvos`. React Native, its dependencies and Hermes ship tvOS binaries.
- **clang crashed** (exit 139) on `SwiftUIVirtualViewObjC.mm` and its Dev twin in expo-modules-core, in
  `ASTContext::attachCommentsToJustParsedDecls`: the doc-comment check behind `-Wdocumentation`. The same source compiles for
  iPhone. Fix: `CLANG_WARN_DOCUMENTATION_COMMENTS = NO` on the pods, for TV builds only.
- One first build aborted seconds into the compile (exit 134): an assertion in xtool's llbuild, `ErrorOr.h ... Cannot get value
  when an error exists`, when a file vanished while it was listing a folder. `native-build.sh` retries once on that message only.
- `check-bundle.sh` now checks each binary against the platform the app claims (relabelling the TV app as iPhone fails it).
- Checked: a complete first server build of the test app takes about 13 min; `--tv` builds a phone + TV project and stops on an iPhone-only one;
  an iPhone app still builds; all binaries are tvOS 26.5 SDK, minimum 16.4;
  signing tested with a made-up tvOS profile and certificate; an iOS profile and an upload without an icon are both refused.
- **Not checked:** running on an Apple TV, a real tvOS profile, App Store Connect.

### Apple TV app icons (2026-12-26)

AssetKit and xtool beta.5 don't compile `.brandassets`, and Xcode 26.6 holds no compiled example. The format was read from the
tvOS release of an open source app built with Xcode 27.2 (Yattee, AGPL: only looked at, nothing of it is in this repo) and its
source images. The code is in the vendored AssetKit, `AppIcon/BrandAssets.swift`.

- The platform string in EXTENDED_METADATA is `atv`, not `tvos`.
- The icon's name is that of the 400x240 stack. The App Store stack (1280x768) is stored under the same name with idiom 6
  (marketing), and has no facet of its own. Info.plist: `CFBundleIcons.CFBundlePrimaryIcon` is that name (a string), and
  `TVTopShelfImage` names the top shelf image sets.
- Layer list: part 181, CSI layout 1002, pixel format `DATA`, no idiom for the small stack, scale 1 only, body an empty `DWAR`.
  TLV 1012 holds count, 0, then 48 bytes per layer, back to front: three zeros, width, height, 0, opacity 1.0, key length 16,
  key (element, part, identifier). 1020, 1021 and 1022 are 8 bytes plus 13, 20 and 12 per layer; 1005 is a type name.
- Layer images are plain images named `<stack>/<layer>/Content`. A layer without images is left out.
- Per scale also: the merged image (part 208, `ZZZZFlattenedImage-<scale>.1.0-gamut0`) and a glow (part 209,
  `ZZZZRadiosityImage-<scale>.0.0`, 40 pt larger each side). Both have layout 0. Xcode stores the glow as a reduced image
  (compression 6) that CoreUI blurs; ours is a finished blurred image in the normal encoding, so the glow may look a little different.
- BITMAPKEYS values are bit masks, one per KEYFORMAT attribute, of the values an asset uses (scale 1 and 2: 6). Apple TV catalogs
  get the exact masks; the iPhone templates were left alone because they work.
- **Checked:** Yattee's own source images compiled here give the same names, records, layer lists, masks and plist keys as Xcode
  (0 differences, apart from pixels' compression and the ID numbers derived from names). A three-layer icon compiles, and its merged image and glow look
  right when decoded. Six iPhone app catalogs compile to the same bytes as before the Apple TV work.
- Server builds of the test app, with three-layer artwork and with none (icon made from the app icon), both contain the full icon
  and the plist keys; an iPhone app still builds with its icon.
- **Not checked:** App Store Connect, the icon on an Apple TV, and Xcode's own output for three or more layers.

## Android on the install page (2026-12-29)

Each app has one card with an "Install on iPhone" and a "Download for Android" button; `build-apk-remote --link` publishes the APK. An
app's folder is named by its bundle ID / package name and holds `app.json` (iPhone) and `android.json`, so one platform's build
never removes the other's, and entries made before this still work.

- Title, version, icon and the dev client's `exp+` scheme come from the APK through the Android SDK's `aapt2`. The Windows `aapt2.exe` took
  over 10 s per run to read a 50 MB APK out of WSL (three runs), so it gets a small zip with only `AndroidManifest.xml` and
  `resources.arsc`: 2 s in all. It then warns about every file left out, which is hidden unless it fails.
