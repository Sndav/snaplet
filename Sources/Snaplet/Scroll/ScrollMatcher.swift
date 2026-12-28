import Foundation

/// A frame reduced to per-row luminance averages. Full vertical resolution is kept so
/// that offsets are exact to the pixel, while columns are averaged to keep matching cheap.
struct ScrollSignature {
    let height: Int
    let columns: Int
    fileprivate let cells: [UInt8]

    init(base: UnsafeRawPointer, bytesPerRow: Int, width: Int, height: Int) {
        let columns = max(1, min(64, width / 4))
        let edges = (0...columns).map { $0 * width / columns }
        // Scrolling never moves pixels sideways, so skipping columns loses no accuracy.
        let step = width >= 1000 ? 8 : 4
        self.height = height
        self.columns = columns
        cells = [UInt8](unsafeUninitializedCapacity: height * columns) { output, count in
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for column in 0..<columns {
                    var sum = 0
                    var samples = 0
                    var offset = edges[column] * 4
                    let end = edges[column + 1] * 4
                    while offset < end {
                        sum += Int(row[offset]) + 2 * Int(row[offset + 1]) + Int(row[offset + 2])
                        samples += 4
                        offset += step
                    }
                    output[y * columns + column] = UInt8(sum / samples)
                }
            }
            count = height * columns
        }
    }
}

enum ScrollMatch: Equatable {
    /// Nothing moved. Small in-place changes such as a blinking caret are included.
    case still
    /// Content moved up by this many pixels, or down when negative.
    case moved(Int)
    /// Something changed in place, but not enough to say that the position is lost.
    case unsure
    /// The frame no longer overlaps the reference, usually after scrolling too fast.
    case lost
}

enum ScrollMatcher {
    private static let edgeThreshold = 6
    private static let tolerance = 8

    /// Finds the vertical offset between two frames of the same region.
    ///
    /// Only cells that carry a vertical edge *and* changed between both frames vote. Sticky
    /// headers, footers and sidebars do not change, so they never pull the result towards zero.
    /// Cells of both frames are used, otherwise a sparse frame could match almost anywhere.
    static func match(_ previous: ScrollSignature, _ next: ScrollSignature, hint: Int = 0) -> ScrollMatch {
        guard previous.height == next.height, previous.columns == next.columns, next.height > 2 else { return .lost }
        let height = next.height
        let columns = next.columns
        return previous.cells.withUnsafeBufferPointer { old in
            next.cells.withUnsafeBufferPointer { new in
                var textured = 0
                var fromNew: [Int32] = []
                var fromOld: [Int32] = []
                for index in columns..<(height * columns) {
                    let newEdge = abs(Int(new[index]) - Int(new[index - columns])) > edgeThreshold
                    let oldEdge = abs(Int(old[index]) - Int(old[index - columns])) > edgeThreshold
                    guard newEdge || oldEdge else { continue }
                    textured += 1
                    guard abs(Int(new[index]) - Int(old[index])) > tolerance else { continue }
                    if newEdge { fromNew.append(Int32(index)) }
                    if oldEdge { fromOld.append(Int32(index)) }
                }
                let changed = fromNew.count + fromOld.count
                guard changed >= max(12, textured / 200) else { return .still }

                if let offset = search(old: old, new: new, fromOld: fromOld, fromNew: fromNew,
                                       height: height, columns: columns, hint: hint) {
                    return .moved(offset)
                }
                let ratio = Double(changed) / Double(2 * textured)
                return ratio < 0.1 ? .still : ratio < 0.3 ? .unsure : .lost
            }
        }
    }

    private static func search(old: UnsafeBufferPointer<UInt8>, new: UnsafeBufferPointer<UInt8>,
                               fromOld: [Int32], fromNew: [Int32],
                               height: Int, columns: Int, hint: Int) -> Int? {
        let reach = height - max(8, height / 12)
        guard reach > 0 else { return nil }
        let count = height * columns

        func score(_ offset: Int, _ oldCells: [Int32], _ newCells: [Int32]) -> Double {
            let delta = offset * columns
            var compared = 0
            var hits = 0
            for cell in newCells {
                let source = Int(cell) + delta
                guard source >= 0, source < count else { continue }
                compared += 1
                if abs(Int(new[Int(cell)]) - Int(old[source])) <= tolerance { hits += 1 }
            }
            for cell in oldCells {
                let target = Int(cell) - delta
                guard target >= 0, target < count else { continue }
                compared += 1
                if abs(Int(old[Int(cell)]) - Int(new[target])) <= tolerance { hits += 1 }
            }
            let total = oldCells.count + newCells.count
            guard compared >= max(12, total / 25) else { return 0 }
            // The constant discounts offsets that only a few cells speak for.
            return Double(hits) / Double(compared + 4)
        }

        let oldSample = thinned(fromOld, to: 500)
        let newSample = thinned(fromNew, to: 500)
        var coarse = [Double](repeating: 0, count: 2 * reach + 1)
        for offset in -reach...reach where offset != 0 {
            coarse[offset + reach] = score(offset, oldSample, newSample)
        }

        // Rows of a table can repeat exactly. Prefer the offset closest to the last movement.
        func preference(_ offset: Int) -> Double {
            0.05 * Double(min(abs(offset), abs(offset - hint))) / Double(height)
        }
        let candidates = coarse.indices.map { $0 - reach }
            .sorted { coarse[$0 + reach] - preference($0) > coarse[$1 + reach] - preference($1) }
            .prefix(6)
        let oldCells = thinned(fromOld, to: 6000)
        let newCells = thinned(fromNew, to: 6000)
        var best = (offset: 0, score: 0.0, ranked: -1.0)
        for offset in candidates where offset != 0 {
            let value = score(offset, oldCells, newCells)
            if value - preference(offset) > best.ranked { best = (offset, value, value - preference(offset)) }
        }
        guard best.offset != 0, best.score >= 0.55 else { return nil }
        if best.score >= 0.88 { return best.offset }
        let runnerUp = coarse.indices.lazy
            .filter { abs($0 - reach - best.offset) > 3 }
            .map { coarse[$0] }.max() ?? 0
        return best.score - runnerUp >= 0.12 ? best.offset : nil
    }

    private static func thinned(_ cells: [Int32], to limit: Int) -> [Int32] {
        guard cells.count > limit else { return cells }
        return (0..<limit).map { cells[$0 * cells.count / limit] }
    }

    /// Rows at the top (or bottom) that look the same in both frames, such as a sticky header.
    static func fixedRows(_ previous: ScrollSignature, _ next: ScrollSignature, fromTop: Bool) -> Int {
        let columns = next.columns
        let limit = next.height / 4
        // A blinking caret or a hover effect must not split a toolbar.
        let allowed = max(1, columns / 16)
        for distance in 0..<limit {
            let row = fromTop ? distance : next.height - 1 - distance
            var different = 0
            for column in 0..<columns {
                let index = row * columns + column
                if abs(Int(previous.cells[index]) - Int(next.cells[index])) > tolerance { different += 1 }
            }
            if different > allowed { return distance }
        }
        return limit
    }
}
