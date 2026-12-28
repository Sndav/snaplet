import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

/// Streams one screen region into a Live Photo movie. All mutable state lives on `queue`.
final class LiveRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let displayID: CGDirectDisplayID
    private let sourceRect: CGRect
    private let includeCursor: Bool
    private let size: (width: Int, height: Int)
    private let movie: LiveMovieWriter
    private let onProgress: @Sendable (Double) -> Void
    private let queue = DispatchQueue(label: "local.sndav.Snaplet.live", qos: .userInteractive)

    private var latest: CVPixelBuffer?
    private var timer: DispatchSourceTimer?
    private var startedAt: TimeInterval = 0
    private var lastIndex = -1
    private var outcome: Result<Void, Error>?
    private var waiting: CheckedContinuation<Void, Error>?

    init(displayID: CGDirectDisplayID, sourceRect: CGRect, scale: CGFloat, includeCursor: Bool,
         shot: LiveShot, files: LivePhotoFiles, onProgress: @escaping @Sendable (Double) -> Void) throws {
        self.displayID = displayID
        self.sourceRect = sourceRect
        self.includeCursor = includeCursor
        self.onProgress = onProgress
        size = RecordingGeometry.outputPixelSize(for: sourceRect, backingScale: scale, codec: .h264)
        movie = try LiveMovieWriter(files: files, width: size.width, height: size.height,
                                    marks: shot.marks(forWidth: size.width))
        super.init()
    }

    /// Returns when the movie is complete. Cancelling the task stops the stream.
    func record(excluding windowIDs: Set<CGWindowID>) async throws {
        var stream: SCStream?
        do {
            let started = try await start(excluding: windowIDs)
            stream = started
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        if let outcome = self.outcome {
                            continuation.resume(with: outcome)
                        } else {
                            self.waiting = continuation
                        }
                    }
                }
            } onCancel: {
                queue.async { self.end(.failure(CancellationError())) }
            }
            try? await started.stopCapture()
            try await movie.finish()
        } catch {
            try? await stream?.stopCapture()
            movie.cancel()
            if (error as NSError).domain == SCStreamErrorDomain,
               (error as NSError).code == SCStreamError.Code.userDeclined.rawValue {
                throw CaptureError.denied
            }
            throw error
        }
    }

    private func start(excluding windowIDs: Set<CGWindowID>) async throws -> SCStream {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.missingDisplay
        }
        let filter = SCContentFilter(display: display,
                                     excludingWindows: content.windows.filter { windowIDs.contains($0.windowID) })
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = size.width
        config.height = size.height
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        // The same color space as the still image, so that playback does not shift colors.
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(LiveMovieWriter.framesPerSecond))
        config.showsCursor = includeCursor
        config.queueDepth = 6
        config.captureResolution = .best
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        return stream
    }

    // MARK: - Queue

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, outcome == nil, CMSampleBufferIsValid(sampleBuffer),
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let frame = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        do {
            latest = try movie.annotated(frame)
        } catch {
            end(.failure(error))
            return
        }
        if timer == nil { startTimer() }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        queue.async { self.end(.failure(error)) }
    }

    /// The stream only delivers changes. A steady clock repeats the latest frame while nothing moves.
    private func startTimer() {
        startedAt = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Double(LiveMovieWriter.framesPerSecond), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        guard outcome == nil, let latest else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        let index = Int((elapsed * Double(LiveMovieWriter.framesPerSecond)).rounded())
        guard index < LiveMovieWriter.frameCount else {
            end(.success(()))
            return
        }
        guard index > lastIndex else { return }
        do {
            if try movie.append(latest, at: index) { lastIndex = index }
            onProgress(Double(index + 1) / Double(LiveMovieWriter.frameCount))
        } catch {
            end(.failure(error))
        }
    }

    private func end(_ result: Result<Void, Error>) {
        guard outcome == nil else { return }
        outcome = result
        timer?.cancel()
        timer = nil
        latest = nil
        waiting?.resume(with: result)
        waiting = nil
    }
}
