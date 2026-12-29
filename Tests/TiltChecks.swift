import AppKit
import CoreImage.CIFilterBuiltins

private struct Label {
    let text: String
    let rect: CGRect
    let isSecret: Bool
}

/// Draws with the origin at the top left.
func picture(_ width: Int, _ height: Int, fill: Int = 0xFFFFFF, _ draw: (CGContext) throws -> Void) throws -> CGImage {
    let context = try Renderer.bitmap(width: width, height: height)
    context.setFillColor(NSColor(rgb: fill).cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    try draw(context)
    guard let image = context.makeImage() else { throw Failure("Picture fixture") }
    return image
}

func write(_ text: String, at point: CGPoint, size: CGFloat = 26, color: Int = 0x1D1D1F, alpha: CGFloat = 1) -> CGRect {
    let string = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(rgb: color).withAlphaComponent(alpha)
    ])
    string.draw(at: point)
    return CGRect(origin: point, size: string.size())
}

private func order(_ labels: inout [Label]) {
    let rows = [("收货人", "张晓明", true), ("联系电话", "138 0013 8000", true), ("电子邮箱", "zhang.xm@example.com", true),
                ("身份证号", "110101199001010015", true), ("下单时间", "2026-12-24 09:18:27", false), ("实付金额", "¥1,299.00", false)]
    for (index, row) in rows.enumerated() {
        let y = 60 + CGFloat(index) * 76
        labels.append(Label(text: row.0, rect: write(row.0, at: CGPoint(x: 60, y: y), color: 0x86868B), isSecret: false))
        labels.append(Label(text: row.1, rect: write(row.1, at: CGPoint(x: 300, y: y)), isSecret: row.2))
    }
}

private func check(_ name: String, _ labels: [Label], _ regions: [Region], _ place: (CGPoint) -> CGPoint) throws {
    for label in labels {
        let band = label.rect.insetBy(dx: 2, dy: label.rect.height * 0.28)
        let points = stride(from: band.minX, through: band.maxX, by: 4).flatMap { x in [band.minY, band.maxY].map { place(CGPoint(x: x, y: $0)) } }
        let share = Double(points.filter { point in regions.contains { $0.contains(point) } }.count) / Double(points.count)
        try expect(label.isSecret ? share == 1 : share < 0.1, "\(name): \(label.text) covered \(share)")
    }
}

/// Blocks have to follow the text when the picture, or a photo in it, is tilted.
func checkTiltedText() throws {
    let region = Region(CGRect(x: 100, y: 100, width: 200, height: 40), angle: 0.5)
    try expect(region.contains(CGPoint(x: 200, y: 120).offset(by: CGSize(width: 90 * cos(0.5), height: 90 * sin(0.5))))
               && !region.contains(CGPoint(x: 290, y: 120)), "Turned hit test")
    try expect(Region(region.rect, angle: .pi).angle == 0 && Region(region.rect, angle: .pi / 2) == Region(CGRect(x: 180, y: 20, width: 40, height: 200)),
               "Quarter turns need no angle")
    let limit = CGRect(x: 0, y: 0, width: 600, height: 400)
    let resized = region.resized([.right], to: CGPoint(x: 330, y: 190), inside: limit)
    try expect(resized.corners[0].distance(to: region.corners[0]) < 0.01 && resized.corners[3].distance(to: region.corners[3]) < 0.01
               && resized.rect.width > 210 && resized.angle == region.angle, "The other edge stays: \(resized)")
    let blank = try picture(600, 400) { _ in }
    let covered = try Renderer(blank).flatten(limit, marks: [Mark.mask(region)])
    let inside = region.expanded(-3).corners, outside = region.expanded(4).corners
    for point in inside { try expect(try color(covered, x: Int(point.x), y: Int(point.y)).redComponent < 0.2, "Turned block at \(point)") }
    for point in outside { try expect(try color(covered, x: Int(point.x), y: Int(point.y)).redComponent > 0.9, "Turned block too large at \(point)") }

    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data("https://example.com/pay".utf8)
    guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)),
          let code = CIContext().createCGImage(output, from: output.extent) else { throw Failure("Tilted QR fixture") }
    let codeRect = CGRect(x: 700, y: 330, width: 162, height: 162)
    var labels: [Label] = []
    let page = try picture(960, 540) { context in
        order(&labels)
        context.draw(code, in: codeRect)
    }
    let kinds = Set(PrivacyKind.allCases)
    for degrees in [2, 9, -24, 90] as [CGFloat] {
        let angle = degrees * .pi / 180, center = CGPoint(x: 700, y: 600)
        let tilted = try picture(1400, 1200, fill: 0xF4F1EA) { context in
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: angle)
            context.scaleBy(x: 1, y: -1)
            context.draw(page, in: CGRect(x: -480, y: -270, width: 960, height: 540))
        }
        let place = { (point: CGPoint) in CGPoint(x: point.x - 480, y: point.y - 270).turned(by: angle).offset(by: CGSize(width: center.x, height: center.y)) }
        let found = try Recognition.masks(in: tilted, kinds: kinds)
        try check("Tilted \(degrees)°", labels, found.content, place)
        try expect(found.watermark.isEmpty, "Tilted \(degrees)° has no watermark")
        let masked = try Renderer(tilted).flatten(tilted.pixelBounds, marks: found.content.map { .redaction($0, style: .mosaic) })
        try expect(try Recognition.codes(in: masked).isEmpty, "Tilted \(degrees)° QR remains readable")
        if degrees == 9 { try writeImage(masked, "Tilted") }
    }

    // Turned level, this picture would be larger than a valid bitmap.
    let long = try picture(1400, 16000) { context in
        for y in [300, 15600] {
            context.saveGState()
            context.translateBy(x: 700, y: CGFloat(y))
            context.rotate(by: -0.4)
            _ = write("联系电话 13912345678", at: .zero, size: 40)
            context.restoreGState()
        }
    }
    try expect(try Recognition.masks(in: long, kinds: [.phone]).content.count == 2, "Slanted words in a long picture")

    // A photo in a window: the text around it is level, its grey labels are no watermark.
    var level: [Label] = []
    let window = try picture(1700, 1300) { context in
        for index in 0..<12 { _ = write("今天的会议改到下午三点，地点不变", at: CGPoint(x: 60 + CGFloat(index % 3) * 520, y: 30 + CGFloat(index / 3) * 50)) }
        level.append(Label(text: "level phone", rect: write("13912345678", at: CGPoint(x: 60, y: 1230)), isSecret: true))
        context.translateBy(x: 850, y: 740)
        context.rotate(by: -0.24)
        context.scaleBy(x: 1, y: -1)
        context.draw(page, in: CGRect(x: -480, y: -270, width: 960, height: 540))
    }
    let found = try Recognition.masks(in: window, kinds: kinds)
    try check("Level text", level, found.content) { $0 }
    try check("Tilted photo", labels, found.content) {
        CGPoint(x: $0.x - 480, y: $0.y - 270).turned(by: -0.24).offset(by: CGSize(width: 850, height: 740))
    }
    try expect(found.watermark.isEmpty, "Grey labels of a photo: \(found.watermark)")
}

/// A faint, slanted name over the whole screen. The content hides some copies from OCR.
func checkWatermark() throws {
    let kinds = Set(PrivacyKind.allCases), angle = -0.35
    func screen(_ mark: String?, alpha: CGFloat, dark: Bool) throws -> (image: CGImage, labels: [Label], copies: [Region]) {
        var labels: [Label] = [], copies: [Region] = []
        let image = try picture(1400, 900, fill: dark ? 0x1E1E1E : 0xFFFFFF) { context in
            order(&labels)
            for index in 0..<9 {
                let text = "第 \(index + 1) 段：地铁 10 号线因施工临时停运，请改乘 4 号线"
                labels.append(Label(text: text, rect: write(text, at: CGPoint(x: 700, y: 60 + CGFloat(index) * 90), color: dark ? 0xE6E6E6 : 0x1D1D1F), isSecret: false))
            }
            guard let mark else { return }
            for (row, y) in stride(from: 70, to: 900, by: 190).enumerated() {
                for x in stride(from: row % 2 == 0 ? 40 : 200, to: 1400, by: 320) {
                    context.saveGState()
                    context.translateBy(x: CGFloat(x), y: CGFloat(y))
                    context.rotate(by: angle)
                    let rect = write(mark, at: .zero, size: 28, color: dark ? 0xFFFFFF : 0, alpha: alpha)
                    context.restoreGState()
                    let center = CGPoint(x: rect.midX, y: rect.midY).turned(by: angle).offset(by: CGSize(width: x, height: y))
                    copies.append(Region(CGRect(x: center.x - rect.width / 2, y: center.y - rect.height / 2, width: rect.width, height: rect.height), angle: angle))
                }
            }
        }
        return (image, labels, copies)
    }
    let bounds = CGRect(x: 0, y: 0, width: 1400, height: 900)
    for (mark, alpha, dark) in [("王小明 8023", 0.08, false), ("wangxiaoming", 0.10, true), ("李思远 A10234", 0.03, false)] as [(String, CGFloat, Bool)] {
        let sample = try screen(mark, alpha: alpha, dark: dark)
        let found = try Recognition.masks(in: sample.image, kinds: kinds)
        let missed = sample.copies.filter { copy in
            bounds.contains(copy.bounds) && !found.watermark.contains { block in copy.expanded(-5).corners.allSatisfy(block.contains) }
        }
        try expect(missed.isEmpty, "\(mark) \(alpha): missed \(missed.map(\.center)) of \(sample.copies.count)")
        let stray = found.watermark.filter { block in !sample.copies.contains { $0.contains(block.center) } }
        try expect(stray.isEmpty, "\(mark) \(alpha): blocks without a watermark \(stray)")
        // The watermark crosses some labels, so only the numbers have to be found.
        if !dark { try check(mark, sample.labels.filter { $0.isSecret && $0.text != "张晓明" }, found.all) { $0 } }
        if alpha == 0.08 {
            try writeImage(try Renderer(sample.image).flatten(bounds, marks: found.all.map { .redaction($0, style: .mosaic) }), "Watermark")
            try expect(try Recognition.masks(in: sample.image, kinds: kinds.subtracting([.watermark])).watermark.isEmpty, "Watermark switched off")
            let only = try Recognition.masks(in: sample.image, kinds: [.watermark])
            try expect(only.content.isEmpty && only.watermark.count >= sample.copies.count - 4, "Watermark only: \(only.watermark.count)")
            let crop = CGRect(x: 100, y: 50, width: 1200, height: 800)
            guard case .masks(let moved) = try ImageWork(image: sample.image, crop: crop, marks: [], kinds: [.watermark]).run(.redact) else {
                throw Failure("Watermark response")
            }
            try expect(sample.copies.filter { crop.contains($0.bounds) }.allSatisfy { copy in moved.watermark.contains { $0.contains(copy.center) } },
                       "Watermark in a crop")
        }
    }

    for dark in [false, true] {
        let clean = try screen(nil, alpha: 0, dark: dark)
        try expect(try Recognition.masks(in: clean.image, kinds: kinds).watermark.isEmpty, "No watermark, dark \(dark)")
    }
    // Slanted dates below a chart and a ribbon in a corner are content.
    let chart = try picture(1400, 700) { context in
        for index in 0..<8 { _ = write("共 1,284 条记录，第 \(index + 1) / 65 页", at: CGPoint(x: 60, y: 40 + CGFloat(index) * 50)) }
        for index in 0..<10 {
            context.saveGState()
            context.translateBy(x: 80 + CGFloat(index) * 120, y: 640)
            context.rotate(by: -.pi / 4)
            _ = write("2026-12-\(10 + index)", at: .zero, size: 22, color: 0x9A9AA0)
            context.restoreGState()
        }
        context.translateBy(x: 1180, y: 60)
        context.rotate(by: .pi / 4)
        _ = write("限时特惠", at: .zero, size: 30, color: 0xD0342C)
    }
    let found = try Recognition.masks(in: chart, kinds: kinds)
    try expect(found.watermark.isEmpty, "Chart labels: \(found.watermark)")
}

/// The watermark blocks are a step of their own, and a turned block moves and stays turned.
@MainActor
func checkTiltedEditor() async throws {
    let angle = -0.35
    let image = try picture(1300, 800) { context in
        var labels: [Label] = []
        order(&labels)
        for y in stride(from: 100, to: 800, by: 190) {
            for x in stride(from: 60, to: 1300, by: 320) {
                context.saveGState()
                context.translateBy(x: CGFloat(x), y: CGFloat(y))
                context.rotate(by: angle)
                _ = write("王小明 8023", at: .zero, size: 28, color: 0, alpha: 0.08)
                context.restoreGState()
            }
        }
    }
    let frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
    let editor = EditorView(frame: frame, image: image, mode: .image, preferences: Preferences(), backing: 2)
    panel.contentView = editor
    editor.begin()
    editor.act(.redact)
    await editor.operation?.value
    let all = editor.history.marks
    editor.act(.undo)
    let content = editor.history.marks
    try expect(!content.isEmpty && content.allSatisfy { $0.angle == 0 } && all.count >= content.count + 14,
               "Watermark step: \(all.count) blocks, \(content.count) after undo")
    editor.act(.undo)
    try expect(editor.history.marks.isEmpty, "Content step")

    let mask = Mark.mask(Region(CGRect(x: 500, y: 380, width: 240, height: 40), angle: 0.6))
    editor.history.commit([mask])
    editor.choose(.mask)
    func event(_ type: NSEvent.EventType, _ pixel: CGPoint) throws -> NSEvent {
        let point = editor.convert(editor.viewRect(CGRect(origin: pixel, size: .zero)).origin, to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("Synthetic event") }
        return event
    }
    func drag(_ start: CGPoint, _ end: CGPoint) throws -> Region? {
        editor.mouseDown(with: try event(.leftMouseDown, start))
        editor.mouseDragged(with: try event(.leftMouseDragged, end))
        editor.mouseUp(with: try event(.leftMouseUp, end))
        return editor.history.marks.count == 1 ? editor.history.marks[0].region : nil
    }
    // Near the end of the turned block, outside of the rectangle before the turn.
    let grip = CGPoint(x: 80, y: 0).turned(by: 0.6).offset(by: CGSize(width: 620, height: 400))
    let moved = try drag(grip, grip.offset(by: CGSize(width: -60, height: 30)))
    try expect(moved?.angle == 0.6 && (moved?.center.distance(to: CGPoint(x: 560, y: 430)) ?? 99) < 3, "Moved block: \(String(describing: moved))")
    let edge = CGPoint(x: 120, y: 0).turned(by: 0.6).offset(by: CGSize(width: 560, height: 430))
    let wider = try drag(edge, edge.offset(by: CGSize(width: 50 * cos(0.6), height: 50 * sin(0.6))))
    try expect(wider?.angle == 0.6 && abs((wider?.rect.width ?? 0) - 290) < 4 && abs((wider?.rect.height ?? 0) - 40) < 0.01,
               "Resized block: \(String(describing: wider))")
}
