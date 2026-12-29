@preconcurrency import AVFoundation
import CoreGraphics
import ImageIO
@preconcurrency import Photos
import UniformTypeIdentifiers

/// The framed region of a screenshot and the annotations on it, relative to the region's top left.
struct LiveShot: @unchecked Sendable {
    let image: CGImage
    /// Moved copies that nothing else mutates.
    let marks: [Mark]

    init?(image: CGImage, crop: CGRect, marks: [Mark]) {
        guard let region = image.cropping(to: crop) else { return nil }
        self.image = region
        self.marks = marks.map { $0.moved(by: CGSize(width: -crop.minX, height: -crop.minY)) }
    }

    func still() throws -> CGImage {
        try Renderer(image).flatten(image.pixelBounds, marks: marks)
    }

    func marks(forWidth width: Int) -> [Mark] {
        let factor = CGFloat(width) / CGFloat(image.width)
        return factor == 1 ? marks : marks.map { $0.scaled(by: factor) }
    }

    /// The still image without annotations in the size of the movie.
    func cover(width: Int, height: Int) throws -> CGImage {
        guard width != image.width || height != image.height else { return image }
        let context = try Renderer.bitmap(width: width, height: height)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw PictureError.allocation }
        return result
    }
}

/// A Live Photo is a still image and a short movie that carry the same identifier.
struct LivePhotoFiles: Sendable {
    let identifier = UUID().uuidString
    let folder: URL
    let still: URL
    let movie: URL

    init() throws {
        let files = FileManager.default
        folder = files.temporaryDirectory.appendingPathComponent("Snaplet-Live-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (RecordingGeometry.defaultFilename() as NSString).deletingPathExtension
        still = folder.appendingPathComponent(name).appendingPathExtension("jpg")
        movie = folder.appendingPathComponent(name).appendingPathExtension("mov")
    }

    /// The pairing identifier is random and the only metadata added to the pixels.
    func write(_ image: CGImage) throws {
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyMakerAppleDictionary: ["17": identifier]
        ]
        guard let target = CGImageDestinationCreateWithURL(still as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PictureError.encoding
        }
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw PictureError.encoding }
    }

    /// Returns nil when the system does not accept the two files as a pair.
    @MainActor
    func load() async -> PHLivePhoto? {
        // The photo stays on the main actor: the macOS 15 SDK does not mark it Sendable.
        var loaded: PHLivePhoto?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var isWaiting = true
            PHLivePhoto.request(withResourceFileURLs: [still, movie], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { photo, info in
                guard isWaiting, info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                isWaiting = false
                loaded = photo
                continuation.resume()
            }
        }
        return loaded
    }

    /// PhotoKit runs the change block on its own queue, so this must stay off the main actor.
    nonisolated func addToPhotos() async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: still, options: nil)
            request.addResource(with: .pairedVideo, fileURL: movie, options: nil)
        }
    }

    /// Both copies share one name, and existing files are never replaced.
    func copy(to directory: URL) throws -> [URL] {
        let files = FileManager.default
        let base = still.deletingPathExtension().lastPathComponent
        var name = base
        var suffix = 2
        func targets() -> [URL] {
            [still, movie].map { directory.appendingPathComponent(name).appendingPathExtension($0.pathExtension) }
        }
        while targets().contains(where: { files.fileExists(atPath: $0.path) }) {
            name = "\(base)-\(suffix)"
            suffix += 1
        }
        for (source, target) in zip([still, movie], targets()) { try files.copyItem(at: source, to: target) }
        return targets()
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Writes the moving part of a Live Photo with the annotations drawn into every frame.
/// Callers use it from one queue at a time.
final class LiveMovieWriter: @unchecked Sendable {
    static let framesPerSecond = 30
    static let frameCount = 3 * framesPerSecond
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let frames: AVAssetWriterInputPixelBufferAdaptor
    private let timing: AVAssetWriterInput
    private let marks: [Mark]
    private let cover: CGImage
    private let width: Int
    private let height: Int

    init(files: LivePhotoFiles, width: Int, height: Int, shot: LiveShot) throws {
        self.width = width
        self.height = height
        marks = shot.marks(forWidth: width)
        cover = try shot.cover(width: width, height: height)
        writer = try AVAssetWriter(outputURL: files.movie, fileType: .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2 * RecordingGeometry.recommendedBitrate(
                    width: width, height: height, fps: Self.framesPerSecond, codec: .h264),
                AVVideoExpectedSourceFrameRateKey: Self.framesPerSecond
            ]
        ])
        video.expectsMediaDataInRealTime = true
        frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])

        // A timed metadata track marks where the still image belongs in the movie.
        let specification: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8
        ]
        var format: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &format)
        timing = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
        let timingAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: timing)

        writer.metadata = [Self.item("com.apple.quicktime.content.identifier", files.identifier as NSString,
                                     kCMMetadataBaseDataType_UTF8)]
        guard writer.canAdd(video), writer.canAdd(timing) else { throw RecordingError.startFailed("") }
        writer.add(video)
        writer.add(timing)
        guard writer.startWriting() else { throw writer.error ?? RecordingError.startFailed("") }
        writer.startSession(atSourceTime: .zero)
        let still = Self.item("com.apple.quicktime.still-image-time", 0 as NSNumber, kCMMetadataBaseDataType_SInt8)
        timingAdaptor.append(AVTimedMetadataGroup(items: [still],
                                                  timeRange: CMTimeRange(start: .zero, duration: Self.time(1))))
        timing.markAsFinished()
    }

    private static func item(_ key: String, _ value: NSCopying & NSObjectProtocol, _ type: CFString) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = value
        item.dataType = type as String
        return item
    }

    private static func time(_ index: Int) -> CMTime {
        CMTime(value: CMTimeValue(index), timescale: CMTimeScale(framesPerSecond))
    }

    /// Draws the annotations on a copy of the frame. Without annotations the frame is used as it is.
    func annotated(_ frame: CVPixelBuffer) throws -> CVPixelBuffer {
        guard !marks.isEmpty else { return frame }
        // makeImage copies, because the context does not own the frame's memory.
        guard let source = try Self.draw(on: frame, readOnly: true, { $0.makeImage() }) else { throw PictureError.allocation }
        // Every mosaic keeps the colors of the still image. Following text that moves below
        // would show it once per frame, and comparing the frames would cancel the noise.
        let flat = try Renderer(source, mosaicSource: cover).flatten(source.pixelBounds, marks: marks)
        var buffer: CVPixelBuffer?
        guard let pool = frames.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
            throw PictureError.allocation
        }
        try Self.draw(on: buffer) { $0.draw(flat, in: flat.pixelBounds) }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, Self.colorSpace, .shouldPropagate)
        return buffer
    }

    @discardableResult
    static func draw<Result>(on buffer: CVPixelBuffer, readOnly: Bool = false,
                             _ body: (CGContext) -> Result) throws -> Result {
        let flags: CVPixelBufferLockFlags = readOnly ? .readOnly : []
        guard CVPixelBufferLockBaseAddress(buffer, flags) == kCVReturnSuccess else { throw PictureError.allocation }
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                      width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: colorSpace, bitmapInfo: bitmapInfo) else {
            throw PictureError.allocation
        }
        return body(context)
    }

    /// Returns false when the encoder is still busy, so that the caller can skip this frame.
    func append(_ frame: CVPixelBuffer, at index: Int) throws -> Bool {
        guard video.isReadyForMoreMediaData else {
            if writer.status == .failed { throw writer.error ?? RecordingError.finishFailed("") }
            return false
        }
        guard frames.append(frame, withPresentationTime: Self.time(index)) else {
            throw writer.error ?? RecordingError.finishFailed("")
        }
        return true
    }

    func finish() async throws {
        video.markAsFinished()
        writer.endSession(atSourceTime: Self.time(Self.frameCount))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingError.finishFailed("") }
    }

    func cancel() {
        writer.cancelWriting()
    }
}
