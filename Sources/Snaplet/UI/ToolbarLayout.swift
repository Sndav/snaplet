import SwiftUI

/// Everything the editor toolbar can show, in the standard order.
enum BarItem: String, Codable, CaseIterable {
    case rectangle, ellipse, arrow, pen, text, mosaic, mask, line1
    case undo, redo, line2
    case ocr, qr, redact, pin, scroll, live, record, line3
    case save, copy, line4
    case close, done

    var isLine: Bool { [.line1, .line2, .line3, .line4].contains(self) }

    var width: CGFloat { isLine ? 9 : self == .done ? 38 : 32 }

    /// Only available while the screen itself is framed, not for an opened image or a pin.
    var needsScreen: Bool { [.scroll, .live, .record].contains(self) }

    var tool: Tool? {
        switch self {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pen: return .pen
        case .text: return .text
        case .mosaic: return .mosaic
        case .mask: return .mask
        default: return nil
        }
    }

    var action: EditorAction? {
        switch self {
        case .undo: return .undo
        case .redo: return .redo
        case .ocr: return .ocr
        case .qr: return .qr
        case .redact: return .redact
        case .pin: return .pin
        case .scroll: return .scroll
        case .live: return .live
        case .record: return .record
        case .save: return .save
        case .copy: return .copy
        case .close: return .cancel
        case .done: return .finish
        default: return nil
        }
    }

    /// The command whose shortcut can be changed in the settings.
    private var command: Command? {
        switch self {
        case .ocr: return .ocr
        case .qr: return .scan
        case .redact: return .redact
        case .pin: return .pin
        case .record: return .record
        default: return nil
        }
    }

    var title: String {
        if let tool { return tool.title }
        switch self {
        case .undo: return L10n.Editor.undo
        case .redo: return L10n.Editor.redo
        case .qr: return L10n.Editor.scanQR
        case .scroll: return L10n.Scroll.action
        case .live: return L10n.Live.action
        case .record: return L10n.Editor.recordSelection
        case .save: return L10n.Editor.save
        case .copy: return L10n.Editor.copy
        case .close: return L10n.Editor.close
        case .done: return L10n.Editor.done
        default: return command?.title ?? L10n.Editor.divider
        }
    }

    /// The title and the key that does the same.
    func tip(_ shortcuts: [Command: Shortcut]) -> String {
        if let tool { return "\(tool.title)  \(tool.shortcutHint)" }
        switch self {
        case .undo: return L10n.Editor.undoTip
        case .redo: return L10n.Editor.redoTip
        case .scroll: return L10n.Scroll.actionTip
        case .live: return L10n.Live.actionTip
        case .save: return L10n.Editor.saveTip
        case .copy: return L10n.Editor.copyTip
        case .close: return L10n.Editor.closeTip
        case .done: return L10n.Editor.doneTip
        default: return [title, command.flatMap { shortcuts[$0]?.label }].compactMap { $0 }.joined(separator: "  ")
        }
    }

    private var symbol: String {
        if let tool { return tool.symbol }
        switch self {
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .scroll: return ScrollCaptureController.symbol
        case .live: return LiveCaptureController.symbol
        case .save: return "square.and.arrow.down"
        case .copy: return "doc.on.doc"
        case .close: return "xmark"
        case .done: return "checkmark"
        default: return command?.symbol ?? "poweron"
        }
    }

    @ViewBuilder var icon: some View {
        switch self {
        case .text:
            Text("T").font(.system(size: 16, weight: .medium, design: .serif))
        case .undo, .redo, .copy:
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        case .close:
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
        case .done:
            Image(systemName: symbol).font(.system(size: 14.5, weight: .bold))
        case .record:
            Image(systemName: symbol).font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(Color(nsColor: NSColor(rgb: 0xFF3B30)))
        default:
            Image(systemName: symbol).font(.system(size: 14.5, weight: .medium))
        }
    }
}

/// Which items the editor toolbar shows, and where. Every item is in exactly one of the lists.
struct ToolbarLayout: Codable, Equatable {
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 7

    private(set) var shown = BarItem.allCases
    private(set) var hidden: [BarItem] = []

    init() {}

    /// Settings of another version may lack items or name unknown ones.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var seen: Set<BarItem> = []
        func items(_ key: CodingKeys) throws -> [BarItem] {
            try (container.decodeIfPresent([String].self, forKey: key) ?? [])
                .compactMap(BarItem.init).filter { seen.insert($0).inserted }
        }
        shown = try items(.shown)
        hidden = try items(.hidden)
        for item in BarItem.allCases where !seen.contains(item) { show(item) }
        if !isUsable { self = ToolbarLayout() }
    }

    /// An opened image needs a button as well, so items for the screen alone do not count.
    private var isUsable: Bool { shown.contains { !$0.isLine && !$0.needsScreen } }

    /// Moves an item to a place among the others, or back to its standard neighbor.
    mutating func show(_ item: BarItem, at index: Int? = nil) {
        shown.removeAll { $0 == item }
        hidden.removeAll { $0 == item }
        let before = BarItem.allCases.prefix { $0 != item }
        let neighbor = before.last { shown.contains($0) }
        let standard = shown.firstIndex { $0 == neighbor }.map { $0 + 1 } ?? 0
        shown.insert(item, at: min(max(0, index ?? standard), shown.count))
    }

    /// Returns false for the last button that is always available.
    @discardableResult
    mutating func hide(_ item: BarItem) -> Bool {
        var next = self
        next.shown.removeAll { $0 == item }
        guard next.isUsable else { return false }
        if !next.hidden.contains(item) { next.hidden.append(item) }
        next.hidden = BarItem.allCases.filter(next.hidden.contains)
        self = next
        return true
    }

    static func width(of row: [BarItem]) -> CGFloat {
        row.reduce(padding * 2 - spacing) { $0 + $1.width + spacing }
    }

    /// The rows of a toolbar that is at most `width` wide. Dividers never start or end a row.
    func rows(canRecord: Bool, width: CGFloat) -> [[BarItem]] {
        var rows: [[BarItem]] = []
        var row: [BarItem] = []
        func finish(_ items: [BarItem]) {
            let trimmed = Array(items.drop(while: \.isLine).reversed().drop(while: \.isLine).reversed())
            if !trimmed.isEmpty { rows.append(trimmed) }
        }
        for item in shown where canRecord || !item.needsScreen {
            if item.isLine, row.last?.isLine ?? true { continue }
            row.append(item)
            guard Self.width(of: row) > width, row.count > 1, !item.isLine else { continue }
            // Groups stay together when that leaves a reasonably long row.
            let cut = row.lastIndex(where: \.isLine).flatMap { $0 * 2 >= row.count ? $0 + 1 : nil } ?? row.count - 1
            finish(Array(row[..<cut]))
            row = Array(row[cut...])
        }
        finish(row)
        return rows
    }
}
