// Vendored from github.com/xtool-org/AssetKit 1.0.0 (bc9912b), MIT. Local change: the app icon gets the
// MultiSized Image rendition Xcode's actool writes (CAR/MultiSizeImage.swift); see docs/FIXES.md T2.
// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "AssetKit",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "AssetKit",
            targets: ["AssetKit"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/tayloraswift/swift-png", from: "4.5.0"),
    ],
    targets: [
        .target(
            name: "CLZFSE",
            path: "Sources/CLZFSE",
            exclude: ["LICENSE", "UPSTREAM.md"],
            publicHeadersPath: "include"
        ),
        .target(
            name: "AssetKit",
            dependencies: [
                .product(name: "PNG", package: "swift-png"),
                "CLZFSE",
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
