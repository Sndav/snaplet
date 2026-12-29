import AppKit
import ImageIO
import UniformTypeIdentifiers
import zlib

enum PictureError: LocalizedError {
    case tooLarge
    case unreadable
    case invalidCrop
    case allocation
    case encoding
    case clipboard

    var errorDescription: String? {
        switch self {
        case .tooLarge: return L10n.Errors.imageTooLarge
        case .unreadable: return L10n.Errors.imageUnreadable
        case .invalidCrop: return L10n.Errors.invalidCrop
        case .allocation: return L10n.Errors.allocationFailed
        case .encoding: return L10n.Errors.encodingFailed
        case .clipboard: return L10n.Errors.clipboardFailed
        }
    }
}

private struct RawSendablePtr: @unchecked Sendable {
    let ptr: UnsafePointer<UInt8>
}

private struct MutableSendablePtr: @unchecked Sendable {
    let ptr: UnsafeMutablePointer<UInt8>
}

private final class ParallelPNGStrip: @unchecked Sendable {
    var compressed: UnsafeMutablePointer<UInt8>?
    var compressedCount: Int = 0
    var rawCount: Int = 0
    var adler: uLong = 1
    var crc: uLong = 0
    var failed: Bool = false

    deinit {
        compressed?.deallocate()
    }
}

extension CGImage {
    var pixelBounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    static let maximumSide = 16_384
    static let maximumPixels = 40_000_000

    static func validate(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw PictureError.unreadable }
        guard width <= maximumSide, height <= maximumSide, width * height <= maximumPixels else {
            throw PictureError.tooLarge
        }
    }

    static func decode(_ source: CGImageSource?) throws -> CGImage {
        guard let source, CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            throw PictureError.unreadable
        }
        try validate(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let decoded: CGImage?
        if orientation == 1 {
            let fullSize = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            decoded = CGImageSourceCreateImageAtIndex(source, 0, fullSize)
        } else {
            decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let image = decoded, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw PictureError.unreadable
        }
        try validate(width: image.width, height: image.height)
        return image
    }

    /// Parallel multi-core lossless PNG encoder (pigz-style independent Z_SYNC_FLUSH
    /// deflate strips + O(1) adler32_combine / crc32_combine).
    ///
    /// The file holds pixels and the standard sRGB tag, nothing else. Other formats, such as images
    /// from the clipboard, are converted first: ImageIO would add EXIF and the source's color profile,
    /// and the profile of a screenshot names the monitor it was taken on.
    func png() throws -> Data {
        if let fast = fastParallelOpaquePNG() { return fast }
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo)
        let context: CGContext
        if isOpaque {
            context = try Renderer.bitmap(width: width, height: height)
        } else {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let transparent = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw PictureError.allocation
            }
            context = transparent
        }
        context.draw(self, in: pixelBounds)
        guard let converted = context.makeImage() else { throw PictureError.allocation }
        if isOpaque, let fast = converted.fastParallelOpaquePNG() { return fast }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw PictureError.encoding
        }
        CGImageDestinationAddImage(target, converted, nil)
        guard CGImageDestinationFinalize(target) else { throw PictureError.encoding }
        return try Self.pixelsOnly(data as Data)
    }

    /// Drops every PNG chunk that is not needed to draw the image.
    private static func pixelsOnly(_ png: Data) throws -> Data {
        var output = Data(png.prefix(8))
        var rest = png.dropFirst(8)
        while rest.count >= 12 {
            let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard rest.count >= 12 + length else { break }
            let type = String(decoding: rest.dropFirst(4).prefix(4), as: UTF8.self)
            if ["IHDR", "PLTE", "tRNS", "IDAT", "IEND"].contains(type) { output.append(rest.prefix(12 + length)) }
            if type == "IHDR" { appendChunk(type: (0x73, 0x52, 0x47, 0x42), body: [0], to: &output) }
            if type == "IEND" { return output }
            rest = rest.dropFirst(12 + length)
        }
        throw PictureError.encoding
    }

    private func fastParallelOpaquePNG() -> Data? {
        guard bitsPerComponent == 8, bitsPerPixel == 32,
              alphaInfo == .noneSkipFirst,
              byteOrderInfo == .order32Little,
              colorSpace?.name == CGColorSpace.sRGB,
              width > 0, height > 0,
              let providerData = dataProvider?.data else {
            return nil
        }
        let w = width
        let h = height
        let srcStride = bytesPerRow
        guard CFDataGetLength(providerData) >= srcStride * h,
              let srcBase = CFDataGetBytePtr(providerData) else {
            return nil
        }

        let rowBytes = 1 + w * 3
        let cores = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let stripCount = (w * h >= 65_536) ? min(cores, h) : 1
        let rowsPerStrip = (h + stripCount - 1) / stripCount
        let strips = (0..<stripCount).map { _ in ParallelPNGStrip() }
        let srcRef = RawSendablePtr(ptr: srcBase)

        let processStrip: @Sendable (Int) -> Void = { index in
            let startRow = index * rowsPerStrip
            let endRow = min(h, startRow + rowsPerStrip)
            let strip = strips[index]
            guard startRow < endRow else { return }

            let stripRows = endRow - startRow
            let rawCount = stripRows * rowBytes
            strip.rawCount = rawCount

            let rawBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: rawCount)
            defer { rawBuf.deallocate() }

            // Pack native BGRx (4B) -> PNG filter-0 RGB (3B)
            for localY in 0..<stripRows {
                let sRow = srcRef.ptr.advanced(by: (startRow + localY) * srcStride)
                let dRow = rawBuf.advanced(by: localY * rowBytes)
                dRow[0] = 0
                var dst = dRow.advanced(by: 1)
                var src = sRow
                for _ in 0..<w {
                    dst[0] = src[2]
                    dst[1] = src[1]
                    dst[2] = src[0]
                    src = src.advanced(by: 4)
                    dst = dst.advanced(by: 3)
                }
            }

            strip.adler = adler32(1, rawBuf, uInt(rawCount))

            // Raw deflate (windowBits = -15) at Z_BEST_SPEED (level 1)
            var stream = z_stream()
            let initStatus = deflateInit2_(
                &stream,
                Z_BEST_SPEED,
                Z_DEFLATED,
                -15,
                8,
                Z_DEFAULT_STRATEGY,
                ZLIB_VERSION,
                Int32(MemoryLayout<z_stream>.size)
            )
            guard initStatus == Z_OK else {
                strip.failed = true
                return
            }
            defer { deflateEnd(&stream) }

            let bound = Int(deflateBound(&stream, uLong(rawCount))) + 64
            let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: bound)
            stream.next_in = rawBuf
            stream.avail_in = uInt(rawCount)
            stream.next_out = outBuf
            stream.avail_out = uInt(bound)

            let flushMode = (index == stripCount - 1) ? Z_FINISH : Z_SYNC_FLUSH
            let status = deflate(&stream, flushMode)
            let expected = (flushMode == Z_FINISH) ? Z_STREAM_END : Z_OK
            guard status == expected else {
                outBuf.deallocate()
                strip.failed = true
                return
            }

            let outCount = Int(stream.total_out)
            strip.compressed = outBuf
            strip.compressedCount = outCount
            strip.crc = crc32(0, outBuf, uInt(outCount))
        }

        if stripCount > 1 {
            DispatchQueue.concurrentPerform(iterations: stripCount, execute: processStrip)
        } else {
            processStrip(0)
        }

        var totalDeflated = 0
        var combinedAdler = adler32(0, nil, 0)
        let idatType: [UInt8] = [0x49, 0x44, 0x41, 0x54]
        let zlibHeader: [UInt8] = [0x78, 0x01]
        var idatCRC = crc32(0, idatType, 4)
        idatCRC = crc32(idatCRC, zlibHeader, 2)

        for strip in strips {
            if strip.failed { return nil }
            guard strip.rawCount > 0 else { continue }
            totalDeflated += strip.compressedCount
            combinedAdler = adler32_combine(combinedAdler, strip.adler, strip.rawCount)
            idatCRC = crc32_combine(idatCRC, strip.crc, strip.compressedCount)
        }

        var adlerBE = UInt32(truncatingIfNeeded: combinedAdler).bigEndian
        let adlerBytes = withUnsafeBytes(of: &adlerBE) { Array($0) }
        idatCRC = crc32(idatCRC, adlerBytes, 4)

        let zlibCount = 2 + totalDeflated + 4
        var output = Data()
        output.reserveCapacity(8 + 25 + 13 + (12 + zlibCount) + 12)

        // PNG Signature
        output.append(contentsOf: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // IHDR
        var ihdr = [UInt8](repeating: 0, count: 13)
        Self.writeBE32(UInt32(w), to: &ihdr, at: 0)
        Self.writeBE32(UInt32(h), to: &ihdr, at: 4)
        ihdr[8] = 8
        ihdr[9] = 2
        Self.appendChunk(type: (0x49, 0x48, 0x44, 0x52), body: ihdr, to: &output)

        // sRGB chunk
        Self.appendChunk(type: (0x73, 0x52, 0x47, 0x42), body: [0], to: &output)

        // IDAT
        Self.appendBE32(UInt32(zlibCount), to: &output)
        output.append(contentsOf: idatType)
        output.append(contentsOf: zlibHeader)
        for strip in strips where strip.compressedCount > 0 {
            if let ptr = strip.compressed {
                output.append(ptr, count: strip.compressedCount)
            }
        }
        output.append(contentsOf: adlerBytes)
        Self.appendBE32(UInt32(truncatingIfNeeded: idatCRC), to: &output)

        // IEND
        Self.appendChunk(type: (0x49, 0x45, 0x4E, 0x44), body: [], to: &output)
        return output
    }

    private static func writeBE32(_ value: UInt32, to buffer: inout [UInt8], at offset: Int) {
        buffer[offset] = UInt8((value >> 24) & 0xFF)
        buffer[offset + 1] = UInt8((value >> 16) & 0xFF)
        buffer[offset + 2] = UInt8((value >> 8) & 0xFF)
        buffer[offset + 3] = UInt8(value & 0xFF)
    }

    private static func appendBE32(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendChunk(type: (UInt8, UInt8, UInt8, UInt8), body: [UInt8], to data: inout Data) {
        appendBE32(UInt32(body.count), to: &data)
        let typeBytes: [UInt8] = [type.0, type.1, type.2, type.3]
        data.append(contentsOf: typeBytes)
        if !body.isEmpty { data.append(contentsOf: body) }
        var crc = crc32(0, typeBytes, 4)
        if !body.isEmpty {
            body.withUnsafeBufferPointer { ptr in
                crc = crc32(crc, ptr.baseAddress, uInt(ptr.count))
            }
        }
        appendBE32(UInt32(truncatingIfNeeded: crc), to: &data)
    }
}

final class Renderer {
    private static let sRGBSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let image: CGImage
    /// Where mosaics take their colors from. Has the size of the image.
    private let mosaicSource: CGImage

    init(_ image: CGImage, mosaicSource: CGImage? = nil) {
        self.image = image
        self.mosaicSource = mosaicSource ?? image
    }

    static func bitmap(width: Int, height: Int) throws -> CGContext {
        try CGImage.validate(width: width, height: height)
        let bytesPerRow = ((width * 4) + 63) & ~63
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: sRGBSpace,
                                      bitmapInfo: bitmapInfo) else {
            throw PictureError.allocation
        }
        return context
    }

    /// Always allocate independent pixels for output, even when the crop has no marks.
    /// Uses direct parallel `memcpy` when source matches native 32-bit BGRx sRGB format.
    func flatten(_ rect: CGRect, marks: [Mark]) throws -> CGImage {
        let crop = rect.integral
        guard !crop.isEmpty, image.pixelBounds.contains(crop) else { throw PictureError.invalidCrop }
        let width = Int(crop.width)
        let height = Int(crop.height)
        let context = try Self.bitmap(width: width, height: height)

        if !copyNativePixels(crop: crop, into: context) {
            context.saveGState()
            context.translateBy(x: -crop.minX, y: crop.maxY)
            context.scaleBy(x: 1, y: -1)
            drawRegion(crop, in: context)
            context.restoreGState()
        }

        if !marks.isEmpty {
            context.translateBy(x: -crop.minX, y: crop.maxY)
            context.scaleBy(x: 1, y: -1)
            let needsText = marks.contains { $0.tool == .text }
            if needsText {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            }
            defer {
                if needsText { NSGraphicsContext.restoreGraphicsState() }
            }
            draw(marks, in: context)
        }

        guard let result = context.makeImage() else { throw PictureError.allocation }
        return result
    }

    private func copyNativePixels(crop: CGRect, into context: CGContext) -> Bool {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.byteOrderInfo == .order32Little,
              image.alphaInfo == .noneSkipFirst || image.alphaInfo == .premultipliedFirst,
              image.colorSpace?.name == CGColorSpace.sRGB,
              let dstRaw = context.data,
              let providerData = image.dataProvider?.data,
              let srcBase = CFDataGetBytePtr(providerData) else {
            return false
        }
        let x0 = Int(crop.minX)
        let y0 = Int(crop.minY)
        let w = Int(crop.width)
        let h = Int(crop.height)
        let srcStride = image.bytesPerRow
        let dstStride = context.bytesPerRow
        guard CFDataGetLength(providerData) >= (y0 + h) * srcStride else { return false }

        let copyBytes = w * 4
        let srcOffset = x0 * 4
        let dstBase = dstRaw.assumingMemoryBound(to: UInt8.self)

        let srcRef = RawSendablePtr(ptr: srcBase)
        let dstRef = MutableSendablePtr(ptr: dstBase)
        if x0 == 0 && w == image.width && srcStride == dstStride {
            let totalBytes = h * dstStride
            if totalBytes >= 1_048_576 {
                let strips = min(4, h)
                let rowsPerStrip = (h + strips - 1) / strips
                DispatchQueue.concurrentPerform(iterations: strips) { strip in
                    let start = strip * rowsPerStrip
                    let count = min(h, start + rowsPerStrip) - start
                    if count > 0 {
                        memcpy(dstRef.ptr.advanced(by: start * dstStride),
                               srcRef.ptr.advanced(by: (y0 + start) * srcStride),
                               count * dstStride)
                    }
                }
            } else {
                memcpy(dstBase, srcBase.advanced(by: y0 * srcStride), totalBytes)
            }
            return true
        }
        if w * h >= 262_144 {
            let stripCount = min(4, h)
            let rowsPerStrip = (h + stripCount - 1) / stripCount
            DispatchQueue.concurrentPerform(iterations: stripCount) { strip in
                let start = strip * rowsPerStrip
                let end = min(h, start + rowsPerStrip)
                for y in start..<end {
                    memcpy(dstRef.ptr.advanced(by: y * dstStride),
                           srcRef.ptr.advanced(by: (y0 + y) * srcStride + srcOffset),
                           copyBytes)
                }
            }
        } else {
            for y in 0..<h {
                memcpy(dstBase.advanced(by: y * dstStride),
                       srcBase.advanced(by: (y0 + y) * srcStride + srcOffset),
                       copyBytes)
            }
        }
        return true
    }

    /// Draws only the clipped dirty sub-region of the base image using zero-copy `CGImage.cropping`.
    func drawBase(in context: CGContext) {
        let full = image.pixelBounds
        let dirty = context.boundingBoxOfClipPath.integral.intersection(full)
        guard !dirty.isEmpty else { return }
        drawRegion(dirty, in: context)
    }

    private func drawRegion(_ region: CGRect, in context: CGContext) {
        let full = image.pixelBounds
        if region == full {
            drawImage(image, in: context, bounds: full)
        } else if let cropped = image.cropping(to: region) {
            drawImage(cropped, in: context, bounds: region)
        } else {
            drawImage(image, in: context, bounds: full)
        }
    }

    private func drawImage(_ source: CGImage, in context: CGContext, bounds: CGRect) {
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(source, in: CGRect(origin: .zero, size: bounds.size))
        context.restoreGState()
    }

    /// Generates an irreversible (anti-Depix) mosaic texture for the local region of a mark.
    /// Combines per-mark random grid phase, cross-block spatial diffusion, stochastic neighbor
    /// mixing, coarse quantization, and deterministic cryptographic per-block noise (seeded by
    /// `mark.id` so tiles never flicker during drag and match between preview and export).
    /// With `grained`, every block is split into smaller cells for the look of a finer mosaic.
    private func localMosaic(for area: CGRect, block: Int, seedID: UUID, grained: Bool) -> (CGImage, CGRect)? {
        let full = image.pixelBounds
        let b = CGFloat(block)
        let (seed0, seed1) = Self.uuidSeeds(seedID)
        let phaseX = CGFloat(Self.mix64(seed0 ^ 0x9E3779B97F4A7C15) % UInt64(block))
        let phaseY = CGFloat(Self.mix64(seed1 ^ 0xBF58476D1CE4E5B9) % UInt64(block))

        // Align outward to the random phase-shifted block grid (with 1-block bleed margin)
        let gxStart = Int(floor((area.minX - phaseX) / b)) - 1
        let gyStart = Int(floor((area.minY - phaseY) / b)) - 1
        let gxEnd = Int(ceil((area.maxX - phaseX) / b)) + 1
        let gyEnd = Int(ceil((area.maxY - phaseY) / b)) + 1

        let gridMinX = phaseX + CGFloat(gxStart) * b
        let gridMinY = phaseY + CGFloat(gyStart) * b
        let gridMaxX = phaseX + CGFloat(gxEnd) * b
        let gridMaxY = phaseY + CGFloat(gyEnd) * b

        let clamped = CGRect(
            x: max(full.minX, gridMinX),
            y: max(full.minY, gridMinY),
            width: max(1, min(full.maxX, gridMaxX) - max(full.minX, gridMinX)),
            height: max(1, min(full.maxY, gridMaxY) - max(full.minY, gridMinY))
        ).integral.intersection(full)
        guard !clamped.isEmpty, let slice = mosaicSource.cropping(to: clamped) else { return nil }

        let cols = max(1, gxEnd - gxStart)
        let rows = max(1, gyEnd - gyStart)
        let gridRect = CGRect(x: gridMinX, y: gridMinY, width: CGFloat(cols) * b, height: CGFloat(rows) * b)

        do {
            let context = try Self.bitmap(width: cols, height: rows)
            // Fill edges first in case the phase-shifted grid overhangs the image boundary
            context.interpolationQuality = .high
            let drawInGrid = CGRect(
                x: (clamped.minX - gridMinX) / b,
                y: (gridMaxY - clamped.maxY) / b,
                width: clamped.width / b,
                height: clamped.height / b
            )
            // Clamp-to-edge background fill with slice stretched underneath to prevent dark borders
            context.draw(slice, in: CGRect(x: 0, y: 0, width: cols, height: rows))
            context.draw(slice, in: drawInGrid)

            if let data = context.data {
                Self.hardenMosaicPixels(
                    buffer: data.assumingMemoryBound(to: UInt8.self),
                    cols: cols,
                    rows: rows,
                    stride: context.bytesPerRow,
                    gxStart: gxStart,
                    gyStart: gyStart,
                    seed0: seed0,
                    seed1: seed1
                )
            }
            guard let texture = context.makeImage() else { return nil }
            return (grained ? try Self.grained(texture, seed: seed0 ^ seed1.byteSwapped) : texture, gridRect)
        } catch {
            return nil
        }
    }

    /// Splits every block into 3 × 3 cells of random strength, darker on a light ground and lighter
    /// on a dark one. The cells depend on nothing but the finished blocks and the mark's random
    /// seed, so they tell no more about the original than the blocks do.
    private static func grained(_ blocks: CGImage, seed: UInt64) throws -> CGImage {
        let context = try bitmap(width: blocks.width * 3, height: blocks.height * 3)
        context.interpolationQuality = .low
        context.draw(blocks, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PictureError.allocation }
        for y in 0..<context.height {
            for x in 0..<context.width {
                let cell = data + y * context.bytesPerRow + x * 4
                let strength = 6 + Int(mix64(seed ^ mix64(UInt64(x) << 32 | UInt64(y))) % 52)
                let change = cell[1] >= 128 ? -strength : strength
                for channel in 0..<3 { cell[channel] = UInt8(min(255, max(0, Int(cell[channel]) + change))) }
            }
        }
        guard let result = context.makeImage() else { throw PictureError.allocation }
        return result
    }

    private static func uuidSeeds(_ id: UUID) -> (UInt64, UInt64) {
        withUnsafeBytes(of: id.uuid) { raw in
            let lo = raw.load(fromByteOffset: 0, as: UInt64.self)
            let hi = raw.load(fromByteOffset: 8, as: UInt64.self)
            return (lo, hi)
        }
    }

    @inline(__always)
    private static func mix64(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Destroys exact per-block linear averages via 3x3 cross-block diffusion, stochastic
    /// neighbor mixing, coarse color quantization, and bounded per-block noise.
    private static func hardenMosaicPixels(buffer: UnsafeMutablePointer<UInt8>,
                                           cols: Int,
                                           rows: Int,
                                           stride: Int,
                                           gxStart: Int,
                                           gyStart: Int,
                                           seed0: UInt64,
                                           seed1: UInt64) {
        let count = cols * rows
        var diffused = [UInt8](repeating: 0, count: count * 3)

        // Pass 1: 3x3 weighted spatial diffusion (bleeds ink density irreversibly across blocks)
        for y in 0..<rows {
            let ym1 = max(0, y - 1)
            let yp1 = min(rows - 1, y + 1)
            for x in 0..<cols {
                let xm1 = max(0, x - 1)
                let xp1 = min(cols - 1, x + 1)
                var sumB = 0, sumG = 0, sumR = 0
                let samples: [(Int, Int, Int)] = [
                    (xm1, ym1, 1), (x, ym1, 2), (xp1, ym1, 1),
                    (xm1, y,   2), (x, y,   4), (xp1, y,   2),
                    (xm1, yp1, 1), (x, yp1, 2), (xp1, yp1, 1)
                ]
                for (sx, sy, w) in samples {
                    let off = sy * stride + sx * 4
                    sumB += Int(buffer[off]) * w
                    sumG += Int(buffer[off + 1]) * w
                    sumR += Int(buffer[off + 2]) * w
                }
                let out = (y * cols + x) * 3
                diffused[out] = UInt8((sumB + 8) >> 4)
                diffused[out + 1] = UInt8((sumG + 8) >> 4)
                diffused[out + 2] = UInt8((sumR + 8) >> 4)
            }
        }

        // Pass 2: Stochastic neighbor scramble + coarse 16-level quantization + per-block jitter
        let neighborOffsets: [(Int, Int)] = [
            (-1, -1), (0, -1), (1, -1),
            (-1,  0),          (1,  0),
            (-1,  1), (0,  1), (1,  1)
        ]
        for y in 0..<rows {
            for x in 0..<cols {
                let gx = UInt64(bitPattern: Int64(gxStart + x))
                let gy = UInt64(bitPattern: Int64(gyStart + y))
                let h1 = mix64(seed0 ^ (gx &* 0xD1B54A32D192ED03) ^ (gy &* 0x94D049BB133111EB))
                let h2 = mix64(seed1 ^ h1)

                let (dx, dy) = neighborOffsets[Int(h1 & 7)]
                let nx = min(cols - 1, max(0, x + dx))
                let ny = min(rows - 1, max(0, y + dy))

                let cIdx = (y * cols + x) * 3
                let nIdx = (ny * cols + nx) * 3

                // Blend 68% center + 32% random neighbor
                let mixB = (Int(diffused[cIdx]) * 174 + Int(diffused[nIdx]) * 82) >> 8
                let mixG = (Int(diffused[cIdx + 1]) * 174 + Int(diffused[nIdx + 1]) * 82) >> 8
                let mixR = (Int(diffused[cIdx + 2]) * 174 + Int(diffused[nIdx + 2]) * 82) >> 8

                // Quantize to 16-step bins (collapsing fractional ink-area precision)
                let qB = min(255, ((mixB + 8) >> 4) << 4)
                let qG = min(255, ((mixG + 8) >> 4) << 4)
                let qR = min(255, ((mixR + 8) >> 4) << 4)

                // Add organic luma jitter (±14) + subtle per-channel noise (±5)
                let lumaNoise = Int(h1 >> 32 & 31) - 15
                let nB = Int(h2 & 15) - 7
                let nG = Int((h2 >> 8) & 15) - 7
                let nR = Int((h2 >> 16) & 15) - 7

                let dst = y * stride + x * 4
                buffer[dst] = UInt8(min(255, max(0, qB + lumaNoise + (nB / 2))))
                buffer[dst + 1] = UInt8(min(255, max(0, qG + lumaNoise + (nG / 2))))
                buffer[dst + 2] = UInt8(min(255, max(0, qR + lumaNoise + (nR / 2))))
                buffer[dst + 3] = 255
            }
        }
    }

    /// Shared tapered vector arrow geometry used by both GPU live preview and final bitmap export.
    static func arrowPath(from start: CGPoint, to end: CGPoint, width: CGFloat) -> CGPath? {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let dist = hypot(dx, dy)
        guard dist > 1 else { return nil }
        let angle = atan2(dy, dx)
        let headLength = min(dist * 0.55, max(19, width * 5.0))
        let headWidth = headLength * 0.64
        let shaftEndDist = max(0, dist - headLength * 0.72)
        let shaftEnd = CGPoint(x: start.x + cos(angle) * shaftEndDist,
                               y: start.y + sin(angle) * shaftEndDist)
        let nx = -sin(angle)
        let ny = cos(angle)
        let tailHalf = max(1, width * 0.34)
        let neckHalf = max(1.5, width * 0.58)
        let headBase = CGPoint(x: end.x - cos(angle) * headLength,
                               y: end.y - sin(angle) * headLength)
        let leftWing = CGPoint(x: headBase.x + nx * (headWidth / 2),
                               y: headBase.y + ny * (headWidth / 2))
        let rightWing = CGPoint(x: headBase.x - nx * (headWidth / 2),
                                y: headBase.y - ny * (headWidth / 2))

        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + nx * tailHalf, y: start.y + ny * tailHalf))
        path.addLine(to: CGPoint(x: shaftEnd.x + nx * neckHalf, y: shaftEnd.y + ny * neckHalf))
        path.addLine(to: leftWing)
        path.addLine(to: end)
        path.addLine(to: rightWing)
        path.addLine(to: CGPoint(x: shaftEnd.x - nx * neckHalf, y: shaftEnd.y - ny * neckHalf))
        path.addLine(to: CGPoint(x: start.x - nx * tailHalf, y: start.y - ny * tailHalf))
        path.closeSubpath()
        return path
    }

    func draw(_ marks: [Mark], in context: CGContext) {
        let dirty = context.boundingBoxOfClipPath
        for mark in marks where mark.tool != .mask && mark.paintBounds.intersects(dirty) {
            drawMark(mark, in: context)
        }
        context.saveGState()
        context.setShouldAntialias(false)
        context.setFillColor(NSColor.ink.cgColor)
        for mark in marks where mark.tool == .mask && mark.paintBounds.intersects(dirty) {
            if mark.angle == 0 {
                context.fill(mark.box.integral)
            } else {
                context.addPath(mark.region.path)
                context.fillPath()
            }
        }
        context.restoreGState()
    }

    private func drawMark(_ mark: Mark, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let style = mark.style
        let color = NSColor(rgb: style.color).cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(style.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch mark.tool {
        case .rectangle, .ellipse:
            if mark.tool == .ellipse {
                context.addEllipse(in: mark.box)
            } else if !style.filled && min(mark.box.width, mark.box.height) >= 16 {
                let radius = min(max(3, style.width * 0.9), min(mark.box.width, mark.box.height) * 0.16)
                context.addPath(CGPath(roundedRect: mark.box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            } else {
                context.addRect(mark.box)
            }
            context.drawPath(using: style.filled ? .fillStroke : .stroke)
        case .arrow:
            if let path = Self.arrowPath(from: mark.start, to: mark.end, width: style.width) {
                context.addPath(path)
                context.fillPath()
            }
        case .pen:
            if let path = mark.path {
                context.addPath(path)
                context.strokePath()
            }
        case .text:
            (mark.text as NSString).draw(at: mark.start, withAttributes: style.textAttributes)
        case .mosaic:
            if let path = mark.path {
                context.setLineWidth(style.brushWidth)
                context.addPath(path)
                context.replacePathWithStrokedPath()
                context.clip()
            } else if mark.angle != 0 {
                // Smooth edges would let the original shine through.
                context.setShouldAntialias(false)
                context.addPath(mark.region.path)
                context.clip()
            } else {
                context.clip(to: mark.box.integral)
            }
            let block = max(4, Int(style.pixelSize))
            if let (texture, drawRect) = localMosaic(for: mark.paintBounds, block: block, seedID: mark.id, grained: mark.automatic) {
                context.interpolationQuality = .none
                drawImage(texture, in: context, bounds: drawRect)
            } else {
                context.setFillColor(NSColor.ink.cgColor)
                context.fill(mark.paintBounds)
            }
        case .mask:
            break
        }
    }
}
