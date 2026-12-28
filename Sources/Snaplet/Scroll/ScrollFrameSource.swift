import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

struct ScrollProgress: Sendable {
    let width: Int
    let height: Int
    let preview: CGImage?
    let isLost: Bool
    let isFull: Bool
}

/// Streams one screen region and stitches it. All stitching state lives on `queue`.
final class ScrollFrameSource: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let displayID: CGDirectDisplayID
    private let sourceRect: CGRect
    private let previewSize: (width: Int, height: Int)
    private let width: Int
    private let height: Int
    private let queue = DispatchQueue(label: "local.sndav.Snaplet.scroll", qos: .userInteractive)
    private let onProgress: @Sendable (ScrollProgress) -> Void
    private let onStop: @Sendable (Error) -> Void
    private var stream: SCStream?

    private let stitcher: ScrollStitcher
    private var isLost = false
    private var isStopping = false
    private var publishedAt: TimeInterval = 0
    private var publishPending = false

    init(displayID: CGDirectDisplayID, sourceRect: CGRect, scale: CGFloat, previewSize: (width: Int, height: Int),
         onProgress: @escaping @Sendable (ScrollProgress) -> Void,
         onStop: @escaping @Sendable (Error) -> Void) {
        self.displayID = displayID
        self.sourceRect = sourceRect
        self.previewSize = previewSize
        self.onProgress = onProgress
        self.onStop = onStop
        width = Int((sourceRect.width * scale).rounded())
        height = Int((sourceRect.height * scale).rounded())
        stitcher = ScrollStitcher(width: width, height: height, scale: scale)
        super.init()
    }

    func start() async throws {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw CaptureError.missingDisplay
            }
            // Pins and our own controls stay in place while the page moves, so leave them out.
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = width
            config.height = height
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.showsCursor = false
            config.captureResolution = .best
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            self.stream = stream
            try await stream.startCapture()
        } catch let error as NSError where error.domain == SCStreamErrorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue {
            throw CaptureError.denied
        }
    }

    func cancel() async {
        await halt()
    }

    /// Stops the stream and returns everything captured so far, or nil without a single frame.
    func finish() async throws -> CGImage? {
        await halt()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    guard !self.stitcher.isEmpty else { return nil }
                    self.stitcher.trimOverscroll()
                    return try self.stitcher.image()
                })
            }
        }
    }

    private func halt() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.isStopping = true
                continuation.resume()
            }
        }
        // Fails when the system has already ended the stream, which is fine here.
        try? await stream?.stopCapture()
        stream = nil
    }

    // MARK: - Stream Callbacks

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !isStopping, CMSampleBufferIsValid(sampleBuffer),
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }

        let isFirst = stitcher.isEmpty
        let step = stitcher.add(base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
        let wasLost = isLost
        switch step {
        case .lost: isLost = true
        case .moved, .full, .still: isLost = false
        case .unsure: break
        }
        if step == .full {
            isStopping = true
            publish()
        } else if isFirst || isLost != wasLost {
            publish()
        } else if step != .lost && step != .unsure {
            publishSoon()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async {
            guard !self.isStopping else { return }
            self.isStopping = true
            self.onStop(error)
        }
    }

    /// Limits preview updates while making sure that the last frame is always shown.
    private func publishSoon() {
        let wait = publishedAt + 0.08 - ProcessInfo.processInfo.systemUptime
        if wait <= 0 {
            publish()
        } else if !publishPending {
            publishPending = true
            queue.asyncAfter(deadline: .now() + wait) {
                guard self.publishPending, !self.isStopping else { return }
                self.publish()
            }
        }
    }

    private func publish() {
        publishPending = false
        publishedAt = ProcessInfo.processInfo.systemUptime
        onProgress(ScrollProgress(
            width: width,
            height: stitcher.totalHeight,
            preview: stitcher.preview(width: previewSize.width, height: previewSize.height),
            isLost: isLost,
            isFull: stitcher.isFull
        ))
    }
}
