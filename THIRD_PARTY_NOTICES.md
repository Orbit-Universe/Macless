# Third-party software

The MIT licence in `LICENSE` covers this project's own code. The software below keeps its own licence.

## Included in this repository

| Component | Where | Licence |
|---|---|---|
| AssetKit (xtool-org), with changes marked "rnios" | `tools/rnios-actool/Vendor/AssetKit` | MIT, see its `LICENSE` |
| LZFSE (Apple Inc.) | `tools/rnios-actool/Vendor/AssetKit/Sources/CLZFSE` | BSD 3-Clause, see its `LICENSE` |

## Downloaded by `setup.sh` or the build scripts (not included)

| Component | Licence |
|---|---|
| xtool | MIT |
| Swift toolchain (swift.org) | Apache 2.0 with Runtime Library Exception |
| Node.js | MIT |
| rcodesign (apple-platform-rs) | MPL 2.0 |
| asc (App Store Connect CLI) | see its repository |
| CocoaPods | MIT |
| usbmuxd, built by `tools/usbmuxd/build.sh` with a small patch | GPL 2.0 / 3.0 |
| Ubuntu packages, Docker base images, Android SDK and Gradle downloads | their own licences |

## Not included, never downloaded

The iOS SDK and anything else from Xcode. Each user extracts it from their own Xcode download, under Apple's licence for
Xcode. It must not be added to this repository or to a published Docker image.
