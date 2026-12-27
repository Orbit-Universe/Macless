# Plan: faster first builds

Status: planned 2026-12-15, nothing done yet. Measure before and after every step.

## Where the time goes now

Measured on a large Expo app's first dev build (1,321 s native build, 1,473 s in total), from `lib/swb-timings.py`:

| Kind of work | Tasks | Summed task time |
|---|---|---|
| C, C++ and Objective-C compiles (pods: RN, Expo modules, Reanimated, LiveKit...) | 665 | 8,098 s |
| Apple SDK Swift modules compiled from `.swiftinterface` | 674 | 2,758 s |
| Swift sources | 150 | 553 s |
| Clang modules for Swift, precompiled modules, dependency scans | ~2,000 | 1,109 s |
| Script phases (ExpoModulesJSI.xcframework alone: 85 s) | 90 | 170 s |

- **Only 3–4 compile jobs run at once** on a 12-thread Ryzen 5 5600X: WSL gets 7.9 GB of the PC's 16 GB, and
  `native-build.sh` allows one job per 1.5 GB available. Windows had 1.2 GB free while this was measured.
- **Swift's own core module is compiled 8 times** (one per flag combination), up to 168 s each, and again in every project
  and for dev and release separately.
- A large Expo app's release build: 800 s native, 877 s in total. Its dev build: 1,473 s in total.

## Diagnosed 2026-12-15: a first build that took 40+ minutes (a pnpm workspace app, dev build)

After 50 minutes it had finished 2,510 tasks; a large Expo app's first dev build did 6,136 in 22 minutes. Every kind of task was 2–20× slower
(C compiles 23 s on average against 12 s, dependency scans 44 s against 2 s), with the same 4-job limit.

- **Windows was out of memory**: about 900 MB available, 35 of 40 GB committed, 3,700–8,500 pages/s of paging. WSL's VM held
  8.2 GB, and desktop apps most of the rest. When Windows runs short it pages the WSL VM's memory out, so inside WSL nothing looks
  wrong (4 GB available, swap unused) while every process stalls waiting for its memory. This is the main cause.
- **The build was pinned to 4 of 12 threads** (`taskset` in `native-build.sh`), and the PC was about 80% idle.

So memory has to be balanced across the whole PC, not just raised for WSL: giving WSL more while Windows is short makes it worse.

## Steps, biggest expected win first

0. **Fit memory to the PC before building.** Check Windows' available memory before a native build and warn when it is low (for
   example under 3 GB), naming the largest processes. Builds run best with other heavy apps closed.
   Consider a WSL memory limit that leaves Windows enough (`.wslconfig`), plus `autoMemoryReclaim` so WSL hands back cache.
   More RAM in the PC (32 GB) would remove the problem.


1. **Smarter job limit.** Raise WSL's memory only if step 0 shows Windows can spare it. Size the job
   limit by job kind instead of a flat 1.5 GB: measure peak memory per task kind first (C/C++ is far smaller than Swift
   interface compiles). Target 7–9 jobs. Expected 1.5–2× on every first build. Needs a WSL restart, so no build or `rnios-serve`
   may be running.
2. **Share compiled Apple SDK modules between projects and configurations.** Find where SwiftBuild's explicit module builds put
   them and whether a shared, persistent cache path can be set (or whether implicit modules with a shared module cache are
   faster here). Expected 5–8 min off each later first build. Uncertain; start with a one-hour trial.
3. **Compiler cache for C/C++/Objective-C** (ccache or sccache), keyed so that different staging paths still hit. Helps the next
   app on the same Expo SDK and builds after `--clean`; not the very first app. Known risk: clang modules (`-fmodules`) don't
   cache well. Trial first.
4. **Prebuilt Expo pieces.** React Native core already comes prebuilt. Check whether Expo SDK 58 offers precompiled modules, and
   why `ExpoModulesJSI.xcframework` is rebuilt from source on every first build (85 s).
5. **Trim unneeded work:** dSYM generation for phone builds, repeated script phases. About a minute.

## Results so far (2026-12-16)

- **Step 0 done.** `native-build.sh` now checks Windows' free memory through PowerShell before the native build and warns under
  3 GB (`RNIOS_MIN_WINDOWS_GB`), naming the five largest Windows apps. `RNIOS_SKIP_MEMCHECK=1` turns it off.
- **Memory per job measured** (`RNIOS_MEMLOG=<file>` records it, `lib/memlog.py`). Clean Release build of the Expo template,
  3 jobs: C/C++/ObjC compile up to 573 MB (402 jobs), clang module up to 131 MB, clang module for Swift up to 203 MB, Swift
  interface module up to 936 MB (132), Swift compile up to 1,257 MB (27). All jobs together peaked at 3.9 GB, and xtool itself
  used 2.6 GB. So inside WSL, 3 jobs fit in about 6.5 GB, and the 1.5 GB-per-job limit is about right. Step 1 has little to
  gain until Windows can give WSL more memory. Left unchanged.
- **Step 2 tried, didn't work, reverted.** `SDK_EXPLICIT_MODULES_OUTPUT_PATH` does move Apple's modules to a shared folder, and
  the build wrote there, but it still rebuilt 121 modules that were already there. SwiftBuild trusts only files recorded in its
  own project's build database. The other 279 had different names because the flags differ per project. Sharing would only
  save disk space, and two builds at once could overwrite each other's files. The remaining route is compile caching
  (`COMPILATION_CACHE_ENABLE_CACHING` with a shared `COMPILATION_CACHE_CAS_PATH`), which is keyed by content; untested with the
  Linux toolchain.
- **Step 4: already in use.** Expo SDK 58 ships precompiled xcframeworks inside its npm packages (expo-modules-core,
  expo-camera, expo-file-system, expo-font, expo-video, expo-modules-jsi), and builds use them. What's left to compile is
  React Native's own pods and third-party native packages, which ship no prebuilt versions.
- **The trial's times can't be used.** The clean build took 8,022 s (native build 6,301 s, pod install 1,407 s) with Windows at
  about 1 GB free: each C file averaged 62 s. For comparison, a larger Expo app built its native part in 800 s when memory was free.
  Benchmarks wait until Windows has several GB free.

## How to measure

Clean builds (`--clean`) of the default Expo template and of a large Expo app before any change, then after each step, on an otherwise
idle PC with no other build running. Record the timings table and the `native build: N parallel jobs` line.
