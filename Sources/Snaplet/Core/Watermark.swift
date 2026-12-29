import CoreGraphics
import Foundation

/// Finds the visible watermark that some apps and companies lay over a screen:
/// a faint name or number, repeated at regular distances and usually slanted.
/// Content hides part of the copies from OCR, so the missing ones are computed
/// from the pattern and then checked against the pixels. The content is level.
struct Watermark {
    struct Line {
        let text: String
        /// Pixels from the top left. The angle is clockwise, in radians.
        let center: CGPoint
        let size: CGSize
        let angle: CGFloat
    }

    let regions: [Region]
    /// Indices of the lines that belong to the watermark.
    let lines: Set<Int>
    /// Whether the distances between the copies are known, so that no copy is missing.
    let isComplete: Bool

    init(regions: [Region], lines: Set<Int>) {
        self.regions = regions
        self.lines = lines
        isComplete = true
    }

    /// A mark that shows only once needs at least `length` characters.
    init(_ pixels: Luminance, lines: [Line], length: Int = 2) {
        var regions: [Region] = []
        var members: Set<Int> = []
        var isComplete = false
        // OCR reads some outlines upwards or upside down. Watermarks are not.
        var rest = Set(lines.indices.filter { abs(lines[$0].angle) < 1.4 })
        while let first = rest.min(by: { (abs(lines[$0].angle) > 0.1 ? 0 : 1, $0) < (abs(lines[$1].angle) > 0.1 ? 0 : 1, $1) }) {
            let group = rest.filter { abs(remainder(lines[$0].angle - lines[first].angle, 2 * .pi)) < 0.09 }.sorted()
            rest.subtract(group)
            let isSlanted = abs(lines[first].angle) > 0.1
            // Slanted groups come first. Next to a slanted watermark, faint level
            // text is a misread part of it.
            if !isSlanted, !regions.isEmpty { break }
            let texts = group.map { Self.normalized(lines[$0].text) }
            // Where two parts of the picture overlap, OCR read a line twice.
            let single = group.indices.filter { index in
                !group.indices.prefix(index).contains { lines[group[$0]].center.distance(to: lines[group[index]].center) < lines[group[index]].size.height / 2 }
            }
            for pattern in Self.patterns(in: single.map { texts[$0] }, isSlanted: isSlanted) {
                let part = group.indices.filter { !members.contains(group[$0]) && Self.matches(texts[$0], pattern) }
                guard let found = Self.copies(of: pattern, in: part.filter(single.contains).map { (lines[group[$0]], texts[$0]) },
                                              isSlanted: isSlanted, search: isSlanted && !isComplete, pixels: pixels) else { continue }
                regions += found.regions
                isComplete = isComplete || found.isComplete
                members.formUnion(part.map { group[$0] })
            }
            guard isSlanted else { continue }
            // A small selection may show just one copy, or parts of several. In a
            // tilted photo, grey lines are next to black ones: those are content.
            let others = group.filter { !members.contains($0) }
            let faint = others.filter { Self.isFaint(lines[$0], pixels: pixels, limit: 0.24) }
            let isMark = regions.contains { abs(remainder($0.angle - lines[first].angle, .pi)) < 0.09 }
                || faint.count * 3 > others.count * 2 && (faint.count < 3 || !Self.isRow(faint.map { lines[$0] }))
            for index in others {
                let line = lines[index]
                if regions.contains(where: { $0.expanded(line.size.height / 2).contains(line.center) }) {
                    members.insert(index)
                } else if isMark, faint.contains(index), texts[group.firstIndex(of: index)!].count >= length {
                    members.insert(index)
                    regions.append(Self.whole(line, pixels: pixels).expanded(line.size.height * 0.2))
                }
            }
        }
        // Parts of a copy that is covered as a whole need no block of their own.
        self.regions = regions.sorted { $0.rect.width > $1.rect.width }.reduce(into: []) { kept, region in
            let ends = [CGPoint(x: region.rect.minX, y: region.rect.midY), CGPoint(x: region.rect.maxX, y: region.rect.midY)]
                .map { $0.turned(by: region.angle, around: region.center) }
            let isCovered = kept.contains { other in ends.allSatisfy { Region(other.rect.insetBy(dx: -region.rect.height * 0.4, dy: 0), angle: other.angle).contains($0) } }
            if !isCovered { kept.append(region) }
        }
        self.lines = members
        self.isComplete = isComplete
    }

    // MARK: Text

    /// Letters and digits that OCR confuses become the same character.
    private static func normalized(_ text: String) -> [Character] {
        text.lowercased().filter { $0.isLetter || $0.isNumber }.map { character in
            switch character {
            case "l", "i", "|": return "1"
            case "o": return "0"
            default: return character
            }
        }
    }

    private static func similarity(_ a: [Character], _ b: [Character]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        for left in a {
            var row = previous
            for (index, right) in b.enumerated() {
                row[index + 1] = left == right ? previous[index] + 1 : max(previous[index + 1], row[index])
            }
            previous = row
        }
        return Double(previous[b.count] * 2) / Double(a.count + b.count)
    }

    private static func offset(of part: [Character], in text: [Character]) -> Int? {
        guard !part.isEmpty, part.count <= text.count else { return nil }
        return (0...(text.count - part.count)).first { start in
            zip(part, text[start...]).allSatisfy { $0 == $1 }
        }
    }

    private static func matches(_ text: [Character], _ pattern: [Character]) -> Bool {
        text.count >= 2 && offset(of: text, in: pattern) != nil || similarity(text, pattern) >= 0.6
    }

    /// The texts that repeat, without fragments of longer ones.
    private static func patterns(in texts: [[Character]], isSlanted: Bool) -> [[Character]] {
        var counts = Dictionary(grouping: texts.filter { $0.count >= 2 }, by: { $0 }).mapValues(\.count)
        if isSlanted, !counts.values.contains(where: { $0 >= 2 }) {
            // Each copy was read a little differently: take the one most others resemble.
            for text in counts.keys { counts[text] = texts.filter { similarity($0, text) >= 0.6 }.count }
            counts = counts.filter { $0.value >= 3 }.max { ($0.value, $0.key.count) < ($1.value, $1.key.count) }.map { [$0.key: $0.value] } ?? [:]
        }
        var patterns: [[Character]] = []
        for (text, _) in counts.filter({ $0.value >= 2 }).sorted(by: { ($0.key.count, $0.value) > ($1.key.count, $1.value) })
        where !patterns.contains(where: { offset(of: text, in: $0) != nil || similarity(text, $0) >= 0.7 }) {
            patterns.append(text)
        }
        return patterns
    }

    /// Labels along an axis: all centres on one line.
    private static func isRow(_ lines: [Line]) -> Bool {
        guard let first = lines.first?.center,
              let last = lines.map(\.center).max(by: { $0.distance(to: first) < $1.distance(to: first) }) else { return true }
        let length = max(1, first.distance(to: last))
        return lines.allSatisfy { line in
            abs((last.x - first.x) * (line.center.y - first.y) - (last.y - first.y) * (line.center.x - first.x)) / length < line.size.height * 1.5
        }
    }

    // MARK: Copies

    private static func copies(of pattern: [Character], in lines: [(line: Line, text: [Character])], isSlanted: Bool, search: Bool,
                               pixels: Luminance) -> (regions: [Region], isComplete: Bool)? {
        let whole = lines.filter { abs($0.text.count - pattern.count) <= 1 && similarity($0.text, pattern) >= (isSlanted ? 0.6 : 0.8) }.map(\.line)
        guard whole.count >= 2, lines.count >= 3 || isSlanted else { return nil }
        // Slanted dates below a chart resemble each other as well.
        let isExact = whole.filter { normalized($0.text) == pattern }.count >= 2
        let faint = whole.filter { isFaint($0, pixels: pixels, limit: !isSlanted ? 0.2 : isExact ? 0.42 : 0.24) }.count
        guard faint * 2 >= whole.count, isExact || !isRow(whole) else { return nil }
        let angle = whole.map(\.angle).sorted()[whole.count / 2]
        let size = CGSize(width: whole.map(\.size.width).sorted()[whole.count / 2],
                          height: whole.map(\.size.height).sorted()[whole.count / 2])

        // Level copies have to form rows and columns: a repeated grey label or
        // time stamp in a list is content.
        let centers = whole.map { $0.center.turned(by: -angle) }
        let grid = Grid(centers, size: size)
        var isComplete = false
        if !isSlanted {
            guard let grid, whole.count >= 5, grid.columns >= 2, grid.rows >= 2 else { return nil }
        }

        var places = whole.map { Line(text: $0.text, center: $0.center, size: size, angle: angle) }
        // A fragment tells where the whole copy is.
        for (line, text) in lines where text.count < pattern.count - 1 {
            guard let start = offset(of: text, in: pattern) else {
                places.append(line)
                continue
            }
            let shift = (CGFloat(start) + CGFloat(text.count) / 2) / CGFloat(pattern.count) - 0.5
            let center = CGPoint(x: line.center.x - shift * size.width * cos(line.angle),
                                 y: line.center.y - shift * size.width * sin(line.angle))
            places.append(Line(text: line.text, center: center, size: CGSize(width: size.width * 1.06, height: size.height), angle: angle))
        }

        let stencil = Stencil(whole, size: size, angle: angle, pixels: pixels)
        if var grid, let stencil {
            // Exact places replace the estimated ones. The first ones correct the
            // distances, so that the far ones are found as well.
            let area = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height).expanded(size.height)
            var exact: [CGPoint] = []
            for _ in 0..<4 {
                let known = exact.count
                exact = []
                for point in grid.points(in: Region(area).corners.map { $0.turned(by: -angle) }) {
                    let center = point.turned(by: angle)
                    let shape = Region(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                              width: size.width, height: size.height), angle: angle)
                    guard shape.bounds.intersects(area), let place = stencil.copy(near: center) else { continue }
                    exact.append(place)
                }
                let expected = grid.points(in: Region(area).corners.map { $0.turned(by: -angle) })
                    .filter { area.contains($0.turned(by: angle)) }.count
                isComplete = exact.count * 10 >= expected * 6
                guard exact.count > known, grid.fit(exact.map { $0.turned(by: -angle) }) else { break }
            }
            places = places.filter { place in !exact.contains { $0.distance(to: place.center) < size.width * 0.25 } }
                + exact.map { Line(text: "", center: $0, size: size, angle: angle) }
        } else if search, whole.count >= 3, let stencil {
            // Too few copies to know the distances: look everywhere.
            for center in stencil.copies() where !places.contains(where: { $0.center.distance(to: center) < size.width * 0.4 }) {
                places.append(Line(text: "", center: center, size: size, angle: angle))
            }
        }
        return (places.map { Region($0.rect, angle: $0.angle).expanded($0.size.height * 0.2) }, isComplete)
    }

    // MARK: Pixels

    /// The places inside a line, row by row along the text, from its centre.
    private static func offsets(_ size: CGSize, angle: CGFloat) -> [CGPoint] {
        let step: CGFloat = size.height > 30 ? 2 : 1
        let columns = Array(stride(from: -size.width / 2, to: size.width / 2, by: step))
        let rows = Array(stride(from: -size.height / 2, to: size.height / 2, by: step))
        return rows.flatMap { y in columns.map { x in CGPoint(x: x, y: y).turned(by: angle) } }
    }

    private static func samples(_ size: CGSize, at center: CGPoint, angle: CGFloat, pixels: Luminance) -> [UInt8?] {
        offsets(size, angle: angle).map { pixels.value(at: CGPoint(x: center.x + $0.x, y: center.y + $0.y)) }
    }

    private static func background(of samples: [UInt8?]) -> Int {
        var counts = [Int](repeating: 0, count: 258)
        for case let value? in samples { counts[Int(value) + 1] += 1 }
        // Older compilers give up on this sum when it is written inside the comparison.
        func weight(_ index: Int) -> Int {
            let neighbors: Int = counts[index - 1] + counts[index + 1]
            return neighbors + counts[index] * 2
        }
        let commonest: Int = (1...256).max { weight($0) < weight($1) }!
        return commonest - 1
    }

    /// Whether the strokes differ from their background by less than `limit`
    /// of the whole range. Content below the line does not count.
    private static func isFaint(_ line: Line, pixels: Luminance, limit: CGFloat, share: CGFloat = 1) -> Bool {
        let samples = samples(line.size, at: line.center, angle: line.angle, pixels: pixels)
        let background = background(of: samples)
        let differences = samples.compactMap { $0 }.map { abs(Int($0) - background) }
        let edge = Int(limit * 255)
        let faint = differences.filter { $0 >= 2 && $0 <= edge }.count
        let strong = differences.filter { $0 > edge }.count
        // Grey text has faint edges too, but its strokes are darker than the
        // limit. Black content below a watermark is much darker.
        let middle = differences.filter { $0 > edge && $0 <= edge * 5 / 2 }.count
        return faint * 20 >= differences.count && CGFloat(faint) > CGFloat(strong) * share && faint > middle * 3
    }

    /// OCR loses characters at the ends of a single mark: goes on while there are faint strokes.
    private static func whole(_ line: Line, pixels: Luminance) -> Region {
        let step = line.size.height * 0.8
        var ends = [-line.size.width / 2, line.size.width / 2]
        for (index, side) in [CGFloat(-1), 1].enumerated() {
            for _ in 0..<3 {
                let middle = ends[index] + side * (step / 2 + line.size.height * 0.1)
                let cell = Line(text: "", center: CGPoint(x: line.center.x + middle * cos(line.angle), y: line.center.y + middle * sin(line.angle)),
                                size: CGSize(width: step, height: line.size.height), angle: line.angle)
                guard isFaint(cell, pixels: pixels, limit: 0.24, share: 0.5) else { break }
                ends[index] += side * step
            }
        }
        let shift = (ends[0] + ends[1]) / 2, width = ends[1] - ends[0]
        let center = CGPoint(x: line.center.x + shift * cos(line.angle), y: line.center.y + shift * sin(line.angle))
        return Region(CGRect(x: center.x - width / 2, y: center.y - line.size.height / 2, width: width, height: line.size.height), angle: line.angle)
    }

    /// The shape of the strokes, averaged over the copies that OCR read. The
    /// median removes the content below single copies.
    private struct Stencil {
        let size: CGSize
        let angle: CGFloat
        let pixels: Luminance
        /// Places on the strokes and between them, from the centre of the copy.
        private let probes: (strokes: [CGPoint], gaps: [CGPoint])
        private let fewProbes: (strokes: [CGPoint], gaps: [CGPoint])
        private let contrast: CGFloat
        private let limit: Int

        init?(_ lines: [Line], size: CGSize, angle: CGFloat, pixels: Luminance) {
            self.size = size
            self.angle = angle
            self.pixels = pixels
            let copies = lines.prefix(15).map { line -> [Int?] in
                let samples = Watermark.samples(size, at: line.center, angle: angle, pixels: pixels)
                let background = Watermark.background(of: samples)
                return samples.map { $0.map { Int($0) - background } }
            }
            guard let count = copies.first?.count, count > 0 else { return nil }
            let shape = (0..<count).map { index -> Int in
                let values = copies.compactMap { $0[index] }.sorted()
                return values.isEmpty ? 0 : values[values.count / 2]
            }
            let ranked = shape.map(abs).sorted()
            let peak = ranked[ranked.count * 95 / 100]
            guard peak >= 2 else { return nil }
            let strokes = shape.indices.filter { abs(shape[$0]) * 10 >= peak * 6 }
            let gaps = shape.indices.filter { abs(shape[$0]) * 10 <= peak * 2 }
            guard !strokes.isEmpty, !gaps.isEmpty else { return nil }
            func mean(_ indices: [Int]) -> CGFloat { CGFloat(indices.reduce(0) { $0 + shape[$1] }) / CGFloat(indices.count) }
            contrast = mean(strokes) - mean(gaps)
            limit = peak * 3 + 6
            let offsets = Watermark.offsets(size, angle: angle)
            func part(_ indices: [Int], _ count: Int) -> [CGPoint] {
                stride(from: 0, to: indices.count, by: max(1, indices.count / count)).map { offsets[indices[$0]] }
            }
            probes = (part(strokes, 400), part(gaps, 400))
            fewProbes = (part(strokes, 40), part(gaps, 40))
        }

        /// The copy at this place, if it shows at least between the content.
        /// The place may be off by a part of the text height.
        func copy(near center: CGPoint) -> CGPoint? {
            guard abs(contrast) >= 1 else { return nil }
            let step: CGFloat = size.height > 30 ? 2 : 1, reach = (size.height * 0.4 / step).rounded(.up) * step
            var best: (score: CGFloat, center: CGPoint)?
            for dy in stride(from: -reach, through: reach, by: step) {
                for dx in stride(from: -reach, through: reach, by: step) {
                    let place = CGPoint(x: center.x + dx, y: center.y + dy)
                    let score = score(at: place, probes: probes, minimum: 0.12)
                    if score > max(0.4, best?.score ?? 0) { best = (score, place) }
                }
            }
            return best?.center
        }

        /// All places that look like a copy.
        func copies() -> [CGPoint] {
            guard abs(contrast) >= 2 else { return [] }
            let step = size.height > 30 ? 3 : 2
            var found: [(score: CGFloat, center: CGPoint)] = []
            for y in stride(from: 0, to: pixels.height, by: step) {
                for x in stride(from: 0, to: pixels.width, by: step) {
                    let center = CGPoint(x: x, y: y)
                    guard score(at: center, probes: fewProbes, minimum: 0.5) > 0.5 else { continue }
                    let score = score(at: center, probes: probes, minimum: 0.5)
                    if score > 0.6 { found.append((score, center)) }
                }
            }
            var result: [CGPoint] = []
            for item in found.sorted(by: { $0.score > $1.score })
            where !result.contains(where: { $0.distance(to: item.center) < size.width * 0.4 }) {
                result.append(item.center)
            }
            return result
        }

        /// 1 for the same difference between strokes and gaps as in the shape.
        private func score(at center: CGPoint, probes: (strokes: [CGPoint], gaps: [CGPoint]), minimum: CGFloat) -> CGFloat {
            // The gaps are the background; what is far from it is content.
            var counts = (0, 0), sums = (0, 0)
            var values: [Int] = []
            values.reserveCapacity(probes.gaps.count)
            for offset in probes.gaps {
                if let value = pixels.value(at: CGPoint(x: center.x + offset.x, y: center.y + offset.y)) { values.append(Int(value)) }
            }
            guard CGFloat(values.count) > CGFloat(probes.gaps.count) * minimum else { return 0 }
            var histogram = [Int](repeating: 0, count: 33)
            for value in values { histogram[value / 8] += 1 }
            let peak = histogram.indices.max { histogram[$0] < histogram[$1] }! * 8 + 4
            for value in values where abs(value - peak) <= limit + 4 { counts.1 += 1; sums.1 += value }
            for offset in probes.strokes {
                guard let value = pixels.value(at: CGPoint(x: center.x + offset.x, y: center.y + offset.y)),
                      abs(Int(value) - peak) <= limit + 4 else { continue }
                counts.0 += 1
                sums.0 += Int(value)
            }
            guard CGFloat(counts.0) > CGFloat(probes.strokes.count) * minimum,
                  CGFloat(counts.1) > CGFloat(probes.gaps.count) * minimum else { return 0 }
            return (CGFloat(sums.0) / CGFloat(counts.0) - CGFloat(sums.1) / CGFloat(counts.1)) / contrast
        }
    }

    // MARK: Pattern

    /// Copies at equal distances, also when every other row is shifted.
    private struct Grid {
        private var origin: CGPoint
        private var first: CGPoint
        private var second: CGPoint
        private let slack: CGFloat
        let columns: Int
        let rows: Int

        init?(_ points: [CGPoint], size: CGSize) {
            guard points.count >= 4 else { return nil }
            let points = Array(points.prefix(60))
            let slack = max(5, size.height * 0.4)
            self.slack = slack
            var steps: [CGPoint] = []
            for a in points {
                for b in points {
                    let step = CGPoint(x: b.x - a.x, y: b.y - a.y)
                    guard step.x > slack || abs(step.x) <= slack && step.y > slack else { continue }
                    if !steps.contains(where: { $0.distance(to: step) < slack }) { steps.append(step) }
                }
            }
            steps = Array(steps.sorted { hypot($0.x, $0.y) < hypot($1.x, $1.y) }.prefix(28))

            var best: (count: Int, area: CGFloat, origin: CGPoint, u: CGPoint, v: CGPoint)?
            for (index, u) in steps.enumerated() {
                for v in steps.dropFirst(index + 1) {
                    let area = abs(u.x * v.y - u.y * v.x)
                    // Copies do not cover each other.
                    guard area > size.width * size.height * 0.9 else { continue }
                    for origin in points.prefix(3) {
                        let count = Self.members(points, origin, u, v, slack: slack).count
                        // The widest pattern that explains the same copies: a
                        // finer one would invent copies in between.
                        if let current = best, count * 10 < current.count * 11, count * 10 <= current.count * 9 || area <= current.area * 1.05 { continue }
                        best = (count, area, origin, u, v)
                    }
                }
            }
            guard let best, best.count >= max(4, (points.count * 6 + 9) / 10) else { return nil }

            origin = best.origin
            first = best.u
            second = best.v
            columns = Set(points.map { ($0.x / size.width * 2).rounded() }).count
            rows = Set(points.map { ($0.y / size.height).rounded() }).count
            guard fit(points) else { return nil }
        }

        /// The points at a place of the pattern, with the number of steps to it.
        private static func members(_ points: [CGPoint], _ origin: CGPoint, _ u: CGPoint, _ v: CGPoint,
                                    slack: CGFloat) -> [(point: CGPoint, i: CGFloat, j: CGFloat)] {
            let det = u.x * v.y - u.y * v.x
            return points.compactMap { point in
                let x = point.x - origin.x, y = point.y - origin.y
                let i = ((x * v.y - y * v.x) / det).rounded(), j = ((u.x * y - u.y * x) / det).rounded()
                let expected = CGPoint(x: origin.x + i * u.x + j * v.x, y: origin.y + i * u.y + j * v.y)
                // Small errors of the steps add up with the distance.
                return expected.distance(to: point) <= slack * (1 + 0.15 * (abs(i) + abs(j))) ? (point, i, j) : nil
            }
        }

        /// Least squares over all copies, with the shortest steps of the pattern:
        /// long ones add up small errors.
        mutating func fit(_ points: [CGPoint]) -> Bool {
            for _ in 0..<3 {
                for _ in 0..<20 {
                    if hypot(first.x, first.y) > hypot(second.x, second.y) { swap(&first, &second) }
                    let times = ((first.x * second.x + first.y * second.y) / (first.x * first.x + first.y * first.y)).rounded()
                    if times == 0 { break }
                    second = CGPoint(x: second.x - times * first.x, y: second.y - times * first.y)
                }
                let found = Self.members(points, origin, first, second, slack: slack)
                guard found.count >= 4 else { return false }
                let n = CGFloat(found.count)
                let mi = found.reduce(0) { $0 + $1.i } / n, mj = found.reduce(0) { $0 + $1.j } / n
                let mx = found.reduce(0) { $0 + $1.point.x } / n, my = found.reduce(0) { $0 + $1.point.y } / n
                var ii: CGFloat = 0, jj: CGFloat = 0, ij: CGFloat = 0, ix: CGFloat = 0, iy: CGFloat = 0, jx: CGFloat = 0, jy: CGFloat = 0
                for item in found {
                    let i = item.i - mi, j = item.j - mj, x = item.point.x - mx, y = item.point.y - my
                    ii += i * i; jj += j * j; ij += i * j; ix += i * x; iy += i * y; jx += j * x; jy += j * y
                }
                let det = ii * jj - ij * ij
                // Copies in a single row leave the other direction open.
                guard det > 0.01 else { return false }
                first = CGPoint(x: (ix * jj - jx * ij) / det, y: (iy * jj - jy * ij) / det)
                second = CGPoint(x: (jx * ii - ix * ij) / det, y: (jy * ii - iy * ij) / det)
                origin = CGPoint(x: mx - mi * first.x - mj * second.x, y: my - mi * first.y - mj * second.y)
            }
            return true
        }

        func points(in corners: [CGPoint]) -> [CGPoint] {
            let det = first.x * second.y - first.y * second.x
            guard abs(det) > 100 else { return [] }
            let places = corners.map { corner -> (i: CGFloat, j: CGFloat) in
                let x = corner.x - origin.x, y = corner.y - origin.y
                return ((x * second.y - y * second.x) / det, (first.x * y - first.y * x) / det)
            }
            let i = Int(places.map(\.i).min()!.rounded(.down))...Int(places.map(\.i).max()!.rounded(.up))
            let j = Int(places.map(\.j).min()!.rounded(.down))...Int(places.map(\.j).max()!.rounded(.up))
            guard i.count * j.count <= 20_000 else { return [] }
            return i.flatMap { a in
                j.map { b in
                    CGPoint(x: origin.x + CGFloat(a) * first.x + CGFloat(b) * second.x,
                            y: origin.y + CGFloat(a) * first.y + CGFloat(b) * second.y)
                }
            }
        }
    }

    // MARK: Very faint marks

    /// Keeps only small differences from the background and makes them strong.
    /// Black content disappears, a hardly visible watermark becomes readable.
    static func revealed(_ pixels: Luminance, limit: Int, zoom: CGFloat) -> CGImage? {
        let width = pixels.width, height = pixels.height, block = 48
        var output = [UInt8](repeating: 255, count: width * height)
        for top in stride(from: 0, to: height, by: block) {
            for left in stride(from: 0, to: width, by: block) {
                let rows = top..<min(height, top + block), columns = left..<min(width, left + block)
                var counts = [Int](repeating: 0, count: 256)
                for y in rows { for x in columns { counts[Int(pixels.pixels[y * width + x])] += 1 } }
                let background = counts.indices.max { counts[$0] < counts[$1] }!
                for y in rows {
                    for x in columns {
                        let difference = abs(Int(pixels.pixels[y * width + x]) - background)
                        if difference > 0, difference <= limit { output[y * width + x] = UInt8(max(0, 255 - difference * 24)) }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(output) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let size = CGRect(x: 0, y: 0, width: max(1, Int(CGFloat(width) * zoom)), height: max(1, Int(CGFloat(height) * zoom)))
        guard zoom < 1, let context = try? Renderer.bitmap(width: Int(size.width), height: Int(size.height)) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: size)
        return context.makeImage()
    }
}

extension Watermark.Line {
    var rect: CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
}
