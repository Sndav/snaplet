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
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .microQR]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { result in
            let rect = pixels(result.boundingBox, in: image.pixelBounds)
            guard !rect.isEmpty else { return nil }
            return CodeResult(rect: rect, payload: result.payloadStringValue)
        }
    }

    static func text(in image: CGImage, options: TextOptions) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = options.language.identifiers
        request.usesLanguageCorrection = options.correctWords
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: options.keepLines ? "\n" : " ")
    }

    static func masks(in image: CGImage, kinds: Set<PrivacyKind>) throws -> [CGRect] {
        let bounds = image.pixelBounds
        let wantsQR = kinds.contains(.qr)
        let wantsText = !kinds.subtracting([.qr]).isEmpty
        guard wantsQR || wantsText else { return [] }

        var requests: [VNRequest] = []
        let qrRequest: VNDetectBarcodesRequest?
        if wantsQR {
            let req = VNDetectBarcodesRequest()
            req.symbologies = [.qr, .microQR]
            requests.append(req)
            qrRequest = req
        } else {
            qrRequest = nil
        }

        let textRequest: VNRecognizeTextRequest?
        if wantsText {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["zh-Hans", "en-US"]
            req.usesLanguageCorrection = false
            requests.append(req)
            textRequest = req
        } else {
            textRequest = nil
        }

        // Single VNImageRequestHandler pass shares one CVPixelBuffer upload for QR + OCR.
        try VNImageRequestHandler(cgImage: image).perform(requests)
        try Task.checkCancellation()

        var regions: [CGRect] = []
        if let results = qrRequest?.results {
            for item in results {
                let rect = pixels(item.boundingBox, in: bounds)
                guard !rect.isEmpty else { continue }
                regions.append(rect.expanded(5).integral.intersection(bounds))
            }
        }

        if let results = textRequest?.results {
            let matcher = try SensitiveMatcher(kinds: kinds)
            for observation in results {
                try Task.checkCancellation()
                guard let candidate = observation.topCandidates(1).first else { continue }
                for range in matcher.matches(in: candidate.string) {
                    let normalized: CGRect
                    do {
                        normalized = try candidate.boundingBox(for: range)?.boundingBox ?? observation.boundingBox
                    } catch {
                        normalized = observation.boundingBox
                    }
                    let area = pixels(normalized, in: bounds)
                    guard !area.isEmpty else { continue }
                    let padded = area.expanded(max(4, area.height * 0.2)).integral.intersection(bounds)
                    if !regions.contains(where: { $0.contains(padded) }) {
                        regions.append(padded)
                    }
                }
            }
        }
        return regions
    }
}
