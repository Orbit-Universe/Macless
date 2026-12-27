import Foundation

// rnios: Apple TV app icons and top shelf images (`.brandassets`), as Xcode's actool compiles them. Layout read from
// a catalog compiled by Xcode 27.2 (docs/FIXES.md, "Apple TV app icons"):
//   * the icon goes by the name of the 400x240 stack. The 1280x768 App Store stack shares that name, under the
//     "marketing" idiom;
//   * per stack: a layer list (CSI layout 1002), the layers merged into one image per scale (part 208) and a blurred
//     glow, 40 pt larger on each side (part 209);
//   * each layer's image is an ordinary image called "<stack>/<layer>/Content"; a layer without images is left out;
//   * the top shelf images are ordinary image sets.

struct BrandAssetsContents: Codable, Sendable {
    struct Asset: Codable, Sendable {
        var filename: String?
        var role: String?
        var size: String?
    }
    var assets: [Asset]?
}

struct ImageStackContents: Codable, Sendable {
    struct Layer: Codable, Sendable { var filename: String }
    var layers: [Layer]?
}

struct ImageStackLayerContents: Codable, Sendable {
    struct Properties: Codable, Sendable {
        struct Reference: Codable, Sendable { var name: String? }
        var content: Reference?
    }
    var properties: Properties?
}

enum BrandAssets {
    struct Output {
        var renditions: [Rendition] = []
        var infoPlistAdditions: [String: any Sendable] = [:]
        var warnings: [String] = []
    }

    static func compile(_ directory: URL, svgRasterizer: any SVGRasterizer) throws -> Output {
        let setName = directory.deletingPathExtension().lastPathComponent
        let contents = try CatalogLoader.decodeContents(BrandAssetsContents.self, at: directory)
        var out = Output()
        var stacks: [String: URL] = [:]
        var shelf: [String: any Sendable] = [:]
        for asset in contents.assets ?? [] {
            guard let filename = asset.filename, let role = asset.role else { continue }
            let url = directory.appendingPathComponent(filename)
            switch role {
            case "primary-app-icon":
                stacks[asset.size ?? ""] = url
            case "top-shelf-image", "top-shelf-image-wide":
                let name = url.deletingPathExtension().lastPathComponent
                let set = LoadedImageSet(
                    name: name, directory: url,
                    contents: try CatalogLoader.decodeContents(ImageSetContents.self, at: url)
                )
                let images = try ImageRenderer.renditions(for: set, svgRasterizer: svgRasterizer).map { image in
                    var image = image
                    image.scale = image.scale ?? .x1
                    return image
                }
                guard !images.isEmpty else { continue }
                out.renditions += images
                shelf[role == "top-shelf-image" ? "TVTopShelfPrimaryImage" : "TVTopShelfPrimaryImageWide"] = name
            default:
                out.warnings.append("\(setName): \(role) isn't supported, left out")
            }
        }

        guard let small = stacks["400x240"] else { throw invalid(setName, "it has no 400x240 app icon") }
        let iconName = small.deletingPathExtension().lastPathComponent
        try addStack(small, iconName: iconName, width: 400, height: 240, scales: [.x1, .x2], appStore: false, to: &out)
        if let large = stacks["1280x768"] {
            try addStack(large, iconName: iconName, width: 1280, height: 768, scales: [.x1], appStore: true, to: &out)
        } else {
            out.warnings.append("\(setName): no 1280x768 App Store icon; App Store Connect requires one")
        }
        if shelf["TVTopShelfPrimaryImageWide"] == nil {
            out.warnings.append("\(setName): no wide top shelf image; App Store Connect requires one")
        }

        out.infoPlistAdditions["CFBundleIcons"] = ["CFBundlePrimaryIcon": iconName]
        if !shelf.isEmpty { out.infoPlistAdditions["TVTopShelfImage"] = shelf }
        return out
    }

    private static func invalid(_ asset: String, _ reason: String) -> XCAssetCompilerError {
        .invalidBrandAssets(asset: asset, reason: reason)
    }

    private struct Layer {
        var name: String
        var images: [Scale: BitmapBody]
    }

    private static func addStack(
        _ url: URL, iconName: String, width: UInt32, height: UInt32, scales: [Scale], appStore: Bool, to out: inout Output
    ) throws {
        let stackName = url.deletingPathExtension().lastPathComponent
        let list = try CatalogLoader.decodeContents(ImageStackContents.self, at: url).layers ?? []
        var layers: [Layer] = []                               // back to front; the source lists them front first
        for item in list.reversed() {
            let dir = url.appendingPathComponent(item.filename)
            let layer = "\(stackName)/\(dir.deletingPathExtension().lastPathComponent)"
            if try CatalogLoader.decodeContents(ImageStackLayerContents.self, at: dir).properties?.content != nil {
                throw invalid(layer, "layers that use another image set aren't supported; put the image in the layer")
            }
            let images = try layerImages(
                dir.appendingPathComponent("Content.imageset"), layer: layer, width: width, height: height, scales: scales
            )
            if !images.isEmpty { layers.append(Layer(name: "\(layer)/Content", images: images)) }
        }
        guard (2...5).contains(layers.count) else {
            throw invalid(stackName, "an Apple TV icon needs 2 to 5 layers with images, this has \(layers.count)")
        }
        let used = scales.filter { scale in layers.contains { $0.images[scale] != nil } }
        for layer in layers where layer.images.count != used.count {
            throw invalid(layer.name, "every layer needs the same scales (\(used.map(\.rawValue).joined(separator: ", ")))")
        }
        for scale in scales where !used.contains(scale) {
            out.warnings.append("\(stackName): no \(scale.rawValue) images; App Store Connect requires them")
        }
        for scale in used where stride(from: 3, to: layers[0].images[scale]!.pixelsBGRA.count, by: 4)
            .contains(where: { layers[0].images[scale]!.pixelsBGRA[$0] != 255 }) {
            out.warnings.append("\(stackName): the back layer (\(scale.rawValue)) isn't opaque; App Store Connect rejects that")
        }

        let idiom: Idiom = appStore ? .marketing : .tv
        func add(_ name: String, _ idiom: Idiom, _ scale: Scale, _ body: Rendition.Body) {
            out.renditions.append(Rendition(name: name, idiom: idiom, scale: scale, appearance: nil, gamut: .sRGB, body: body))
        }
        add(iconName, appStore ? .marketing : .universal, .x1, .layerStack(LayerStackBody(
            width: width, height: height, layerNames: layers.map(\.name)
        )))
        for scale in used {
            let images = layers.map { $0.images[scale]! }
            for (layer, image) in zip(layers, images) { add(layer.name, idiom, scale, .bitmap(image)) }
            var flat = images[0]
            for image in images.dropFirst() { flat.pixelsBGRA = over(image.pixelsBGRA, flat.pixelsBGRA) }
            flat.kind = .flattenedStack
            flat.renditionName = "ZZZZFlattenedImage-\(scale.factor).1.0-gamut0"
            add(iconName, idiom, scale, .bitmap(flat))
            add(iconName, idiom, scale, .bitmap(glow(of: flat, scale: scale.factor)))
        }
    }

    private static func layerImages(
        _ set: URL, layer: String, width: UInt32, height: UInt32, scales: [Scale]
    ) throws -> [Scale: BitmapBody] {
        var out: [Scale: BitmapBody] = [:]
        for image in try CatalogLoader.decodeContents(ImageSetContents.self, at: set).images {
            guard let filename = image.filename, !filename.isEmpty else { continue }
            let scale = image.scale ?? .x1
            guard scales.contains(scale) else { continue }
            guard SourceFormat.detect(filename: filename) == .png else {
                throw invalid(layer, "\(filename) isn't a PNG")
            }
            let source = set.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw XCAssetCompilerError.missingReferencedFile(asset: layer, filename: filename)
            }
            let (w, h, pixels) = try PNGSource.decodeBGRA(try Data(contentsOf: source))
            let factor = UInt32(scale.factor)
            guard w == width * factor, h == height * factor else {
                throw invalid(layer, "\(filename) is \(w)x\(h), it must be \(width * factor)x\(height * factor)")
            }
            out[scale] = BitmapBody(
                width: w, height: h, pixelsBGRA: pixels,
                colorSpaceID: (image.displayGamut ?? .sRGB).colorSpaceID, kind: .image, renditionName: filename
            )
        }
        return out
    }

    /// Premultiplied "source over".
    private static func over(_ top: [UInt8], _ bottom: [UInt8]) -> [UInt8] {
        var out = bottom
        for i in stride(from: 0, to: top.count, by: 4) {
            let rest = 255 - Int(top[i + 3])
            for c in i..<i + 4 { out[c] = UInt8(min(255, Int(top[c]) + (Int(bottom[c]) * rest + 127) / 255)) }
        }
        return out
    }

    /// The coloured glow behind a focused icon: the flat icon on a canvas 40 pt larger on each side, blurred.
    /// Xcode stores a reduced image CoreUI blurs itself; this is the finished image in the ordinary encoding.
    private static func glow(of image: BitmapBody, scale: Int) -> BitmapBody {
        let margin = 40 * scale, w = Int(image.width), h = Int(image.height)
        let cw = w + 2 * margin, ch = h + 2 * margin
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<h {
            let from = y * w * 4, to = ((y + margin) * cw + margin) * 4
            px.replaceSubrange(to..<to + w * 4, with: image.pixelsBGRA[from..<from + w * 4])
        }
        // Three box blurs come close to a Gaussian, and together reach just short of the canvas edge.
        for _ in 0..<3 {
            px = boxBlur(px, count: cw, step: 4, lines: ch, lineStep: cw * 4, radius: 13 * scale)
            px = boxBlur(px, count: ch, step: cw * 4, lines: cw, lineStep: 4, radius: 13 * scale)
        }
        return BitmapBody(
            width: UInt32(cw), height: UInt32(ch), pixelsBGRA: px, colorSpaceID: image.colorSpaceID,
            kind: .stackGlow, renditionName: "ZZZZRadiosityImage-\(scale).0.0"
        )
    }

    private static func boxBlur(
        _ src: [UInt8], count: Int, step: Int, lines: Int, lineStep: Int, radius: Int
    ) -> [UInt8] {
        var dst = src
        let span = 2 * radius + 1
        for line in 0..<lines {
            for c in 0..<4 {
                let base = line * lineStep + c
                var sum = 0
                for i in 0..<min(radius, count) { sum += Int(src[base + i * step]) }
                for i in 0..<count {
                    if i + radius < count { sum += Int(src[base + (i + radius) * step]) }
                    if i - radius - 1 >= 0 { sum -= Int(src[base + (i - radius - 1) * step]) }
                    dst[base + i * step] = UInt8(sum / span)
                }
            }
        }
        return dst
    }
}
