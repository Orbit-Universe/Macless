# macless

Build and sign Expo and React Native apps for iPhone and Apple TV on Windows or Linux. No Mac or EAS needed.

`macless build` turns an Expo or bare React Native project into a signed `.ipa` and can upload it to App Store Connect.
Everything runs in WSL2 Ubuntu (or plain Linux). It doesn't use a Mac, Xcode.app, EAS or a macOS VM. The native build runs
on [xtool](https://github.com/xtool-org/xtool) and SwiftBuild, Apple's open-source Xcode build engine.

It has built, signed and shipped real Expo apps to iPhones and TestFlight (Expo SDK 58, React Native 0.88–0.89), including
apps with native modules and a Live Activities extension. It is still young: expect rough edges with apps and packages it
hasn't seen. See [Known limitations](#known-limitations).

It also compiles [Apple TV apps](#apple-tv-apps), which is newer and hasn't been tried on a real Apple TV.

Every problem found so far and its fix: [docs/FIXES.md](docs/FIXES.md).

## What you need

- **Windows 11 with WSL2 Ubuntu 24.04**, or Ubuntu 24.04 on its own (x86_64). At least 8 GB of RAM for WSL; 16 GB is much
  better. About 40 GB of free disk.
- **Your own copy of Xcode** as a `.xip`, downloaded from <https://developer.apple.com/download/all/> with your Apple ID.
  The iOS SDK is extracted from it on your machine. Use the Xcode version `macless setup` names: the Swift compiler it installs has
  to match the one in that Xcode.
- **An Apple Developer Program membership** to sign for the App Store, TestFlight or ad hoc installs. A free Apple ID can only
  install on your own phone over USB, for 7 days at a time.

### About Apple's software

This repository contains no Apple software, and it never downloads any: the iOS SDK comes from the Xcode you download
yourself. Apple's licence for Xcode doesn't allow redistributing the SDK, so don't share your extracted SDK, or a Docker
image or folder that contains it. Apple's terms also expect Xcode to be used on Apple computers; using its SDK elsewhere is
your own decision. This is not legal advice.

## Setup (once)

In WSL2 Ubuntu 24.04:

```bash
git clone <this repo> ~/macless && cd ~/macless
bin/macless setup                            # toolchain into ~/.iosbuild (Node, Swift, xtool, rcodesign, asc, CocoaPods)
bin/macless setup --sdk /mnt/c/Users/<you>/Downloads/Xcode_26.6_Apple_silicon.xip   # extract the iOS SDK
```

* **SDK extraction** takes 1–2 h and ~20 GB free disk on an 8 GB machine. You only do it once per Xcode version.
* **apt packages** need root. If `sudo` asks for a password you don't have, run `wsl -u root` once for the apt step.
* Give WSL enough memory in `%UserProfile%\.wslconfig` (for example `memory=8GB`, `swap=8GB`), then `wsl --shutdown`.

## Build

```bash
source ~/.iosbuild/env.sh                                   # puts macless on your PATH
macless build ~/apps/MyApp -o ~/out/MyApp.ipa                # App Store signing (env below)
macless build ~/apps/MyApp --adhoc                           # unsigned-identity build, structure check only
macless build ~/apps/MyApp --upload                          # build, sign, upload to App Store Connect
```

Keep the project inside WSL (`~/apps/...`), not on `/mnt/c`: builds over `/mnt/c` are many times slower. Run `npm ci` (or
your package manager's install) in the project first.

**EAS projects:** pass `--eas-profile production` so the build gets that profile's `env` and update channel from
`eas.json`. Without a channel the app never receives EAS Updates, and `macless build` warns about it.

### Build cache

Each project gets a persistent work directory under `~/.cache/rnios/projects/` (`RNIOS_CACHE` to move it).
Your project is never modified: it's mirrored there with `rsync`, and `node_modules` is hard-linked.

* **Native build:** SwiftBuild's DerivedData stays at the same path, so a rebuild only recompiles what changed.
  That includes the compiled pods and Apple's SDK modules.
* **`expo prebuild`** reruns only when something `ios/` is made from changes: the resolved Expo config, the icons,
  fonts and local plugins it refers to, `package.json` or the lockfile. Pods and compiled files are kept.
* **Version and build number** don't count as a change. They are written straight into the built app and its
  extensions. Two exceptions still regenerate `ios/`: versions typed into `app.config.js`/`.ts`, and a
  `runtimeVersion` policy. Projects with their own `ios/` keep using the versions in their Xcode project.
* **`pod install`** reruns only when `ios/Podfile`, `Podfile.properties.json`, `Podfile.lock` or the JS install change.
* **`node_modules`** is re-linked only when the lockfile or install changes.
* **Timings:** every build ends with a per-stage timing table.

| Flag | Effect |
|---|---|
| `--clean` | wipe this project's cache first (next build is cold) |
| `--clean-prebuild` | regenerate `ios/` without keeping compiled files (close to cold) |
| `--no-cache` | build in a throwaway temp directory (always cold) |

The cache is about 2–4 GB per Expo project. Delete `~/.cache/rnios` to reclaim the space.
Only one build per project runs at a time (lock file).

Measured on the default Expo template (WSL2, 12 threads, 8 GB RAM): **cold about 15 min, warm rebuild 48 s**.
A new build number on a small app: 37 s.

**Parallel jobs:** the native build runs one compile job per ~1.5 GB of free memory, because uncapped it can swap a small WSL
VM into the ground. Set `RNIOS_JOBS=<n>` to override. Before compiling, the build warns when Windows itself has under 3 GB
free (`RNIOS_MIN_WINDOWS_GB`): WSL's memory is Windows' memory, and when Windows pages, a build can run several times slower.
`RNIOS_SKIP_MEMCHECK=1` skips the check.

Pipeline stages (all in a staging copy; your project isn't modified):

1. `expo prebuild` if `ios/` is missing.
2. `pod install` with Linux shims (`lib/shims`).
3. Generate the AppIcon set from your PNG icon.
4. Patch the staging project (`lib/patch_project.rb`):
   * bash for script phases
   * our actool
   * no storyboards
   * no Xcode signing
5. **xtool / SwiftBuild** builds the workspace (`lib/native-build.sh`). Metro + Hermes bytecode run inside it,
   in RN's own "Bundle React Native code and images" phase.
6. Info.plist finalization: DT* keys from the real SDK/Xcode, and `UILaunchScreen` (`lib/finalize_plist.py`).
7. Bundle checks (`lib/check-bundle.sh`).
8. Signing with rcodesign (`lib/sign.sh`), then packaging `Payload/App.app` into the `.ipa`.
9. Optional upload with `asc builds upload` (`lib/upload.sh`).

### Secrets: environment variables only

Nothing secret is read from the repo or written into it. Keep your keys outside the repo.

| Variable | Purpose |
|---|---|
| `IOS_P12_PATH` | Apple Distribution certificate + key (.p12) |
| `IOS_P12_PASSWORD` or `IOS_P12_PASSWORD_FILE` | its password (written to a 0600 temp file, deleted on exit) |
| `IOS_PROFILE_PATH` | App Store provisioning profile (.mobileprovision) |
| `IOS_ADHOC_PROFILE_PATH` | ad hoc profile, for `--link` builds |
| `IOS_EXTENSION_PROFILE_PATHS` | Only for apps with extensions (widgets, Live Activities): one profile per extension, separated by `:`. |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_PATH` | App Store Connect API key (.p8) for upload |
| `ASC_APP_ID` | optional; defaults to the bundle id |

The certificate and profiles can be made without a Mac through the App Store Connect API, for example with `asc`
(installed by `macless setup`). The app record itself has to be created once on the App Store Connect website.

## Building on another machine

`macless build <project> --remote [options]` takes the same options, but compiles on another Linux machine you
own, in a capped Docker container, and signs on your PC, so keys and profiles never leave it. Useful when the PC is short of
memory. `macless build <project> --android` builds Android APKs and App Bundles there too. Setup: [docs/REMOTE-BUILD.md](docs/REMOTE-BUILD.md).

## Apple TV apps

Projects that use `react-native-tvos` and `@react-native-tvos/config-tv` build into tvOS `.ipa`s with the same commands; add
`--tv` when a project targets both phone and TV. Layered app icons and top shelf images are compiled too. It needs a tvOS
provisioning profile. Setup, icons, signing and limits: [docs/TVOS.md](docs/TVOS.md).

## Dev builds and installing from a link

Like EAS development builds and internal distribution, served from your PC over Tailscale.

| Command | What it does |
|---|---|
| `macless build <app> --dev --link` | development build (Debug, needs `expo-dev-client`), signed for your iPhones and put on the install page |
| `macless build <app> --link` | the same for a Release build |
| `macless serve <app>` | serves the install page and the app's Expo dev server until Ctrl+C |

Open the address `macless serve` prints on the iPhone, tap **Install**, then **Open and connect to the dev server**.
Rebuild only when native code or the app config changes.

Setup, once:

1. Install Tailscale on Windows and the iPhone, with the same account, and enable HTTPS at
   https://login.tailscale.com/admin/dns. Only your own Tailscale devices can open the links.
2. Register the iPhone with Apple and create an ad hoc profile: `asc profiles create --profile-type IOS_APP_ADHOC ...`
   with your distribution certificate and device IDs. A new iPhone needs a new profile and a rebuild.
3. Set `IOS_ADHOC_PROFILE_PATH`, plus the `.p12` variables used for App Store builds.

Give the dev build its own bundle ID (such as `com.you.app.dev`), or it replaces the TestFlight app. Dev builds have their own
cache, about 5 GB per project.

## Install on an iPhone over USB

Needs usbipd-win on Windows (without USBPcap installed), Developer Mode on the phone, and an Apple ID.

1. Windows, admin, once per phone: `usbipd bind --busid <id> --force` (`usbipd list` shows the id).
2. Windows, after each replug or WSL restart: `usbipd attach --wsl --busid <id>`.
3. WSL as root, once: `bash tools/usbmuxd/build.sh` (patched usbmuxd; the stock one stalls on uploads through usbip).
4. WSL, once: `xtool auth login`.
5. WSL: `xtool install --usb app.ipa` (re-signs the app and installs it).
   For a `--link` build, which is already signed, use `ideviceinstaller -i app.ipa` instead (`sudo apt install ideviceinstaller`).
   It keeps the signature, the bundle ID and the extensions.

`usbipd unbind --busid <id>` gives the phone back to Windows.

## Names you will still see

`macless` calls the scripts in `bin/` (`build-ipa`, `build-ipa-remote`, `build-apk-remote`, `rnios-serve`), and they work on their
own too. The project was first called rnios, so its settings (`RNIOS_...`), cache folder and Docker images keep that name.

## Known limitations

* **Tested with** Expo SDK 58 and React Native 0.88–0.89. Other versions may need fixes.
* **App extensions** are tested with one `expo-widgets` extension (Live Activities and the Dynamic Island work). Home-screen
  widgets and other extension types are untested.
* **App icons:** only the light icon is used; dark and tinted variants are dropped with a warning.
* **Apple TV** builds compile and sign, but none has been run on an Apple TV or sent to App Store Connect yet.
* **Storyboards / XIBs can't be compiled** (there's no ibtool on Linux). The launch storyboard is replaced by an
  Info.plist `UILaunchScreen` (background colour + image from expo-splash-screen's assets). Apps with
  other storyboards or XIBs fail with a clear error.
* **Icon Composer `.icon` files aren't compiled.** The app icon comes from a 1024×1024 PNG (`expo.icon`,
  `expo.ios.icon`, or `--icon`), so iOS 26 Liquid Glass icon layers aren't used. With no icon at all,
  a placeholder is generated and a warning printed.
* **Asset catalogs** are compiled by AssetKit (a clean-room reimplementation of CoreUI's format), not by
  Apple's actool, vendored in `tools/rnios-actool/Vendor/AssetKit` with two changes: the app icon is written the way
  Xcode writes a single-size icon (docs/FIXES.md T2), and Apple TV icons are supported. Typed asset symbols (`ImageResource.foo`) aren't generated.
* **xtool 2.0 is a beta.** The version is pinned in `setup.sh`.
* Builds are arm64 device only (no simulator, no Mac Catalyst).
* `xtool launch` doesn't work; open the app by tapping it.

## Troubleshooting

* `xtool build failed`: `build-ipa` prints each failing task's command and output, pulled from the verbose
  SwiftBuild log by `lib/swb-failures.py`. The full log is `xtool-build.log` in the output's work dir
  (`--keep-work`).
* WSL stops answering during SDK extraction or a build: give WSL more memory in `%UserProfile%\.wslconfig`
  (`memory=8GB`, `swap=8GB`) and retry, or lower `RNIOS_JOBS`.
* Many more symptoms and their causes are in [docs/FIXES.md](docs/FIXES.md).

## Licence

MIT, see [LICENSE](LICENSE). Bundled and downloaded third-party software keeps its own licence: see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
