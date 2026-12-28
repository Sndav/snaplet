@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

/// Low-overhead ScreenCaptureKit + AVAssetWriter engine writing MP4 (H.264/HEVC + optional AAC system audio).
/// All writer & sample-buffer state is serialized onto `writerQueue`.
final class ScreenVideoRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let spec: RecordingSpec
    private let outputURL: URL
    private let isTemporary: Bool
    private let writerQueue = DispatchQueue(label: "local.sndav.Snaplet.record.writer", qos: .userInitiated)

    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?

    // All mutable fields below are exclusively read/written on `writerQueue`.
    private var isStopping = false
    private var isPaused = false
    private var sessionStarted = false
    private var sessionStartPTS: CMTime = .invalid
    private var lastVideoPTS: CMTime = .invalid
    private var lastAudioPTS: CMTime = .invalid
    private var lastVideoUptime: TimeInterval = 0
    private var pauseBeganUptime: TimeInterval = 0
    private var pausedSeconds: TimeInterval = 0
    private var writtenVideoFrames = 0
    private var lastPixelBuffer: CVPixelBuffer?
    private var streamFailure: Error?

    var onUnexpectedStop: (@Sendable (Error) -> Void)?

    init(spec: RecordingSpec, outputURL: URL, isTemporary: Bool) {
        self.spec = spec
        self.outputURL = outputURL
        self.isTemporary = isTemporary
        super.init()
    }

    func start(excludingWindowIDs: Set<CGWindowID>) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch let error as NSError where error.domain == SCStreamErrorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue {
            throw RecordingError.denied
        }

        guard let display = content.displays.first(where: { $0.displayID == spec.displayID }) else {
            throw RecordingError.missingDisplay
        }

        let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

        let config = SCStreamConfiguration()
        config.sourceRect = spec.sourceRect
        config.width = spec.pixelWidth
        config.height = spec.pixelHeight
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(spec.fps))
        config.showsCursor = spec.includeCursor
        if #available(macOS 15.0, *) {
            config.showMouseClicks = spec.includeCursor && spec.showClicks
        }
        config.queueDepth = 6
        config.captureResolution = .best
        config.capturesAudio = spec.captureAudio
        config.excludesCurrentProcessAudio = true
        if spec.captureAudio {
            config.sampleRate = 48_000
            config.channelCount = 2
        }

        try setupAssetWriter()

        let captureStream = SCStream(filter: filter, configuration: config, delegate: self)
        try captureStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writerQueue)
        if spec.captureAudio {
            try captureStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: writerQueue)
        }
        stream = captureStream

        do {
            try await captureStream.startCapture()
        } catch let error as NSError where error.domain == SCStreamErrorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue {
            await cleanupCancelledWriter()
            throw RecordingError.denied
        } catch {
            await cleanupCancelledWriter()
            throw RecordingError.startFailed(error.localizedDescription)
        }
    }

    func pause() {
        writerQueue.async { [weak self] in
            guard let self, !self.isStopping, !self.isPaused else { return }
            self.isPaused = true
            self.pauseBeganUptime = ProcessInfo.processInfo.systemUptime
        }
    }

    func resume() {
        writerQueue.async { [weak self] in
            guard let self, !self.isStopping, self.isPaused else { return }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - self.pauseBeganUptime)
            self.pausedSeconds += elapsed
            self.isPaused = false
        }
    }

    func stop() async throws -> RecordingOutput {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                if !self.isStopping {
                    self.isStopping = true
                }
                continuation.resume()
            }
        }

        if let captureStream = stream {
            try? await captureStream.stopCapture()
            stream = nil
        }

        return try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: RecordingError.finishFailed(""))
                    return
                }
                self.finalizeOnWriterQueue(continuation: continuation)
            }
        }
    }

    func cancel() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [weak self] in
                self?.isStopping = true
                continuation.resume()
            }
        }
        if let captureStream = stream {
            try? await captureStream.stopCapture()
            stream = nil
        }
        await cleanupCancelledWriter()
    }

    // MARK: - AVAssetWriter Setup

    private func setupAssetWriter() throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: spec.bitrate,
            AVVideoExpectedSourceFrameRateKey: spec.fps,
            AVVideoMaxKeyFrameIntervalKey: spec.fps * 2,
            AVVideoAllowFrameReorderingKey: false
        ]
        if spec.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: spec.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: spec.pixelWidth,
            AVVideoHeightKey: spec.pixelHeight,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: spec.pixelWidth,
            kCVPixelBufferHeightKey as String: spec.pixelHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        guard writer.canAdd(vInput) else {
            throw RecordingError.startFailed(L10n.Errors.recordStartFailed)
        }
        writer.add(vInput)

        var aInput: AVAssetWriterInput?
        if spec.captureAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ]
            let candidate = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            candidate.expectsMediaDataInRealTime = true
            if writer.canAdd(candidate) {
                writer.add(candidate)
                aInput = candidate
            }
        }

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? L10n.Errors.recordStartFailed
            throw RecordingError.startFailed(reason)
        }

        assetWriter = writer
        videoInput = vInput
        pixelBufferAdaptor = adaptor
        audioInput = aInput
    }

    private func cleanupCancelledWriter() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.lastPixelBuffer = nil
                self.assetWriter?.cancelWriting()
                self.assetWriter = nil
                self.videoInput = nil
                self.pixelBufferAdaptor = nil
                self.audioInput = nil
                try? FileManager.default.removeItem(at: self.outputURL)
                continuation.resume()
            }
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isStopping, !isPaused,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              let writer = assetWriter,
              writer.status == .writing else { return }

        switch type {
        case .screen:
            handleVideoSample(sampleBuffer, writer: writer)
        case .audio:
            handleAudioSample(sampleBuffer)
        default:
            break
        }
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer, writer: AVAssetWriter) {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRaw = attachments[SCStreamFrameInfo.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let vInput = videoInput,
              let adaptor = pixelBufferAdaptor else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, rawPTS.isNumeric else { return }

        let offset = CMTime(seconds: pausedSeconds, preferredTimescale: 600)
        let pts = pausedSeconds > 0 ? CMTimeSubtract(rawPTS, offset) : rawPTS

        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            sessionStartPTS = pts
        }

        if lastVideoPTS.isValid && CMTimeCompare(pts, lastVideoPTS) <= 0 {
            return
        }
        guard vInput.isReadyForMoreMediaData else { return }

        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            lastVideoPTS = pts
            lastVideoUptime = ProcessInfo.processInfo.systemUptime
            lastPixelBuffer = pixelBuffer
            writtenVideoFrames += 1
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard sessionStarted,
              let aInput = audioInput,
              aInput.isReadyForMoreMediaData,
              CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid, rawPTS.isNumeric else { return }

        let bufferToAppend: CMSampleBuffer
        let effectivePTS: CMTime
        if pausedSeconds > 0 {
            let offset = CMTime(seconds: pausedSeconds, preferredTimescale: 600)
            guard let retimed = Self.retimeSampleBuffer(sampleBuffer, subtracting: offset) else { return }
            bufferToAppend = retimed
            effectivePTS = CMSampleBufferGetPresentationTimeStamp(retimed)
        } else {
            bufferToAppend = sampleBuffer
            effectivePTS = rawPTS
        }

        guard CMTimeCompare(effectivePTS, sessionStartPTS) >= 0 else { return }
        if lastAudioPTS.isValid && CMTimeCompare(effectivePTS, lastAudioPTS) <= 0 {
            return
        }

        if aInput.append(bufferToAppend) {
            lastAudioPTS = effectivePTS
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        writerQueue.async { [weak self] in
            guard let self, !self.isStopping else { return }
            self.streamFailure = error
            self.isStopping = true
            let callback = self.onUnexpectedStop
            DispatchQueue.main.async {
                callback?(error)
            }
        }
    }

    // MARK: - Finalize

    private func finalizeOnWriterQueue(continuation: CheckedContinuation<RecordingOutput, Error>) {
        guard let writer = assetWriter else {
            try? FileManager.default.removeItem(at: outputURL)
            continuation.resume(throwing: RecordingError.finishFailed(""))
            return
        }

        guard sessionStarted, writtenVideoFrames > 0, lastVideoPTS.isValid, sessionStartPTS.isValid else {
            lastPixelBuffer = nil
            writer.cancelWriting()
            clearWriterRefs()
            try? FileManager.default.removeItem(at: outputURL)
            continuation.resume(throwing: RecordingError.tooShort)
            return
        }

        let holdReferenceUptime = isPaused ? pauseBeganUptime : ProcessInfo.processInfo.systemUptime
        let extraSeconds = min(3600, max(0, holdReferenceUptime - lastVideoUptime))
        var endPTS = lastVideoPTS
        if extraSeconds >= 0.05,
           let lastPixelBuffer,
           let vInput = videoInput,
           let adaptor = pixelBufferAdaptor,
           writer.status == .writing,
           vInput.isReadyForMoreMediaData {
            let heldPTS = CMTimeAdd(lastVideoPTS, CMTime(seconds: extraSeconds, preferredTimescale: 600))
            if CMTimeCompare(heldPTS, lastVideoPTS) > 0,
               adaptor.append(lastPixelBuffer, withPresentationTime: heldPTS) {
                endPTS = heldPTS
                lastVideoPTS = heldPTS
            }
        }

        lastPixelBuffer = nil
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        if writer.status == .writing {
            writer.endSession(atSourceTime: endPTS)
        }

        let duration = max(0, CMTimeGetSeconds(CMTimeSubtract(endPTS, sessionStartPTS)))
        let url = outputURL
        let width = spec.pixelWidth
        let height = spec.pixelHeight
        let temporary = isTemporary

        writer.finishWriting { [weak self] in
            guard let self else {
                continuation.resume(throwing: RecordingError.finishFailed(""))
                return
            }
            self.writerQueue.async {
                let status = self.assetWriter?.status ?? .failed
                let writerError = self.assetWriter?.error
                self.clearWriterRefs()
                if status == .completed {
                    let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    continuation.resume(returning: RecordingOutput(
                        url: url,
                        duration: duration,
                        pixelWidth: width,
                        pixelHeight: height,
                        fileSize: size,
                        isTemporary: temporary
                    ))
                } else {
                    try? FileManager.default.removeItem(at: url)
                    let reason = writerError?.localizedDescription ?? ""
                    continuation.resume(throwing: RecordingError.finishFailed(reason))
                }
            }
        }
    }

    private func clearWriterRefs() {
        assetWriter = nil
        videoInput = nil
        pixelBufferAdaptor = nil
        audioInput = nil
    }

    /// Creates a re-timed copy of an audio CMSampleBuffer subtracting `offset` from its timestamps.
    static func retimeSampleBuffer(_ sampleBuffer: CMSampleBuffer, subtracting offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else { return nil }
        var timings = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count) == noErr else {
            return nil
        }
        for idx in 0..<timings.count {
            if timings[idx].presentationTimeStamp.isValid {
                timings[idx].presentationTimeStamp = CMTimeSubtract(timings[idx].presentationTimeStamp, offset)
            }
            if timings[idx].decodeTimeStamp.isValid {
                timings[idx].decodeTimeStamp = CMTimeSubtract(timings[idx].decodeTimeStamp, offset)
            }
        }
        var adjusted: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &adjusted
        )
        return status == noErr ? adjusted : nil
    }
}
