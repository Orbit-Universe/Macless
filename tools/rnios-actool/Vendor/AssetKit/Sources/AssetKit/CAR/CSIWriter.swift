import Foundation

/// Builds the per-rendition CSI ("CTSI") record CoreUI binary-searches at
/// runtime: 184-byte header + TVL metadata block + body bytes.
///
/// Three orchestrators, one per rendition body kind. Each composes a header
/// (`CSIHeader`), a list of TVL entries (`TVLEntry` + `CSITVL`), and a body
/// (`MLECBody` for bitmaps, `DWAREnvelope` for preserved-source, an inline
/// COLR block for color).
enum CSIWriter {
    static func bitmap(name: String, body: BitmapBody, scaleFactor: UInt32) -> Data {
        // rnios: the images generated for an Apple TV icon state no size in 1001, have no 1003, and use layout 0.
        let generated = body.kind == .flattenedStack || body.kind == .stackGlow
        let tvl = CSITVL.encode(generated ? [
            .bitmapDescriptor(width: 0, height: 0),
            .sliceScale,
            .bitmapFlag,
            .bytesPerRow(width: body.width),
        ] : [
            .bitmapDescriptor(width: body.width, height: body.height),
            .destRect(width: body.width, height: body.height),
            .sliceScale,
            .bitmapFlag,
            .bytesPerRow(width: body.width),
        ])
        let payload = MLECBody.encode(width: body.width, height: body.height, pixelsBGRA: body.pixelsBGRA)

        // Bit 4 (0x10): generic-image category; set for `.image`, cleared
        // for `.appIcon`. Matches what UIImage(named:) walks for imageset
        // resolution.
        //
        // Bits 2 and 8 (0x104): set when this bitmap was rasterised from a
        // vector source (SVG / PDF). Matches actool's reference output for
        // SVG-rasterised bitmaps (flags=0x114 vs flags=0x10 for native PNG).
        // Bit 2 (0x04) is also set on the standalone vector source rendition
        // emitted from `preservedSource(.svg)`; the pair (0x04, 0x100)
        // together appears to mark "rendition is a raster derived from a
        // vector source", letting CoreUI's runtime branch into the
        // re-rasterise-from-vector path at non-intrinsic sizes.
        var renditionFlags: UInt32 = (body.kind == .image) ? 0x10 : 0x00
        if body.derivedFromVector {
            renditionFlags |= 0x104
        }

        let header = CSIHeader.encode(
            renditionFlags: renditionFlags,
            width: body.width,
            height: body.height,
            scaleFactor: scaleFactor,
            pixelFormat: CSIHeader.pixelFormatARGB,
            colorSpace: UInt32(body.colorSpaceID),
            layout: generated ? .generatedImage : .bitmapIcon,
            name: body.renditionName,
            tvlLength: UInt32(tvl.count),
            bitmapCount: 1,
            renditionLength: UInt32(payload.count)
        )
        return header + tvl + payload
    }

    /// Preserved-source rendition for `.svg` and `.jpg`. The CSI header is
    /// the same shape as for bitmaps (184 bytes) but several fields encode
    /// "not a decoded bitmap": dimensions, scaleFactor (for SVG), and
    /// colorSpace are all zero. The body is a DWAR envelope wrapping the
    /// original source bytes, with LZFSE compression for SVG and raw
    /// passthrough for JPG. Layout, pixelFormat, renditionFlags, and TVL
    /// shape all differ by source format.
    static func preservedSource(body: PreservedSourceBody, scaleFactor: UInt32) -> Data {
        let layout: CSIHeader.Layout
        let pixelFormat: UInt32
        let renditionFlags: UInt32
        let tvl: Data
        let envelope: Data
        switch body.format {
        case .svg:
            layout = .vector
            pixelFormat = CSIHeader.pixelFormatSVG
            // Bit 2 set; this distinguishes the vector category from the
            // generic-image bitmap category (bit 4) in the reference output.
            renditionFlags = 0x04
            // Trimmed TVL for vector renditions: only slice/scale and the
            // bitmap-count flag. Width, height, and bytes-per-row are not
            // meaningful for a scale-free vector source.
            tvl = CSITVL.encode([.sliceScale, .bitmapFlag])
            envelope = DWAREnvelope.encode(flags: 1, payload: LZFSE.encode([UInt8](body.sourceData)))
        case .jpeg(let width, let height):
            layout = .bitmapIcon
            pixelFormat = CSIHeader.pixelFormatJPEG
            // Same bit as generic-image bitmap; JPEG lives in the bitmap
            // category from CoreUI's classification standpoint.
            renditionFlags = 0x10
            // JPG TVL is the bitmap shape with bytes-per-row omitted: stride
            // is a strided-bitmap concept that has no analogue in a JPEG
            // bitstream (CoreUI consumes the JPG by decoding the SOS markers
            // itself).
            tvl = CSITVL.encode([
                .bitmapDescriptor(width: width, height: height),
                .destRect(width: width, height: height),
                .sliceScale,
                .bitmapFlag,
            ])
            envelope = DWAREnvelope.encode(flags: 0, payload: [UInt8](body.sourceData))
        }
        let header = CSIHeader.encode(
            renditionFlags: renditionFlags,
            // Width / height live in TVL 1001 for JPG; the CSI header carries
            // zeros for both preserved-source variants in the reference.
            width: 0,
            height: 0,
            scaleFactor: scaleFactor,
            pixelFormat: pixelFormat,
            colorSpace: 0,
            layout: layout,
            name: body.renditionName,
            tvlLength: UInt32(tvl.count),
            bitmapCount: 1,
            renditionLength: UInt32(envelope.count)
        )
        return header + tvl + envelope
    }

    /// rnios: MultiSized Image rendition, byte for byte as Xcode's actool writes it.
    static func multiSize(name: String, body: MultiSizeBody) -> Data {
        let tvl = CSITVL.encode([.sliceScaleZero, .bitmapFlag])
        var b = ByteWriter()
        b.write([0x53, 0x49, 0x53, 0x4D])          // "SISM" on disk
        b.writeLE(UInt32(1))                       // version
        b.writeLE(UInt32(body.sizes.count))
        for size in body.sizes {
            b.writeLE(size.width)
            b.writeLE(size.height)
            b.writeLE(size.index)
        }
        let payload = b.data
        let header = CSIHeader.encode(
            renditionFlags: 0,
            width: 0,
            height: 0,
            scaleFactor: 0,
            pixelFormat: 0,
            colorSpace: 0,
            layout: .multiSizeImage,
            name: name,
            tvlLength: UInt32(tvl.count),
            bitmapCount: 1,
            renditionLength: UInt32(payload.count)
        )
        return header + tvl + payload
    }

    /// rnios: an Apple TV icon's layer list, as Xcode's actool writes it. The per-layer sizes of 1020 to 1022 come
    /// from two-layer stacks (the only sample), so other counts are extrapolated.
    static func layerStack(body: LayerStackBody) -> Data {
        let count = body.layerNames.count
        var layers = ByteWriter(), t1020 = ByteWriter(), t1021 = ByteWriter(), t1022 = ByteWriter()
        layers.writeLE(UInt32(count)); layers.writeZeros(4)
        t1020.writeLE(UInt32(count)); t1020.writeZeros(4)
        t1021.writeLE(UInt32(count)); t1021.writeZeros(4 + 20 * count)
        t1022.writeLE(UInt32(count)); t1022.writeZeros(4 + 12 * count)
        for name in body.layerNames {
            layers.writeZeros(12)                                  // x, y and one more
            layers.writeLE(body.width)
            layers.writeLE(body.height)
            layers.writeZeros(4)                                   // blend mode: normal
            layers.writeLE(Float(1).bitPattern)                    // opacity
            layers.writeLE(UInt32(16))                             // length of the key below
            let key: [(AttributeID, UInt16)] = [
                (.element, RenditionKey.Element.bitmap.rawValue),
                (.part, RenditionKey.Part.image.rawValue),
                (.identifier, UInt16(FacetKeys.nameHash(name) & 0xFFFF)),
            ]
            for (attribute, value) in key {
                layers.writeLE(UInt16(attribute.rawValue))
                layers.writeLE(value)
            }
            layers.writeZeros(4)                                   // end of key
            t1020.writeZeros(8)
            t1020.write(byte: 1)
            t1020.writeZeros(4)
        }
        var type = ByteWriter()
        type.writeLE(UInt32(20))
        type.writeZeros(4)
        type.writePadded("public.layeredimage", length: 20)
        let tvl = CSITVL.encode([
            .raw(type: 1012, value: layers.data),
            .raw(type: 1020, value: t1020.data),
            .raw(type: 1021, value: t1021.data),
            .raw(type: 1022, value: t1022.data),
            .sliceScale,
            .raw(type: 1005, value: type.data),
            .bitmapFlag,
        ])
        let payload = DWAREnvelope.encode(flags: 0, payload: [])
        let header = CSIHeader.encode(
            renditionFlags: 0,
            width: body.width,
            height: body.height,
            scaleFactor: 100,
            pixelFormat: CSIHeader.pixelFormatData,
            colorSpace: 0,
            layout: .layerStack,
            name: "Contents.json",
            tvlLength: UInt32(tvl.count),
            bitmapCount: 1,
            renditionLength: UInt32(payload.count)
        )
        return header + tvl + payload
    }

    static func color(name: String, body: ColorBody) -> Data {
        let payload = colorBody(body: body)
        let header = CSIHeader.encode(
            renditionFlags: 0,
            width: 0,
            height: 0,
            scaleFactor: 100,
            pixelFormat: 0,
            colorSpace: UInt32(body.colorSpaceID),
            layout: .namedColor,
            name: name,
            tvlLength: 0,
            bitmapCount: 0,
            renditionLength: UInt32(payload.count)
        )
        return header + payload
    }

    private static func colorBody(body: ColorBody) -> Data {
        var w = ByteWriter()
        w.writeFourCC("COLR")
        w.writeLE(UInt32(0))                    // version
        w.writeLE(UInt32(body.colorSpaceID))    // colorSpaceID with flag bits
        w.writeLE(UInt32(4))                    // numberOfComponents
        for component in [body.red, body.green, body.blue, body.alpha] {
            w.writeLE(component.bitPattern)
        }
        return w.data
    }
}
