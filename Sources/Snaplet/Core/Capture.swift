import AppKit
@preconcurrency import ScreenCaptureKit

struct ScreenShot {
    let screen: NSScreen
    let image: CGImage
    let windows: [CGRect]
}

enum CaptureError: LocalizedError {
    case missingDisplay
    case denied

    var errorDescription: String? {
        switch self {
        case .missingDisplay: return L10n.Errors.missingDisplay
        case .denied: return L10n.Errors.captureDenied
        }
    }
}

extension NSScreen {
    static var underCursor: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }

    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum Capture {
    @MainActor private static var filterCache: [CGDirectDisplayID: SCContentFilter] = [:]

    @MainActor
    static func invalidateCache() {
        filterCache.removeAll()
    }

    @MainActor
    static func screens(scan: Bool, options: Options) async throws -> [ScreenShot] {
        do {
            return try await captureDisplays(scan: scan, options: options)
        } catch let error as NSError where error.domain == SCStreamErrorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue {
            invalidateCache()
            throw CaptureError.denied
        } catch {
            // If cached filters became stale (e.g. display reconfiguration), clear and retry once.
            if !filterCache.isEmpty {
                invalidateCache()
                do {
                    return try await captureDisplays(scan: scan, options: options)
                } catch let retryError as NSError where retryError.domain == SCStreamErrorDomain
                    && retryError.code == SCStreamError.Code.userDeclined.rawValue {
                    throw CaptureError.denied
                }
            }
            throw error
        }
    }

    @MainActor
    private static func captureDisplays(scan: Bool, options: Options) async throws -> [ScreenShot] {
        let targets = scan ? [NSScreen.underCursor].compactMap { $0 } : NSScreen.screens
        guard !targets.isEmpty else { throw CaptureError.missingDisplay }

        let skipWindowList = scan || !options.windowSelection
        async let orderedWindows: [CGRect] = skipWindowList ? [] : Task.detached(priority: .userInitiated) {
            windowFrames()
        }.value

        let targetIDs = try targets.map { screen -> CGDirectDisplayID in
            guard let id = screen.displayID else { throw CaptureError.missingDisplay }
            return id
        }

        // Skip the slow SCShareableContent IPC query whenever display filters are already warm.
        if !targetIDs.allSatisfy({ filterCache[$0] != nil }) {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            for display in content.displays {
                filterCache[display.displayID] = SCContentFilter(display: display, excludingWindows: [])
            }
        }

        var jobs: [(Int, SCContentFilter, SCStreamConfiguration)] = []
        jobs.reserveCapacity(targets.count)
        for (index, screen) in targets.enumerated() {
            try Task.checkCancellation()
            let id = targetIDs[index]
            guard let filter = filterCache[id] else { throw CaptureError.missingDisplay }
            let config = SCStreamConfiguration()
            config.width = Int((screen.frame.width * screen.backingScaleFactor).rounded())
            config.height = Int((screen.frame.height * screen.backingScaleFactor).rounded())
            try CGImage.validate(width: config.width, height: config.height)
            config.showsCursor = !scan && options.includeCursor
            config.captureResolution = .best
            jobs.append((index, filter, config))
        }

        // Capture all displays concurrently off the main thread while window list finishes.
        let capturedImages: [(Int, CGImage)] = try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (index, filter, config) in jobs {
                group.addTask { @MainActor @Sendable in
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return (index, image)
                }
            }
            var results: [(Int, CGImage)] = []
            results.reserveCapacity(jobs.count)
            for try await pair in group {
                results.append(pair)
            }
            return results
        }

        let windows = await orderedWindows
        return capturedImages.map { index, image in
            let screen = targets[index]
            let displayBounds = CGDisplayBounds(targetIDs[index])
            let rects = windows.compactMap { rect in
                localWindow(rect, display: displayBounds, pixels: image.pixelBounds)
            }
            return ScreenShot(screen: screen, image: image, windows: rects)
        }
    }

    @MainActor
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func localWindow(_ rect: CGRect, display: CGRect, pixels: CGRect) -> CGRect? {
        let clipped = rect.intersection(display)
        guard !clipped.isEmpty, display.width > 0, display.height > 0 else { return nil }
        let local = clipped.offsetBy(dx: -display.minX, dy: -display.minY)
        let transform = CGAffineTransform(scaleX: pixels.width / display.width, y: pixels.height / display.height)
        return local.applying(transform).integral.intersection(pixels)
    }

    // Front-to-back order relative to the top left of the primary display.
    private static func windowFrames() -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        guard let entries = list as? [[CFString: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let layer = entry[kCGWindowLayer] as? Int, layer == 0,
                  let alpha = entry[kCGWindowAlpha] as? Double, alpha > 0,
                  let dictionary = entry[kCGWindowBounds] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dictionary),
                  rect.width >= 24, rect.height >= 24 else { return nil }
            return rect
        }
    }
}
