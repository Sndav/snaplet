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
struct EditorToolbar: View {
    /// Below this window width the groups are stacked instead of placed in one row.
    static let rowWidth: CGFloat = 760

    @ObservedObject var box: Toolbox
    let preferences: Preferences
    var wraps: Bool
    var canRecord: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout = wraps ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 2))
        layout {
            annotationGroup
            if !wraps { hairline }
            historyGroup
            if !wraps { hairline }
            smartActionGroup
            if !wraps { hairline }
            outputGroup
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(GlassBackdrop(cornerRadius: 14, blendingMode: .withinWindow, material: .popover))
        .fixedSize()
    }

    private var annotationGroup: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases, id: \.self) { tool in
                GlassToolbarButton(
                    selected: box.tool == tool,
                    tooltip: "\(tool.title)  \(tool.shortcutHint)",
                    onHoverTip: { box.hoverTip?($0) }
                ) {
                    box.changeTool?(tool == box.tool ? nil : tool)
                } label: {
                    if tool == .text {
                        Text("T").font(.system(size: 16, weight: .medium, design: .serif))
                    } else {
                        Image(systemName: tool.symbol).font(.system(size: 14.5, weight: .medium))
                    }
                }
                .accessibilityLabel(tool.title)
            }
        }
    }

    private var historyGroup: some View {
        HStack(spacing: 2) {
            GlassToolbarButton(
                disabled: !box.canUndo,
                tooltip: L10n.Editor.undoTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.undo)
            } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 14, weight: .medium))
            }
            .accessibilityLabel(L10n.Editor.undo)

            GlassToolbarButton(
                disabled: !box.canRedo,
                tooltip: L10n.Editor.redoTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.redo)
            } label: {
                Image(systemName: "arrow.uturn.forward").font(.system(size: 14, weight: .medium))
            }
            .accessibilityLabel(L10n.Editor.redo)
        }
    }

    private var smartActionGroup: some View {
        HStack(spacing: 2) {
            commandIcon(.ocr, help: Command.ocr.title, action: .ocr)
            commandIcon(.scan, help: L10n.Editor.scanQR, action: .qr)
            commandIcon(.redact, help: Command.redact.title, action: .redact)
            commandIcon(.pin, help: Command.pin.title, action: .pin)
            if canRecord {
                scrollIcon
                liveIcon
                recordIcon
            }
        }
    }

    private var scrollIcon: some View {
        GlassToolbarButton(
            accentHover: true,
            tooltip: L10n.Scroll.actionTip,
            onHoverTip: { box.hoverTip?($0) }
        ) {
            box.action?(.scroll)
        } label: {
            Image(systemName: ScrollCaptureController.symbol).font(.system(size: 14.5, weight: .medium))
        }
        .accessibilityLabel(L10n.Scroll.action)
    }

    private var liveIcon: some View {
        GlassToolbarButton(
            accentHover: true,
            tooltip: L10n.Live.actionTip,
            onHoverTip: { box.hoverTip?($0) }
        ) {
            box.action?(.live)
        } label: {
            Image(systemName: LiveCaptureController.symbol).font(.system(size: 14.5, weight: .medium))
        }
        .accessibilityLabel(L10n.Live.action)
    }

    private var recordIcon: some View {
        let hint = [L10n.Editor.recordSelection, preferences.shortcuts[.record]?.label]
            .compactMap { $0 }
            .joined(separator: "  ")
        return GlassToolbarButton(
            destructive: true,
            tooltip: hint,
            onHoverTip: { box.hoverTip?($0) }
        ) {
            box.action?(.record)
        } label: {
            Image(systemName: Command.record.symbol)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(Color(nsColor: NSColor(rgb: 0xFF3B30)))
        }
        .accessibilityLabel(L10n.Editor.recordSelection)
    }

    private var outputGroup: some View {
        HStack(spacing: 2) {
            GlassToolbarButton(
                tooltip: L10n.Editor.saveTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.save)
            } label: {
                Image(systemName: "square.and.arrow.down").font(.system(size: 14.5, weight: .medium))
            }
            .accessibilityLabel(L10n.Editor.save)

            GlassToolbarButton(
                tooltip: L10n.Editor.copyTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.copy)
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 14, weight: .medium))
            }
            .accessibilityLabel(L10n.Editor.copy)

            hairline

            GlassToolbarButton(
                destructive: true,
                tooltip: L10n.Editor.closeTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.cancel)
            } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
            }
            .accessibilityLabel(L10n.Editor.close)

            GlassToolbarButton(
                prominent: true,
                width: 38,
                tooltip: L10n.Editor.doneTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.finish)
            } label: {
                Image(systemName: "checkmark").font(.system(size: 14.5, weight: .bold))
            }
            .accessibilityLabel(L10n.Editor.done)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 4)
    }

    private func commandIcon(_ command: Command, help: String, action: EditorAction) -> some View {
        let hint = [help, preferences.shortcuts[command]?.label].compactMap { $0 }.joined(separator: "  ")
        return GlassToolbarButton(
            accentHover: true,
            tooltip: hint,
            onHoverTip: { box.hoverTip?($0) }
        ) {
            box.action?(action)
        } label: {
            Image(systemName: command.symbol).font(.system(size: 14.5, weight: .medium))
        }
        .accessibilityLabel(help)
    }
}
