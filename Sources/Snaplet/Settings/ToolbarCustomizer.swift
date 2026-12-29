import SwiftUI

/// Where every item lies while the toolbar is customized: the shown ones in reading
/// order on top, the hidden ones in a tray below.
struct ToolbarBoard {
    static let tile = CGSize(width: 53, height: 50)
    private static let inset: CGFloat = 6
    private static let trayTitle: CGFloat = 36

    let shown: CGRect
    let tray: CGRect
    private(set) var frames: [BarItem: CGRect] = [:]
    private let order: [BarItem]

    init(_ layout: ToolbarLayout, width: CGFloat) {
        var frames: [BarItem: CGRect] = [:]
        func place(_ items: [BarItem], from top: CGFloat) -> CGRect {
            var origin = CGPoint(x: Self.inset, y: top + Self.inset)
            for item in items {
                let size = CGSize(width: item.isLine ? 14 : Self.tile.width, height: Self.tile.height)
                if origin.x + size.width > width - Self.inset {
                    origin = CGPoint(x: Self.inset, y: origin.y + size.height)
                }
                frames[item] = CGRect(origin: origin, size: size)
                origin.x += size.width
            }
            return CGRect(x: 0, y: top, width: width, height: origin.y + Self.tile.height + Self.inset - top)
        }
        shown = place(layout.shown, from: 0)
        tray = place(layout.hidden, from: shown.maxY + Self.trayTitle)
        order = layout.shown
        self.frames = frames
    }

    /// The place among the shown items for something dropped at a point.
    func index(at point: CGPoint) -> Int {
        order.filter { item in
            guard let frame = frames[item] else { return false }
            return frame.maxY <= point.y || (frame.minY <= point.y && frame.midX < point.x)
        }.count
    }

    /// The layout after an item was dropped at a point. Positions refer to the other items
    /// alone, so the result does not depend on where the item was shown before.
    static func dropping(_ item: BarItem, at point: CGPoint, in layout: ToolbarLayout, width: CGFloat) -> ToolbarLayout {
        var result = layout
        var others = layout
        guard others.hide(item) else {
            // The last button that is always available may move, but not leave.
            result.show(item, at: ToolbarBoard(layout, width: width).index(at: point))
            return result
        }
        let board = ToolbarBoard(others, width: width)
        if point.y > (board.shown.maxY + board.tray.minY) / 2 {
            result.hide(item)
        } else {
            result.show(item, at: board.index(at: point))
        }
        return result
    }
}

/// The settings window follows a drag on its background. While buttons can be dragged,
/// only the title bar moves the window.
private struct WindowHolder: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            window?.isMovableByWindowBackground = true
            newWindow?.isMovableByWindowBackground = false
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

/// Lets the user drag the toolbar's buttons to other places or into the tray of hidden ones.
struct ToolbarCustomizer: View {
    private struct Drag {
        let item: BarItem
        /// From the pointer to the center of the tile.
        let offset: CGSize
        var point: CGPoint
    }

    private static let space = "toolbar"

    @Binding var layout: ToolbarLayout
    let width: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: Drag?
    @State private var hovered: BarItem?

    /// What a drop at the current position leads to.
    private var preview: ToolbarLayout {
        drag.map { ToolbarBoard.dropping($0.item, at: $0.point, in: layout, width: width) } ?? layout
    }

    var body: some View {
        let preview = preview
        let board = ToolbarBoard(preview, width: width)
        ZStack(alignment: .topLeading) {
            panel(board.shown)
            panel(board.tray)
            Text(L10n.Settings.sectionToolbarHidden)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .offset(x: 12, y: board.tray.minY - 20)
            if preview.hidden.isEmpty {
                Text(L10n.Settings.toolbarHiddenHint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .position(x: board.tray.midX, y: board.tray.midY)
            }
            ForEach(BarItem.allCases, id: \.self) { item in
                if let frame = board.frames[item] {
                    tile(item, frame: frame, isShown: preview.shown.contains(item))
                }
            }
        }
        .frame(width: width, height: board.tray.maxY, alignment: .topLeading)
        .background(WindowHolder())
        .coordinateSpace(name: Self.space)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: preview)
    }

    private func panel(_ area: CGRect) -> some View {
        let dark = colorScheme == .dark
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(dark ? Color.white.opacity(0.055) : Color.white.opacity(0.86))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07), lineWidth: 0.5)
            )
            .frame(width: area.width, height: area.height)
            .offset(x: area.minX, y: area.minY)
    }

    private func tile(_ item: BarItem, frame: CGRect, isShown: Bool) -> some View {
        let dragged = drag?.item == item
        let center = drag.flatMap { dragged ? CGPoint(x: $0.point.x + $0.offset.width, y: $0.point.y + $0.offset.height) : nil }
            ?? CGPoint(x: frame.midX, y: frame.midY)
        return content(item)
            .frame(width: frame.width, height: frame.height)
            .background {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                if dragged {
                    shape.fill(Color.adaptive(0xFFFFFF, 0x48484C))
                        .overlay(shape.strokeBorder(Color.accentInk, lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                } else {
                    shape.fill(Color.primary.opacity(hovered == item ? 0.07 : 0))
                }
            }
            .opacity(isShown || dragged ? 1 : 0.6)
            .contentShape(Rectangle())
            .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
            .onTapGesture { toggle(item) }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                    .onChanged { value in
                        let start = drag ?? Drag(item: item, offset: CGSize(width: frame.midX - value.startLocation.x,
                                                                            height: frame.midY - value.startLocation.y),
                                                 point: value.location)
                        guard start.item == item else { return }
                        drag = Drag(item: item, offset: start.offset, point: value.location)
                    }
                    .onEnded { value in
                        guard drag?.item == item else { return }
                        layout = ToolbarBoard.dropping(item, at: value.location, in: layout, width: width)
                        drag = nil
                    }
            )
            .position(center)
            // The dragged tile follows the pointer without delay.
            .transaction { if dragged { $0.animation = nil } }
            .zIndex(dragged ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityValue(isShown ? L10n.Settings.toolbarShownValue : L10n.Settings.toolbarHiddenValue)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggle(item) }
            .accessibilityAction(named: L10n.Settings.toolbarMoveLeft) { move(item, by: -1) }
            .accessibilityAction(named: L10n.Settings.toolbarMoveRight) { move(item, by: 1) }
    }

    @ViewBuilder private func content(_ item: BarItem) -> some View {
        if item.isLine {
            Rectangle()
                .fill(Color.primary.opacity(0.28))
                .frame(width: 1, height: 24)
        } else {
            VStack(spacing: 4) {
                item.icon.frame(height: 20)
                Text(item.title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                    .frame(height: 24, alignment: .top)
            }
        }
    }

    private func toggle(_ item: BarItem) {
        if layout.shown.contains(item) {
            layout.hide(item)
        } else {
            layout.show(item)
        }
    }

    private func move(_ item: BarItem, by step: Int) {
        guard let index = layout.shown.firstIndex(of: item) else { return }
        layout.show(item, at: index + step)
    }
}
