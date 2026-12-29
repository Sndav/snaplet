import Foundation
import Vision

struct CodeResult {
    let rect: CGRect
    let payload: String?
    var turned: Region?

    var region: Region { turned ?? Region(rect) }

    var webURL: URL? {
        guard let payload,
              !payload.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: payload, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }
}

enum Recognition {
    static func pixels(_ normalized: CGRect, in bounds: CGRect) -> CGRect {
        let rect = CGRect(x: bounds.minX + normalized.minX * bounds.width,
                          y: bounds.minY + (1 - normalized.maxY) * bounds.height,
                          width: normalized.width * bounds.width, height: normalized.height * bounds.height)
        return rect.integral.intersection(bounds)
    }

    static func codes(in image: CGImage) throws -> [CodeResult] {
        try scan(image, codes: codeRequest(), text: nil).codes
    }

    static func text(in image: CGImage, options: TextOptions) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = options.language.identifiers
        request.usesLanguageCorrection = options.correctWords
        let lines = try scan(image, codes: nil, text: request).lines
        try Task.checkCancellation()
        return unique(lines).map(\.text.string).joined(separator: options.keepLines ? "\n" : " ")
    }

    struct Redaction {
        var content: [Region] = []
        var watermark: [Region] = []
        var all: [Region] { content + watermark }
    }

    static func masks(in image: CGImage, kinds: Set<PrivacyKind>) throws -> Redaction {
        try masks(in: image, kinds: kinds, step: .whole)
    }

    /// Rows, columns and character boxes only exist along the text. A tilted
    /// picture, or a tilted part, is therefore turned level and read again.
    private enum Step { case whole, levelled, part }

    private static func masks(in image: CGImage, kinds: Set<PrivacyKind>, step: Step) throws -> Redaction {
        let bounds = image.pixelBounds
        let wantsQR = kinds.contains(.qr)
        let wantsText = !kinds.subtracting([.qr]).isEmpty
        guard wantsQR || wantsText else { return Redaction() }

        let tiles = tiles(of: bounds)
        let found = try scan(image, codes: wantsQR ? codeRequest() : nil, text: wantsText ? textRequest() : nil,
                             in: tiles.map(\.area))
        try Task.checkCancellation()
        if step == .whole {
            let angle = try direction(of: found.lines, in: image)
            if angle != 0 {
                return try levelled(image, covered(bounds, along: angle), angle: angle, lines: found.lines, kinds: kinds, step: .levelled)
            }
        }

        var result = Redaction(content: found.codes.map { $0.region.expanded(5) })
        var lines = found.lines
        if kinds.contains(.watermark) {
            let watermark = try watermark(in: image, lines: lines)
            result.watermark = watermark.regions
            lines = lines.indices.filter { !watermark.lines.contains($0) }.map { lines[$0] }
        }

        // Every reading counts here, also the less likely ones and a second one
        // of the same line: hiding too much is safer than missing a number.
        let matcher = SensitiveMatcher(kinds: kinds)
        var areas: [CGRect] = []
        var runs: [TextRun] = []
        for line in lines where abs(line.angle) < level {
            try Task.checkCancellation()
            for (index, text) in line.readings.enumerated() {
                let run = run(of: text, in: line)
                areas += matcher.hits(in: run.text).map { run.area($0.range) }
                // Text inside an overlap was read twice; each half keeps its own.
                guard index == 0, let core = tiles.first(where: { $0.area == line.strip })?.core,
                      (core.minY..<core.maxY).contains(line.rect.midY) else { continue }
                let isOwn = { (box: CGRect) in (core.minX..<core.maxX).contains(box.midX) }
                if let first = run.boxes.firstIndex(where: isOwn), let last = run.boxes.lastIndex(where: isOwn) {
                    runs.append(run[first..<last + 1])
                }
            }
        }
        areas += try SensitiveLayout(runs).areas(for: matcher)
        var content = merged(areas).map { Region($0.integral.intersection(bounds)) }

        if step != .part {
            for group in groups(of: lines.filter { abs($0.angle) >= level }) {
                try Task.checkCancellation()
                let part = try levelled(image, group.area, angle: group.angle, lines: group.lines,
                                        kinds: kinds.subtracting([.qr, .watermark]), step: .part)
                // Vision reports a short tilted word as level: the turned block replaces it.
                content.removeAll { block in part.content.contains { $0.contains(block.center) } }
                content += part.content
            }
        }
        result.content += content
        return result
    }

    /// Reads the part of the picture around the centre of `area`, turned by `-angle`.
    private static func levelled(_ image: CGImage, _ area: CGRect, angle: CGFloat, lines: [Line],
                                 kinds: Set<PrivacyKind>, step: Step) throws -> Redaction {
        // Turning softens small text; twice the size keeps it readable. A turned
        // long screenshot is reduced until it is a valid bitmap.
        let height = lines.map(\.size.height).sorted()[lines.count / 2]
        let zoom = min(height < 24 ? 2 : 1, CGFloat(CGImage.maximumSide - 1) / max(area.width, area.height),
                       sqrt(CGFloat(CGImage.maximumPixels) * 0.99 / (area.width * area.height)))
        let size = CGSize(width: (area.width * zoom).rounded(.up), height: (area.height * zoom).rounded(.up))
        let context = try Renderer.bitmap(width: Int(size.width), height: Int(size.height))
        context.interpolationQuality = .high
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.rotate(by: angle)
        context.scaleBy(x: zoom, y: zoom)
        context.translateBy(x: -area.midX, y: area.midY - CGFloat(image.height))
        context.draw(image, in: image.pixelBounds)
        guard let level = context.makeImage() else { throw PictureError.allocation }
        let bounds = image.pixelBounds
        let restore = { (region: Region) -> Region? in
            let offset = CGPoint(x: (region.center.x - size.width / 2) / zoom, y: (region.center.y - size.height / 2) / zoom).turned(by: angle)
            let width = region.rect.width / zoom, height = region.rect.height / zoom
            var result = Region(CGRect(x: area.midX + offset.x - width / 2, y: area.midY + offset.y - height / 2,
                                       width: width, height: height), angle: region.angle + angle)
            if result.angle == 0 { result.rect = result.rect.integral.intersection(bounds) }
            return result.bounds.intersects(bounds) ? result : nil
        }
        let found = try masks(in: level, kinds: kinds, step: step)
        return Redaction(content: found.content.compactMap(restore), watermark: found.watermark.compactMap(restore))
    }

    private static func merged(_ areas: [CGRect]) -> [CGRect] {
        var regions: [CGRect] = []
        for area in areas where !area.isEmpty {
            var padded = area.expanded(max(4, area.height * 0.2))
            if regions.contains(where: { $0.contains(padded) }) { continue }
            regions.removeAll { region in
                guard isSame(region, padded) else { return false }
                padded = padded.union(region)
                return true
            }
            regions.append(padded)
        }
        return regions
    }

    private static func textRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        return request
    }

    private static func watermark(in image: CGImage, lines: [Line]) throws -> Watermark {
        let pixels = try Luminance(image)
        func marks(_ lines: [Line], zoom: CGFloat = 1) -> [Watermark.Line] {
            lines.map { line in
                Watermark.Line(text: line.text.string, center: CGPoint(x: line.center.x / zoom, y: line.center.y / zoom),
                               size: CGSize(width: line.size.width / zoom, height: line.size.height / zoom), angle: line.angle)
            }
        }
        let visible = Watermark(pixels, lines: marks(lines))
        if visible.isComplete { return visible }

        // Content covers copies, and on a 1x screen a mark below about 5% is too
        // faint for OCR. Without the content they become readable, also when the
        // picture is reduced: first the faint marks only, then stronger ones.
        var best = visible
        let zoom = min(1, 1600 / CGFloat(image.width))
        for limit in [24, 44] {
            try Task.checkCancellation()
            guard let revealed = Watermark.revealed(pixels, limit: limit, zoom: zoom) else { continue }
            let found = try scan(revealed, codes: nil, text: textRequest()).lines
            let result = Watermark(pixels, lines: marks(found, zoom: zoom), length: 4)
            if result.regions.count > best.regions.count { best = result }
            if result.isComplete { break }
        }
        guard best.regions.count > visible.regions.count else { return visible }
        let covered = lines.indices.filter { index in
            abs(lines[index].angle) >= level && best.regions.contains { $0.contains(lines[index].center) }
        }
        return Watermark(regions: best.regions, lines: visible.lines.union(covered))
    }

    private static func run(of text: VNRecognizedText, in line: Line) -> TextRun {
        let string = text.string
        let step = line.rect.width / CGFloat(max(1, string.count))
        let boxes = string.indices.enumerated().map { offset, index in
            if let box = try? text.boundingBox(for: index..<string.index(after: index)), !box.boundingBox.isEmpty {
                return pixels(box.boundingBox, in: line.strip)
            }
            return CGRect(x: line.rect.minX + CGFloat(offset) * step, y: line.rect.minY, width: step, height: line.rect.height)
        }
        return TextRun(text: Array(string), boxes: boxes)
    }

    // MARK: Direction

    /// The size that holds all of `bounds` after a turn, around the same centre.
    private static func covered(_ bounds: CGRect, along angle: CGFloat) -> CGRect {
        let width = (abs(bounds.width * cos(angle)) + abs(bounds.height * sin(angle))).rounded()
        let height = (abs(bounds.width * sin(angle)) + abs(bounds.height * cos(angle))).rounded()
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    /// Up to about 4° the upright box of a line still fits it.
    private static let level: CGFloat = 0.07

    /// The angle of most text in the picture, 0 when it is level.
    private static func direction(of lines: [Line], in image: CGImage) throws -> CGFloat {
        // Vision measures long lines only. The copies of a watermark count once.
        var seen: Set<String> = []
        let long = lines.filter { $0.size.width > $0.size.height * 4 && seen.insert($0.text.string).inserted }
        func weight(_ lines: [Line]) -> CGFloat { lines.reduce(0) { $0 + $1.size.width } }
        let groups = groups(of: long)
        guard let main = groups.max(by: { weight($0.lines) < weight($1.lines) }) else { return 0 }
        if abs(main.angle) < 0.11 {
            // Even then it reports many lines of a slightly tilted picture as level.
            let tilted = long.filter { (0.013..<0.11).contains(abs($0.angle)) }
            guard weight(tilted) > weight(long) * 0.05 else { return 0 }
            let skew = try Luminance(image, side: 1200).skew()
            return abs(skew) < 0.008 ? 0 : skew
        }
        return weight(main.lines) > weight(long.filter { abs($0.angle) < level }) * 2 ? main.angle : 0
    }

    /// Lines with the same direction and the area they cover along it, around
    /// its centre in the picture.
    private static func groups(of lines: [Line]) -> [(angle: CGFloat, area: CGRect, lines: [Line])] {
        var groups: [(angle: CGFloat, weight: CGFloat, lines: [Line])] = []
        for line in lines.sorted(by: { $0.size.width > $1.size.width }) {
            if let index = groups.firstIndex(where: { abs(remainder($0.angle - line.angle, 2 * .pi)) < level }) {
                groups[index].weight += line.size.width
                groups[index].angle += remainder(line.angle - groups[index].angle, 2 * .pi) * line.size.width / groups[index].weight
                groups[index].lines.append(line)
            } else {
                groups.append((line.angle, line.size.width, [line]))
            }
        }
        return groups.map { group in
            let covered = group.lines.reduce(CGRect.null) { area, line in
                let center = line.center.turned(by: -group.angle), margin = line.size.height * 3
                return area.union(CGRect(x: center.x - line.size.width / 2 - margin, y: center.y - line.size.height / 2 - margin,
                                         width: line.size.width + 2 * margin, height: line.size.height + 2 * margin))
            }
            let center = CGPoint(x: covered.midX, y: covered.midY).turned(by: group.angle)
            return (group.angle, CGRect(x: center.x - covered.width / 2, y: center.y - covered.height / 2,
                                        width: covered.width, height: covered.height), group.lines)
        }
    }

    private static func shape(of box: VNRectangleObservation, in area: CGRect) -> (center: CGPoint, size: CGSize, angle: CGFloat) {
        func point(_ point: CGPoint) -> CGPoint {
            CGPoint(x: area.minX + point.x * area.width, y: area.minY + (1 - point.y) * area.height)
        }
        let a = point(box.topLeft), b = point(box.topRight), c = point(box.bottomRight), d = point(box.bottomLeft)
        return (CGPoint(x: (a.x + b.x + c.x + d.x) / 4, y: (a.y + b.y + c.y + d.y) / 4),
                CGSize(width: (a.distance(to: b) + d.distance(to: c)) / 2, height: (a.distance(to: d) + b.distance(to: c)) / 2),
                atan2(b.y - a.y + c.y - d.y, b.x - a.x + c.x - d.x))
    }

    // MARK: Dense images

    /// Vision drops whole regions of a screen full of text, without an error:
    /// a 5120 × 2880 desktop lost up to 94% of its lines. Parts of this size
    /// stay complete. `core` divides the overlaps, so that no text counts twice.
    static func tiles(of bounds: CGRect) -> [(area: CGRect, core: CGRect)] {
        func spans(_ length: CGFloat, limit: CGFloat) -> [(area: Range<CGFloat>, core: Range<CGFloat>)] {
            let overlap: CGFloat = 160
            let count = max(1, ((length - overlap) / (limit - overlap)).rounded(.up))
            let step = (length - overlap) / count
            return (0..<Int(count)).map { index in
                let start = (CGFloat(index) * step).rounded(), next = (CGFloat(index + 1) * step).rounded()
                let isFirst = index == 0, isLast = index == Int(count) - 1
                return (start..<(isLast ? length : next + overlap),
                        (isFirst ? 0 : start + overlap / 2)..<(isLast ? length : next + overlap / 2))
            }
        }
        func rect(_ x: Range<CGFloat>, _ y: Range<CGFloat>) -> CGRect {
            CGRect(x: bounds.minX + x.lowerBound, y: bounds.minY + y.lowerBound,
                   width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
        }
        let columns = spans(bounds.width, limit: 1200)
        return spans(bounds.height, limit: 1000).flatMap { row in
            columns.map { (rect($0.area, row.area), rect($0.core, row.core)) }
        }
    }

    // MARK: Long images

    private struct Line {
        let rect: CGRect
        /// The most likely text first.
        let readings: [VNRecognizedText]
        let strip: CGRect
        /// The turned box: `rect` is only the upright one around it.
        let center: CGPoint
        let size: CGSize
        let angle: CGFloat

        var text: VNRecognizedText { readings[0] }
    }

    private static func codeRequest() -> VNDetectBarcodesRequest {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .microQR]
        return request
    }

    // Vision shrinks a picture before it searches it, so small text and codes
    // vanish from a long screenshot without an error. Long images are read in
    // strips instead. Whole screens (up to 3384 px tall) still take one pass.
    static func strips(of bounds: CGRect, height: CGFloat, overlap: CGFloat) -> [CGRect] {
        guard bounds.height > max(1500, min(bounds.width, 3400)) else { return [bounds] }
        return stride(from: 0, to: bounds.height - overlap, by: height - overlap).map { top in
            let y = max(0, min(top, bounds.height - height))
            return CGRect(x: bounds.minX, y: bounds.minY + y, width: bounds.width, height: height)
                .intersection(bounds)
        }
    }

    private static func scan(_ image: CGImage, codes codeRequest: VNDetectBarcodesRequest?,
                             text textRequest: VNRecognizeTextRequest?, in areas: [CGRect]? = nil) throws
        -> (codes: [CodeResult], lines: [Line]) {
        let bounds = image.pixelBounds
        // The overlap is the largest line or code that no cut can split.
        let textStrips = areas ?? strips(of: bounds, height: 1200, overlap: 240)
        var codeStrips = strips(of: bounds, height: 2400, overlap: 1200)
        // Small codes also vanish from a whole screen.
        if let areas, areas.count > 1 { codeStrips += areas }
        let passes: [(area: CGRect, requests: [VNRequest])]
        if textStrips.count == 1 {
            // One handler shares the CVPixelBuffer upload for QR + OCR.
            passes = [(bounds, [codeRequest, textRequest].compactMap { $0 })]
        } else {
            passes = (codeRequest.map { request in codeStrips.map { ($0, [request]) } } ?? [])
                + (textRequest.map { request in textStrips.map { ($0, [request]) } } ?? [])
        }

        var codes: [CodeResult] = []
        var lines: [Line] = []
        for (area, requests) in passes {
            try Task.checkCancellation()
            guard let part = area == bounds ? image : image.cropping(to: area) else { throw PictureError.allocation }
            try autoreleasepool { try VNImageRequestHandler(cgImage: part).perform(requests) }
            if let codeRequest, requests.contains(codeRequest) {
                for result in codeRequest.results ?? [] {
                    let rect = pixels(result.boundingBox, in: area)
                    guard !rect.isEmpty, area == bounds || !codes.contains(where: { isSame($0.rect, rect) }) else {
                        continue
                    }
                    let shape = shape(of: result, in: area)
                    // A code looks the same after a quarter turn.
                    let turn = remainder(shape.angle, .pi / 2)
                    let region = Region(CGRect(x: shape.center.x - shape.size.width / 2, y: shape.center.y - shape.size.height / 2,
                                               width: shape.size.width, height: shape.size.height), angle: turn)
                    codes.append(CodeResult(rect: rect, payload: result.payloadStringValue, turned: abs(turn) < 0.013 ? nil : region))
                }
            }
            if let textRequest, requests.contains(textRequest) {
                for result in textRequest.results ?? [] {
                    let readings = result.topCandidates(3)
                    guard !readings.isEmpty else { continue }
                    let shape = shape(of: result, in: area)
                    lines.append(Line(rect: pixels(result.boundingBox, in: area), readings: readings, strip: area,
                                      center: shape.center, size: shape.size, angle: shape.angle))
                }
            }
        }
        return (codes, lines)
    }

    // Lines inside an overlap are read twice. Keep the larger reading, because
    // a cut leaves the other one incomplete.
    private static func unique(_ lines: [Line]) -> [Line] {
        var kept: [Line] = []
        for line in lines {
            let same = kept.indices.filter { kept[$0].strip != line.strip && isSame(kept[$0].rect, line.rect) }
            guard let first = same.first else {
                kept.append(line)
                continue
            }
            let area = same.reduce(0) { $0 + kept[$1].rect.width * kept[$1].rect.height }
            guard line.rect.width * line.rect.height > area * 1.1 else { continue }
            kept[first] = line
            for index in same.dropFirst().reversed() { kept.remove(at: index) }
        }
        return kept
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        return !shared.isNull && shared.width * shared.height
            > 0.5 * min(a.width * a.height, b.width * b.height)
    }
}
