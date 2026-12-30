# Building on a server (`macless build --remote`, `macless build --android`)

Compiling is the slow, memory-hungry part of a build. If you have another Linux machine with more memory (a home server, a
spare PC, a VPS), `macless build --remote` does the compiling there and keeps the signing on your PC:

1. **Here (WSL):** sync the pipeline and the project (with its `node_modules`, without `.env*`, `.git`, `build/`, `android/`) to
   the server.
2. **Server:** `build-ipa --unsigned` in a Docker container capped in memory and CPU. Output: `<App>-unsigned.tar`, holding the
   `.app`, its entitlements and the extension list.
3. **Here:** fetch the tar and run `build-ipa --sign-only <tar>` with the signing options (`--link`, `--upload`, `--adhoc`). The
   `.p12`, its password, the profiles and the App Store Connect key never leave your PC.

```bash
export RNIOS_REMOTE=you@your-server          # ssh target
macless build ~/apps/MyApp --remote --link --eas-profile production
```

Build options (`--scheme`, `--configuration`, `--eas-profile`, `--no-prebuild`, `--clean-prebuild`, `--dev`, `--clean`) go to
the server. `--icon`, `--dev-sign` and `--no-cache` aren't supported remotely.

## Settings

| | default | env |
|---|---|---|
| server | none: required | `RNIOS_REMOTE` (`user@host`) |
| folder on the server mounted as the container's home | `~/rnios-build/home` on the server | `RNIOS_REMOTE_HOME` |
| the container's home path | your home here (it must match: the toolchain has its path baked in) | `RNIOS_CONTAINER_HOME` |
| memory cap | 7 GB, plus up to 2 GB of swap | `RNIOS_REMOTE_MEM`, `RNIOS_REMOTE_SWAP` |
| CPUs | 8, CPU weight 256 (other containers have 1024) | `RNIOS_REMOTE_CPUS` |
| parallel compile jobs | 3 | `RNIOS_REMOTE_JOBS` |
| ssh program | Windows' `ssh.exe` when run under WSL (it has your Windows ssh key), else `ssh` | `RNIOS_SSH` |

If the build needs more memory than its cap, it swaps or is stopped; the kernel doesn't take memory from other containers,
so the server can keep running other services. A build uses about 2.6 GB for xtool plus 0.6–1.3 GB per job (measured,
`BUILD-SPEED-PLAN.md`). A large Expo app needs the 7 GB cap at 3 jobs; small apps fit in 5 GB.

One build at a time: both scripts refuse to start while an `rnios-build-*` or `rnios-android-*` container is running on the
server (`RNIOS_REMOTE_PARALLEL=1` overrides). Two capped builds together can take twice the memory.

## Setting up the server

Needs Docker, ssh access with a key, and a user in the `docker` group. Nothing else is installed on the server itself;
everything lives in `~/rnios-build/`:

- `home/`, mounted as the container's home:
  - `.iosbuild/` (the toolchain, without `dl/`), `.config/xtool/darwin.xtoolsdk/` (your iOS SDK) and `.cocoapods/`,
    copied from your WSL. Not copied: `.config/xtool/data` (xtool's Apple sign-in).
  - `rnios/repo/` (the pipeline, re-synced by every build), `rnios/apps/<name>/`, `rnios/out/`.
  - `.cache/rnios/projects/`: build caches, so second builds are incremental as in WSL.

1. Build the images on the server, with **your WSL user name and uid** (run `whoami` and `id -u` in WSL). The container's
   home must be the same path as your WSL home, because the toolchain has that path baked in:

   ```bash
   # on the server, in a copy of this repo's docker/ folder
   mkdir -p ~/rnios-build/home
   docker build -t rnios-builder -f rnios-builder.Dockerfile --build-arg USER_NAME=<wsl user> --build-arg USER_UID=<uid> .
   docker build -t rnios-android -f rnios-android.Dockerfile --build-arg USER_NAME=<wsl user> --build-arg USER_UID=<uid> .   # Android only
   ```

2. From WSL, copy the toolchain and SDK into `home/`. The server may not have rsync, so its far end runs inside the image:

   ```bash
   R=you@your-server; RH=/home/<server user>/rnios-build/home
   for d in .iosbuild .config/xtool/darwin.xtoolsdk .cocoapods; do
     rsync -a --mkpath --exclude dl/ -e ssh --rsync-path="docker run --rm -i -v $RH:$HOME rnios-builder rsync" \
       "$HOME/$d/" "$R:$HOME/$d/"
   done
   ```

   That's about 10 GB. Do it again after `macless setup` installs a new Swift, xtool or SDK.

The images contain no Apple software. The SDK only ever sits in your own server's folder, copied from your own Xcode download;
don't publish an image or volume that contains it.

## Android builds (`macless build --android`)

There is no Android pipeline on the PC. Android builds use the same server, caps and copy of the app, in the `rnios-android`
image (Ubuntu 24.04, JDK 17, ccache, `libatomic1` for Node).

```bash
macless build ~/apps/MyApp --android --eas-profile production                          # release APK
macless build ~/apps/MyApp --android --eas-profile production --link                   # ...put on the install page
macless build ~/apps/MyApp --android --eas-profile production --install                # ...installed with adb
macless build ~/apps/MyApp --android --dev --link                                      # development build (expo-dev-client)
macless build ~/apps/MyApp --android --eas-profile production --aab --version-code 42  # App Bundle for Google Play
```

Needs Android Studio's SDK on Windows (for its licence files, `apksigner` and `adb`) and a Windows Java (Android Studio's own is
found automatically).

1. **Here:** sync the pipeline and the app as for iOS, plus the PC's Android SDK licence files (`%LOCALAPPDATA%\Android\Sdk\
   licenses`, accepted in Android Studio). The server never accepts a licence itself.
2. **Server:** `lib/android-build.sh` in the container. It stages the app in `rnios/android/<name>/` (keeping `android/` and
   its compiled files), writes the eas.json profile's env, runs `expo prebuild -p android` when the Expo config, packages or
   local plugins change, writes the update channel into the manifest, then runs Gradle twice: the JavaScript bundle and
   the expo-updates fingerprint alone, then the rest. The release build is signed with the project's debug key.
3. **Here:** fetch it and, if `ANDROID_KEYSTORE` is set, re-sign it with your real key using the PC's Java and `apksigner`
   (APK) or `jarsigner` (AAB). The key and its passwords (`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
   `ANDROID_KEY_PASSWORD`) never leave the PC; the passwords go to the Windows tools as environment variables, not on a
   command line.

The Android SDK is installed into `home/android-sdk/` on the first build (Gradle downloads the platform, build tools, NDK
and CMake it needs), and Gradle's caches go in `home/.gradle/`. Node is the iOS toolchain's copy in `home/.iosbuild/node`.

Memory: AGP starts one `ninja` per native module with as many jobs as the machine has cores, whatever the container's CPU cap.
`android-build.sh` wraps the SDK's `ninja` to hold each to `RNIOS_NINJA_JOBS` (2), with 3 Gradle workers. The Gradle JVM is
capped at 3 GB of heap and Kotlin's at 1.5 GB.

Compile caches: C++ goes through ccache (cache in `home/.cache/ccache-android/`, up to 10 GB, `RNIOS_CCACHE_SIZE`) and Gradle
runs with `--build-cache`. So a build after a native change (a new package, an Expo upgrade, `--clean`) compiles only what
changed. `--no-cache` bypasses both.

Measured on a large Expo app (release APK, arm64, 16-thread server):

| build | time |
|---|---|
| first build, caches empty | about 6.5 min |
| from nothing, caches warm | about 2.5 min |
| no changes | about 70 s |

## Notes

- rsync out of the container corrupts its stream ("unexpected tag"), so results come back with `ssh cat` and a checksum check.
- A cold iOS build of a large Expo app took about 22 minutes of compiling at the 7 GB cap, against 13 on a PC with memory
  free. The server is worth it when the PC is short of memory or busy.

## Removing it

```bash
docker rmi rnios-builder rnios-android && rm -rf ~/rnios-build    # on the server
```
