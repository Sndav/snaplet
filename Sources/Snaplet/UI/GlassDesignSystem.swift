import SwiftUI

// MARK: - Brand & Semantic Color Tokens

extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                  green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var rgbInt: Int {
        let srgb = usingColorSpace(.sRGB) ?? self
        let r = max(0, min(255, Int((srgb.redComponent * 255).rounded())))
        let g = max(0, min(255, Int((srgb.greenComponent * 255).rounded())))
        let b = max(0, min(255, Int((srgb.blueComponent * 255).rounded())))
        return (r << 16) | (g << 8) | b
    }

    static let ink = NSColor(rgb: 0x15213B)
    static let brand = NSColor(rgb: 0x245BE6)
    static let cyanHint = NSColor(rgb: 0x53E4F7)
    static let marker = NSColor(rgb: 0xFFD34D)
}

extension Color {
    static let navy = Color(nsColor: .ink)
    static let snapBlue = Color(nsColor: .brand)
    static let gold = Color(nsColor: .marker)

    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
    }

    static let canvas = adaptive(0xF4F7FC, 0x0E1628)
    static let panel = adaptive(0xFFFFFF, 0x15213B)
    static let primaryInk = adaptive(0x15213B, 0xFFFFFF)
    static let subtle = adaptive(0x485975, 0xBECBE4)
    static let accentInk = adaptive(0x245BE6, 0x8AB4FF)
}

// MARK: - Native macOS Vibrancy & Hosting Views

/// Native macOS NSVisualEffectView wrapper for authentic Apple frosted glass.
struct VisualEffectSurface: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .active
    var emphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = emphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        nsView.isEmphasized = emphasized
    }
}

/// Hosting view that always accepts the first mouse click even in non-key
/// or floating borderless panels, preventing dead clicks on HUD buttons.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Non-interactive hosting view for floating tooltips so they never intercept cursor hits.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Apple Frosted-Glass Surface & Icon Chrome

/// Reusable Apple frosted-glass surface with top specular hairline rim.
struct GlassBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 14
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var material: NSVisualEffectView.Material = .popover
    var forcedDark: Bool = false

    var body: some View {
        let dark = forcedDark || colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            VisualEffectSurface(
                material: dark ? .hudWindow : material,
                blendingMode: blendingMode,
                state: .active
            )
            shape.fill(dark
                       ? Color(nsColor: NSColor(rgb: 0x111726)).opacity(0.46)
                       : Color.white.opacity(0.58))
            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(dark ? 0.11 : 0.48),
                        Color.white.opacity(0.0)
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            )
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(dark ? 0.24 : 0.88),
                        Color.white.opacity(dark ? 0.08 : 0.30)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        )
        .overlay(
            shape.stroke(Color.black.opacity(dark ? 0.48 : 0.12), lineWidth: 0.5)
        )
    }
}

/// Tactile glass icon button with hover highlight, press feedback, and instant hover tips.
struct GlassToolbarButton<Label: View>: View {
    var selected: Bool = false
    var prominent: Bool = false
    var destructive: Bool = false
    var accentHover: Bool = false
    var disabled: Bool = false
    var width: CGFloat? = 32
    var height: CGFloat = 32
    var cornerRadius: CGFloat = 9
    var tooltip: String? = nil
    var onHoverTip: ((String?) -> Void)? = nil
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        let dark = colorScheme == .dark
        Button(action: action) {
            label()
                .frame(width: width, height: height)
                .foregroundStyle(foregroundColor(dark: dark))
                .background(backgroundFill(dark: dark), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor(dark: dark), lineWidth: selected || prominent ? 0.75 : 0)
                )
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .scaleEffect(pressed && !disabled ? 0.92 : 1.0)
                .animation(.easeOut(duration: 0.12), value: hovered)
                .animation(.easeOut(duration: 0.08), value: pressed)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.32 : 1.0)
        .help(tooltip ?? "")
        .onHover { isHovering in
            hovered = isHovering
            if let tooltip {
                onHoverTip?(isHovering ? tooltip : nil)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true } }
                .onEnded { _ in pressed = false }
        )
    }

    private func foregroundColor(dark: Bool) -> Color {
        if prominent || selected { return .white }
        if destructive && hovered && !disabled { return Color(nsColor: NSColor(rgb: 0xFF453A)) }
        if accentHover && hovered && !disabled { return Color.accentInk }
        return dark ? Color.white.opacity(0.92) : Color(nsColor: NSColor(rgb: 0x15213B))
    }

    private func backgroundFill(dark: Bool) -> Color {
        if prominent {
            return hovered ? Color(nsColor: NSColor(rgb: 0x356AF0)) : Color.snapBlue
        }
        if selected { return Color.snapBlue }
        if hovered && !disabled {
            if destructive { return Color(nsColor: NSColor(rgb: 0xFF453A)).opacity(dark ? 0.22 : 0.14) }
            if accentHover { return Color.accentInk.opacity(dark ? 0.18 : 0.12) }
            return dark ? Color.white.opacity(0.13) : Color.black.opacity(0.07)
        }
        return .clear
    }

    private func borderColor(dark: Bool) -> Color {
        (prominent || selected) ? Color.white.opacity(dark ? 0.25 : 0.38) : .clear
    }
}
