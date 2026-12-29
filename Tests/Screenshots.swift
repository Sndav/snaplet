import SwiftUI

/// Generates authentic 2x Retina in-use product screenshots from the live Snaplet UI
/// into `design/screenshots/` for documentation and README showcase.
@MainActor
enum Screenshots {
    private static let outputDir = URL(fileURLWithPath: "design/screenshots")

    static func run() async throws {
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.applicationIconImage = NSImage(contentsOfFile: "design/Snaplet.png")
        let preferences = Preferences()
        preferences.options.language = .chinese
        preferences.options.toolbar = ToolbarLayout()
        preferences.options.redactStyle = .mosaic
        DisplayLanguage.chinese.activate()

        let panel = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: 1080, height: 700),
                             styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false

        try await captureEditorViews(panel: panel, preferences: preferences)
        try capturePinDesktop(panel: panel)
        try captureSettingsWindow(panel: panel, preferences: preferences)

        panel.close()
        print("OK generated README screenshots in design/screenshots/")
    }

    private static func save(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw Failure("Cannot allocate screenshot \(name)")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage else { throw Failure("Cannot render screenshot \(name)") }
        try image.png().write(to: outputDir.appendingPathComponent("\(name).png"))
    }

    private static func makeAnnotatedMarks() -> [Mark] {
        var rectStyle = Style()
        rectStyle.color = 0xFF3B30
        rectStyle.width = 5
        var rect = Mark(.rectangle, rectStyle, at: CGPoint(x: 320, y: 498))
        rect.extend(to: CGPoint(x: 672, y: 615))

        var arrowStyle = Style()
        arrowStyle.color = 0xFF3B30
        arrowStyle.width = 5
        var arrow = Mark(.arrow, arrowStyle, at: CGPoint(x: 920, y: 522))
        arrow.extend(to: CGPoint(x: 704, y: 558))

        var textStyle = Style()
        textStyle.color = 0xFF3B30
        textStyle.fontSize = 32
        var label = Mark(.text, textStyle, at: CGPoint(x: 944, y: 498))
        label.text = "核对金额"

        var mosaicStyle = Style()
        mosaicStyle.pixelSize = 24
        var mosaic = Mark(.mosaic, mosaicStyle, at: CGPoint(x: 336, y: 332))
        mosaic.extend(to: CGPoint(x: 760, y: 392))

        return [mosaic, rect, arrow, label]
    }

    private static func captureEditorViews(panel: KeyPanel, preferences: Preferences) async throws {
        let frame = CGRect(x: 0, y: 0, width: 1020, height: 660)
        panel.setFrame(frame, display: false)
        let sample = try Sample.receipt()

        // 1. Dark Mode: full annotation + 8-color & custom wheel StyleBar + hover tip
        panel.appearance = NSAppearance(named: .darkAqua)
        let darkEditor = EditorView(frame: frame, image: sample, mode: .image, preferences: preferences, backing: 2)
        panel.contentView = darkEditor
        darkEditor.begin()
        darkEditor.history.commit(makeAnnotatedMarks())
        darkEditor.choose(.rectangle)
        darkEditor.showHoverTip(L10n.Editor.smartRedactTip)
        // Align hover tip cleanly above the shield icon
        if let controls = darkEditor.controls, let tip = darkEditor.hoverTipView {
            tip.frame.origin = CGPoint(x: controls.frame.minX + 388 - tip.frame.width / 2,
                                       y: controls.frame.minY - tip.frame.height - 8)
        }
        try save(darkEditor, name: "editor-dark")
        darkEditor.dispose()

        // 2. Light Mode: frosted white glass toolbar + mosaic StyleBar
        panel.appearance = NSAppearance(named: .aqua)
        let lightEditor = EditorView(frame: frame, image: sample, mode: .image, preferences: preferences, backing: 2)
        panel.contentView = lightEditor
        lightEditor.begin()
        lightEditor.history.commit(makeAnnotatedMarks())
        lightEditor.choose(.mosaic)
        lightEditor.box.style.brush = true
        try save(lightEditor, name: "editor-light")
        lightEditor.dispose()

        // 3. Real Vision OCR Preview Popover
        panel.appearance = NSAppearance(named: .darkAqua)
        let ocrEditor = EditorView(frame: frame, image: sample, mode: .image, preferences: preferences, backing: 2)
        panel.contentView = ocrEditor
        ocrEditor.begin()
        ocrEditor.act(.ocr)
        await ocrEditor.operation?.value
        if let preview = ocrEditor.preview {
            preview.frame.origin = CGPoint(x: frame.midX - preview.frame.width / 2 + 120,
                                           y: frame.midY - preview.frame.height / 2 - 16)
        }
        try save(ocrEditor, name: "editor-ocr")
        ocrEditor.dispose()

        // 4. Real Vision Smart Redact (一键打码)
        let redactEditor = EditorView(frame: frame, image: sample, mode: .image, preferences: preferences, backing: 2)
        panel.contentView = redactEditor
        redactEditor.begin()
        redactEditor.act(.redact)
        await redactEditor.operation?.value
        redactEditor.feedback?.alphaValue = 1
        try save(redactEditor, name: "editor-redact")
        redactEditor.dispose()
    }

    private static func capturePinDesktop(panel: KeyPanel) throws {
        let sample = try Sample.receipt()
        let flattened = try Renderer(sample).flatten(sample.pixelBounds, marks: makeAnnotatedMarks())
        let nsImage = NSImage(cgImage: flattened, size: NSSize(width: 670, height: 330))
        let status = PinStatus()
        status.percent = 100

        let showcase = ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: NSColor(rgb: 0x1D2951)),
                    Color(nsColor: NSColor(rgb: 0x2B4C8C)),
                    Color(nsColor: NSColor(rgb: 0x2D88A8)),
                    Color(nsColor: NSColor(rgb: 0x5CC8C5))
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color(nsColor: NSColor(rgb: 0x53E4F7)).opacity(0.22))
                .frame(width: 440, height: 440)
                .blur(radius: 70)
                .offset(x: 240, y: 150)

            VStack(alignment: .trailing, spacing: 8) {
                PinBar(status: status, resetZoom: {}, menu: {}, close: {})
                    .shadow(color: .black.opacity(0.32), radius: 14, y: 5)

                Image(nsImage: nsImage)
                    .resizable()
                    .frame(width: 640, height: 315)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.38), radius: 28, y: 14)
            }
        }
        .frame(width: 920, height: 520)

        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setContentSize(CGSize(width: 920, height: 520))
        let host = NSHostingView(rootView: showcase)
        panel.contentView = host
        try save(host, name: "pin-desktop")
    }

    private static func captureSettingsWindow(panel: KeyPanel, preferences: Preferences) throws {
        func renderSettings(page: SettingsPage, dark: Bool, name: String) throws {
            let canvasSize = CGSize(width: 780, height: 588)
            let framed = ZStack {
                LinearGradient(
                    colors: dark
                        ? [Color(nsColor: NSColor(rgb: 0x161D2F)), Color(nsColor: NSColor(rgb: 0x0F1422))]
                        : [Color(nsColor: NSColor(rgb: 0xE7EFFA)), Color(nsColor: NSColor(rgb: 0xD8E4F6))],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                ZStack(alignment: .topLeading) {
                    SettingsView(preferences: preferences, page: page, sample: {})
                        .background(dark ? Color(nsColor: NSColor(rgb: 0x1E1E1E)) : Color(nsColor: NSColor(rgb: 0xF5F5F7)))
                    HStack(spacing: 8) {
                        Circle().fill(Color(nsColor: NSColor(rgb: 0xFF5F57))).frame(width: 12, height: 12)
                        Circle().fill(Color(nsColor: NSColor(rgb: 0xFEBC2E))).frame(width: 12, height: 12)
                        Circle().fill(Color(nsColor: NSColor(rgb: 0x28C840))).frame(width: 12, height: 12)
                    }
                    .padding(.leading, 16)
                    .padding(.top, 14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(dark ? 0.45 : 0.18), radius: 28, y: 12)
            }
            .frame(width: canvasSize.width, height: canvasSize.height)

            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.setContentSize(canvasSize)
            let host = NSHostingView(rootView: framed)
            panel.contentView = host
            try save(host, name: name)
        }

        try renderSettings(page: .general, dark: true, name: "settings-general")
        try renderSettings(page: .keys, dark: false, name: "settings-shortcuts")
        // Two hidden buttons and one-click redaction in front.
        preferences.options.toolbar.hide(.ellipse)
        preferences.options.toolbar.hide(.pen)
        preferences.options.toolbar.show(.redact, at: 0)
        try renderSettings(page: .toolbar, dark: false, name: "settings-toolbar")
        preferences.options.toolbar = ToolbarLayout()
    }
}
