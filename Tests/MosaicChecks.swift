import SwiftUI

/// Blocks of one-click redaction as a mosaic: nothing shines through and nothing can be read again.
func checkMosaicRedaction() throws {
    // Fine stripes turn into a middle grey, so any original pixel stands out.
    let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
    let stripes = try picture(600, 400) { context in
        context.setFillColor(NSColor.black.cgColor)
        for x in stride(from: 0, to: 600, by: 4) { context.fill(CGRect(x: x, y: 0, width: 2, height: 400)) }
    }
    let before = NSBitmapImageRep(cgImage: stripes)
    for region in [Region(CGRect(x: 100, y: 120, width: 300, height: 40)), Region(CGRect(x: 100, y: 120, width: 300, height: 40), angle: 0.5),
                   Region(CGRect(x: 180, y: 100, width: 200, height: 200), angle: -0.12)] {
        let mark = Mark.redaction(region, style: .mosaic)
        try expect(mark.tool == .mosaic && mark.automatic && mark.region == region, "Mosaic of \(region)")
        try expect(mark.style.pixelSize >= min(region.rect.width, region.rect.height) * 0.75, "Block size \(mark.style.pixelSize)")
        let after = NSBitmapImageRep(cgImage: try Renderer(stripes).flatten(bounds, marks: [mark]))
        let inner = region.expanded(-1), outer = region.expanded(2)
        for y in 0..<400 {
            for x in 0..<600 {
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                var old = [0, 0, 0, 0], new = [0, 0, 0, 0]
                if inner.contains(point) {
                    after.getPixel(&new, atX: x, y: y)
                    try expect((50...205).contains(new[0]) && (50...205).contains(new[1]), "Original at \(point) in \(region): \(new)")
                } else if !outer.contains(point), x % 7 == 0 {
                    after.getPixel(&new, atX: x, y: y)
                    before.getPixel(&old, atX: x, y: y)
                    try expect(old == new, "Changed \(point) outside of \(region)")
                }
            }
        }
    }
    try expect(Mark.redaction(Region(bounds), style: .solid).tool == .mask, "Solid blocks")

    // Large text needs larger blocks. The secrets cannot be read again, whatever their size and angle.
    for (size, angle) in [(13, 0), (26, 0), (26, 0.16), (64, 0), (64, -0.2)] as [(CGFloat, CGFloat)] {
        let image = try picture(1300, 700) { context in
            context.translateBy(x: 100, y: 300)
            context.rotate(by: angle)
            _ = write("联系电话 13912345678", at: .zero, size: size)
            _ = write("邮箱 wang.xm@example.com", at: CGPoint(x: 0, y: size * 2), size: size)
        }
        let found = try Recognition.masks(in: image, kinds: [.phone, .email]).content
        let hidden = try Renderer(image).flatten(image.pixelBounds, marks: found.map { .redaction($0, style: .mosaic) })
        if size == 64, angle != 0 { try writeImage(hidden, "Mosaic") }
        let text = try Recognition.text(in: hidden, options: TextOptions()).filter { !$0.isWhitespace }
        try expect(found.count == 2 && !["139", "2345", "678", "wang", "xm@", "example"].contains(where: text.contains), "Readable at \(size) px, \(angle): \(text)")
        try expect(try Recognition.masks(in: hidden, kinds: Set(PrivacyKind.allCases)).all.isEmpty, "Nothing left at \(size) px, \(angle)")
    }
}

/// The settings choose between mosaic and solid blocks. Both can be moved, resized and removed.
@MainActor
func checkRedactStyle() async throws {
    let name = "SnapletTests-redact-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: name) else { throw Failure("Test defaults") }
    defer { defaults.removePersistentDomain(forName: name) }
    let preferences = Preferences(defaults: defaults)
    try expect(preferences.options.redactStyle == .mosaic, "Mosaic is the default")
    let frame = CGRect(x: 0, y: 0, width: 980, height: 650)
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    for style in RedactStyle.allCases {
        preferences.options.redactStyle = style
        let editor = EditorView(frame: frame, image: try Sample.receipt(), mode: .image, preferences: preferences, backing: 2)
        panel.contentView = editor
        editor.begin()
        editor.act(.redact)
        await editor.operation?.value
        try expect(!editor.history.marks.isEmpty && editor.history.marks.allSatisfy { $0.tool == style.tool && $0.automatic }, "\(style) blocks")
        try expect(editor.box.tool == style.tool, "Tool after redaction with \(style)")
        try snapshot(editor, name: "Redact-\(style)")

        func send(_ from: CGPoint, _ to: CGPoint?) throws {
            for (type, pixel) in [(.leftMouseDown, from), (.leftMouseDragged, to), (.leftMouseUp, to ?? from)] as [(NSEvent.EventType, CGPoint?)] {
                guard let pixel else { continue }
                let point = editor.convert(editor.viewRect(CGRect(origin: pixel, size: .zero)).origin, to: nil)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("Synthetic event") }
                switch type {
                case .leftMouseDown: editor.mouseDown(with: event)
                case .leftMouseDragged: editor.mouseDragged(with: event)
                default: editor.mouseUp(with: event)
                }
            }
        }
        for angle in [0, 0.4] as [CGFloat] {
            let mark = Mark.redaction(Region(CGRect(x: 500, y: 300, width: 200, height: 40), angle: angle), style: style)
            editor.history.commit([mark])
            let direction = CGPoint(x: 1, y: 0).turned(by: angle), center = mark.region.center
            let edge = center.offset(by: CGSize(width: direction.x * 100, height: direction.y * 100))
            try send(edge, edge.offset(by: CGSize(width: direction.x * 40, height: direction.y * 40)))
            let wider = editor.history.marks[0]
            try expect(abs(wider.region.rect.width - 240) < 3 && wider.angle == mark.angle && wider.id == mark.id, "\(style) edge at \(angle): \(wider.region)")
            try send(wider.region.center, nil)
            try expect(editor.history.marks.isEmpty, "Click removes a \(style) block at \(angle)")
        }
        editor.dispose()
    }
}
