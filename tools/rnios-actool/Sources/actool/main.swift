// rnios-actool — a Linux stand-in for Apple's `actool`, backed by AssetKit.
//
// Accepts the subset of actool's command line that Xcode/SwiftBuild and build-ipa use:
//   actool [--compile <outdir>] [--output-partial-info-plist <plist>] [--app-icon <name>]
//          [--minimum-deployment-target <v>] [--platform iphoneos|appletvos] [--export-dependency-info <f>]
//          [--output-format ...] [--notices] [--warnings] [--errors] [--target-device ...]
//          [--compress-pngs] [--enable-on-demand-resources NO] [--development-region en]
//          [--include-all-app-icons] [--accent-color <n>] [--version]
//          <catalog.xcassets>...
// Unknown flags with a value are ignored with a warning, so new Xcode flags don't break builds.
import AssetKit
import Foundation

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("actool: error: \(msg)\n".utf8))
    exit(1)
}
func warn(_ msg: String) {
    FileHandle.standardError.write(Data("actool: warning: \(msg)\n".utf8))
}

var outDir: String?
var partialPlist: String?
var depInfo: String?
var appIconName: String?
var deploymentTarget = "16.4"
var platform = "iphoneos"
var catalogs: [String] = []
var printTagCombinations = false
var swiftSymbolsPath: String?
var objcSymbolsPath: String?
var symbolIndexPath: String?
var outputFormat = "human-readable-text"

let flagsWithValue: Set<String> = [
    "--compile", "--output-partial-info-plist", "--app-icon", "--minimum-deployment-target",
    "--platform", "--export-dependency-info", "--output-format", "--target-device",
    "--enable-on-demand-resources", "--development-region", "--accent-color",
    "--widget-background-color", "--sticker-pack-identifier-prefix", "--product-type",
    "--filter-for-device-model", "--filter-for-device-os-version", "--alternate-app-icon",
    "--standalone-icon-behavior", "--lightweight-asset-runtime-mode", "--asset-pack-output-specifications",
    "--launch-image", "--enable-icon-stack-fallback-generation", "--include-sticker-content",
    "--skip-app-store-deployment",
]

var args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    let a = args[i]
    func value() -> String {
        guard i + 1 < args.count else { fail("missing value for \(a)") }
        i += 1
        return args[i]
    }
    switch a {
    case "--version":
        print("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>com.apple.actool.version</key><dict>
        <key>bundle-version</key><string>24000</string><key>short-bundle-version</key><string>26.4</string>
        </dict></dict></plist>
        """)
        exit(0)
    case "--compile": outDir = value()
    case "--output-partial-info-plist": partialPlist = value()
    case "--export-dependency-info": depInfo = value()
    case "--app-icon":
        let name = value()
        appIconName = name.isEmpty ? nil : name
    case "--minimum-deployment-target": deploymentTarget = value()
    case "--platform":
        platform = value()
        if platform != "iphoneos" && platform != "appletvos" { warn("platform \(platform) treated as iphoneos") }
    case "--notices", "--warnings", "--errors", "--compress-pngs", "--include-all-app-icons":
        break
    case "--print-asset-tag-combinations":
        printTagCombinations = true
    case "--generate-swift-asset-symbols": swiftSymbolsPath = value()
    case "--generate-objc-asset-symbols": objcSymbolsPath = value()
    case "--generate-asset-symbol-index": symbolIndexPath = value()
    case "--output-format":
        outputFormat = value()
    default:
        if a.hasPrefix("--") {
            if flagsWithValue.contains(a) {
                _ = value()
            } else {
                // Unknown flag: if the next token isn't a flag or a catalog, it is this flag's value.
                if i + 1 < args.count, !args[i + 1].hasPrefix("--"),
                   !args[i + 1].hasSuffix(".xcassets"), !args[i + 1].hasSuffix(".icon") {
                    i += 1
                }
                warn("ignoring unknown flag \(a)")
            }
        } else {
            catalogs.append(a)
        }
    }
    i += 1
}

func emitPlist(_ dict: [String: Any]) {
    let data = try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    FileHandle.standardOutput.write(data)
}

// SwiftBuild asks this during planning. AssetKit has no on-demand-resource tags, so there are none.
if printTagCombinations {
    emitPlist(["com.apple.actool.asset-tag-combinations": [[String]]()])
    exit(0)
}

// SwiftBuild's GenerateAssetSymbols step: produce the symbol sources only (the CompileAssetCatalog
// step compiles separately). We don't generate typed accessors (Xcode's ImageResource/ColorResource
// symbols); RN/Expo code never uses them, so empty-but-valid sources are emitted.
if swiftSymbolsPath != nil || objcSymbolsPath != nil || symbolIndexPath != nil {
    if let p = swiftSymbolsPath {
        try Data("// Generated by rnios-actool: asset symbols are not generated on Linux.\nimport Foundation\n".utf8)
            .write(to: URL(fileURLWithPath: p))
    }
    if let p = objcSymbolsPath {
        try Data("// Generated by rnios-actool: asset symbols are not generated on Linux.\n#import <Foundation/Foundation.h>\n".utf8)
            .write(to: URL(fileURLWithPath: p))
    }
    if let p = symbolIndexPath {
        let d = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)
        try d.write(to: URL(fileURLWithPath: p))
    }
    exit(0)
}

guard let outDir else { fail("--compile <dir> is required") }
guard !catalogs.isEmpty else { fail("no input asset catalogs") }

let fm = FileManager.default
let outURL = URL(fileURLWithPath: outDir)
try fm.createDirectory(at: outURL, withIntermediateDirectories: true)

// AssetKit compiles one catalog; merge several into one temporary catalog.
// Icon Composer `.icon` bundles can't be compiled here — skip them loudly.
var catalogURL: URL
var tempDir: URL?
let realCatalogs = catalogs.filter { path in
    if path.hasSuffix(".icon") {
        warn("Icon Composer bundle \(path) is not supported on Linux; supply an AppIcon.appiconset instead")
        return false
    }
    return true
}
guard !realCatalogs.isEmpty else { fail("no .xcassets inputs left after filtering") }
if realCatalogs.count == 1 {
    catalogURL = URL(fileURLWithPath: realCatalogs[0])
} else {
    let t = fm.temporaryDirectory.appendingPathComponent("actool-\(UUID().uuidString).xcassets")
    try fm.createDirectory(at: t, withIntermediateDirectories: true)
    try Data(#"{"info":{"author":"xcode","version":1}}"#.utf8).write(to: t.appendingPathComponent("Contents.json"))
    for c in realCatalogs {
        for item in try fm.contentsOfDirectory(atPath: c) where item != "Contents.json" {
            let dst = t.appendingPathComponent(item)
            if fm.fileExists(atPath: dst.path) { warn("duplicate asset \(item); keeping first"); continue }
            try fm.copyItem(atPath: (c as NSString).appendingPathComponent(item), toPath: dst.path)
        }
    }
    catalogURL = t
    tempDir = t
}
defer { if let tempDir { try? fm.removeItem(at: tempDir) } }

// Apple TV: the icon is a .brandassets (layered icon and top shelf images), not an appiconset.
let tv = platform == "appletvos"
var brandAssets: String?       // path inside the catalog
if tv, let appIconName {
    let found = (fm.enumerator(atPath: catalogURL.path)?.allObjects as? [String] ?? [])
        .first { ($0 as NSString).lastPathComponent == "\(appIconName).brandassets" }
    brandAssets = found
    if found == nil { fail("Apple TV icon '\(appIconName).brandassets' not found in \(realCatalogs.joined(separator: ", "))") }
}

// Only the requested app icon set should become the primary icon; drop other appiconsets.
if let appIconName {
    let sets = (try? fm.contentsOfDirectory(atPath: catalogURL.path))?.filter { $0.hasSuffix(".appiconset") } ?? []
    let extra = sets.filter { tv || $0 != "\(appIconName).appiconset" }
    if !extra.isEmpty {
        let t = fm.temporaryDirectory.appendingPathComponent("actool-\(UUID().uuidString).xcassets")
        try fm.copyItem(at: catalogURL, to: t)
        for e in extra { try fm.removeItem(at: t.appendingPathComponent(e)) }
        if let tempDir { try? fm.removeItem(at: tempDir) }
        catalogURL = t
        tempDir = t
    }
    if !tv && !sets.contains("\(appIconName).appiconset") {
        warn("app icon set '\(appIconName)' not found in catalog")
    }
}

// The car holds only the 1024 icon (per idiom, with its size table: the vendored AssetKit, docs/FIXES.md T2), as
// Xcode writes a single-size icon. The other sizes ship as loose PNGs named in Info.plist; keep one per idiom
// (iPhone 60pt, iPad 76pt, plus the 1024), as before (T1). The iPad Pro size (83.5pt) is added as a loose PNG below.
var ipadProIcon: Data?
if let appIconName {
    let setPath = (catalogURL.path as NSString).appendingPathComponent("\(appIconName).appiconset")
    let contents = (setPath as NSString).appendingPathComponent("Contents.json")
    if let data = fm.contents(atPath: contents),
       var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
       let images = json["images"] as? [[String: Any]] {
        func has(_ idiom: String, _ size: String) -> Bool {
            images.contains { $0["idiom"] as? String == idiom && $0["size"] as? String == size && $0["filename"] != nil }
        }
        let keepSize = ["iphone": "60x60", "ipad": "76x76"].filter { has($0.key, $0.value) }
        let kept = images.filter { image in
            guard let want = keepSize[image["idiom"] as? String ?? ""] else { return true }
            return image["size"] as? String == want
        }
        if let pro = images.first(where: { $0["size"] as? String == "83.5x83.5" }), let name = pro["filename"] as? String {
            ipadProIcon = fm.contents(atPath: (setPath as NSString).appendingPathComponent(name))
        }
        if kept.count < images.count {
            let t = fm.temporaryDirectory.appendingPathComponent("actool-\(UUID().uuidString).xcassets")
            try fm.copyItem(at: catalogURL, to: t)
            json["images"] = kept
            try JSONSerialization.data(withJSONObject: json)
                .write(to: t.appendingPathComponent("\(appIconName).appiconset/Contents.json"))
            if let tempDir { try? fm.removeItem(at: tempDir) }
            catalogURL = t
            tempDir = t
        }
    }
}

let compiler = XCAssetCompiler(deploymentTarget: deploymentTarget, platform: tv ? "atv" : "ios")
let result: CompileResult
do {
    result = try await compiler.compile(catalog: catalogURL, brandAssets: brandAssets.map { catalogURL.appendingPathComponent($0) })
} catch {
    fail("compiling \(catalogURL.path): \(error)")
}

var outputs: [String] = []
let carURL = outURL.appendingPathComponent("Assets.car")
try result.carData.write(to: carURL)
outputs.append(carURL.path)

for w in result.warnings { warn(w) }
var plistDict: [String: Any] = result.brandAssetsPlist
if let bundle = result.appIconBundle {
    for (k, v) in bundle.infoPlistAdditions { plistDict[k] = v }
    for f in bundle.looseFiles {
        let u = outURL.appendingPathComponent(f.name)
        try f.data.write(to: u)
        outputs.append(u.path)
    }
}
// The loose iPad Pro icon, unless the compiler already emitted it.
if let ipadProIcon, let appIconName, var ipad = plistDict["CFBundleIcons~ipad"] as? [String: Any],
   var primary = ipad["CFBundlePrimaryIcon"] as? [String: Any],
   var files = primary["CFBundleIconFiles"] as? [String], !files.contains("\(appIconName)83.5x83.5") {
    let u = outURL.appendingPathComponent("\(appIconName)83.5x83.5@2x.png")
    try ipadProIcon.write(to: u)
    outputs.append(u.path)
    files.append("\(appIconName)83.5x83.5")
    primary["CFBundleIconFiles"] = files
    ipad["CFBundlePrimaryIcon"] = primary
    plistDict["CFBundleIcons~ipad"] = ipad
}
if let partialPlist {
    let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
    try data.write(to: URL(fileURLWithPath: partialPlist))
}
if let depInfo {
    // ld64-style dependency info: version byte 0x00 "tool", 0x10 inputs, 0x40 outputs.
    var d = Data([0x00]); d.append(Data("rnios-actool\0".utf8))
    let enumerator = realCatalogs.flatMap { c -> [String] in
        (fm.enumerator(atPath: c)?.allObjects as? [String] ?? []).map { (c as NSString).appendingPathComponent($0) }
    }
    for p in enumerator { d.append(0x10); d.append(Data("\(p)\0".utf8)) }
    for p in outputs { d.append(0x40); d.append(Data("\(p)\0".utf8)) }
    try d.write(to: URL(fileURLWithPath: depInfo))
}
if outputFormat == "xml1" || outputFormat == "binary1" {
    emitPlist(["com.apple.actool.compilation-results": ["output-files": outputs]])
} else {
    print("/* com.apple.actool.compilation-results */")
    for o in outputs { print(o) }
}
