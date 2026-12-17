import SwiftUI
import CoreImage.CIFilterBuiltins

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

func checkPatterns() throws {
    let examples: [(PrivacyKind, String)] = [
        (.phone, "+86 138-0000-0000"), (.email, "snaplet+test@example.com"),
        (.identity, "11010119900101001X"), (.card, "4111 1111 1111 1111")
    ]
    for (kind, example) in examples {
        let matcher = try SensitiveMatcher(kinds: [kind])
        try expect(matcher.matches(in: "示例 \(example) 结束").count == 1, "Pattern \(kind.title)")
        try expect(matcher.matches(in: "￥ 129.00").isEmpty, "False price match \(kind.title)")
    }
    let disabled = try SensitiveMatcher(kinds: [])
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
}

func checkRecognition() throws {
    let sample = try Sample.receipt()
    let matches = try Recognition.masks(in: sample, kinds: [.email])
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
    try expect(try Recognition.masks(in: masked, kinds: [.email]).isEmpty, "Rescan must see flattened image")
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
    guard case .masks(let regions) = try work.run(.redact) else { throw Failure("QR mask response") }
    try expect(regions.count == 1 && regions[0].minX >= 650, "Crop to image QR remap")
    let output = try Renderer(image).flatten(crop, marks: regions.map(Mark.mask))
    try expect(try Recognition.codes(in: output).isEmpty, "Masked QR remains readable")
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
    panel.close()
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
    editor.dispose()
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
            try checkPixels()
            try checkPatterns()
            try checkRecognition()
            try await checkInterface()
            print("PASS settings, geometry, render, history, PNG, input validation, OCR, QR, shortcuts and editor")
        } catch {
            print("FAIL \(error.localizedDescription)")
            exit(1)
        }
    }
}
