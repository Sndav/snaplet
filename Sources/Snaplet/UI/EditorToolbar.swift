import SwiftUI

enum EditorAction {
    case undo, redo, pin, record, scroll, live, save, copy, cancel, finish, redact, qr, ocr
}

@MainActor
final class Toolbox: ObservableObject {
    @Published var tool: Tool?
    @Published var inspectedTool: Tool?
    @Published var style = Style()
    @Published var canUndo = false
    @Published var canRedo = false
    var isSyncingSelection = false
    var action: ((EditorAction) -> Void)?
    var changeTool: ((Tool?) -> Void)?
    var hoverTip: ((String?) -> Void)?
    var openColorPicker: (() -> Void)?

    var styleTool: Tool? { inspectedTool ?? tool }
}

/// Compact icon-only frosted-glass floating toolbar; labels appear cleanly on hover.
/// The user chooses the buttons and their order in the settings.
struct EditorToolbar: View {
    @ObservedObject var box: Toolbox
    let preferences: Preferences
    let rows: [[BarItem]]

    @Environment(\.colorScheme) private var colorScheme

    /// Buttons that do not fit into the width continue in another row.
    init(box: Toolbox, preferences: Preferences, width: CGFloat, canRecord: Bool = false) {
        self.box = box
        self.preferences = preferences
        rows = preferences.options.toolbar.rows(canRecord: canRecord, width: width)
    }

    var body: some View {
        VStack(spacing: 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: ToolbarLayout.spacing) {
                    ForEach(row, id: \.self) { item in
                        if item.isLine { hairline } else { button(item) }
                    }
                }
            }
        }
        .padding(.horizontal, ToolbarLayout.padding)
        .padding(.vertical, 6)
        .background(GlassBackdrop(cornerRadius: 14, blendingMode: .withinWindow, material: .popover))
        .fixedSize()
    }

    private var hairline: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11))
            .frame(width: 1, height: 18)
            .frame(width: BarItem.line1.width)
    }

    private func button(_ item: BarItem) -> some View {
        GlassToolbarButton(
            selected: item.tool != nil && box.tool == item.tool,
            prominent: item == .done,
            destructive: item == .close || item == .record,
            accentHover: [.ocr, .qr, .redact, .pin, .scroll, .live].contains(item),
            disabled: item == .undo && !box.canUndo || item == .redo && !box.canRedo,
            width: item.width,
            tooltip: item.tip(preferences.shortcuts),
            onHoverTip: { box.hoverTip?($0) }
        ) {
            if let tool = item.tool {
                box.changeTool?(tool == box.tool ? nil : tool)
            } else if let action = item.action {
                box.action?(action)
            }
        } label: {
            item.icon
        }
        .accessibilityLabel(item.title)
    }
}
