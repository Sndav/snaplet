import SwiftUI

@MainActor
final class ScrollHUDState: ObservableObject {
    @Published var size: CGSize?
    @Published var preview: CGImage?
    @Published var hasScrolled = false
    @Published var isLost = false
    @Published var isFinishing = false
}

/// Compact control pill next to the region: live size, cancel and done.
struct ScrollHUDView: View {
    @ObservedObject var state: ScrollHUDState
    let onCancel: () -> Void
    let onFinish: () -> Void

    @State private var hoverCancel = false
    @State private var hoverFinish = false

    private var status: String {
        if state.isLost { return L10n.Scroll.lost }
        guard state.hasScrolled, let size = state.size else { return L10n.Scroll.hint }
        return "\(Int(size.width)) × \(Int(size.height)) px"
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: state.isLost ? "exclamationmark.triangle.fill" : ScrollCaptureController.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(state.isLost ? Color(nsColor: NSColor(rgb: 0xFF9F0A)) : Color(nsColor: .cyanHint))
                    .frame(width: 16)
                Text(status)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white.opacity(0.94))
            }
            .frame(width: 218, alignment: .leading)
            .padding(.leading, 4)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(hoverCancel ? Color(nsColor: NSColor(rgb: 0xFF453A)) : .white.opacity(0.84))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(hoverCancel
                        ? Color(nsColor: NSColor(rgb: 0xFF453A)).opacity(0.22)
                        : Color.white.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(state.isFinishing)
            .onHover { hoverCancel = $0 }
            .help(L10n.Editor.cancelTip)
            .accessibilityLabel(L10n.Scroll.cancel)

            Button(action: onFinish) {
                HStack(spacing: 5) {
                    if state.isFinishing {
                        ProgressView().controlSize(.mini).colorScheme(.dark)
                    } else {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    }
                    Text(L10n.Editor.done).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(hoverFinish ? Color(nsColor: NSColor(rgb: 0x356AF0)) : Color.snapBlue))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(state.isFinishing)
            .onHover { hoverFinish = $0 }
            .help(L10n.Scroll.finishTip)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(GlassBackdrop(cornerRadius: 20, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .fixedSize()
    }
}

/// Live thumbnail of the end that is growing. It never takes clicks or scroll events.
struct ScrollPreviewView: View {
    static let imageWidth: CGFloat = 148
    static let inset: CGFloat = 6

    @ObservedObject var state: ScrollHUDState

    var body: some View {
        VStack {
            if let preview = state.preview {
                Image(decorative: preview, scale: CGFloat(preview.width) / Self.imageWidth)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .opacity(state.isLost ? 0.45 : 1)
                    .padding(Self.inset)
                    .background(GlassBackdrop(cornerRadius: 12, blendingMode: .behindWindow,
                                              material: .hudWindow, forcedDark: true))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
