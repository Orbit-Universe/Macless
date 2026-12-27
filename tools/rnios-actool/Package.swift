// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "rnios-actool",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "Vendor/AssetKit"), // AssetKit 1.0.0 plus the app icon fix (docs/FIXES.md T2)
    ],
    targets: [
        .executableTarget(
            name: "actool",
            dependencies: [.product(name: "AssetKit", package: "AssetKit")]
        ),
    ]
)
