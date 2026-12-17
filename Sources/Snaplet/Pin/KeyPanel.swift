import SwiftUI

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        if let editor = contentView as? EditorView {
            editor.handleEscape()
        } else if let pin = contentView as? PinView {
            pin.close?()
        } else {
            close()
        }
    }
}

@MainActor
final class PinStatus: ObservableObject {
    @Published var percent = 100
}

/// Compact frosted-glass hover pill displayed above a pinned desktop image.
struct PinBar: View {
    @ObservedObject var status: PinStatus
    let resetZoom: () -> Void
    let menu: () -> Void
    let close: () -> Void

    @State private var hoverZoom = false
    @State private var hoverMenu = false
    @State private var hoverClose = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "pin.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .rotationEffect(.degrees(35))
                .foregroundStyle(Color.gold)
                .frame(width: 24, height: 24)
                .help(L10n.Pin.alwaysOnTop)

            Button(action: resetZoom) {
                Text("\(status.percent)%")
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(minWidth: 42, minHeight: 24)
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(hoverZoom ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hoverZoom = $0 }
            .help(L10n.Pin.actualSize)

            Rectangle()
                .fill(Color.white.opacity(0.15))
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            Button(action: menu) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(hoverMenu ? Color.white.opacity(0.16) : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoverMenu = $0 }
            .help(L10n.Pin.moreActions)

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(hoverClose ? Color(nsColor: NSColor(rgb: 0xFF453A)) : .white.opacity(0.92))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(hoverClose ? Color(nsColor: NSColor(rgb: 0xFF453A)).opacity(0.24) : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .help(L10n.Pin.closeTip)
        }
        .padding(.horizontal, 7)
        .frame(height: 34)
        .background(GlassBackdrop(cornerRadius: 17, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
        .fixedSize()
    }
}
