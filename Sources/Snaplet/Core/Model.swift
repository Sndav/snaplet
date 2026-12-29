import AppKit

extension CGPoint {
    func offset(by delta: CGSize) -> CGPoint {
        CGPoint(x: x + delta.width, y: y + delta.height)
    }

    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }

    /// Clockwise on screen, because y grows downwards.
    func turned(by angle: CGFloat, around center: CGPoint = .zero) -> CGPoint {
        guard angle != 0 else { return self }
        let dx = x - center.x, dy = y - center.y
        return CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle), y: center.y + dx * sin(angle) + dy * cos(angle))
    }

    func clamped(to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(x, bounds.minX), bounds.maxX),
                y: min(max(y, bounds.minY), bounds.maxY))
    }
}

extension CGRect {
    init(from start: CGPoint, to end: CGPoint) {
        self.init(x: min(start.x, end.x), y: min(start.y, end.y),
                  width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    func expanded(_ margin: CGFloat) -> CGRect {
        insetBy(dx: -margin, dy: -margin)
    }

    func clampedOrigin(in bounds: CGRect) -> CGRect {
        let x = max(bounds.minX, min(minX, bounds.maxX - width))
        let y = max(bounds.minY, min(minY, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

/// A rectangle turned around its centre, for text in tilted pictures.
struct Region: Equatable {
    var rect: CGRect
    /// Clockwise, in radians, from more than -90° to 90°.
    var angle: CGFloat

    init(_ rect: CGRect, angle: CGFloat = 0) {
        // Upside down is the same rectangle, and on its side needs no angle.
        let half = (angle / .pi).rounded()
        var angle = angle - half * .pi
        var rect = rect
        if abs(abs(angle) - .pi / 2) < 0.005 {
            rect = CGRect(x: rect.midX - rect.height / 2, y: rect.midY - rect.width / 2, width: rect.height, height: rect.width)
            angle = 0
        }
        self.rect = rect
        self.angle = abs(angle) < 0.005 ? 0 : angle
    }

    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    var corners: [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)].map { $0.turned(by: angle, around: center) }
    }

    var bounds: CGRect {
        guard angle != 0 else { return rect }
        let corners = corners
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(from: CGPoint(x: xs.min()!, y: ys.min()!), to: CGPoint(x: xs.max()!, y: ys.max()!))
    }

    var path: CGPath {
        let path = CGMutablePath()
        path.addLines(between: corners)
        path.closeSubpath()
        return path
    }

    /// The same point for the rectangle before it is turned.
    func level(_ point: CGPoint) -> CGPoint {
        point.turned(by: -angle, around: center)
    }

    func contains(_ point: CGPoint) -> Bool {
        rect.contains(level(point))
    }

    func contains(_ other: CGRect) -> Bool {
        Region(other).corners.allSatisfy { rect.insetBy(dx: -0.01, dy: -0.01).contains(level($0)) }
    }

    func offsetBy(dx: CGFloat, dy: CGFloat) -> Region {
        var result = self
        result.rect = rect.offsetBy(dx: dx, dy: dy)
        return result
    }

    func expanded(_ margin: CGFloat) -> Region {
        var result = self
        result.rect = rect.expanded(margin)
        return result
    }

    /// Moves some edges and keeps the opposite ones where they are on screen.
    func resized(_ edges: Edges, to point: CGPoint, inside limit: CGRect) -> Region {
        guard angle != 0 else { return Region(edges.resized(rect, to: point, inside: limit)) }
        let changed = edges.resized(rect, to: level(point.clamped(to: limit)), inside: .infinite)
        let middle = CGPoint(x: changed.midX, y: changed.midY).turned(by: angle, around: center)
        var result = self
        result.rect = CGRect(x: middle.x - changed.width / 2, y: middle.y - changed.height / 2,
                             width: changed.width, height: changed.height)
        return result
    }
}

struct Edges: OptionSet {
    let rawValue: Int
    static let left = Edges(rawValue: 1)
    static let top = Edges(rawValue: 2)
    static let right = Edges(rawValue: 4)
    static let bottom = Edges(rawValue: 8)

    static func near(_ point: CGPoint, in rect: CGRect, radius: CGFloat) -> Edges {
        guard rect.expanded(radius).contains(point) else { return [] }
        var result: Edges = []
        if abs(point.x - rect.minX) <= radius {
            result.insert(.left)
        } else if abs(point.x - rect.maxX) <= radius {
            result.insert(.right)
        }
        if abs(point.y - rect.minY) <= radius {
            result.insert(.top)
        } else if abs(point.y - rect.maxY) <= radius {
            result.insert(.bottom)
        }
        return result
    }

    func resized(_ rect: CGRect, to point: CGPoint, inside limit: CGRect) -> CGRect {
        let point = point.clamped(to: limit)
        let start = CGPoint(x: contains(.left) ? min(rect.maxX - 1, point.x) : rect.minX,
                            y: contains(.top) ? min(rect.maxY - 1, point.y) : rect.minY)
        let end = CGPoint(x: contains(.right) ? max(rect.minX + 1, point.x) : rect.maxX,
                          y: contains(.bottom) ? max(rect.minY + 1, point.y) : rect.maxY)
        return CGRect(from: start, to: end).integral.intersection(limit)
    }
}

enum Tool: String, CaseIterable {
    case rectangle = "矩形"
    case ellipse = "椭圆"
    case arrow = "箭头"
    case pen = "画笔"
    case text = "文字"
    case mosaic = "马赛克"
    case mask = "实色遮挡"

    var title: String {
        switch self {
        case .rectangle: return L10n.Tool.rectangle
        case .ellipse: return L10n.Tool.ellipse
        case .arrow: return L10n.Tool.arrow
        case .pen: return L10n.Tool.pen
        case .text: return L10n.Tool.text
        case .mosaic: return L10n.Tool.mosaic
        case .mask: return L10n.Tool.mask
        }
    }

    var symbol: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil"
        case .text: return "t.square"
        case .mosaic: return "checkerboard.rectangle"
        case .mask: return "eye.slash"
        }
    }

    var shortcutHint: String {
        switch self {
        case .rectangle: return "R"
        case .ellipse: return "O"
        case .arrow: return "A"
        case .pen: return "P"
        case .text: return "T"
        case .mosaic: return "M"
        case .mask: return "B"
        }
    }
}

/// How one-click redaction hides what it finds.
enum RedactStyle: String, Codable, CaseIterable {
    case mosaic, solid

    var tool: Tool { self == .mosaic ? .mosaic : .mask }
}

struct Style: Equatable {
    static let palette = [0xFF3B30, 0xFF9500, 0xFFD34D, 0x34C759, 0x53E4F7, 0x245BE6, 0xFFFFFF, 0x15213B]
    var color = 0xFF3B30
    var width: CGFloat = 5
    var filled = false
    var fontSize: CGFloat = 32
    var pixelSize: CGFloat = 24
    var brushWidth: CGFloat = 48
    var brush = false

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
         .foregroundColor: NSColor(rgb: color)]
    }
}

// Geometry is always in source pixels with the origin at the top left.
// Resizing the crop or zooming a pin never resamples an annotation.
struct Mark: Identifiable {
    let id = UUID()
    let tool: Tool
    var style: Style
    var start: CGPoint
    var end: CGPoint
    var text = ""
    private(set) var path: CGMutablePath?
    var automatic = false
    /// Only blocks of one-click redaction are turned, see `Region`.
    private(set) var angle: CGFloat = 0

    init(_ tool: Tool, _ style: Style, at point: CGPoint) {
        self.tool = tool
        self.style = style
        start = point
        end = point
        if tool == .pen || (tool == .mosaic && style.brush) {
            let stroke = CGMutablePath()
            stroke.move(to: point)
            stroke.addLine(to: point)
            path = stroke
        }
    }

    static func mask(_ rect: CGRect) -> Mark {
        mask(Region(rect))
    }

    static func mask(_ region: Region) -> Mark {
        var mark = Mark(.mask, Style(), at: region.rect.origin)
        mark.region = region
        mark.automatic = true
        return mark
    }

    /// A block of one-click redaction.
    static func redaction(_ region: Region, style: RedactStyle) -> Mark {
        guard style == .mosaic else { return mask(region) }
        var mark = Mark(.mosaic, Style(), at: region.rect.origin)
        mark.region = region
        mark.automatic = true
        // Blocks smaller than half a line show enough of large text to guess it
        // from a list of candidates, in spite of the noise. These stay well above.
        mark.style.pixelSize = max(12, (min(region.rect.width, region.rect.height) * 0.75).rounded(.up))
        return mark
    }

    /// The shape of a box, with its angle.
    var region: Region {
        get { Region(box, angle: angle) }
        set {
            start = newValue.rect.origin
            end = CGPoint(x: newValue.rect.maxX, y: newValue.rect.maxY)
            angle = newValue.angle
        }
    }

    // Paths are appended only while drafting. Committed paths are immutable
    // and shared between history entries. A move creates a translated copy.
    mutating func extend(to point: CGPoint) {
        end = point
        path?.addLine(to: point)
    }

    func snapshot() -> Mark {
        var result = self
        if let path {
            // The worker owns this copy even if an edit resumes after cancellation.
            let independent = CGMutablePath()
            independent.addPath(path)
            result.path = independent
        }
        return result
    }

    var box: CGRect {
        if tool == .text {
            let size = (text as NSString).size(withAttributes: style.textAttributes)
            return CGRect(origin: start, size: size)
        }
        return path?.boundingBoxOfPath ?? CGRect(from: start, to: end)
    }

    var paintBounds: CGRect {
        switch tool {
        case .arrow: return box.expanded(style.width * 5)
        case .mosaic where style.brush: return box.expanded(style.brushWidth / 2 + 1)
        case .mask, .mosaic: return region.bounds.integral
        default: return box.expanded(style.width / 2 + 1)
        }
    }

    func moved(by delta: CGSize) -> Mark {
        var result = self
        result.start = start.offset(by: delta)
        result.end = end.offset(by: delta)
        if let path {
            let transform = CGAffineTransform(translationX: delta.width, y: delta.height)
            let translated = CGMutablePath()
            translated.addPath(path, transform: transform)
            result.path = translated
        }
        return result
    }

    /// Keeps the id, which seeds the mosaic pattern.
    func scaled(by factor: CGFloat) -> Mark {
        let transform = CGAffineTransform(scaleX: factor, y: factor)
        var result = self
        result.start = start.applying(transform)
        result.end = end.applying(transform)
        result.style.width *= factor
        result.style.fontSize *= factor
        result.style.pixelSize *= factor
        result.style.brushWidth *= factor
        if let path {
            let resized = CGMutablePath()
            resized.addPath(path, transform: transform)
            result.path = resized
        }
        return result
    }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let hitTol = max(tolerance, 5)
        guard paintBounds.expanded(hitTol).contains(point) else { return false }
        if let path {
            let width = max(10, tool == .pen ? style.width : style.brushWidth)
            let stroke = path.copy(strokingWithWidth: width + 2 * hitTol,
                                   lineCap: .round, lineJoin: .round, miterLimit: 1)
            return stroke.contains(point)
        }
        switch tool {
        case .arrow:
            let line = CGMutablePath()
            line.move(to: start)
            line.addLine(to: end)
            return line.copy(strokingWithWidth: max(12, style.width * 2) + 2 * hitTol,
                             lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
        case .rectangle where !style.filled:
            let band = max(6, style.width / 2) + hitTol
            let outer = box.expanded(band)
            let inner = box.insetBy(dx: band, dy: band)
            return outer.contains(point) && (inner.isEmpty || !inner.contains(point))
        case .ellipse where !style.filled:
            let band = max(12, style.width) + 2 * hitTol
            let path = CGPath(ellipseIn: box, transform: nil)
            return path.copy(strokingWithWidth: band, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(point)
        default:
            return region.expanded(hitTol).contains(point)
        }
    }
}

struct History {
    private(set) var marks: [Mark] = []
    private var past: [[Mark]] = []
    private var future: [[Mark]] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func commit(_ updated: [Mark]) {
        past.append(marks)
        if past.count > 100 { past.removeFirst() }
        marks = updated
        future.removeAll()
    }

    mutating func replaceCurrent(_ updated: [Mark]) {
        marks = updated
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(marks)
        marks = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(marks)
        marks = next
    }
}
