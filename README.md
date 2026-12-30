# macless

Build and sign Expo and React Native apps for iPhone and Apple TV on Windows or Linux. No Mac or EAS needed.

`macless build` turns an Expo or bare React Native project into a signed `.ipa` and can upload it to App Store Connect.
Everything runs in WSL2 Ubuntu (or plain Linux). It doesn't use a Mac, Xcode.app, EAS or a macOS VM. The native build runs
on [xtool](https://github.com/xtool-org/xtool) and SwiftBuild, Apple's open-source Xcode build engine.

It has built, signed and shipped real Expo apps to iPhones and TestFlight (Expo SDK 58, React Native 0.88–0.89), including
apps with native modules and a Live Activities extension. It is still young: expect rough edges with apps and packages it
hasn't seen. See [Known limitations](#known-limitations).

It also compiles [Apple TV apps](#apple-tv-apps), which is newer and hasn't been tried on a real Apple TV.

## Contents

- [What you need](#what-you-need)
- [Setup](#setup-once)
- [Your first build](#your-first-build)
- [Signing](#signing)
- [Install from a link](#install-from-a-link)
- [Development builds and the dev server](#development-builds-and-the-dev-server)
- [TestFlight and the App Store](#testflight-and-the-app-store)
- [Commands and options](#commands-and-options)
- [Building on another machine, and Android](#building-on-another-machine-and-android)
- [Apple TV apps](#apple-tv-apps)
- [Install on an iPhone over USB](#install-on-an-iphone-over-usb)
- [How it works](#how-it-works) and the [build cache](#build-cache)
- [Known limitations](#known-limitations)
- [Troubleshooting](#troubleshooting)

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
git clone https://github.com/SSixxstaSS/Macless.git ~/macless && cd ~/macless
bin/macless setup                            # toolchain into ~/.iosbuild (Node, Swift, xtool, rcodesign, asc, CocoaPods)
bin/macless setup --sdk /mnt/c/Users/<you>/Downloads/Xcode_26.6_Apple_silicon.xip   # extract the iOS SDK
echo 'source ~/.iosbuild/env.sh' >> ~/.bashrc && source ~/.bashrc                   # puts macless on your PATH
```

* **SDK extraction** takes 1–2 h and ~20 GB free disk on an 8 GB machine. You only do it once per Xcode version.
* **apt packages** need root. If `sudo` asks for a password you don't have, run `wsl -u root` once for the apt step.
* Give WSL enough memory in `%UserProfile%\.wslconfig` (for example `memory=8GB`, `swap=8GB`), then `wsl --shutdown`.
* If you move the `macless` folder later, run `bin/macless setup` again so the `PATH` line points to the new place.

## Your first build

Check that the tools work before dealing with certificates. This makes an app that can't be installed, but it goes through the
whole build:

```bash
git clone <your app> ~/apps/MyApp && cd ~/apps/MyApp
npm ci                                       # or your package manager's install
macless build ~/apps/MyApp --adhoc
```

* **Keep the project inside WSL** (`~/apps/...`), not on `/mnt/c`: builds over `/mnt/c` are many times slower.
* **The first build is slow** (about 15 minutes for the default Expo template on an 8 GB machine). Rebuilds take a minute or so.
* **Your project isn't modified.** The build works on a copy. The result goes to `<project>/build/<App>.ipa`, or where `-o` says.
* **No `ios/` folder is needed** for Expo projects: it's generated. If you have one, it's used as it is.

What to build next:

| You want | Command |
|---|---|
| the app on your own iPhone | `macless build ~/apps/MyApp --link` ([install from a link](#install-from-a-link)) |
| to develop with live reload | `macless build ~/apps/MyApp --dev --link` ([development builds](#development-builds-and-the-dev-server)) |
| TestFlight or the App Store | `macless build ~/apps/MyApp --upload` ([TestFlight](#testflight-and-the-app-store)) |

**EAS projects:** add `--eas-profile production` so the build gets that profile's `env` and update channel from `eas.json`.
Without a channel the app never receives EAS Updates, and `macless build` warns about it. This only reads `eas.json`; it
doesn't start an EAS build.

## Signing

Apps for iPhones have to be signed with your own certificate and a provisioning profile. You need:

| | For `--link` and `--dev --link` | For `--upload` |
|---|---|---|
| Apple Distribution certificate, as a `.p12` | yes | yes, the same one |
| Provisioning profile | ad hoc (`IOS_APP_ADHOC`): lists the iPhones that may install the app | App Store (`IOS_APP_STORE`) |
| App Store Connect API key (`.p8`) | only to make the profile with `asc` | yes |

### Settings

Everything secret is read from environment variables. Nothing secret is read from the repo or written into it, so keep your
keys outside it.

| Variable | Purpose |
|---|---|
| `IOS_P12_PATH` | Apple Distribution certificate + key (.p12) |
| `IOS_P12_PASSWORD` or `IOS_P12_PASSWORD_FILE` | its password (written to a 0600 temp file, deleted on exit) |
| `IOS_PROFILE_PATH` | App Store provisioning profile (.mobileprovision) |
| `IOS_ADHOC_PROFILE_PATH` | ad hoc profile, for `--link` builds |
| `IOS_EXTENSION_PROFILE_PATHS` | only for apps with extensions (widgets, Live Activities): one profile per extension, separated by `:` |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_PATH` | App Store Connect API key (.p8) |
| `ASC_APP_ID` | optional; defaults to the bundle ID |

A file such as `~/.appstoreconnect/env.sh` keeps them in one place (`chmod 600` it, and `source` it before a build):

```bash
export IOS_P12_PATH=~/.appstoreconnect/dist.p12
export IOS_P12_PASSWORD_FILE=~/.appstoreconnect/p12-password
export IOS_PROFILE_PATH=~/.appstoreconnect/myapp-appstore.mobileprovision
export IOS_ADHOC_PROFILE_PATH=~/.appstoreconnect/myapp-adhoc.mobileprovision
export ASC_KEY_ID=...  ASC_ISSUER_ID=...  ASC_PRIVATE_KEY_PATH=~/.appstoreconnect/AuthKey_....p8
```

A profile belongs to one bundle ID, so the two profile paths change with the app you're building.

### Making them without a Mac

You can use the [developer website](https://developer.apple.com/account/resources) for all of this. Or make an API key at App Store Connect >
Users and Access > Integrations, set the three `ASC_` variables, and use `asc`, which `macless setup` installs:

```bash
umask 077; mkdir -p ~/.appstoreconnect && cd ~/.appstoreconnect

# 1. Certificate. Skip this if you already have a distribution .p12: Apple allows only a few per account.
openssl rand -hex 24 > p12-password
asc certificates create --certificate-type DISTRIBUTION --generate-csr --key-out dist.key --csr-out dist.csr --output json > cert.json
jq -r .data.attributes.certificateContent cert.json | base64 -d | openssl x509 -inform der -out dist.pem
openssl pkcs12 -export -legacy -inkey dist.key -in dist.pem -out dist.p12 -passout file:p12-password

# 2. Bundle ID (once per app) and your iPhone (once per phone)
asc bundle-ids create --identifier com.you.myapp --name "MyApp" --platform IOS
asc devices register --name "My iPhone" --udid <UDID> --platform IOS

# 3. Profile. The IDs come from the list commands: they are Apple's resource IDs, not the bundle ID or UDID.
asc certificates list --output table; asc bundle-ids list --paginate --output table; asc devices list --output table
asc profiles create --name "MyApp ad hoc" --profile-type IOS_APP_ADHOC --bundle <id> --certificate <id> --device <id>,<id>
asc profiles download --id <profile id> --output myapp-adhoc.mobileprovision
```

* **`-legacy` matters:** rcodesign, which signs the app, can't read the newer `.p12` format and reports a wrong password.
* **App Store profile:** the same with `--profile-type IOS_APP_STORE` and no `--device`.
* **Capabilities** such as push notifications have to be enabled on the bundle ID before you make the profile
  (`asc bundle-ids capabilities`, or the website). Changing them later needs a new profile.
* **UDID:** with the phone connected over [USB](#install-on-an-iphone-over-usb), `idevice_id -l` prints it.
* **Another iPhone** needs a new ad hoc profile and a new build.

## Install from a link

Like EAS internal distribution: a page served from your PC, with one card per app and separate **Install on iPhone** and
**Download for Android** buttons for the platforms you have built. The page and the app go over
[Tailscale](https://tailscale.com), a private network between your own devices, so nothing is put on the internet.

**Once:**

1. Install Tailscale on the PC (on Windows, not inside WSL) and on the phone, signed in to the same account.
2. Turn on HTTPS certificates at <https://login.tailscale.com/admin/dns>. iOS only installs apps over HTTPS.
3. For iPhone builds, set `IOS_ADHOC_PROFILE_PATH` and the `.p12` variables ([Signing](#signing)). For Android builds, set up the
   [build server](#building-on-another-machine-and-android).

**For each build:**

```bash
macless build ~/apps/MyApp --link            # iPhone: build, sign, put it on the install page
macless build ~/apps/MyApp --android --link  # Android: the same, compiled on your build server
macless serve                                # serve the page until Ctrl+C
```

Open the address `macless serve` prints (`https://<your-pc>.<tailnet>.ts.net:8444/`) on the phone and tap the button for it.

* **iPhone:** the app appears on the Home Screen. If iOS asks for Developer Mode, turn it on in Settings > Privacy & Security.
* **Android:** the browser downloads the `.apk`; open it when it's done. The first time, Android asks you to allow installs from that browser.

Good to know:

* The page lists the latest iPhone and Android build of every app you've built with `--link`. The two share a card when the iOS bundle ID and
  the Android package name are the same. New builds replace old ones of the same platform, even while `macless serve` is running.
* The PC has to be on, with `macless serve` running, only while you install. The app works without it afterwards.
* **An installed app with the same bundle ID is replaced,** including one from the App Store or TestFlight.
* **Android won't install over a copy signed with another key,** such as one from Google Play. Uninstall that copy first (this deletes its data).
* `--link` builds receive EAS Updates if you built with an `--eas-profile` that has a channel.

## Development builds and the dev server

A development build is your app with Expo's [dev client](https://docs.expo.dev/develop/development-builds/introduction/) inside. It loads its JavaScript from your
PC, so you see changes as you save, without building again. It's the counterpart of an EAS `development` build.

### 1. Prepare the project (once)

```bash
cd ~/apps/MyApp && npx expo install expo-dev-client
```

Give the development build its own bundle ID, or it replaces the real app on your phone. One way is a variable in `app.config.js`:

```js
const dev = process.env.APP_VARIANT === "development";

export default {
  name: dev ? "MyApp (Dev)" : "MyApp",
  slug: "myapp",
  ios: { bundleIdentifier: dev ? "com.you.myapp.dev" : "com.you.myapp" },
  android: { package: dev ? "com.you.myapp.dev" : "com.you.myapp" },
  // ...
};
```

and set that variable in the `development` profile of `eas.json` (an Expo account isn't needed for this):

```json
{ "build": { "development": { "developmentClient": true, "env": { "APP_VARIANT": "development" } } } }
```

Then make an ad hoc profile for `com.you.myapp.dev`, and do the Tailscale steps in [Install from a link](#install-from-a-link).

### 2. Build and install it

```bash
export IOS_ADHOC_PROFILE_PATH=~/.appstoreconnect/myapp-dev-adhoc.mobileprovision
macless build ~/apps/MyApp --dev --link --eas-profile development             # iPhone
macless build ~/apps/MyApp --android --dev --link --eas-profile development   # Android
```

Each makes a debug build and puts it on the install page. Android needs no profile or certificate for this. Add `--remote` to the iPhone build to compile it on your [build server](#building-on-another-machine-and-android).

### 3. Start the dev server

```bash
APP_VARIANT=development macless serve ~/apps/MyApp      # the variable is only needed if your app config uses it
```

This one command runs two things until you press Ctrl+C:

| | Address | What it is |
|---|---|---|
| Install page | `https://<your-pc>.<tailnet>.ts.net:8444/` | where the phone installs the build |
| Dev server | `https://<your-pc>.<tailnet>.ts.net:8445` | `npx expo start --dev-client` for this project, reachable from the phone |

On the phone, open the install page and:

1. Tap **Install on iPhone** or **Download for Android**, and wait until the app is installed.
2. Go back to the page and tap **Open and connect to the dev server**.

The app opens and loads your JavaScript. You can also open the app yourself and enter the dev server address there, or scan
the QR code in the terminal. An iPhone and an Android phone can be connected at the same time. It works from anywhere the phone has Tailscale on, not only on the same Wi-Fi.

### 4. Work on the app

* **Save a file** and the change shows up on the phone (Fast Refresh).
* **In the terminal,** Expo's keys work as usual: `r` reloads the app, `m` opens the developer menu, `j` opens the debugger. `console.log` output appears there too.
* **On the phone,** shake it to open the developer menu.
* **Next time,** run the same `macless serve` command and open the app. There's nothing to build or install.
* **Edit the project that's in WSL.** The dev server watches those files, so changes to another copy on `C:` don't show up. In VS Code, use the WSL
  extension, or run `code ~/apps/MyApp` in WSL.
* **Environment variables:** the dev server uses your shell's variables and the project's `.env` files, not `eas.json`. Set the
  same ones you built with, such as `APP_VARIANT`.

### When to build again

| You changed | What to do |
|---|---|
| JavaScript, TypeScript, styles, images | nothing: it reloads |
| `.env` values or `babel`/`metro` config | restart `macless serve` |
| a package with native code, a config plugin, Expo or React Native version | `macless build --dev --link` (with `--android` for Android), then install again |
| app name, icon, permissions, bundle ID or other native settings in the app config | the same |

Development builds keep their own cache, about 5 GB per project, so they don't slow down your release builds. They are debug
builds: slower and larger than a release, and they can't go to App Store Connect. Check performance with a normal `--link` build.

### Without Tailscale

Build with `--dev` but without `--link`, and install [over USB](#install-on-an-iphone-over-usb) with `xtool install --usb`. `macless serve` needs Tailscale, so
start the server yourself: `npx expo start --dev-client --tunnel` is Expo's way to reach a phone from behind WSL's network. That combination hasn't been tested here.

## TestFlight and the App Store

1. **Create the app once** on the [App Store Connect](https://appstoreconnect.apple.com) website. Apple's API can't do this step.
2. **Set the variables** for App Store signing and the API key ([Signing](#signing)).
3. **Raise the build number** (`ios.buildNumber` in the app config). Apple refuses a number it has seen before. See the last one with
   `asc builds list --app com.you.myapp --output table`.
4. **Build and upload:**

   ```bash
   macless build ~/apps/MyApp --eas-profile production --upload
   ```

The upload waits up to 3 minutes for early rejections, such as a bad signature or a missing icon (`ASC_VERIFY_TIMEOUT` changes that).
Processing then takes 10–60 minutes; `ASC_WAIT=1` waits for it. After that the build is in TestFlight, where you add testers and
submit it for review on the website.

To upload without building again, keep the `.ipa` and run `~/macless/lib/upload.sh MyApp.ipa`.

## Commands and options

| Command | What it does |
|---|---|
| `macless setup [--sdk <Xcode.xip>]` | installs the tools; extracts Apple's SDK |
| `macless build <project> [options]` | builds and signs an `.ipa` on this machine |
| `macless build <project> --remote [options]` | compiles on your build server, signs here |
| `macless build <project> --android [options]` | builds an Android APK or App Bundle on your build server |
| `macless serve [project]` | serves the install page and, with a project, its dev server |
| `macless help [build\|remote\|android]` | every option |

The options of `macless build` you'll use most:

| Option | Effect |
|---|---|
| `--link` | put it on the install page (iPhone: signed with the ad hoc profile) |
| `--dev` | development build (Debug, needs `expo-dev-client`) |
| `--upload` | send it to App Store Connect after building |
| `--eas-profile <name>` | use this `eas.json` profile's `env` and update channel |
| `--tv` | the Apple TV version of a phone + TV project |
| `-o <file>` | where to write the `.ipa` |
| `--scheme <name>` | which Xcode scheme to build, if it picks the wrong one |
| `--icon <png>` | another 1024×1024 app icon (local builds only) |
| `--adhoc` | no real signature: tests the build, can't be installed |
| `--clean` | wipe this project's cache first |

## Building on another machine, and Android

`macless build <project> --remote [options]` compiles on another Linux machine you own, in a Docker container with a memory
limit, and signs on your PC, so keys and profiles never leave it. Useful when the PC is short of memory.
`macless build <project> --android` builds Android APKs and App Bundles there too; Android has no local build.

```bash
export RNIOS_REMOTE=you@your-server
macless build ~/apps/MyApp --remote --link
macless build ~/apps/MyApp --android --link         # APK, put on the install page
macless build ~/apps/MyApp --android --install      # APK, installed on a connected phone with adb
```

Variables from your shell and `.env` files are not sent to the server. Put the ones the build needs in an `eas.json` profile and
pass `--eas-profile`. One build runs on the server at a time. Setting up the server: [docs/REMOTE-BUILD.md](docs/REMOTE-BUILD.md).

## Apple TV apps

Projects that use `react-native-tvos` and `@react-native-tvos/config-tv` build into tvOS `.ipa`s with the same commands; add
`--tv` when a project targets both phone and TV. Layered app icons and top shelf images are compiled too. It needs a tvOS
provisioning profile, and the install page and dev builds are for phones only. Setup, icons, signing and limits:
[docs/TVOS.md](docs/TVOS.md).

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

## How it works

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

Every problem found so far and its fix: [docs/FIXES.md](docs/FIXES.md).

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

### Building

* **`xtool build failed`:** the failing tasks' commands and output are printed at the end. The full log is `out/xtool-build.log` in the
  project's folder under `~/.cache/rnios/projects/`.
* **Strange errors after a package or Expo update:** build once with `--clean`.
* **`another build of this project is running`:** wait for it to finish.
* **WSL stops answering, or builds are very slow:** give WSL more memory in `%UserProfile%\.wslconfig` (`memory=8GB`, `swap=8GB`),
  close other programs, or lower `RNIOS_JOBS`.
* **`Swift ... is installed but this Xcode's SDK was built with Swift ...`:** your Xcode is a different version than the tools expect. Run the
  command it prints.

### Signing and installing

* **`incorrect password given when decrypting PFX data`,** though the password is right: the `.p12` is in the newer format. Make
  it again with `openssl pkcs12 -export -legacy`.
* **"Unable to install" or "integrity could not be verified" on the phone:** the iPhone isn't in the ad hoc profile, or an extension
  has no profile. Make a new profile that includes the phone, and build again.
* **`Tailscale HTTPS is off or Tailscale isn't connected`:** start Tailscale on Windows and turn on HTTPS certificates in its DNS settings.
* **The install page doesn't open:** check that `macless serve` is running and that Tailscale is on, on the phone too.

### Development builds

* **`--dev needs expo-dev-client`:** run `npx expo install expo-dev-client` in the project.
* **The app opens but can't find the server:** `macless serve` was started without the project, so there's only an install page. Run
  `macless serve ~/apps/MyApp`.
* **Expo says port 8081 is in use:** stop the other dev server first. The phone's address always leads to port 8081, so letting Expo pick
  another port doesn't work.
* **There's no "Open and connect" button:** the last `--link` build of that app wasn't a `--dev` build.
* **There's no Android button, or iPhone and Android are on separate cards:** build with `--android --link`, and use the same ID for
  `ios.bundleIdentifier` and `android.package`.
* **Changes don't appear:** you're probably editing a copy outside WSL.
* **"Cannot find native module":** a package with native code was added after the build. Build with `--dev --link` and install again.

More symptoms and their causes: [docs/FIXES.md](docs/FIXES.md).

## Licence

MIT, see [LICENSE](LICENSE). Bundled and downloaded third-party software keeps its own licence: see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
