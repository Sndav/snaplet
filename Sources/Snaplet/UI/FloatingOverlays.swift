import SwiftUI

// MARK: - Instant Hover Tooltip Pill

@MainActor
final class HoverTipState: ObservableObject {
    @Published var text: String = ""
}

struct HoverTipPill: View {
    @ObservedObject var state: HoverTipState

    var body: some View {
        Text(state.text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(GlassBackdrop(cornerRadius: 8, blendingMode: .withinWindow, material: .hudWindow, forcedDark: true))
            .fixedSize()
    }
}

// MARK: - Recognition Result Popover

enum ScanResult {
    case code(CodeResult)
    case text(String, CGRect)

    var rect: CGRect {
        switch self {
        case .code(let code): return code.rect
        case .text(_, let area): return area
        }
    }

    var payload: String? {
        switch self {
        case .code(let code): return code.payload
        case .text(let text, _): return text
        }
    }

    var webURL: URL? {
        if case .code(let code) = self { return code.webURL }
        return nil
    }

    var isText: Bool {
        if case .text = self { return true }
        return false
    }

    var title: String {
        if isText { return Command.ocr.title }
        return webURL == nil ? L10n.Editor.qrContent : L10n.Editor.webLink
    }
}

struct ResultPreview: View {
    let result: ScanResult
    let copy: () -> Void
    let close: () -> Void
    let open: (URL) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: result.isText ? Command.ocr.symbol : "qrcode")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentInk)
                    .frame(width: 24, height: 24)
                    .background(Color.accentInk.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(result.title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let url = result.webURL {
                    GlassToolbarButton(
                        accentHover: true,
                        width: 26,
                        height: 26,
                        cornerRadius: 8,
                        tooltip: L10n.Editor.openLink
                    ) {
                        open(url)
                    } label: {
                        Image(systemName: "safari").font(.system(size: 13, weight: .medium))
                    }
                }
                GlassToolbarButton(
                    prominent: true,
                    disabled: result.payload == nil,
                    width: 28,
                    height: 26,
                    cornerRadius: 8,
                    tooltip: L10n.Editor.copyContentTip
                ) {
                    copy()
                } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 12, weight: .semibold))
                }
                GlassToolbarButton(
                    destructive: true,
                    width: 26,
                    height: 26,
                    cornerRadius: 13,
                    tooltip: L10n.Editor.closeTip
                ) {
                    close()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                }
            }

            ScrollView {
                Text(verbatim: result.payload ?? L10n.Editor.binaryQRUnavailable)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
            }
            .frame(height: result.isText ? 188 : 74)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(dark ? Color.black.opacity(0.28) : Color.black.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06), lineWidth: 0.5)
            )
        }
        .foregroundStyle(dark ? Color.white.opacity(0.94) : Color(nsColor: NSColor(rgb: 0x15213B)))
        .padding(12)
        .frame(width: result.isText ? 400 : 328)
        .background(GlassBackdrop(cornerRadius: 14, blendingMode: .withinWindow, material: .popover))
    }
}

// MARK: - Frosted Glass HUD Toast / Feedback

struct Feedback: View {
    let message: String
    var cancel: (() -> Void)?
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow

    var body: some View {
        HStack(spacing: 10) {
            if cancel != nil {
                ProgressView()
                    .controlSize(.small)
                    .colorScheme(.dark)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: NSColor(rgb: 0x53E4F7)))
            }
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
            if let cancel {
                Divider()
                    .frame(height: 14)
                    .overlay(Color.white.opacity(0.2))
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Color.gold)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.Editor.cancelTip)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(GlassBackdrop(cornerRadius: 20, blendingMode: blendingMode, material: .hudWindow, forcedDark: true))
        .fixedSize()
    }
}

/// Minimal circular frosted-glass close button shown top-right in `.image` editing mode.
struct ImageModeHeader: View {
    let close: () -> Void

    var body: some View {
        GlassToolbarButton(
            destructive: true,
            width: 32,
            height: 32,
            cornerRadius: 16,
            tooltip: L10n.Editor.closeTip
        ) {
            close()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
        }
        .environment(\.colorScheme, .dark)
        .background(GlassBackdrop(cornerRadius: 16, blendingMode: .withinWindow, material: .hudWindow, forcedDark: true))
        .fixedSize()
    }
}
