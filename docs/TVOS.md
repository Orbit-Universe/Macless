# Apple TV (tvOS) apps

`macless build` also builds Apple TV apps from Expo / React Native projects, with the same tools.

## Preparing a project

1. Use the TV fork of React Native, in the version that matches yours, in `package.json`:
   `"react-native": "npm:react-native-tvos@0.88.2-0"` (Expo SDK 58).
2. Add `legacy-peer-deps=true` to `.npmrc`. npm counts the fork's `-0` versions as pre-releases, which fail other
   packages' peer ranges (`ERESOLVE`).
3. `npx expo install @react-native-tvos/config-tv`, then in `app.json`:
   `"plugins": [["@react-native-tvos/config-tv", { "isTV": true }]]`.
   Leave `isTV` out for a project that builds for phone and TV, and pass `--tv` for the TV build.
4. If the project has a checked-in `ios/`, it has to be a TV one. A generated `ios/` is made for TV automatically.

Some libraries don't support tvOS. CocoaPods lists the ones it leaves out during the build ("was not linked: supports iOS but
target is tvOS"); code that uses them fails when the app runs, not when it builds. With Expo SDK 58 that includes
`expo-router`, `expo-web-browser` and `@expo/dom-webview`. The config plugin's README also lists `expo-dev-client` as unsupported.

## Building

```bash
macless build ~/apps/MyTVApp --remote --link      # signed with a tvOS ad hoc profile
macless build ~/apps/MyApp --remote --tv --link   # the TV version of a phone + TV project
```

* **Which platform:** decided by `SDKROOT` in the Xcode project after `expo prebuild` (`lib/target-platform.rb`), not by the flag.
  `--tv` on a project that isn't set up for TV stops with an explanation.
* **Signing:** the same distribution certificate, but its own profiles: `TVOS_APP_ADHOC` or `TVOS_APP_STORE`. An iOS profile
  is refused. Extensions need tvOS profiles too.
* **`--link`** only signs. tvOS has no browser, so there's no install page.
* **Cache:** `--tv` builds keep their own, so phone and TV builds of one project don't overwrite each other.

## App icon and top shelf

An Apple TV icon is 2 to 5 layers that move apart when it's focused, plus "top shelf" pictures shown above the app row. Give
them to the config plugin (sizes must be exact, PNG only; the back layer can't be transparent; a "middle" layer is optional):

```json
["@react-native-tvos/config-tv", { "appleTVImages": {
  "iconSmallLayers":   { "front": "400x240.png",  "back": "400x240.png" },
  "iconSmall2xLayers": { "front": "800x480.png",  "back": "800x480.png" },
  "iconLayers":        { "front": "1280x768.png", "back": "1280x768.png" },
  "topShelf": "1920x720.png",     "topShelf2x": "3840x1440.png",
  "topShelfWide": "2320x720.png", "topShelfWide2x": "4640x1440.png"
} }]
```

* Without `appleTVImages`, the build makes a set from the app icon (`lib/gen-tvicon.sh`): the icon in front, its edge
  colours continued behind it. `--icon <png>` does the same with another picture
  (builds on the PC only).
* A native project's own `.brandassets` is used when the Xcode project names it as the app icon.
* Problems Apple would reject (missing 2x or App Store size, see-through back layer) are printed as warnings; a wrong size or a
  missing file stops the build.
* The output matches Xcode 27.2's for a two-layer icon, but Apple hasn't accepted one yet, and three or more layers are worked
  out from that, not compared. If App Store Connect or the Apple TV rejects an icon, start with `docs/FIXES.md`.

## Not possible yet

* **Storyboards,** as on iOS. The launch screen uses `UILaunchScreen`.
* **Installing.** No Apple TV has been tried. Current models have no USB port, so the app has to go over the network after
  pairing (Xcode or Apple Configurator on a Mac do this).

## How it works

One value, `iphoneos` or `appletvos`, goes through the pipeline:

| Step | For Apple TV |
|---|---|
| SDK | `AppleTVOS.sdk`, from the same Xcode download |
| Native build | `xtool dev build --triple arm64-apple-tvos` |
| `xcrun` / `xcodebuild` stand-ins | know `appletvos` |
| Swift package frameworks (`ExpoModulesJSI`) | built for `arm64-apple-tvos`, linked with `libclang_rt.tvos.a` |
| Asset catalog | marked `atv`, as Xcode does; layered icon and top shelf images compiled by `rnios-actool` |
| Info.plist | `AppleTVOS`, device family 3, `DTSDKName` from the tvOS SDK |
| Bundle check | every binary must be built for tvOS |
| Signing | the profile must be a tvOS one |
