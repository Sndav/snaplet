import SwiftUI
@preconcurrency import AVFoundation
import CoreMedia
import CoreImage.CIFilterBuiltins
import ImageIO
@preconcurrency import Photos
import UniformTypeIdentifiers
import Carbon.HIToolbox

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw Failure(message) }
}

func rejects(_ name: String, _ operation: () throws -> Void) throws {
    do {
        try operation()
    } catch {
        return
    }
    throw Failure("Invalid input accepted: \(name)")
}

func fixture(width: Int, height: Int) throws -> CGImage {
    let context = try Renderer.bitmap(width: width, height: height)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(NSColor.red.cgColor)
    context.fill(CGRect(x: 0, y: height - 20, width: 20, height: 20))
    context.setFillColor(NSColor.blue.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    guard let image = context.makeImage() else { throw Failure("Fixture allocation") }
    return image
}

func color(_ image: CGImage, x: Int, y: Int) throws -> NSColor {
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard x >= 0, y >= 0, x < image.width, y < image.height,
          let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
        throw Failure("Invalid pixel \(x),\(y) in \(image.width) × \(image.height)")
    }
    return color
}

func writeImage(_ image: CGImage, _ name: String) throws {
    let path = URL(fileURLWithPath: ".build/Checks/\(name).png")
    try image.png().write(to: path)
}

func checkGeometry() throws {
    let screen = CGRect(x: -1200, y: -160, width: 1200, height: 800)
    let pixels = CGRect(x: 0, y: 0, width: 2400, height: 1600)
    let window = CGRect(x: -1500, y: -30, width: 600, height: 200)
    let clipped = Capture.localWindow(window, display: screen, pixels: pixels)
    try expect(clipped == CGRect(x: 0, y: 260, width: 600, height: 400), "Retina clipping")
    try expect(Capture.localWindow(.zero, display: screen, pixels: pixels) == nil, "Invisible window")
    let rect = CGRect(x: 20, y: 30, width: 100, height: 80)
    let edges = Edges.near(CGPoint(x: 120, y: 110), in: rect, radius: 5)
    try expect(edges == [.right, .bottom], "Corner hit test")
    let shrunk = edges.resized(rect, to: .zero, inside: pixels)
    try expect(shrunk.width == 1 && shrunk.height == 1, "Resizing across opposite corner")
    let normalized = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.125)
    try expect(Recognition.pixels(normalized, in: pixels) == CGRect(x: 600, y: 1000, width: 1200, height: 200),
               "Vision Y axis")
}

func checkPixels() throws {
    let source = try fixture(width: 120, height: 80)
    let render = Renderer(source)
    let rect = CGRect(x: 4, y: 5, width: 100, height: 70)
    let top = try render.flatten(rect, marks: [])
    try expect(try color(top, x: 3, y: 4).redComponent > 0.97, "Flipped crop top")
    try expect(try color(top, x: 3, y: 65).blueComponent > 0.97, "Flipped crop bottom")
    var style = Style()
    style.filled = true
    var fill = Mark(.rectangle, style, at: .zero)
    fill.extend(to: CGPoint(x: 110, y: 75))
    let mask = Mark.mask(CGRect(x: 15.5, y: 21.5, width: 45, height: 24))
    let flat = try render.flatten(rect, marks: [mask, fill])
    try writeImage(flat, "Coverage")
    let data = try flat.png()
    let decoded = try CGImage.decode(CGImageSourceCreateWithData(data as CFData, nil))
    try expect(decoded.width == 100 && decoded.height == 70, "PNG dimensions")
    for (x, y) in [(11, 16), (56, 40), (28, 27)] {
        let pixel = try color(decoded, x: x, y: y)
        try expect(pixel.alphaComponent == 1 && pixel.redComponent < 0.15 && pixel.greenComponent < 0.2,
                   "Mask coverage at \(x),\(y) \(pixel)")
    }
    try expect(try color(decoded, x: 57, y: 40).redComponent > 0.8, "Mask expanded too far")
    try rejects("over-limit image") { try CGImage.validate(width: Int.max, height: 200) }
    try rejects("pixel budget") { try CGImage.validate(width: 12000, height: 12000) }
    try rejects("truncated image") {
        _ = try CGImage.decode(CGImageSourceCreateWithData(data.prefix(16) as CFData, nil))
    }
    try rejects("negative crop") { _ = try render.flatten(rect.offsetBy(dx: -10, dy: 0), marks: []) }
    try rejects("zero crop") { _ = try render.flatten(.zero, marks: []) }
    var mosaic = Mark(.mosaic, style, at: .zero)
    mosaic.extend(to: CGPoint(x: 48, y: 48))
    let pixellated = try render.flatten(source.pixelBounds, marks: [mosaic])
    let inside = try color(pixellated, x: 3, y: 2)
    try expect(inside.greenComponent > 0.01 && inside.blueComponent < 0.95, "Mosaic sampling")
    try expect(try color(pixellated, x: 3, y: 70).blueComponent > 0.98, "Mosaic clipping")
    var history = History()
    history.commit([fill])
    history.commit([fill, mask, mask.moved(by: CGSize(width: 0, height: 25))])
    history.undo()
    try expect(history.marks.count == 1, "Batch undo")
    history.redo()
    try expect(history.marks.count == 3, "Batch redo")
    history.undo()
    history.commit([])
    try expect(!history.canRedo, "Invalidated redo")
}

func pngChunks(_ data: Data) -> [String] {
    var chunks: [String] = []
    var rest = data.dropFirst(8)
    while rest.count >= 12 {
        let length = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        chunks.append(String(decoding: rest.dropFirst(4).prefix(4), as: UTF8.self))
        rest = rest.dropFirst(12 + length)
    }
    return chunks
}

/// Screenshots, and images that came from the clipboard, are exported as pixels only.
func checkExportMetadata() throws {
    let clean = ["IHDR", "sRGB", "IDAT", "IEND"]
    let source = try fixture(width: 120, height: 80)
    let edited = try Renderer(source).flatten(source.pixelBounds, marks: [.mask(CGRect(x: 30, y: 30, width: 9, height: 9))])
    try expect(pngChunks(try edited.png()) == clean, "Edited screenshot: \(pngChunks(try edited.png()))")

    // A system screenshot on the clipboard carries EXIF and the profile of the monitor.
    guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw Failure("Display P3") }
    for alpha in [CGImageAlphaInfo.noneSkipLast, .premultipliedLast] {
        guard let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: alpha.rawValue) else { throw Failure("P3 bitmap") }
        context.setFillColor(NSColor(srgbRed: 0.8, green: 0.3, blue: 0.1, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 40))
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure("P3 fixture")
        }
        let details: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Screenshot"],
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGSoftware: "PRIVATE"]
        ]
        CGImageDestinationAddImage(target, image, details as CFDictionary)
        try expect(CGImageDestinationFinalize(target), "P3 fixture encoding")
        let chunks = pngChunks(data as Data)
        try expect(chunks.contains("iCCP") && chunks.contains("eXIf"), "Fixture without metadata: \(chunks)")

        let exported = try CGImage.decode(CGImageSourceCreateWithData(data as CFData, nil)).png()
        try expect(pngChunks(exported).filter { $0 != "IDAT" } == clean.filter { $0 != "IDAT" },
                   "Clipboard image: \(pngChunks(exported))")
        let result = try CGImage.decode(CGImageSourceCreateWithData(exported as CFData, nil))
        try expect(result.width == 60 && result.height == 40, "Converted size")
        // Compare bytes: colorAt adds a conversion of its own for colors between black and white.
        let native = try Renderer(result).flatten(result.pixelBounds, marks: [])
        guard let bytes = native.dataProvider?.data as Data? else { throw Failure("Converted pixels") }
        let offset = 20 * native.bytesPerRow + 10 * 4
        let filled = bytes[offset..<offset + 3].map(Int.init)
        try expect(zip(filled, [26, 77, 204]).allSatisfy { abs($0 - $1) <= 1 }, "Converted color (BGR) \(filled)")
        let empty = try color(result, x: 50, y: 20).alphaComponent
        try expect(alpha == .premultipliedLast ? empty == 0 : empty == 1, "Converted transparency")
    }
}

@MainActor
func checkLivePhoto() async throws {
    // Annotations follow the region and the scale of the movie, and keep the id that seeds the mosaic.
    let screen = try fixture(width: 640, height: 480)
    var brush = Style()
    brush.brush = true
    var stroke = Mark(.mosaic, brush, at: CGPoint(x: 120, y: 90))
    stroke.extend(to: CGPoint(x: 160, y: 130))
    let secret = CGRect(x: 180, y: 140, width: 60, height: 40)
    let crop = CGRect(x: 100, y: 80, width: 320, height: 200)
    guard let shot = LiveShot(image: screen, crop: crop, marks: [stroke, .mask(secret)]) else { throw Failure("Live shot") }
    let halved = shot.marks(forWidth: 160)
    try expect(halved[1].box == CGRect(x: 40, y: 30, width: 30, height: 20), "Scaled mask \(halved[1].box)")
    try expect(halved[0].id == stroke.id && halved[0].style.brushWidth == brush.brushWidth / 2
               && halved[0].box == CGRect(x: 10, y: 5, width: 20, height: 20), "Scaled brush \(halved[0].box)")

    let files = try LivePhotoFiles()
    defer { files.remove() }
    let still = try shot.still()
    try expect(still.width == 320 && still.height == 200, "Live still size")
    try expect(try color(still, x: 100, y: 80).redComponent < 0.15, "Mask on the still image")
    try files.write(still)
    guard let source = CGImageSourceCreateWithURL(files.still as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
        throw Failure("Live still")
    }
    try expect((properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any])?["17"] as? String == files.identifier,
               "Pairing identifier")
    let known: Set = [kCGImagePropertyExifColorSpace, kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension]
    let exif = Set((properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]).keys)
    try expect(exif.isSubset(of: known) && properties[kCGImagePropertyGPSDictionary] == nil, "Live still metadata \(exif)")

    let movie: LiveMovieWriter
    do {
        movie = try LiveMovieWriter(files: files, width: 320, height: 200, shot: shot)
    } catch let error as NSError where error.domain == AVFoundationErrorDomain
        && error.code == AVError.Code.encoderNotFound.rawValue {
        return // Virtual machines without a video encoder.
    }
    for index in 0..<LiveMovieWriter.frameCount {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &buffer)
        guard let buffer else { throw Failure("Live frame") }
        try LiveMovieWriter.draw(on: buffer) { context in
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
            context.setFillColor(NSColor.red.cgColor)
            context.fill(CGRect(x: 250, y: 0, width: 20, height: 2 * index))
        }
        let frame = try movie.annotated(buffer)
        if index % 40 == 0 {
            // Text that moves under a mosaic must not show it a second time.
            try LiveMovieWriter.draw(on: buffer) { context in
                context.setFillColor(NSColor.blue.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 200))
            }
            let moved = try LiveMovieWriter.draw(on: try movie.annotated(buffer), readOnly: true) { $0.makeImage() }
            guard let moved else { throw Failure("Live frame") }
            try expect(try color(moved, x: 40, y: 30) == color(still, x: 40, y: 30) && color(moved, x: 90, y: 20).redComponent < 0.1, "Mosaic follows the movie")
        }
        while try !movie.append(frame, at: index) { try await Task.sleep(for: .milliseconds(2)) }
    }
    try await movie.finish()

    let asset = AVURLAsset(url: files.movie)
    let duration = try await asset.load(.duration).seconds
    try expect(abs(duration - 3) < 0.01, "Live movie duration \(duration)")
    let generator = AVAssetImageGenerator(asset: asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    for second in [0.0, 1.5, 2.9] {
        let frame = try await generator.image(at: CMTime(seconds: second, preferredTimescale: 600)).image
        try expect(try color(frame, x: 110, y: 80).redComponent < 0.2, "Mask at \(second) s")
        try expect(try color(frame, x: 200, y: 20).greenComponent > 0.95, "Movie brightness at \(second) s")
    }
    let last = try await generator.image(at: CMTime(seconds: 2.9, preferredTimescale: 600)).image
    try expect(try color(last, x: 260, y: 60).greenComponent < 0.2, "Movement recorded the right way up")

    let photo = await files.load()
    try expect(photo != nil, "The system recognizes the Live Photo")
    let other = try LivePhotoFiles()
    defer { other.remove() }
    try other.write(still)
    try FileManager.default.copyItem(at: files.movie, to: other.movie)
    let mismatched = await other.load()
    try expect(mismatched == nil, "Files with different identifiers are not a Live Photo")

    let first = try files.copy(to: other.folder.appendingPathComponent(".."))
    let second = try files.copy(to: other.folder.appendingPathComponent(".."))
    defer { for url in first + second { try? FileManager.default.removeItem(at: url) } }
    try expect(Set(first + second).count == 4 && (first + second).allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
               "Saved copies keep both files and replace nothing")
    try expect(second[0].deletingPathExtension() == second[1].deletingPathExtension(), "Saved pair shares one name")

    let panel = KeyPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let state = LiveHUDState()
    state.progress = 0.6
    let hud = NSHostingView(rootView: LiveHUDView(state: state, onCancel: {}).padding(16))
    panel.setContentSize(hud.fittingSize)
    panel.contentView = hud
    try snapshot(hud, name: "Live-HUD")
    if let photo {
        let card = NSHostingView(rootView: LivePreviewCard(photo: photo, onAddToPhotos: {}, onSave: {}, onClose: {}))
        panel.setContentSize(card.fittingSize)
        panel.contentView = card
        try snapshot(card, name: "Live-Card")
    }
    panel.close()
}

func keyPress(_ code: Int, _ flags: NSEvent.ModifierFlags = [], window: Int = 0) throws -> NSEvent {
    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: window, context: nil, characters: "",
                                       charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)) else {
        throw Failure("Synthetic key \(code)")
    }
    return event
}

@MainActor
func checkShortcuts() throws {
    let labels = Shortcut.functionKeys.map { Shortcut(code: $0, modifiers: []) }.map { $0.valid ? $0.label : "invalid" }
    try expect(labels == (1...12).map { "F\($0)" }, "Function keys alone: \(labels)")
    // Real F key events carry the fn flag, which is not part of the shortcut.
    let combined = Shortcut(try keyPress(kVK_F5, [.function, .control, .shift]))
    try expect(combined.valid && combined.label == "⌃⇧F5", "Function key combination \(combined.label)")
    try expect(Shortcut(code: kVK_F12, modifiers: []).menuKey?.unicodeScalars.first?.value == UInt32(NSF12FunctionKey),
               "Function key in menus")
    try expect(Command.capture.standard.menuKey == "a", "Letter in menus")
    let unsupported: [(Int, NSEvent.ModifierFlags)] = [(kVK_ANSI_A, []), (kVK_ANSI_A, .shift),
                                                       (kVK_F13, []), (kVK_Space, .option)]
    for (code, flags) in unsupported {
        try expect(!Shortcut(code: code, modifiers: flags).valid, "Unsupported key accepted: \(code)")
    }

    let suite = "SnapletChecks.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("Defaults suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = Preferences(defaults: defaults)
    // Local commands only: assigning a global one would register it with the system.
    preferences.assign(Shortcut(code: kVK_F6, modifiers: []), to: .redact)
    preferences.assign(Shortcut(code: kVK_F6, modifiers: .shift), to: .ocr)
    try expect(preferences.warning == nil, "Function key assignment: \(preferences.warning ?? "")")
    preferences.assign(Shortcut(code: kVK_F6, modifiers: []), to: .ocr)
    try expect(preferences.warning != nil, "Function key conflict")
    let reloaded = Preferences(defaults: defaults).shortcuts
    try expect(reloaded[.redact]?.label == "F6" && reloaded[.ocr]?.label == "⇧F6", "Function keys saved")

    let pin = PinView(image: try fixture(width: 80, height: 60), natural: CGSize(width: 80, height: 60),
                      preferences: preferences)
    var actions: [EditorAction?] = []
    pin.edit = { actions.append($0) }
    pin.keyDown(with: try keyPress(kVK_F6, .function))
    pin.keyDown(with: try keyPress(kVK_F6, [.function, .shift]))
    try expect(actions == [.redact, .ocr], "Function keys on a pin: \(actions)")
}

func checkPatterns() throws {
    let examples: [(PrivacyKind, String)] = [
        (.phone, "+86 138-0000-0000"), (.email, "snaplet+test@example.com"),
        (.identity, "11010119900101001X"), (.card, "4111 1111 1111 1111")
    ]
    for (kind, example) in examples {
        let matcher = SensitiveMatcher(kinds: [kind])
        try expect(matcher.matches(in: "示例 \(example) 结束").count == 1, "Pattern \(kind.title)")
        try expect(matcher.matches(in: "￥ 129.00").isEmpty, "False price match \(kind.title)")
    }
    let disabled = SensitiveMatcher(kinds: [])
    try expect(disabled.matches(in: "snaplet@example.com").isEmpty, "Disabled detector")
    for payload in ["javascript:alert(1)", "file:///etc/hosts", "https://a@b.com", "text", "http:"] {
        try expect(CodeResult(rect: .zero, payload: payload).webURL == nil, "Non-web action")
    }
    try expect(CodeResult(rect: .zero, payload: "https://example.com").webURL != nil, "Web action")
}

func checkOptions() throws {
    var options = Options()
    guard let capture = URL(string: "snaplet://capture") else { throw Failure("Invalid URL fixture") }
    try expect(!options.accepts(capture), "External capture should be opt-in")
    options.allowExternalCapture = true
    try expect(options.accepts(capture), "Opt-in capture")
    for value in ["snaplet://capture?copy=1", "snaplet://capture/file", "snaplet://other", "https://capture"] {
        guard let url = URL(string: value) else { throw Failure("Invalid URL fixture") }
        try expect(!options.accepts(url), "Unexpected external parameters")
    }
    options.hideStatus = true
    options.pinOpacity = -1
    options.dimming = 150
    options.validate()
    try expect(!options.hideStatus && options.pinOpacity == 100 && options.dimming == 48, "Invalid settings")
    let area = CGRect(x: 20, y: 40, width: 100, height: 200)
    try expect(options.measurement(area, scale: 0.5) == "100 × 200 px", "Pixel measurement")
    options.usePoints = true
    options.showPosition = true
    try expect(options.measurement(area, scale: 0.5) == "50 × 100  ·  (10, 20) pt", "Point measurement")
    options.showSize = false
    options.showPosition = false
    try expect(options.measurement(area, scale: 0.5) == nil, "Hidden measurements")
    let encoded = try PropertyListEncoder().encode(options)
    try expect(try PropertyListDecoder().decode(Options.self, from: encoded) == options, "Settings round-trip")
    // Verify legacy v1 plist without the `record` key still decodes cleanly with defaults.
    var legacyDict = try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any] ?? [:]
    legacyDict.removeValue(forKey: "record")
    let legacyData = try PropertyListSerialization.data(fromPropertyList: legacyDict, format: .binary, options: 0)
    let decodedLegacy = try PropertyListDecoder().decode(Options.self, from: legacyData)
    try expect(decodedLegacy.record == RecordOptions(), "Legacy options migration preserves recording defaults")
    var badRecord = RecordOptions()
    badRecord.fps = 144
    badRecord.countdown = 9
    badRecord.validate()
    try expect(badRecord.fps == 30 && badRecord.countdown == 0, "Invalid record options clamped")
}

func checkRecording() async throws {
    // 1. Source rect clamping and minimum bounds
    let display = CGSize(width: 1440, height: 900)
    try expect(RecordingGeometry.normalizedSourceRect(CGRect(x: 10, y: 10, width: 12, height: 12), in: display) == nil,
               "Reject tiny recording area")
    let clipped = RecordingGeometry.normalizedSourceRect(CGRect(x: -20, y: 50.4, width: 400.2, height: 300.6), in: display)
    try expect(clipped == CGRect(x: 0, y: 50, width: 381, height: 301), "Clipped recording rect \(String(describing: clipped))")

    // 2. Display-local top-left to AppKit global bottom-left conversion (including secondary monitor!)
    let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let primaryGlobal = RecordingGeometry.appKitScreenRect(localRect: CGRect(x: 100, y: 50, width: 400, height: 300),
                                                         screenFrame: primary)
    try expect(primaryGlobal == CGRect(x: 100, y: 550, width: 400, height: 300), "Primary AppKit rect")

    let secondary = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
    let secondaryGlobal = RecordingGeometry.appKitScreenRect(localRect: CGRect(x: 40, y: 20, width: 500, height: 260),
                                                           screenFrame: secondary)
    try expect(secondaryGlobal == CGRect(x: -1880, y: 600, width: 500, height: 260), "Secondary AppKit rect")

    // 3. Even pixel dimensions & 5K codec limits
    let oddPixels = RecordingGeometry.outputPixelSize(for: CGRect(x: 0, y: 0, width: 301, height: 201),
                                                      backingScale: 1, codec: .h264)
    try expect(oddPixels.width % 2 == 0 && oddPixels.height % 2 == 0 && oddPixels.width == 300 && oddPixels.height == 200,
               "Even H.264 pixel size")

    let studio5K = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let h264Size = RecordingGeometry.outputPixelSize(for: studio5K, backingScale: 2, codec: .h264)
    try expect(h264Size.width <= 4096 && h264Size.height <= 2304 && h264Size.width % 2 == 0 && h264Size.height % 2 == 0,
               "H.264 5K downscale within codec limits: \(h264Size)")
    let hevcSize = RecordingGeometry.outputPixelSize(for: studio5K, backingScale: 2, codec: .hevc)
    try expect(hevcSize.width == 5120 && hevcSize.height == 2880, "HEVC keeps native 5K resolution: \(hevcSize)")

    // 4. Formatting & bitrate
    try expect(RecordingGeometry.formatDuration(0) == "00:00", "Duration 0")
    try expect(RecordingGeometry.formatDuration(65.8) == "01:05", "Duration mm:ss")
    try expect(RecordingGeometry.formatDuration(3661) == "1:01:01", "Duration h:mm:ss")
    let h264Rate = RecordingGeometry.recommendedBitrate(width: 1920, height: 1080, fps: 30, codec: .h264)
    let hevcRate = RecordingGeometry.recommendedBitrate(width: 1920, height: 1080, fps: 30, codec: .hevc)
    try expect(h264Rate > hevcRate && hevcRate >= 1_500_000, "Bitrate scaling")

    // 5. Unique output URL generation & collision deduplication
    let tempDir = URL(fileURLWithPath: ".build/Checks/RecordTest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let fixedDate = Date(timeIntervalSince1970: 1_765_963_200)
    let firstURL = try RecordingGeometry.uniqueOutputURL(in: tempDir, date: fixedDate)
    try Data("a".utf8).write(to: firstURL)
    let secondURL = try RecordingGeometry.uniqueOutputURL(in: tempDir, date: fixedDate)
    try expect(secondURL != firstURL && secondURL.lastPathComponent.hasSuffix("-2.mp4"), "Unique output filename")

    // 6. Audio CMSampleBuffer re-timing for Pause/Resume
    var asbd = AudioStreamBasicDescription(
        mSampleRate: 48_000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8,
        mFramesPerPacket: 1,
        mBytesPerFrame: 8,
        mChannelsPerFrame: 2,
        mBitsPerChannel: 32,
        mReserved: 0
    )
    var formatDesc: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                         magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                         formatDescriptionOut: &formatDesc) == noErr,
          let audioDesc = formatDesc else {
        throw Failure("Audio format description")
    }
    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 48_000),
        presentationTimeStamp: CMTime(seconds: 10.0, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var rawAudio: CMSampleBuffer?
    guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: true,
                               makeDataReadyCallback: nil, refcon: nil, formatDescription: audioDesc,
                               sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                               sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &rawAudio) == noErr,
          let sample = rawAudio,
          let retimed = ScreenVideoRecorder.retimeSampleBuffer(sample, subtracting: CMTime(seconds: 2.5, preferredTimescale: 600)) else {
        throw Failure("Audio sample re-timing")
    }
    let adjustedSeconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(retimed))
    try expect(abs(adjustedSeconds - 7.5) < 0.001, "Adjusted audio PTS: \(adjustedSeconds)")

    // 7. Real AVAssetWriter H.264 MP4 smoke test (proves AVFoundation + VideoToolbox pipeline works)
    let mp4URL = tempDir.appendingPathComponent("smoke.mp4")
    let writer = try AVAssetWriter(outputURL: mp4URL, fileType: .mp4)
    let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 160,
        AVVideoHeightKey: 120
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: vInput,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160,
            kCVPixelBufferHeightKey as String: 120
        ]
    )
    try expect(writer.canAdd(vInput), "AVAssetWriter canAdd video input")
    writer.add(vInput)
    if writer.startWriting() {
        writer.startSession(atSourceTime: .zero)
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess,
              let buffer = pixelBuffer else {
            throw Failure("CVPixelBuffer allocation")
        }
        try expect(adaptor.append(buffer, withPresentationTime: .zero), "Append frame 0")
        try expect(adaptor.append(buffer, withPresentationTime: CMTime(seconds: 0.5, preferredTimescale: 600)), "Append frame 1")
        vInput.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: 0.5, preferredTimescale: 600))
        await writer.finishWriting()
        try expect(writer.status == .completed, "AVAssetWriter completed: \(String(describing: writer.error))")
        let attrs = try FileManager.default.attributesOfItem(atPath: mp4URL.path)
        let mp4Size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        try expect(mp4Size > 100, "Generated valid MP4 file (\(mp4Size) bytes)")
    } else {
        let nsError = writer.error as NSError?
        try expect(nsError?.domain == AVFoundationErrorDomain && nsError?.code == AVError.Code.encoderNotFound.rawValue,
                   "Unexpected AVAssetWriter startWriting failure: \(String(describing: writer.error))")
    }
}

func checkRecognition() throws {
    let sample = try Sample.receipt()
    let matches = try Recognition.masks(in: sample, kinds: [.email]).content
    try expect(matches.count == 1 && matches.contains { $0.contains(CGPoint(x: 520, y: 360)) },
               "Email OCR / alignment: \(matches)")
    let masked = try Renderer(sample).flatten(sample.pixelBounds, marks: matches.map(Mark.mask))
    try writeImage(masked, "Masked")
    // Verify anti-Depix mosaic: deterministic per mark ID, distinct across marks, and unreadable by OCR
    var mStyle = Style()
    mStyle.pixelSize = 24
    var m1 = Mark(.mosaic, mStyle, at: CGPoint(x: 336, y: 332))
    m1.extend(to: CGPoint(x: 760, y: 392))
    var m2 = Mark(.mosaic, mStyle, at: CGPoint(x: 336, y: 332))
    m2.extend(to: CGPoint(x: 760, y: 392))
    let mosaic1A = try Renderer(sample).flatten(sample.pixelBounds, marks: [m1])
    let mosaic1B = try Renderer(sample).flatten(sample.pixelBounds, marks: [m1])
    let mosaic2 = try Renderer(sample).flatten(sample.pixelBounds, marks: [m2])
    try expect(try mosaic1A.png() == mosaic1B.png(), "Same mosaic mark must render deterministically")
    try expect(try mosaic1A.png() != mosaic2.png(), "Distinct mosaic marks must use distinct phase & noise")
    let mosaicText = try Recognition.text(in: mosaic1A, options: TextOptions())
    try expect(!mosaicText.contains("snaplet") && !mosaicText.contains("@example"),
               "Anti-Depix mosaic must prevent email OCR recovery")
    let extracted = try Recognition.text(in: sample, options: TextOptions())
    try expect(extracted.contains("@example.com") && extracted.contains("\n"), "OCR preview text")
    let flatText = TextOptions(language: .simplified, correctWords: false, keepLines: false)
    let hidden = ImageWork(image: sample, crop: sample.pixelBounds, marks: matches.map(Mark.mask),
                           kinds: [], textOptions: flatText)
    guard case .text(let result) = try hidden.run(.ocr) else { throw Failure("OCR response") }
    try expect(!result.contains("@example.com") && !result.contains("\n"), "OCR must respect redaction and line settings")
    let priceOnly = ImageWork(image: sample, crop: CGRect(x: 30, y: 480, width: 1000, height: 170),
                              marks: [], kinds: [])
    guard case .text(let price) = try priceOnly.run(.ocr) else { throw Failure("Cropped OCR") }
    try expect(price.contains("129") && !price.contains("@"), "OCR region isolation")
    try expect(try Recognition.masks(in: masked, kinds: [.email]).all.isEmpty, "Rescan must see flattened image")
    let filter = CIFilter.qrCodeGenerator()
    let payload = "https://example.com/snaplet"
    filter.message = Data(payload.utf8)
    guard let code = filter.outputImage else { throw Failure("QR fixture") }
    let enlarged = code.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    guard let bitmap = CIContext().createCGImage(enlarged, from: enlarged.extent) else {
        throw Failure("QR image")
    }
    let context = try Renderer.bitmap(width: 1100, height: 600)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1100, height: 600))
    for x in [60, 650] {
        context.draw(bitmap, in: CGRect(x: x, y: 170, width: bitmap.width, height: bitmap.height))
    }
    guard let image = context.makeImage() else { throw Failure("QR source") }
    let found = try Recognition.codes(in: image)
    try expect(found.count == 2 && found.allSatisfy { $0.payload == payload }, "Multi-code scan: \(found.count)")
    let crop = CGRect(x: 560, y: 40, width: 520, height: 510)
    let work = ImageWork(image: image, crop: crop, marks: [], kinds: [.qr])
    guard case .masks(let redaction) = try work.run(.redact) else { throw Failure("QR mask response") }
    let regions = redaction.all
    try expect(regions.count == 1 && regions[0].bounds.minX >= 650, "Crop to image QR remap")
    for style in RedactStyle.allCases {
        let output = try Renderer(image).flatten(crop, marks: regions.map { .redaction($0, style: style) })
        try writeImage(output, "QR-\(style)")
        try expect(try Recognition.codes(in: output).isEmpty, "QR remains readable: \(style)")
    }
}

// Vision finds nothing in a very tall picture, so long images are read in
// strips. Numbers and codes lie across the cuts here, where a strip loses them.
func checkLongRecognition() throws {
    let bounds = CGRect(x: 0, y: 0, width: 1400, height: 9000)
    let whole = Recognition.strips(of: CGRect(x: 0, y: 0, width: 6016, height: 3384), height: 1200, overlap: 240)
    try expect(whole.count == 1, "A full screen takes one pass: \(whole.count)")
    let strips = Recognition.strips(of: bounds, height: 1200, overlap: 240)
    try expect(strips.first?.minY == 0 && strips.last?.maxY == bounds.maxY
               && zip(strips, strips.dropFirst()).allSatisfy { $0.maxY - $1.minY >= 240 }, "Strips: \(strips)")

    let context = try Renderer.bitmap(width: 1400, height: 9000)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(bounds)
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data("https://example.com/long".utf8)
    guard let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 16, y: 16)),
          let bitmap = CIContext().createCGImage(code, from: code.extent) else { throw Failure("Long QR fixture") }
    // Bitmap contexts count from the bottom; pixel rectangles from the top.
    let codeRect = CGRect(x: 900, y: 2400 - bitmap.height / 2, width: bitmap.width, height: bitmap.height)
    context.draw(bitmap, in: CGRect(x: codeRect.minX, y: 9000 - codeRect.maxY,
                                    width: codeRect.width, height: codeRect.height))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    var secrets: [CGRect] = []
    let font = NSFont.systemFont(ofSize: 26)
    let edges: [CGFloat] = strips.flatMap { [$0.minY, $0.maxY] }
    for (index, cut) in edges.filter({ $0 > 0 && $0 < 9000 }).sorted().enumerated() {
        let text = NSAttributedString(string: "1380013\(8000 + index)", attributes: [.font: font])
        let size = text.size()
        let rect = CGRect(x: 60, y: cut - size.height / 2, width: size.width, height: size.height)
        text.draw(at: CGPoint(x: rect.minX, y: 9000 - rect.maxY))
        secrets.append(rect)
    }
    guard let image = context.makeImage() else { throw Failure("Long OCR fixture") }
    let masks = try Recognition.masks(in: image, kinds: [.phone, .qr]).all.map(\.bounds)
    let missed = secrets.filter { secret in !masks.contains { $0.contains(secret.insetBy(dx: 4, dy: 8)) } }
    try expect(missed.isEmpty && masks.count == secrets.count + 1, "Long redaction: \(masks.count), missed \(missed)")
    try expect(masks.contains { $0.insetBy(dx: -20, dy: -20).contains(codeRect.insetBy(dx: 32, dy: 32)) }, "Long QR mask")
    let codes = try Recognition.codes(in: image)
    try expect(codes.count == 1 && codes[0].payload == "https://example.com/long", "Long QR scan: \(codes.count)")
    let lines = try Recognition.text(in: image, options: TextOptions()).split(separator: "\n").map(String.init)
    let expected = secrets.indices.map { "1380013\(8000 + $0)" }
    try expect(lines.filter { $0.hasPrefix("1380013") } == expected, "Long OCR: \(lines)")
}

@MainActor
func snapshot(_ view: NSView, name: String) throws {
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw Failure("Cannot allocate preview \(name)")
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let image = rep.cgImage else { throw Failure("Cannot draw preview \(name)") }
    try writeImage(image, name)
}

@MainActor
func checkInterface() async throws {
    let app = NSApplication.shared
    app.applicationIconImage = NSImage(contentsOfFile: "design/Snaplet.png")
    let preferences = Preferences()
    let old = preferences.shortcuts[.redact]
    if let capture = preferences.shortcuts[.capture] {
        preferences.assign(capture, to: .redact)
        try expect(preferences.shortcuts[.redact] == old && preferences.warning != nil, "Shortcut conflict")
    }
    preferences.warning = nil
    let panel = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: 610, height: 448),
                         styleMask: .borderless, backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    for page in SettingsPage.allCases {
        let root = SettingsView(preferences: preferences, page: page, sample: {})
        let view = NSHostingView(rootView: root)
        panel.setContentSize(SettingsView.size)
        panel.contentView = view
        try snapshot(view, name: "Settings-\(page)")
    }
    DisplayLanguage.english.activate()
    panel.appearance = NSAppearance(named: .aqua)
    for page in [SettingsPage.general, .keys] {
        let root = SettingsView(preferences: preferences, page: page, sample: {})
        let host = NSHostingView(rootView: root)
        panel.setContentSize(SettingsView.size)
        panel.contentView = host
        try snapshot(host, name: "English-\(page)")
    }
    try expect(Command.capture.title == "Capture", "Language override")
    panel.appearance = nil
    preferences.options.language.activate()
    let frame = CGRect(x: 0, y: 0, width: 980, height: 650)
    panel.setFrame(frame, display: false)
    let sample = try Sample.receipt()
    let editor = EditorView(frame: frame, image: sample, mode: .image, preferences: preferences, backing: 2)
    panel.contentView = editor
    editor.begin()
    editor.choose(.rectangle)
    func event(_ type: NSEvent.EventType, pixel: CGPoint) throws -> NSEvent {
        let point = editor.viewRect(CGRect(origin: pixel, size: .zero)).origin
        let windowPoint = editor.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: [],
                                              timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                              eventNumber: 1, clickCount: 1, pressure: 1) else {
            throw Failure("Synthetic event")
        }
        return event
    }
    let start = CGPoint(x: 320, y: 498)
    let end = CGPoint(x: 672, y: 615)
    editor.mouseDown(with: try event(.leftMouseDown, pixel: start))
    editor.mouseDragged(with: try event(.leftMouseDragged, pixel: end))
    editor.mouseUp(with: try event(.leftMouseUp, pixel: end))
    try expect(editor.history.marks.count == 1, "Rectangle gesture")
    var arrow = Mark(.arrow, Style(), at: CGPoint(x: 920, y: 520))
    arrow.extend(to: CGPoint(x: 715, y: 560))
    var label = Mark(.text, Style(), at: CGPoint(x: 946, y: 500))
    label.text = "核对金额"
    editor.history.commit(editor.history.marks + [arrow, label])
    editor.choose(.mosaic)
    editor.box.style.brush = true
    try snapshot(editor, name: "Editor")
    panel.appearance = NSAppearance(named: .aqua)
    try snapshot(editor, name: "Editor-Light")
    panel.appearance = nil
    guard let toolbar = editor.controls else { throw Failure("Toolbar unavailable") }
    try expect(toolbar.frame.width > 400 && editor.bounds.contains(toolbar.frame), "Toolbar \(toolbar.frame)")
    editor.box.action?(.ocr)
    await editor.operation?.value
    try expect(editor.preview != nil && toolbar.isHidden, "OCR preview on selection")
    editor.closeResults()
    try expect(editor.preview == nil && !toolbar.isHidden && editor.history.marks.count == 3,
               "Close OCR without losing annotations")
    editor.act(.undo)
    try expect(editor.history.marks.count == 1 && editor.box.tool == .mosaic, "Editor undo keeps active tool")
    editor.act(.redo)
    try expect(editor.history.marks.count == 3 && editor.box.tool == .mosaic, "Editor redo keeps active tool")
    editor.act(.undo)
    editor.act(.redact)
    try expect(editor.waiting, "Pending recognition")
    editor.cancelOperation()
    try expect(!editor.waiting && editor.history.marks.count == 1, "Cancelled recognition")
    var exited = false
    editor.onExit = { exited = true }
    editor.choose(.arrow)
    editor.handleEscape()
    try expect(editor.box.tool == nil && !exited, "First Escape deselects tool")
    editor.handleEscape()
    try expect(exited, "Second Escape exits editor")
    exited = false
    editor.act(.redact)
    editor.act(.cancel)
    try expect(exited && !editor.waiting, "Close button cancels active operation and exits")
    editor.onExit = nil
    // No system pasteboard access: seed a stand-in for the encoded bytes.
    editor.cachedPNG = Data([1])
    editor.history.commit([Mark.mask(CGRect(x: 40, y: 40, width: 240, height: 50))])
    try expect(editor.cachedPNG == nil, "Mask must invalidate cached export")
    editor.cachedPNG = Data([2])
    editor.history.undo()
    try expect(editor.cachedPNG == nil, "Undo must invalidate cached export")
    editor.cachedPNG = Data([3])
    editor.crop = CGRect(x: 20, y: 20, width: 1200, height: 520)
    try expect(editor.cachedPNG == nil, "Crop must invalidate cached export")
    var pinSize: CGSize?
    editor.onPin = { image, _ in pinSize = image.pixelBounds.size }
    guard let pinKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: "s", charactersIgnoringModifiers: "s",
                                        isARepeat: false, keyCode: UInt16(Command.pin.standard.code)) else {
        throw Failure("Synthetic pin key")
    }
    try expect(editor.handleKey(pinKey), "Editor-local pin shortcut")
    await editor.operation?.value
    try expect(pinSize == editor.crop?.size, "Pin crop resolution")
    editor.dispose()
    try checkScreenGestures(panel: panel, preferences: preferences)
    try await checkLongImage(panel: panel, preferences: preferences)
    panel.close()
}

/// Tall images stay readable, scroll within limits, and keep view and pixel positions aligned.
@MainActor
func checkLongImage(panel: NSPanel, preferences: Preferences) async throws {
    let frame = CGRect(x: 0, y: 0, width: 980, height: 650)
    let page = try ScrollScene(rows: 6000, viewport: 600, width: 1200).page
    let editor = EditorView(frame: frame, image: page, mode: .image, preferences: preferences, backing: 2, isLong: true)
    panel.contentView = editor
    panel.setContentSize(frame.size)
    editor.begin()
    try expect(editor.scale == 0.5 && editor.imageFrame == CGRect(x: 190, y: 60, width: 600, height: 3000),
               "Readable long image \(editor.imageFrame)")
    guard let toolbar = editor.controls else { throw Failure("Long image toolbar") }
    let toolbarFrame = toolbar.frame
    try expect(editor.bounds.contains(toolbarFrame), "Long image toolbar \(toolbarFrame)")
    try snapshot(editor, name: "Editor-Long")
    editor.scrollImage(by: 500)
    try expect(editor.imageFrame.minY == 60, "Scroll stops at the top")
    editor.scrollImage(by: -1000)
    try expect(editor.imageFrame.minY == -940 && editor.pixelPoint(CGPoint(x: 190, y: 60)) == CGPoint(x: 0, y: 2000),
               "Scrolled pixel position")
    editor.history.commit([Mark.mask(CGRect(x: 100, y: 2300, width: 500, height: 200))])
    try snapshot(editor, name: "Editor-Long-Scrolled")
    editor.scrollImage(by: -10_000)
    try expect(editor.imageFrame.maxY == 650 - 144 && toolbar.frame == toolbarFrame, "Scroll stops at the bottom")
    var pinned: (CGSize, CGRect)?
    editor.onPin = { image, frame in pinned = (image.pixelBounds.size, frame) }
    editor.act(.pin)
    await editor.operation?.value
    try expect(pinned?.0 == page.pixelBounds.size && (pinned?.1.height ?? .infinity) <= 650, "Long pin fits the screen")
    editor.dispose()
    let short = EditorView(frame: frame, image: try Sample.receipt(), mode: .image, preferences: preferences,
                           backing: 2, isLong: true)
    try expect(short.scrollRange == nil, "Short result keeps the fitted layout")
    short.dispose()

    let state = ScrollHUDState()
    state.size = CGSize(width: 1200, height: 4820)
    state.hasScrolled = true
    let run = try ScrollRun(ScrollScene(rows: 2600, viewport: 360), Array(stride(from: 0, through: 900, by: 90)))
    state.preview = run.stitcher.preview(width: Int(ScrollPreviewView.imageWidth * 2), height: 600)
    for (name, lost) in [("Scroll-HUD", false), ("Scroll-HUD-Lost", true)] {
        state.isLost = lost
        let host = NSHostingView(rootView: HStack(alignment: .top) {
            ScrollHUDView(state: state, onCancel: {}, onFinish: {})
            ScrollPreviewView(state: state).frame(width: 160, height: 330)
        }.padding(16))
        panel.setContentSize(host.fittingSize)
        panel.contentView = host
        try snapshot(host, name: name)
    }

    // Controls never cover the preview, also for small regions and regions at a screen edge
    let safe = CGRect(x: 12, y: 12, width: 1400, height: 860)
    for region in [CGRect(x: 300, y: 200, width: 600, height: 500), CGRect(x: 600, y: 400, width: 90, height: 90),
                   CGRect(x: 1000, y: 100, width: 420, height: 700), CGRect(x: 0, y: 0, width: 1424, height: 884)] {
        let preview = ScrollCaptureController.previewFrame(beside: region, in: safe)
        let controls = ScrollCaptureController.controlsFrame(size: CGSize(width: 380, height: 40), near: region, in: safe)
        try expect(safe.contains(preview) && safe.contains(controls), "Panels on screen for \(region)")
        try expect(region.width > 1400 || !preview.intersects(controls), "Panels overlap for \(region)")
    }
}

@MainActor
func checkScreenGestures(panel: NSPanel, preferences: Preferences) throws {
    let frame = CGRect(x: 0, y: 0, width: 980, height: 650)
    let window = CGRect(x: 140, y: 130, width: 1120, height: 540)
    let image = try fixture(width: 1960, height: 1300)
    let editor = EditorView(frame: frame, image: image, mode: .capture(windows: [window]),
                            preferences: preferences, backing: 2)
    panel.contentView = editor
    func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        let point = editor.convert(CGPoint(x: x, y: y), to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                              timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                              eventNumber: 1, clickCount: 1, pressure: 1) else {
            throw Failure("Synthetic selection gesture")
        }
        switch type {
        case .leftMouseDown: editor.mouseDown(with: event)
        case .leftMouseDragged: editor.mouseDragged(with: event)
        case .leftMouseUp: editor.mouseUp(with: event)
        default: throw Failure("Unexpected mouse event")
        }
    }
    try send(.leftMouseDown, 100, 100)
    try send(.leftMouseUp, 100, 100)
    try expect(editor.crop == window, "Single-click window capture")
    try send(.leftMouseDown, 630, 335)
    try send(.leftMouseDragged, 720, 425)
    try send(.leftMouseUp, 720, 425)
    try expect(editor.crop == CGRect(x: 140, y: 130, width: 1300, height: 720), "Resize bottom right")
    editor.spaceHeld = true
    try send(.leftMouseDown, 140, 150)
    try send(.leftMouseDragged, 160, 160)
    try send(.leftMouseUp, 160, 160)
    editor.spaceHeld = false
    try expect(editor.crop == CGRect(x: 180, y: 150, width: 1300, height: 720), "Space-drag")
    try send(.leftMouseDown, 880, 520)
    try send(.leftMouseDragged, 130, 130)
    try send(.leftMouseUp, 130, 130)
    try expect(editor.crop == CGRect(x: 260, y: 260, width: 1500, height: 780), "Reverse drag")
    editor.choose(.mask)
    editor.history.commit([Mark.mask(CGRect(x: 300, y: 300, width: 200, height: 100))])
    try send(.leftMouseDown, 250, 175)
    try send(.leftMouseDragged, 275, 175)
    try send(.leftMouseUp, 275, 175)
    try expect(editor.history.marks.first?.box.width == 250, "Mask edge adjustment")
    try send(.leftMouseDown, 200, 175)
    try send(.leftMouseUp, 200, 175)
    try expect(editor.history.marks.isEmpty, "Click to remove automatic mask")
    editor.choose(.text)
    try send(.leftMouseDown, 230, 200)
    guard let textBox = editor.textInput else { throw Failure("Text input missing") }
    try expect(textBox.frame.width < 120, "Text box should start compact, got \(textBox.frame.width)")
    textBox.string = "Line one\nLine two"
    editor.resizeTextInput()
    try expect(textBox.frame.width > 60 && textBox.frame.width < 220, "Text box should hug text, got \(textBox.frame.width)")
    editor.commitText()
    try expect(editor.history.marks.first?.text.contains("\n") == true, "Multiline annotation")
    // Drag text WHILE text tool is still active (no need to deselect tool first!)
    try send(.leftMouseDown, 235, 205)
    try send(.leftMouseDragged, 260, 230)
    try send(.leftMouseUp, 260, 230)
    try expect(editor.history.marks.first?.start == CGPoint(x: 510, y: 450), "Move text while tool active")
    editor.deleteSelection()
    try expect(editor.history.marks.isEmpty, "Delete selected annotation")
    // Draw a rectangle, then drag it by its border WHILE rectangle tool is still active
    editor.choose(.rectangle)
    try send(.leftMouseDown, 200, 180)
    try send(.leftMouseDragged, 300, 240)
    try send(.leftMouseUp, 300, 240)
    try expect(editor.history.marks.count == 1, "Draw rectangle")
    let origOrigin = editor.history.marks[0].box.origin
    try send(.leftMouseDown, 250, 180)
    try send(.leftMouseDragged, 270, 200)
    try send(.leftMouseUp, 270, 200)
    try expect(editor.history.marks.count == 1 && editor.history.marks[0].box.origin.x > origOrigin.x,
               "Drag rectangle border while rectangle tool active")
    // Live-edit selected rectangle color, width, and fill directly from StyleBar
    editor.choose(nil)
    try send(.leftMouseDown, 270, 200)
    try send(.leftMouseUp, 270, 200)
    try expect(editor.selected == editor.history.marks[0].id && editor.box.styleTool == .rectangle,
               "Selecting rectangle reveals its style inspector")
    editor.box.style.color = 0x245BE6
    editor.box.style.width = 14
    editor.box.style.filled = true
    try expect(editor.history.marks[0].style.color == 0x245BE6 &&
               editor.history.marks[0].style.width == 14 &&
               editor.history.marks[0].style.filled == true,
               "Live style update applied to selected annotation")
    editor.act(.undo)
    try expect(editor.history.marks[0].style.filled == false, "Undo reverts style change")
    // Verify capture-mode toolbar exposes the Record button and invokes onRecord with display-local points
    try expect(editor.canRecord, "Capture mode enables record action")
    try snapshot(editor, name: "Editor-Capture")
    var recordedRect: CGRect?
    editor.onRecord = { recordedRect = $0 }
    // Tiny crop is rejected without invoking onRecord
    editor.crop = CGRect(x: 100, y: 100, width: 10, height: 10)
    editor.act(.record)
    try expect(recordedRect == nil, "Tiny capture crop rejected for recording")
    // Valid crop converts pixels -> display-local points cleanly
    editor.crop = CGRect(x: 200, y: 120, width: 800, height: 500)
    guard let recordKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option,
                                           timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                           characters: "r", charactersIgnoringModifiers: "r",
                                           isARepeat: false, keyCode: UInt16(Command.record.standard.code)) else {
        throw Failure("Synthetic record key")
    }
    try expect(editor.handleKey(recordKey), "Editor-local record shortcut")
    try expect(recordedRect == CGRect(x: 100, y: 60, width: 400, height: 250),
               "Record region converted to display-local points: \(String(describing: recordedRect))")
    var scrolledRect: CGRect?
    editor.onScroll = { scrolledRect = $0 }
    editor.act(.scroll)
    try expect(scrolledRect == recordedRect, "Long screenshot region \(String(describing: scrolledRect))")
    var live: (rect: CGRect, shot: LiveShot)?
    editor.onLive = { live = ($0, $1) }
    editor.history.commit([.mask(CGRect(x: 300, y: 220, width: 50, height: 30))])
    editor.act(.live)
    try expect(live?.rect == recordedRect && live?.shot.image.width == 800 && live?.shot.image.height == 500,
               "Live Photo region \(String(describing: live?.rect))")
    try expect(live?.shot.marks.first?.box == CGRect(x: 100, y: 100, width: 50, height: 30), "Live Photo keeps annotations")
    let toolbar = NSHostingView(rootView: EditorToolbar(box: editor.box, preferences: preferences, width: 750, canRecord: true))
    let expected = ToolbarLayout.width(of: preferences.options.toolbar.rows(canRecord: true, width: 750)[0])
    try expect(toolbar.fittingSize.width == expected && toolbar.fittingSize.height == 44, "Toolbar in one row: \(toolbar.fittingSize), \(expected)")
    scrolledRect = nil
    editor.crop = CGRect(x: 100, y: 100, width: 600, height: 120)
    editor.act(.scroll)
    try expect(scrolledRect == nil, "Region too flat for a long screenshot")
    editor.dispose()

    // Snapshot floating Recording HUD (active & paused)
    let hudState = RecordingHUDState()
    hudState.elapsed = 14
    hudState.audioEnabled = true
    let hudHost = NSHostingView(rootView: RecordingHUDView(
        state: hudState,
        stopShortcut: "⌥R",
        onTogglePause: {},
        onDiscard: {},
        onStop: {}
    ).padding(16))
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.setContentSize(hudHost.fittingSize)
    panel.contentView = hudHost
    try snapshot(hudHost, name: "Record-HUD")
    panel.appearance = nil
}

@main
struct Checks {
    @MainActor
    static func main() async {
        do {
            if CommandLine.arguments.contains("--benchmark") {
                try Benchmark.run()
                return
            }
            if CommandLine.arguments.contains("--screenshots") {
                try await Screenshots.run()
                return
            }
            try checkOptions()
            try checkGeometry()
            try await checkRecording()
            async let long: Void = Task.detached {
                try checkLongRecognition()
                try checkDenseScreen()
                try checkTiltedText()
                try checkWatermark()
            }.value
            try await checkScrolling()
            try await long
            try checkPixels()
            try checkExportMetadata()
            try await checkLivePhoto()
            try checkShortcuts()
            try checkPatterns()
            try checkSensitiveText()
            try checkSensitiveLayout()
            try checkRecognition()
            try checkMosaicRedaction()
            try await checkInterface()
            try await checkTiltedEditor()
            try checkToolbarLayout()
            try await checkToolbarCustomizer()
            try await checkRedactStyle()
            print("PASS settings, geometry, recording, scrolling, render, history, PNG, metadata, Live Photo, input validation, OCR, tilted text, watermark, mosaic, QR, shortcuts, toolbar and editor")
        } catch {
            print("FAIL \(error.localizedDescription)")
            exit(1)
        }
    }
}
