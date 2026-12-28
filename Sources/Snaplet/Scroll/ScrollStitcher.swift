import CoreGraphics
import Foundation

/// Sparse bitmap addressed by absolute content row. Grows in both directions without
/// copying what is already there, so the user may scroll up as well as down.
private final class ScrollCanvas {
    static let tileRows = 256

    final class Tile {
        let bytes: UnsafeMutableRawPointer
        var thumbnail: CGImage?

        init(size: Int) {
            bytes = .allocate(byteCount: size, alignment: 64)
            bytes.initializeMemory(as: UInt8.self, repeating: 0xFF, count: size)
        }

        deinit { bytes.deallocate() }
    }

    let width: Int
    let bytesPerRow: Int
    private var tiles: [Int: Tile] = [:]

    init(width: Int) {
        self.width = width
        bytesPerRow = width * 4
    }

    static func tileIndex(_ row: Int) -> Int {
        Int((Double(row) / Double(tileRows)).rounded(.down))
    }

    func tile(_ index: Int) -> Tile {
        if let tile = tiles[index] { return tile }
        let tile = Tile(size: bytesPerRow * Self.tileRows)
        tiles[index] = tile
        return tile
    }

    func pointer(_ row: Int) -> UnsafeMutableRawPointer {
        let index = Self.tileIndex(row)
        return tile(index).bytes.advanced(by: (row - index * Self.tileRows) * bytesPerRow)
    }

    func write(_ row: Int, from source: UnsafeRawPointer) {
        pointer(row).copyMemory(from: source, byteCount: bytesPerRow)
        tile(Self.tileIndex(row)).thumbnail = nil
    }
}

/// Joins successive frames of a scrolling region into one tall image.
///
/// Rows close to the edge where new content appears stay provisional and are replaced once
/// they move further into the region. This removes sticky toolbars and floating buttons that
/// covered them at first, and picks up images that finished loading a moment later.
final class ScrollStitcher {
    enum Step: Equatable {
        case still, moved(Int), unsure, lost, full
    }

    let width: Int
    let height: Int
    let maximumHeight: Int

    private let canvas: ScrollCanvas
    /// Width without the strip that may hold an overlay scroll bar.
    private let coreBytes: Int
    private let restInterval: TimeInterval = 0.12

    private var reference: ScrollSignature?
    private var lastStep = 0
    private var offset = 0
    private var highest = 0
    private var lowest = 0
    private var top = 0
    private var bottom = 0
    private var settledTop = 0
    private var settledBottom = 0

    // Positions where scrolling paused. Elastic overscroll never pauses.
    private var movedAt: TimeInterval = 0
    private var restHighest = 0
    private var restLowest = 0

    init(width: Int, height: Int, scale: CGFloat, limit: Int = CGImage.maximumSide) {
        self.width = width
        self.height = height
        maximumHeight = max(height, min(limit, CGImage.maximumSide, CGImage.maximumPixels / max(1, width)))
        canvas = ScrollCanvas(width: width)
        let scrollBar = Int(16 * scale)
        coreBytes = (width > scrollBar * 4 ? width - scrollBar : width) * 4
    }

    var isEmpty: Bool { reference == nil }
    var totalHeight: Int { bottom - top }
    var isFull: Bool { totalHeight >= maximumHeight }

    func add(_ base: UnsafeRawPointer, bytesPerRow: Int, time: TimeInterval) -> Step {
        let signature = ScrollSignature(base: base, bytesPerRow: bytesPerRow, width: width, height: height)
        guard let previous = reference else {
            reference = signature
            movedAt = time
            bottom = height
            settledTop = height / 4
            settledBottom = height - height / 4
            replace(top..<bottom, base, bytesPerRow)
            return isFull ? .full : .still
        }
        switch ScrollMatcher.match(previous, signature, hint: lastStep) {
        case .still:
            // The reference stays, so that very slow scrolling adds up until it is measurable.
            refresh(base, bytesPerRow)
            return .still
        case .unsure:
            return .unsure
        case .lost:
            return .lost
        case .moved(let step):
            noteRest(at: time)
            movedAt = time
            offset += step
            lastStep = step
            reference = signature
            if offset > lowest {
                extendDown(base, bytesPerRow,
                           header: ScrollMatcher.fixedRows(previous, signature, fromTop: true))
            } else if offset < highest {
                extendUp(base, bytesPerRow,
                         footer: ScrollMatcher.fixedRows(previous, signature, fromTop: false))
            }
            return isFull ? .full : .moved(step)
        }
    }

    // MARK: - Writing Rows

    private func extendDown(_ base: UnsafeRawPointer, _ stride: Int, header: Int) {
        lowest = offset
        let end = min(offset + height, top + maximumHeight)
        // After a large step, provisional rows may already sit behind a sticky header.
        let start = min(bottom, max(settledBottom, offset + header))
        heal(start..<max(start, min(bottom, end)), base, stride)
        replace(bottom..<max(bottom, end), base, stride)
        bottom = max(bottom, end)
        settledBottom = max(settledBottom, offset + height - height / 4)
    }

    private func extendUp(_ base: UnsafeRawPointer, _ stride: Int, footer: Int) {
        highest = offset
        let start = max(offset, bottom - maximumHeight)
        let end = max(top, min(settledTop, offset + height - footer))
        heal(max(top, start)..<max(end, max(top, start)), base, stride)
        replace(min(start, top)..<top, base, stride)
        top = min(top, start)
        settledTop = min(settledTop, offset + height / 4)
    }

    /// Late changes at a standstill, such as an image that finished loading.
    private func refresh(_ base: UnsafeRawPointer, _ stride: Int) {
        if lowest == highest {
            replace(top..<bottom, base, stride)
        } else if offset == lowest {
            replace(max(settledBottom, offset)..<bottom, base, stride)
        } else if offset == highest && highest < 0 {
            replace(top..<min(settledTop, offset + height), base, stride)
        }
    }

    private func replace(_ rows: Range<Int>, _ base: UnsafeRawPointer, _ stride: Int) {
        for row in rows where row >= offset && row < offset + height {
            canvas.write(row, from: base.advanced(by: (row - offset) * stride))
        }
    }

    /// Rewrites rows whose content differs. A moving scroll bar alone is not a reason to,
    /// because that would smear its thumb along the image.
    private func heal(_ rows: Range<Int>, _ base: UnsafeRawPointer, _ stride: Int) {
        for row in rows where row >= offset && row < offset + height {
            let source = base.advanced(by: (row - offset) * stride)
            if memcmp(canvas.pointer(row), source, coreBytes) != 0 { canvas.write(row, from: source) }
        }
    }

    // MARK: - Elastic Overscroll

    private func noteRest(at time: TimeInterval) {
        guard time - movedAt >= restInterval else { return }
        restLowest = max(restLowest, offset)
        restHighest = min(restHighest, offset)
    }

    private func isFlat(_ rows: Range<Int>) -> Bool {
        rows.allSatisfy { row in
            let pixels = canvas.pointer(row).assumingMemoryBound(to: UInt8.self)
            return stride(from: 4, to: coreBytes, by: 4).allSatisfy { index in
                (0..<3).allSatisfy { abs(Int(pixels[index + $0]) - Int(pixels[$0])) <= 2 }
            }
        }
    }

    /// Call once, when capturing ends. Drops the blank rows that bouncing past either end of
    /// the page revealed. Rows with any content are always kept.
    func trimOverscroll() {
        restLowest = max(restLowest, offset)
        restHighest = min(restHighest, offset)
        let restBottom = restLowest + height
        if restBottom < bottom && isFlat(restBottom..<bottom) { bottom = restBottom }
        if restHighest > top && isFlat(top..<restHighest) { top = restHighest }
    }

    // MARK: - Output

    func image() throws -> CGImage {
        guard totalHeight > 0 else { throw PictureError.unreadable }
        let context = try Renderer.bitmap(width: width, height: totalHeight)
        guard let data = context.data else { throw PictureError.allocation }
        for row in top..<bottom {
            data.advanced(by: (row - top) * context.bytesPerRow)
                .copyMemory(from: canvas.pointer(row), byteCount: canvas.bytesPerRow)
        }
        guard let image = context.makeImage() else { throw PictureError.allocation }
        return image
    }

    /// Small image of the most recent end, for the live preview. Unchanged tiles are reused.
    func preview(width target: Int, height limit: Int) -> CGImage? {
        guard totalHeight > 0, target > 0, limit > 0 else { return nil }
        let rows = ScrollCanvas.tileRows
        let tileHeight = max(4, Int((Double(rows * target) / Double(width)).rounded()))
        let ratio = Double(tileHeight) / Double(rows)
        let visible = min(totalHeight, max(1, Int(Double(limit) / ratio)))
        let showsTop = offset == highest && highest < 0
        let range = showsTop ? top..<(top + visible) : (bottom - visible)..<bottom
        let first = ScrollCanvas.tileIndex(range.lowerBound)
        let last = ScrollCanvas.tileIndex(range.upperBound - 1)
        guard let context = try? Renderer.bitmap(width: target, height: (last - first + 1) * tileHeight) else {
            return nil
        }
        for index in first...last {
            guard let thumbnail = thumbnail(index, width: target, height: tileHeight) else { continue }
            context.draw(thumbnail, in: CGRect(x: 0, y: (last - index) * tileHeight, width: target, height: tileHeight))
        }
        let origin = Int(Double(range.lowerBound - first * rows) * ratio)
        let size = max(1, Int(Double(range.count) * ratio))
        return context.makeImage()?.cropping(to: CGRect(x: 0, y: origin, width: target, height: size))
    }

    private func thumbnail(_ index: Int, width target: Int, height: Int) -> CGImage? {
        let tile = canvas.tile(index)
        if let thumbnail = tile.thumbnail { return thumbnail }
        guard let source = try? Renderer.bitmap(width: width, height: ScrollCanvas.tileRows),
              let data = source.data else { return nil }
        for row in 0..<ScrollCanvas.tileRows {
            data.advanced(by: row * source.bytesPerRow)
                .copyMemory(from: tile.bytes.advanced(by: row * canvas.bytesPerRow), byteCount: canvas.bytesPerRow)
        }
        guard let image = source.makeImage(),
              let context = try? Renderer.bitmap(width: target, height: height) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: target, height: height))
        tile.thumbnail = context.makeImage()
        return tile.thumbnail
    }
}
