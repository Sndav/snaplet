import SwiftUI

/// Secondary contextual floating style bar using visual dots & icons (copy shown on hover).
struct StyleBar: View {
    @ObservedObject var box: Toolbox
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            if let tool = box.styleTool {
                switch tool {
                case .mask:
                    redactControls
                case .mosaic:
                    mosaicControls
                    divider
                    redactControls
                case .text:
                    colorPicker
                    divider
                    textSizeControls
                case .rectangle, .ellipse:
                    colorPicker
                    divider
                    strokeDotControls
                    divider
                    fillToggle
                case .arrow, .pen:
                    colorPicker
                    divider
                    strokeDotControls
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.92) : Color(nsColor: NSColor(rgb: 0x15213B)))
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(GlassBackdrop(cornerRadius: 12, blendingMode: .withinWindow, material: .popover))
        .fixedSize()
    }

    private var divider: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11))
            .frame(width: 1, height: 16)
    }

    private var colorPicker: some View {
        HStack(spacing: 5) {
            ForEach(Style.palette, id: \.self) { color in
                let active = box.style.color == color
                Button {
                    box.style.color = color
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: NSColor(rgb: color)))
                            .frame(width: 15, height: 15)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        color == 0xFFFFFF
                                        ? Color.black.opacity(0.22)
                                        : Color.white.opacity(color == 0x15213B ? 0.28 : 0.18),
                                        lineWidth: 0.75
                                    )
                            )
                        if active {
                            Circle()
                                .strokeBorder(Color.accentInk, lineWidth: 2)
                                .frame(width: 21, height: 21)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            customColorButton
        }
    }

    private var customColorButton: some View {
        let isCustom = !Style.palette.contains(box.style.color)
        return Button {
            box.openColorPicker?()
        } label: {
            ZStack {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red],
                            center: .center
                        )
                    )
                    .frame(width: 15, height: 15)
                if isCustom {
                    Circle()
                        .fill(Color(nsColor: NSColor(rgb: box.style.color)))
                        .frame(width: 8, height: 8)
                    Circle()
                        .strokeBorder(Color.accentInk, lineWidth: 2)
                        .frame(width: 21, height: 21)
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.Editor.customColor)
        .onHover { hovering in
            box.hoverTip?(hovering ? L10n.Editor.customColor : nil)
        }
    }

    private var strokeDotControls: some View {
        let presets: [(CGFloat, CGFloat)] = [(2, 4.5), (5, 7), (8, 9.5), (14, 12.5)]
        return HStack(spacing: 3) {
            ForEach(presets, id: \.0) { stroke, dotSize in
                let active = abs(box.style.width - stroke) < 1.5
                GlassToolbarButton(
                    selected: active,
                    width: 26,
                    height: 26,
                    cornerRadius: 7,
                    tooltip: L10n.Editor.strokeWidth(Int(stroke)),
                    onHoverTip: { box.hoverTip?($0) }
                ) {
                    box.style.width = stroke
                } label: {
                    Circle()
                        .fill(dotColor(active: active))
                        .frame(width: dotSize, height: dotSize)
                }
            }
        }
    }

    private var fillToggle: some View {
        let isEllipse = box.styleTool == .ellipse
        return HStack(spacing: 2) {
            iconSegment(
                icon: isEllipse ? "oval" : "rectangle",
                tip: L10n.Editor.stroke,
                active: !box.style.filled
            ) { box.style.filled = false }
            iconSegment(
                icon: isEllipse ? "oval.fill" : "rectangle.fill",
                tip: L10n.Editor.fill,
                active: box.style.filled
            ) { box.style.filled = true }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
        )
    }

    private var textSizeControls: some View {
        let sizes: [(CGFloat, CGFloat)] = [(18, 10.5), (24, 12.5), (36, 14.5), (52, 16.5)]
        return HStack(spacing: 3) {
            ForEach(sizes, id: \.0) { size, iconSize in
                let active = abs(box.style.fontSize - size) < 4
                GlassToolbarButton(
                    selected: active,
                    width: 26,
                    height: 26,
                    cornerRadius: 7,
                    tooltip: L10n.Editor.fontSizePx(Int(size)),
                    onHoverTip: { box.hoverTip?($0) }
                ) {
                    box.style.fontSize = size
                } label: {
                    Text("A").font(.system(size: iconSize, weight: .semibold))
                }
            }
            stepper(value: $box.style.fontSize,
                    choices: [12, 16, 18, 20, 24, 32, 36, 48, 52, 64, 96, 128],
                    label: L10n.Editor.fontSize)
        }
    }

    private var mosaicControls: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                iconSegment(icon: "rectangle.dashed", tip: L10n.Editor.boxMosaic, active: !box.style.brush) {
                    box.style.brush = false
                }
                iconSegment(icon: "paintbrush.pointed", tip: L10n.Editor.brushMosaic, active: box.style.brush) {
                    box.style.brush = true
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
            )

            divider

            HStack(spacing: 3) {
                ForEach([(12, 5.5), (24, 8.5), (36, 11.5)] as [(CGFloat, CGFloat)], id: \.0) { px, dot in
                    let active = Int(box.style.pixelSize) == Int(px)
                    GlassToolbarButton(
                        selected: active,
                        width: 26,
                        height: 26,
                        cornerRadius: 7,
                        tooltip: L10n.Editor.mosaicBlock(Int(px)),
                        onHoverTip: { box.hoverTip?($0) }
                    ) {
                        box.style.pixelSize = px
                    } label: {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(dotColor(active: active))
                            .frame(width: dot, height: dot)
                    }
                }
            }

            if box.style.brush {
                divider
                HStack(spacing: 3) {
                    ForEach([(24, 6.0), (48, 9.0), (84, 12.5)] as [(CGFloat, CGFloat)], id: \.0) { width, dot in
                        let active = abs(box.style.brushWidth - width) < 12
                        GlassToolbarButton(
                            selected: active,
                            width: 26,
                            height: 26,
                            cornerRadius: 7,
                            tooltip: L10n.Editor.mosaicBrush(Int(width)),
                            onHoverTip: { box.hoverTip?($0) }
                        ) {
                            box.style.brushWidth = width
                        } label: {
                            Circle()
                                .fill(dotColor(active: active))
                                .frame(width: dot, height: dot)
                        }
                    }
                }
            }
        }
    }

    private var redactControls: some View {
        HStack(spacing: 6) {
            GlassToolbarButton(
                accentHover: true,
                width: 28,
                height: 28,
                cornerRadius: 7,
                tooltip: L10n.Editor.smartRedactTip,
                onHoverTip: { box.hoverTip?($0) }
            ) {
                box.action?(.redact)
            } label: {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 13.5, weight: .semibold))
            }
            Image(systemName: "hand.draw")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .help(L10n.Editor.maskHint)
                .onHover { hovering in
                    box.hoverTip?(hovering ? L10n.Editor.maskHint : nil)
                }
        }
    }

    private func dotColor(active: Bool) -> Color {
        if active { return .white }
        return colorScheme == .dark ? Color.white.opacity(0.84) : Color(nsColor: NSColor(rgb: 0x15213B))
    }

    private func iconSegment(icon: String, tip: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(dotColor(active: active))
                .frame(width: 28, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.snapBlue : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tip)
        .onHover { hovering in
            box.hoverTip?(hovering ? tip : nil)
        }
    }

    private func stepper(value: Binding<CGFloat>, choices: [CGFloat], label: String) -> some View {
        HStack(spacing: 2) {
            GlassToolbarButton(
                width: 24,
                height: 24,
                cornerRadius: 6,
                tooltip: "\(label) −",
                onHoverTip: { box.hoverTip?($0) }
            ) {
                if let lower = choices.last(where: { $0 < value.wrappedValue }) { value.wrappedValue = lower }
            } label: {
                Image(systemName: "minus").font(.system(size: 10.5, weight: .semibold))
            }
            GlassToolbarButton(
                width: 24,
                height: 24,
                cornerRadius: 6,
                tooltip: "\(label) +",
                onHoverTip: { box.hoverTip?($0) }
            ) {
                if let higher = choices.first(where: { $0 > value.wrappedValue }) { value.wrappedValue = higher }
            } label: {
                Image(systemName: "plus").font(.system(size: 10.5, weight: .semibold))
            }
        }
    }
}
