import Foundation

/// Dispatches each source file in an asset to the matching source-format
/// handler (`PNGSource`, `SVGSource`, `JPEGSource`). Owns filesystem I/O,
/// missing-file detection, and the imageset / appiconset iteration; the
/// handlers own per-format rendition construction.
enum ImageRenderer {
    static func renditions(
        for set: LoadedImageSet,
        svgRasterizer: any SVGRasterizer
    ) throws -> [Rendition] {
        var out: [Rendition] = []
        for image in set.contents.images {
            guard let filename = image.filename, !filename.isEmpty else { continue }
            let src = set.directory.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw XCAssetCompilerError.missingReferencedFile(asset: set.name, filename: filename)
            }
            guard let format = SourceFormat.detect(filename: filename) else {
                throw XCAssetCompilerError.unsupportedAssetType(filename)
            }
            let bytes = try Data(contentsOf: src)
            let appearance = image.appearances?.first { $0.darkLuminosity }
            switch format {
            case .png:
                let ctx = PNGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    scale: image.scale,
                    appearance: appearance,
                    gamut: image.displayGamut ?? .sRGB,
                    filename: filename,
                    kind: .image
                )
                out.append(contentsOf: try PNGSource.renditions(bytes: bytes, context: ctx))
            case .svg:
                let ctx = SVGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    appearance: appearance,
                    filename: filename
                )
                out.append(contentsOf: try SVGSource.renditions(
                    bytes: bytes,
                    context: ctx,
                    rasteriser: svgRasterizer
                ))
            case .jpeg:
                let ctx = JPEGSource.Context(
                    assetName: set.name,
                    idiom: image.idiom,
                    scale: image.scale,
                    appearance: appearance,
                    filename: filename
                )
                out.append(contentsOf: try JPEGSource.renditions(bytes: bytes, context: ctx))
            }
        }
        return out
    }

    /// rnios: the app icon the way Xcode 14+ actool writes a single-size icon: the 1024 picture once per
    /// idiom (iPhone, and iPad when the set has iPad sizes) at icon index 1, and a size table per idiom
    /// (`appIconSizeTables`). The smaller sizes ship only as the loose PNGs named in Info.plist. AssetKit 1.0.0
    /// put each size in the car under the "ios-marketing" idiom and wrote no size table, so App Store Connect
    /// and TestFlight couldn't find the icon (docs/FIXES.md T2).
    static func appIconRenditions(for appIcon: LoadedAppIcon, files: [IconFile]) throws -> [Rendition] {
        guard let source = files.max(by: { a, b in
            (a.pointSize * Double(a.scale), a.idiom == .marketing ? 1 : 0)
                < (b.pointSize * Double(b.scale), b.idiom == .marketing ? 1 : 0)
        }) else { return [] }
        let filename = source.sourceURL.lastPathComponent
        guard SourceFormat.detect(filename: filename) == .png else {
            throw XCAssetCompilerError.unsupportedAppIconSource(asset: appIcon.name, filename: filename)
        }
        let bytes = try Data(contentsOf: source.sourceURL)
        var idioms: [Idiom] = [.iphone]
        if files.contains(where: { $0.idiom == .ipad }) { idioms.append(.ipad) }
        var out: [Rendition] = []
        for idiom in idioms {
            let ctx = PNGSource.Context(
                assetName: appIcon.name,
                idiom: idiom,
                scale: .x1,
                appearance: nil,
                gamut: .sRGB,
                filename: filename,
                kind: .appIcon
            )
            out.append(contentsOf: try PNGSource.renditions(bytes: bytes, context: ctx))
        }
        return out
    }

    /// rnios: one MultiSized Image per idiom, listing that idiom's icon renditions (all at icon index 1).
    static func appIconSizeTables(for appIcon: LoadedAppIcon, renditions: [Rendition]) -> [Rendition] {
        var byIdiom: [Idiom: [MultiSizeBody.Size]] = [:]
        var order: [Idiom] = []
        for rendition in renditions where rendition.name == appIcon.name {
            guard case .bitmap(let body) = rendition.body, body.kind == .appIcon else { continue }
            let factor = UInt32(rendition.scale?.factor ?? 1)
            let size = MultiSizeBody.Size(width: body.width / factor, height: body.height / factor, index: 1)
            if byIdiom[rendition.idiom] == nil { order.append(rendition.idiom) }
            if !(byIdiom[rendition.idiom] ?? []).contains(where: { $0.width == size.width && $0.height == size.height }) {
                byIdiom[rendition.idiom, default: []].append(size)
            }
        }
        return order.map { idiom in
            Rendition(
                name: appIcon.name,
                idiom: idiom,
                scale: .x1,
                appearance: nil,
                gamut: nil,
                body: .multiSize(MultiSizeBody(sizes: byIdiom[idiom] ?? []))
            )
        }
    }
}
