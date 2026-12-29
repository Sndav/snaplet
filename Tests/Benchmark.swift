import AppKit

// Run in an optimized process. The synthetic canvas avoids screen permissions,
// unpredictable desktop content and clipboard writes during measurements.
@MainActor
enum Benchmark {
    static func measure(_ label: String, count: Int, _ work: () throws -> Void) rethrows {
        try autoreleasepool(invoking: work)
        var times: [Double] = []
        for _ in 0..<count {
            let start = DispatchTime.now().uptimeNanoseconds
            try autoreleasepool(invoking: work)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            times.append(Double(elapsed) / 1_000_000)
        }
        times.sort()
        let median = times[count / 2]
        let p95 = times[Int(ceil(Double(count) * 0.95)) - 1]
        print("\(label), n=\(count)", String(format: "median %.3f ms, p95 %.3f ms", median, p95))
    }

    static func run() throws {
        _ = NSApplication.shared
        let width = 3840
        let height = 2160
        let context = try Renderer.bitmap(width: width, height: height)
        let sample = try Sample.receipt()
        context.setFillColor(NSColor.ink.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for x in [240, 2100] {
            for y in [260, 1180] {
                context.draw(sample, in: CGRect(x: x, y: y, width: sample.width, height: sample.height))
            }
        }
        guard let image = context.makeImage() else { throw Failure("4K fixture allocation") }
        let renderer = Renderer(image)
        var marks: [Mark] = []
        for offset in stride(from: 0, to: 2800, by: 200) {
            var shape = Mark(.rectangle, Style(), at: CGPoint(x: 50 + offset, y: 500))
            shape.extend(to: CGPoint(x: 250 + offset, y: 800))
            marks.append(shape)
        }
        var mosaic = Mark(.mosaic, Style(), at: CGPoint(x: 390, y: 400))
        mosaic.extend(to: CGPoint(x: 960, y: 470))
        marks.append(mosaic)
        marks.append(Mark.mask(CGRect(x: 2450, y: 1250, width: 460, height: 75)))
        let target = try Renderer.bitmap(width: width, height: height)
        target.translateBy(x: 0, y: CGFloat(height))
        target.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: target, flipped: true)
        var pen = Mark(.pen, Style(), at: CGPoint(x: 0, y: 595))
        for x in 1...1000 {
            pen.extend(to: CGPoint(x: CGFloat(x), y: 595 + sin(CGFloat(x) * 0.1) * 28))
        }
        marks.append(pen)
        measure("4K / 17 marks / 80 × 80 dirty region", count: 301) {
            target.saveGState()
            target.clip(to: CGRect(x: 960, y: 550, width: 80, height: 80))
            renderer.drawBase(in: target)
            renderer.draw(marks, in: target)
            target.restoreGState()
        }
        try measure("4K / 17 marks / flatten", count: 31) {
            let output = try Renderer(image).flatten(image.pixelBounds, marks: marks)
            try expect(output.width == width, "4K flatten")
        }
        let output = try renderer.flatten(image.pixelBounds, marks: marks)
        try measure("4K / PNG encoding", count: 11) {
            let bytes = try output.png()
            try expect(bytes.count > 0, "PNG")
        }
        try measure("1340 × 660 / OCR + QR", count: 7) {
            let regions = try Recognition.masks(in: sample, kinds: Set(PrivacyKind.allCases))
            try expect(!regions.all.isEmpty, "OCR")
        }
        let preferences = Preferences()
        let editor = EditorView(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                image: image, mode: .capture(windows: []),
                                preferences: preferences, backing: 2)
        var step: CGFloat = 0
        measure("4K / GPU selection drag frame", count: 501) {
            step += 1
            let w = 600 + step.truncatingRemainder(dividingBy: 900)
            let h = 400 + step.truncatingRemainder(dividingBy: 500)
            editor.crop = CGRect(x: 200, y: 150, width: w, height: h)
            editor.syncOverlay()
        }
        editor.crop = CGRect(x: 100, y: 100, width: 3200, height: 1800)
        var arrowDraft = Mark(.arrow, Style(), at: CGPoint(x: 300, y: 300))
        measure("4K / GPU vector arrow drag frame", count: 501) {
            step += 2
            arrowDraft.extend(to: CGPoint(x: 500 + step.truncatingRemainder(dividingBy: 1200), y: 900))
            editor.draft = arrowDraft
            editor.syncDraft()
        }
        editor.dispose()
    }
}
