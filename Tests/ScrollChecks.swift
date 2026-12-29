import AppKit

/// Simulates scrolling a page inside a fixed viewport, including the parts of real apps that
/// usually break stitching: sticky bars, floating buttons, scroll bars and overscroll.
struct ScrollScene: Sendable {
    let page: CGImage
    let width: Int
    let viewport: Int
    var header = 0
    var footer = 0
    var sidebar = 0
    var button = false
    var scrollBar = false

    init(rows: Int, viewport: Int, width: Int = 400, seed: Int = 0, repeating: Bool = false) throws {
        self.width = width
        self.viewport = viewport
        let context = try Renderer.bitmap(width: width, height: rows)
        context.translateBy(x: 0, y: CGFloat(rows))
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: rows))
        let words = ["截图", "滚动", "selection", "stitch", "订单", "overlap", "页面", "桌面", "frame", "2026", "预览", "scroll"]
        var state = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15
        func next(_ limit: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(limit))
        }
        for (line, y) in stride(from: 12, to: rows - 20, by: 24).enumerated() {
            if repeating {
                context.setFillColor(NSColor(white: 0.85, alpha: 1).cgColor)
                context.fill(CGRect(x: 0, y: y, width: width, height: 1))
            }
            let count = repeating ? 1 : 1 + next(5)
            let text = "\(line) " + (0..<count).map { _ in repeating ? "row" : words[next(words.count)] }.joined(separator: " ")
            (text as NSString).draw(at: CGPoint(x: 60 + (repeating ? 0 : next(3) * 10), y: y + 2), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black
            ])
        }
        guard let image = context.makeImage() else { throw Failure("Scroll page") }
        page = image
    }

    /// `offset` may lie outside the page, which shows blank rows as elastic scrolling does.
    func frame(at offset: Int) throws -> CGContext {
        let context = try Renderer.bitmap(width: width, height: viewport)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: viewport))
        guard let target = context.data, let source = page.dataProvider?.data,
              let bytes = CFDataGetBytePtr(source) else { throw Failure("Scroll frame") }
        for y in 0..<viewport where offset + y >= 0 && offset + y < page.height {
            memcpy(target.advanced(by: y * context.bytesPerRow), bytes + (offset + y) * page.bytesPerRow, width * 4)
        }
        func fill(_ rect: CGRect, _ color: NSColor) {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: rect.minX, y: CGFloat(viewport) - rect.maxY, width: rect.width, height: rect.height))
        }
        if sidebar > 0 {
            for y in stride(from: 0, to: viewport, by: 18) {
                fill(CGRect(x: 0, y: y, width: sidebar, height: 18), y % 36 == 0 ? .systemTeal : .systemIndigo)
            }
        }
        if header > 0 {
            fill(CGRect(x: 0, y: 0, width: width, height: header), .systemBlue)
            fill(CGRect(x: 20, y: header / 3, width: 90, height: header / 3), .white)
        }
        if footer > 0 {
            fill(CGRect(x: 0, y: viewport - footer, width: width, height: footer), .systemGreen)
            fill(CGRect(x: 40, y: viewport - footer * 2 / 3, width: 120, height: footer / 3), .white)
        }
        if button { fill(CGRect(x: width - 70, y: viewport - 60, width: 36, height: 36), .systemRed) }
        if scrollBar {
            let track = viewport - 50
            let y = track * max(0, min(offset, page.height - viewport)) / max(1, page.height - viewport)
            fill(CGRect(x: width - 10, y: y, width: 7, height: 50), .gray)
        }
        return context
    }

    /// The number of rows in `image` that differ from the page, ignoring some columns.
    func mismatches(_ image: CGImage, from start: Int, rows: Range<Int>, columns: Range<Int>) throws -> Int {
        guard let a = image.dataProvider?.data, let b = page.dataProvider?.data,
              let left = CFDataGetBytePtr(a), let right = CFDataGetBytePtr(b) else { throw Failure("Scroll pixels") }
        return rows.filter { row in
            let source = start + row
            guard source >= 0, source < page.height else { return true }
            let x = columns.lowerBound * 4
            return (0..<columns.count).contains { column in
                let offset = x + column * 4
                return memcmp(left + row * image.bytesPerRow + offset, right + source * page.bytesPerRow + offset, 3) != 0
            }
        }.count
    }
}

struct ScrollRun {
    let stitcher: ScrollStitcher
    var steps: [ScrollStitcher.Step] = []

    init(_ scene: ScrollScene, _ offsets: [Int], restAt: Set<Int> = [], limit: Int = CGImage.maximumSide) throws {
        stitcher = ScrollStitcher(width: scene.width, height: scene.viewport, scale: 1, limit: limit)
        var time = 0.0
        for (index, offset) in offsets.enumerated() {
            let frame = try scene.frame(at: offset)
            guard let data = frame.data else { throw Failure("Scroll frame data") }
            steps.append(stitcher.add(data, bytesPerRow: frame.bytesPerRow, time: time))
            if steps.last == .full { break }
            time += restAt.contains(index) ? 0.5 : 1.0 / 60
        }
    }

    func image() throws -> CGImage {
        stitcher.trimOverscroll()
        return try stitcher.image()
    }
}

/// The parts share nothing but the immutable page, so they run side by side.
func checkScrolling() async throws {
    let page = try ScrollScene(rows: 2600, viewport: 360)
    let steps: [(String, [Int])] = [
        ("slow", Array(stride(from: 0, through: 180, by: 3))),
        ("ticks", Array(stride(from: 0, through: 1200, by: 120))),
        ("large", Array(stride(from: 0, through: 1500, by: 300))),
        ("uneven", [0, 1, 2, 5, 40, 41, 160, 163, 400, 640, 641, 900])
    ]
    var parts: [@Sendable () throws -> Void] = []
    for (name, offsets) in steps { parts.append { try checkExactScrolling(page, name, offsets) } }
    for step in [7, 60, 110, 200] { parts.append { try checkStickyBars(page, step: step) } }
    parts += [
        { try checkScrollDirections(page) }, { try checkStickyBarsUpward(page) }, { try checkSidebar(page) },
        { try checkLostPosition(page) }, { try checkOverscroll(page) }, { try checkRepeatingRows() },
        { try checkScrollLimits(page) }
    ]
    try await withThrowingTaskGroup(of: Void.self) { group in
        for part in parts { group.addTask { try part() } }
        try await group.waitForAll()
    }
}

/// Slow, fast and uneven steps all reproduce the page exactly.
private func checkExactScrolling(_ page: ScrollScene, _ name: String, _ offsets: [Int]) throws {
    let image = try ScrollRun(page, offsets).image()
    let last = offsets.last ?? 0
    try expect(image.width == page.width && image.height == last + page.viewport,
               "Stitched \(name) size \(image.height), expected \(last + page.viewport)")
    try expect(try page.mismatches(image, from: 0, rows: 0..<image.height, columns: 0..<page.width) == 0,
               "Stitched \(name) pixels")
}

/// Going back adds nothing, and going above the start extends the top.
private func checkScrollDirections(_ page: ScrollScene) throws {
    let image = try ScrollRun(page, [600, 700, 800, 700, 560, 450, 340, 450, 700, 860]).image()
    try expect(image.height == 860 - 340 + page.viewport, "Bidirectional height \(image.height)")
    try expect(try page.mismatches(image, from: 340, rows: 0..<image.height, columns: 0..<page.width) == 0,
               "Bidirectional pixels")
}

private func withBars(_ page: ScrollScene) -> ScrollScene {
    var scene = page
    scene.header = 48
    scene.footer = 40
    scene.button = true
    scene.scrollBar = true
    return scene
}

/// Sticky bars appear once, floating buttons and scroll bars leave no trail.
private func checkStickyBars(_ page: ScrollScene, step: Int) throws {
    let scene = withBars(page)
    let offsets = Array(stride(from: 0, through: min(1400, step * 60), by: step))
    let image = try ScrollRun(scene, offsets).image()
    try expect(image.height == (offsets.last ?? 0) + scene.viewport, "Sticky height \(image.height) at \(step)")
    let wrong = try scene.mismatches(image, from: 0, rows: 48..<(image.height - 62), columns: 0..<384)
    try expect(wrong == 0, "Sticky bars left \(wrong) rows at step \(step)")
    try expect(try color(image, x: 5, y: 10).blueComponent > 0.8
               && color(image, x: 5, y: image.height - 5).greenComponent > 0.6, "Sticky bars kept at both ends")
    if step == 60 { try writeImage(image, "Scroll-Sticky") }
}

private func checkStickyBarsUpward(_ page: ScrollScene) throws {
    let scene = withBars(page)
    let image = try ScrollRun(scene, Array(stride(from: 1400, through: 200, by: -60))).image()
    try expect(try scene.mismatches(image, from: 200, rows: 48..<(image.height - 62), columns: 0..<384) == 0,
               "Sticky header while scrolling up")
}

/// A static sidebar must not hide the movement.
private func checkSidebar(_ page: ScrollScene) throws {
    var scene = page
    scene.sidebar = 50
    let image = try ScrollRun(scene, Array(stride(from: 0, through: 900, by: 45))).image()
    try expect(try scene.mismatches(image, from: 0, rows: 0..<image.height, columns: 50..<400) == 0
               && image.height == 900 + page.viewport, "Static sidebar \(image.height)")
}

/// Skipping content is reported instead of being stitched, and scrolling back recovers.
private func checkLostPosition(_ page: ScrollScene) throws {
    let run = try ScrollRun(page, [0, 100, 900, 960, 300, 420])
    try expect(run.steps[2] == .lost && run.steps[3] == .lost && run.steps[4] == .moved(200),
               "Lost and recovered \(run.steps)")
    let image = try run.image()
    try expect(try page.mismatches(image, from: 0, rows: 0..<image.height, columns: 0..<page.width) == 0,
               "Pixels after recovery")
}

/// Elastic overscroll at either end leaves no blank rows.
private func checkOverscroll(_ page: ScrollScene) throws {
    let end = page.page.height - page.viewport
    let bottom = try ScrollRun(page, [end - 200, end - 80, end, end + 40, end + 70, end + 40, end + 10, end],
                               restAt: [0]).image()
    try expect(bottom.height == 200 + page.viewport, "Bottom bounce \(bottom.height)")
    let top = try ScrollRun(page, [0, -30, -60, -20, 0, 90, 180], restAt: [0, 4]).image()
    try expect(top.height == 180 + page.viewport, "Top bounce \(top.height)")
}

/// A table of nearly identical rows follows the real movement.
private func checkRepeatingRows() throws {
    let table = try ScrollScene(rows: 2600, viewport: 360, repeating: true)
    let image = try ScrollRun(table, Array(stride(from: 0, through: 1200, by: 20))).image()
    try expect(try table.mismatches(image, from: 0, rows: 0..<image.height, columns: 0..<table.width) == 0
               && image.height == 1560, "Repeating rows \(image.height)")
}

/// No movement keeps a single screen, and the size limit ends the capture in both directions.
private func checkScrollLimits(_ page: ScrollScene) throws {
    let idle = try ScrollRun(page, [300, 300, 300])
    try expect(idle.steps == [.still, .still, .still] && idle.stitcher.totalHeight == page.viewport, "Standstill")
    try expect(ScrollStitcher(width: 400, height: 2000, scale: 1).maximumHeight == 16_384, "Side limit")
    try expect(ScrollStitcher(width: 5000, height: 2000, scale: 2).maximumHeight == 8000, "Pixel limit")
    for (offsets, start) in [(Array(stride(from: 0, through: 1600, by: 160)), 0),
                             (Array(stride(from: 1600, through: 0, by: -160)), 1600 + 360 - 1111)] {
        let run = try ScrollRun(page, offsets, limit: 1111)
        try expect(run.steps.last == .full && run.stitcher.totalHeight == 1111,
                   "Full at \(run.stitcher.totalHeight), \(run.steps)")
        let image = try run.stitcher.image()
        try expect(try page.mismatches(image, from: start, rows: 0..<image.height, columns: 0..<page.width) == 0,
                   "Pixels at the limit")
        guard let preview = run.stitcher.preview(width: 160, height: 300) else { throw Failure("Live preview") }
        try expect(preview.width == 160 && (280...301).contains(preview.height), "Preview size \(preview.height)")
    }
}
