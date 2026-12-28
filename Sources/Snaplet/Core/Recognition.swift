import Foundation
import Vision

enum PrivacyKind: String, CaseIterable {
    case phone, email, identity, card, qr

    var title: String {
        switch self {
        case .phone: return L10n.Privacy.phone
        case .email: return L10n.Privacy.email
        case .identity: return L10n.Privacy.identity
        case .card: return L10n.Privacy.card
        case .qr: return L10n.Privacy.qr
        }
    }

    var symbol: String {
        switch self {
        case .phone: return "phone"
        case .email: return "envelope"
        case .identity: return "person.text.rectangle"
        case .card: return "creditcard"
        case .qr: return "qrcode"
        }
    }

    // Chinese mobile and ID formats. OCR often inserts spaces between groups.
    var pattern: String? {
        switch self {
        case .phone:
            return #"(?<!\d)(?:\+?86[ -]?)?1[3-9](?:[ -]?\d){9}(?!\d)"#
        case .email:
            return #"[A-Za-z0-9._%+\-]+\s*[@＠]\s*[A-Za-z0-9\-]+(?:\s*[.．]\s*[A-Za-z0-9\-]+)+"#
        case .identity:
            return #"(?<!\d)[1-9](?: ?\d){5} ?(?:18|19|20)(?: ?\d){9} ?[\dXx](?!\d)"#
        case .card:
            return #"(?<!\d)[3-6](?:[ -]?\d){12,18}(?!\d)"#
        case .qr:
            return nil
        }
    }
}

struct CodeResult {
    let rect: CGRect
    let payload: String?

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

struct SensitiveMatcher {
    private static let compiled: [PrivacyKind: NSRegularExpression] = {
        var map: [PrivacyKind: NSRegularExpression] = [:]
        for kind in PrivacyKind.allCases {
            if let pattern = kind.pattern, let regex = try? NSRegularExpression(pattern: pattern) {
                map[kind] = regex
            }
        }
        return map
    }()

    private let patterns: [NSRegularExpression]

    init(kinds: Set<PrivacyKind>) throws {
        patterns = kinds.compactMap { Self.compiled[$0] }
    }

    func matches(in text: String) -> [Range<String.Index>] {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let results = patterns.flatMap { pattern in
            pattern.matches(in: text, range: fullRange).compactMap { Range($0.range, in: text) }
        }
        // A single ID may also resemble a card number.
        var merged: [Range<String.Index>] = []
        for range in results.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, last.overlaps(range) {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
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

    static func masks(in image: CGImage, kinds: Set<PrivacyKind>) throws -> [CGRect] {
        let bounds = image.pixelBounds
        let wantsQR = kinds.contains(.qr)
        let wantsText = !kinds.subtracting([.qr]).isEmpty
        guard wantsQR || wantsText else { return [] }

        let textRequest = wantsText ? VNRecognizeTextRequest() : nil
        textRequest?.recognitionLevel = .accurate
        textRequest?.recognitionLanguages = ["zh-Hans", "en-US"]
        textRequest?.usesLanguageCorrection = false

        let found = try scan(image, codes: wantsQR ? codeRequest() : nil, text: textRequest)
        try Task.checkCancellation()

        var regions = found.codes.map { $0.rect.expanded(5).integral.intersection(bounds) }
        let matcher = try SensitiveMatcher(kinds: kinds)
        // Every reading counts here, also a second one of the same line: strips
        // may disagree, and hiding too much is safer than missing a number.
        for line in found.lines {
            try Task.checkCancellation()
            for range in matcher.matches(in: line.text.string) {
                let normalized = (try? line.text.boundingBox(for: range))?.boundingBox
                let area = normalized.map { pixels($0, in: line.strip) } ?? line.rect
                guard !area.isEmpty else { continue }
                var padded = area.expanded(max(4, area.height * 0.2)).integral.intersection(bounds)
                if regions.contains(where: { $0.contains(padded) }) { continue }
                regions.removeAll { region in
                    guard isSame(region, padded) else { return false }
                    padded = padded.union(region)
                    return true
                }
                regions.append(padded)
            }
        }
        return regions
    }

    // MARK: Long images

    private struct Line {
        let rect: CGRect
        let text: VNRecognizedText
        let strip: CGRect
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
                             text textRequest: VNRecognizeTextRequest?) throws
        -> (codes: [CodeResult], lines: [Line]) {
        let bounds = image.pixelBounds
        // The overlap is the largest line or code that no cut can split.
        let textStrips = strips(of: bounds, height: 1200, overlap: 240)
        let codeStrips = strips(of: bounds, height: 2400, overlap: 1200)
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
                    codes.append(CodeResult(rect: rect, payload: result.payloadStringValue))
                }
            }
            if let textRequest, requests.contains(textRequest) {
                for result in textRequest.results ?? [] {
                    guard let text = result.topCandidates(1).first else { continue }
                    lines.append(Line(rect: pixels(result.boundingBox, in: area), text: text, strip: area))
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
