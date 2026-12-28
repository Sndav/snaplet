import AppKit
import CoreGraphics
import Foundation

struct RecordingSpec: Equatable, Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let sourceRect: CGRect
    let backingScale: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int
    let fps: Int
    let codec: RecordCodec
    let bitrate: Int
    let includeCursor: Bool
    let showClicks: Bool
    let captureAudio: Bool
}

struct RecordingOutput: Sendable {
    let url: URL
    let duration: TimeInterval
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSize: Int64
    let isTemporary: Bool
}

enum RecordingError: LocalizedError {
    case missingDisplay
    case areaTooSmall
    case denied
    case tooShort
    case startFailed(String)
    case finishFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDisplay: return L10n.Errors.recordMissingDisplay
        case .areaTooSmall: return L10n.Record.areaTooSmall
        case .denied: return L10n.Errors.captureDenied
        case .tooShort: return L10n.Record.tooShort
        case .startFailed(let detail):
            return detail.isEmpty ? L10n.Errors.recordStartFailed : detail
        case .finishFailed(let detail):
            return detail.isEmpty ? L10n.Errors.recordFinishFailed : detail
        }
    }
}

enum RecordingGeometry {
    static let minimumSidePoints: CGFloat = 16

    /// Clamps and rounds a display-local top-left-origin rect in points for ScreenCaptureKit `sourceRect`.
    static func normalizedSourceRect(_ rect: CGRect, in displaySize: CGSize,
                                     minSide: CGFloat = minimumSidePoints) -> CGRect? {
        guard displaySize.width >= minSide, displaySize.height >= minSide else { return nil }
        let bounds = CGRect(origin: .zero, size: displaySize)
        let clipped = rect.standardized.intersection(bounds)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        let rounded = CGRect(
            x: floor(clipped.minX),
            y: floor(clipped.minY),
            width: min(displaySize.width - floor(clipped.minX), ceil(clipped.width)),
            height: min(displaySize.height - floor(clipped.minY), ceil(clipped.height))
        ).intersection(bounds)
        guard rounded.width >= minSide, rounded.height >= minSide else { return nil }
        return rounded
    }

    /// Converts a display-local top-left-origin rect (points) into AppKit global screen coordinates (bottom-left origin).
    static func appKitScreenRect(localRect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.minX + localRect.minX,
            y: screenFrame.maxY - localRect.maxY,
            width: localRect.width,
            height: localRect.height
        )
    }

    /// Computes encoder-safe even pixel dimensions scaled for Retina while staying within codec limits.
    static func outputPixelSize(for sourceRect: CGRect, backingScale: CGFloat,
                                codec: RecordCodec) -> (width: Int, height: Int) {
        let scale = max(1, backingScale)
        var rawWidth = sourceRect.width * scale
        var rawHeight = sourceRect.height * scale

        let maxSide: CGFloat = codec == .hevc ? 7680 : 4096
        let maxHeight: CGFloat = codec == .hevc ? 4320 : 2304
        let maxPixels: CGFloat = codec == .hevc ? (7680 * 4320) : (4096 * 2304)

        var shrink: CGFloat = 1
        if rawWidth > maxSide { shrink = min(shrink, maxSide / rawWidth) }
        if rawHeight > maxHeight { shrink = min(shrink, maxHeight / rawHeight) }
        if rawWidth * rawHeight > maxPixels {
            shrink = min(shrink, sqrt(maxPixels / (rawWidth * rawHeight)))
        }
        rawWidth *= shrink
        rawHeight *= shrink

        let evenWidth = max(16, (Int(rawWidth.rounded()) & ~1))
        let evenHeight = max(16, (Int(rawHeight.rounded()) & ~1))
        return (evenWidth, evenHeight)
    }

    static func recommendedBitrate(width: Int, height: Int, fps: Int, codec: RecordCodec) -> Int {
        let pixels = Double(max(16, width) * max(16, height))
        let frameRate = Double(max(15, fps))
        let factor = codec == .hevc ? 0.11 : 0.16
        let ceiling = codec == .hevc ? 20_000_000 : 25_000_000
        let raw = Int((pixels * frameRate * factor).rounded())
        return max(1_500_000, min(ceiling, raw))
    }

    static func makeSpec(displayID: CGDirectDisplayID,
                         screenFrame: CGRect,
                         backingScale: CGFloat,
                         localRect: CGRect,
                         options: RecordOptions) throws -> RecordingSpec {
        guard let sourceRect = normalizedSourceRect(localRect, in: screenFrame.size) else {
            throw RecordingError.areaTooSmall
        }
        let pixels = outputPixelSize(for: sourceRect, backingScale: backingScale, codec: options.codec)
        let fps = [30, 60].contains(options.fps) ? options.fps : 30
        let bitrate = recommendedBitrate(width: pixels.width, height: pixels.height, fps: fps, codec: options.codec)
        return RecordingSpec(
            displayID: displayID,
            screenFrame: screenFrame,
            sourceRect: sourceRect,
            backingScale: backingScale,
            pixelWidth: pixels.width,
            pixelHeight: pixels.height,
            fps: fps,
            codec: options.codec,
            bitrate: bitrate,
            includeCursor: options.includeCursor,
            showClicks: options.showClicks,
            captureAudio: options.captureAudio
        )
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func defaultFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Snaplet-\(formatter.string(from: date)).mp4"
    }

    static func uniqueOutputURL(in directory: URL, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let baseName = defaultFilename(date: date).replacingOccurrences(of: ".mp4", with: "")
        var candidate = directory.appendingPathComponent("\(baseName).mp4")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(suffix).mp4")
            suffix += 1
        }
        return candidate
    }

    static func temporaryOutputURL(date: Date = Date()) -> URL {
        let base = defaultFilename(date: date).replacingOccurrences(of: ".mp4", with: "")
        let token = UUID().uuidString.prefix(6)
        return FileManager.default.temporaryDirectory.appendingPathComponent("\(base)-\(token).mp4")
    }

    /// Returns visible layer-0 window frames in display-local top-left-origin points.
    static func windowRects(for displayID: CGDirectDisplayID) -> [CGRect] {
        let displayBounds = CGDisplayBounds(displayID)
        guard displayBounds.width > 0, displayBounds.height > 0 else { return [] }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        guard let entries = list as? [[CFString: Any]] else { return [] }
        let localBounds = CGRect(origin: .zero, size: displayBounds.size)
        return entries.compactMap { entry in
            guard let layer = entry[kCGWindowLayer] as? Int, layer == 0,
                  let alpha = entry[kCGWindowAlpha] as? Double, alpha > 0,
                  let dictionary = entry[kCGWindowBounds] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary),
                  rect.width >= 24, rect.height >= 24 else { return nil }
            let clipped = rect.intersection(displayBounds)
            guard !clipped.isNull, !clipped.isEmpty else { return nil }
            return clipped.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
                .integral
                .intersection(localBounds)
        }
    }
}
