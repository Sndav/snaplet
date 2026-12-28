import AppKit
import Carbon.HIToolbox
import QuartzCore
import SwiftUI

/// Live transparent full-screen overlay for picking a screen recording region directly (via ⌥R or menu bar).
@MainActor
final class RecordSelectionView: NSView {
    let preferences: Preferences
    let screen: NSScreen
    let windows: [CGRect]
    let backingScale: CGFloat

    private let dimLayer = CAShapeLayer()
    private let borderHaloLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handleLayers: [CALayer]
    private let sizeBadgeLayer = CALayer()
    private let sizeTextLayer = CATextLayer()
    private var lastBadgeText: String?

    private var hintHost: PassThroughHostingView<RecordHintPill>?
    private var barHost: FirstMouseHostingView<RecordPreFlightBar>?
    private let hoverTipState = HoverTipState()
    private var hoverTipView: PassThroughHostingView<HoverTipPill>?

    private enum DragMode {
        case select(anchor: CGPoint, window: CGRect?)
        case resize(rect: CGRect, edges: Edges)
        case reposition(rect: CGRect, anchor: CGPoint)
    }

    var selection: CGRect? {
        didSet {
            if selection != oldValue {
                syncLayers()
            }
        }
    }
    private var hover: CGRect?
    private var drag: DragMode?
    var spaceHeld = false

    var onBeginSelection: (() -> Void)?
    var onStartRecording: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    private var canvasBounds: CGRect { CGRect(origin: .zero, size: bounds.size) }

    init(frame: CGRect, screen: NSScreen, windows: [CGRect], preferences: Preferences) {
        self.screen = screen
        self.windows = windows
        self.preferences = preferences
        self.backingScale = screen.backingScaleFactor
        self.handleLayers = (0..<8).map { _ in CALayer() }
        super.init(frame: frame)

        wantsLayer = true
        let root = layer!
        root.backgroundColor = NSColor.clear.cgColor
        root.contentsScale = backingScale

        dimLayer.frame = bounds
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(CGFloat(preferences.options.dimming) / 100).cgColor
        root.addSublayer(dimLayer)

        borderHaloLayer.frame = bounds
        borderHaloLayer.fillColor = nil
        borderHaloLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        borderHaloLayer.lineWidth = 2.5
        borderHaloLayer.isHidden = true
        root.addSublayer(borderHaloLayer)

        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor(rgb: 0xFF3B30).cgColor
        borderLayer.lineWidth = 1.6
        borderLayer.isHidden = true
        root.addSublayer(borderLayer)

        let handleShadow = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)
        for handle in handleLayers {
            handle.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            handle.cornerRadius = 4
            handle.backgroundColor = NSColor.white.cgColor
            handle.borderWidth = 1.6
            handle.borderColor = NSColor(rgb: 0xFF3B30).cgColor
            handle.shadowColor = NSColor.black.cgColor
            handle.shadowOpacity = 0.30
            handle.shadowRadius = 2.5
            handle.shadowOffset = CGSize(width: 0, height: 1)
            handle.shadowPath = handleShadow
            handle.contentsScale = backingScale
            handle.isHidden = true
            root.addSublayer(handle)
        }

        sizeBadgeLayer.backgroundColor = NSColor(rgb: 0x0F1524).withAlphaComponent(0.86).cgColor
        sizeBadgeLayer.cornerRadius = 7
        sizeBadgeLayer.borderWidth = 0.75
        sizeBadgeLayer.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        sizeBadgeLayer.shadowColor = NSColor.black.cgColor
        sizeBadgeLayer.shadowOpacity = 0.30
        sizeBadgeLayer.shadowRadius = 6
        sizeBadgeLayer.shadowOffset = CGSize(width: 0, height: 2)
        sizeBadgeLayer.contentsScale = backingScale
        sizeBadgeLayer.isHidden = true

        sizeTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        sizeTextLayer.fontSize = 11.5
        sizeTextLayer.foregroundColor = NSColor.white.withAlphaComponent(0.95).cgColor
        sizeTextLayer.contentsScale = backingScale
        sizeTextLayer.alignmentMode = .center
        sizeBadgeLayer.addSublayer(sizeTextLayer)
        root.addSublayer(sizeBadgeLayer)

        let hint = PassThroughHostingView(rootView: RecordHintPill())
        hint.frame.size = hint.fittingSize
        hint.frame.origin = CGPoint(x: bounds.midX - hint.frame.width / 2, y: 44)
        hint.wantsLayer = true
        hint.layer?.backgroundColor = NSColor.clear.cgColor
        hint.layer?.shadowColor = NSColor.black.cgColor
        hint.layer?.shadowOpacity = 0.25
        hint.layer?.shadowRadius = 10
        hint.layer?.shadowOffset = CGSize(width: 0, height: -4)
        addSubview(hint)
        hintHost = hint

        syncLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func begin() {
        if let window {
            updateHover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
        NSCursor.crosshair.set()
    }

    func dispose() {
        onBeginSelection = nil
        onStartRecording = nil
        onCancel = nil
    }

    // MARK: - Layer Updates

    private func syncLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let target = selection ?? hover
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if let target {
            dimPath.addRect(target)
        }
        dimLayer.path = dimPath

        if let target {
            let borderPath = CGPath(rect: target.expanded(1), transform: nil)
            borderHaloLayer.path = borderPath
            borderLayer.path = borderPath
            borderHaloLayer.isHidden = false
            borderLayer.isHidden = false

            let showHandles = selection != nil
            if showHandles {
                let points: [CGPoint] = [
                    CGPoint(x: target.minX, y: target.minY), CGPoint(x: target.midX, y: target.minY), CGPoint(x: target.maxX, y: target.minY),
                    CGPoint(x: target.minX, y: target.midY),                                         CGPoint(x: target.maxX, y: target.midY),
                    CGPoint(x: target.minX, y: target.maxY), CGPoint(x: target.midX, y: target.maxY), CGPoint(x: target.maxX, y: target.maxY)
                ]
                for (handle, pt) in zip(handleLayers, points) {
                    handle.position = pt
                    handle.isHidden = false
                }
            } else {
                for handle in handleLayers { handle.isHidden = true }
            }

            updateSizeBadge(for: target)
        } else {
            borderHaloLayer.isHidden = true
            borderLayer.isHidden = true
            sizeBadgeLayer.isHidden = true
            for handle in handleLayers { handle.isHidden = true }
        }

        hintHost?.isHidden = selection != nil
    }

    private func updateSizeBadge(for rect: CGRect) {
        let pixelRect = CGRect(
            x: rect.minX * backingScale,
            y: rect.minY * backingScale,
            width: rect.width * backingScale,
            height: rect.height * backingScale
        )
        guard let label = preferences.options.measurement(pixelRect, scale: 1 / backingScale) else {
            sizeBadgeLayer.isHidden = true
            return
        }
        let width: CGFloat
        if label != lastBadgeText {
            lastBadgeText = label
            sizeTextLayer.string = label
            let measured = (label as NSString).size(withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            ])
            width = ceil(measured.width) + 20
            sizeBadgeLayer.bounds = CGRect(x: 0, y: 0, width: width, height: 24)
            sizeBadgeLayer.shadowPath = CGPath(roundedRect: sizeBadgeLayer.bounds, cornerWidth: 7, cornerHeight: 7, transform: nil)
            sizeTextLayer.frame = CGRect(x: 0, y: (24 - ceil(measured.height)) / 2, width: width, height: ceil(measured.height))
        } else {
            width = sizeBadgeLayer.bounds.width
        }
        let y = rect.minY >= 38 ? rect.minY - 34 : rect.minY + 10
        sizeBadgeLayer.frame = CGRect(x: rect.minX, y: y, width: width, height: 24).clampedOrigin(in: bounds.expanded(-8))
        sizeBadgeLayer.isHidden = false
    }

    // MARK: - Pre-flight Control Bar

    private func showBar() {
        guard let selection else {
            hideBar()
            return
        }
        let host: FirstMouseHostingView<RecordPreFlightBar>
        if let existing = barHost {
            host = existing
        } else {
            let created = FirstMouseHostingView(rootView: RecordPreFlightBar(
                preferences: preferences,
                onHoverTip: { [weak self] in self?.showHoverTip($0) },
                onCancel: { [weak self] in self?.onCancel?() },
                onStart: { [weak self] in self?.confirmStart() }
            ))
            created.wantsLayer = true
            created.layer?.backgroundColor = NSColor.clear.cgColor
            created.layer?.shadowColor = NSColor.black.cgColor
            created.layer?.shadowOpacity = 0.30
            created.layer?.shadowRadius = 14
            created.layer?.shadowOffset = CGSize(width: 0, height: -5)
            addSubview(created)
            barHost = created
            host = created
        }
        host.layoutSubtreeIfNeeded()
        host.frame.size = host.fittingSize
        let safe = bounds.expanded(-10)
        let below = selection.maxY + 10 + host.frame.height <= safe.maxY
        let above = selection.minY - 10 - host.frame.height >= safe.minY
        let y: CGFloat
        if below {
            y = selection.maxY + 10
        } else if above {
            y = selection.minY - 10 - host.frame.height
        } else {
            y = safe.maxY - host.frame.height
        }
        host.frame.origin = CGPoint(x: selection.midX - host.frame.width / 2, y: y)
        host.frame = host.frame.clampedOrigin(in: safe)
        host.isHidden = false
    }

    private func hideBar() {
        barHost?.isHidden = true
        showHoverTip(nil)
    }

    private func showHoverTip(_ text: String?) {
        guard let text, !text.isEmpty, let barHost, !barHost.isHidden else {
            hoverTipView?.isHidden = true
            return
        }
        if hoverTipState.text != text { hoverTipState.text = text }
        let host: PassThroughHostingView<HoverTipPill>
        if let existing = hoverTipView {
            host = existing
        } else {
            let created = PassThroughHostingView(rootView: HoverTipPill(state: hoverTipState))
            created.wantsLayer = true
            created.layer?.backgroundColor = NSColor.clear.cgColor
            created.layer?.shadowColor = NSColor.black.cgColor
            created.layer?.shadowOpacity = 0.25
            created.layer?.shadowRadius = 8
            created.layer?.shadowOffset = CGSize(width: 0, height: -3)
            addSubview(created)
            hoverTipView = created
            host = created
        }
        host.layoutSubtreeIfNeeded()
        host.frame.size = host.fittingSize
        let mouseX = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil).x } ?? barHost.frame.midX
        let clampedX = min(max(mouseX - host.frame.width / 2, 10), bounds.width - host.frame.width - 10)
        let aboveY = barHost.frame.minY - host.frame.height - 6
        let y = aboveY >= 8 ? aboveY : min(barHost.frame.maxY + 6, bounds.maxY - host.frame.height - 8)
        host.frame.origin = CGPoint(x: clampedX, y: y)
        host.isHidden = false
    }

    func confirmStart() {
        guard let selection else { return }
        guard let normalized = RecordingGeometry.normalizedSourceRect(selection, in: bounds.size) else {
            NSSound.beep()
            return
        }
        onStartRecording?(normalized)
    }

    // MARK: - Pointer & Keyboard Interaction

    private func location(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func updateHover(at point: CGPoint) {
        guard selection == nil, drag == nil, preferences.options.windowSelection else { return }
        let target = canvasBounds.contains(point) ? windows.first { $0.contains(point) } : nil
        if hover != target {
            hover = target
            syncLayers()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        updateHover(at: point)
        if let selection {
            let edges = Edges.near(point, in: selection, radius: 7)
            if !edges.isEmpty {
                (edges.intersection([.left, .right]).isEmpty ? NSCursor.resizeUpDown : .resizeLeftRight).set()
            } else if selection.contains(point) {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = location(event)
        guard let selection else {
            onBeginSelection?()
            updateHover(at: point)
            drag = .select(anchor: point.clamped(to: canvasBounds), window: hover)
            syncLayers()
            return
        }
        let edges = Edges.near(point, in: selection, radius: 6)
        if spaceHeld {
            drag = .reposition(rect: selection, anchor: point)
            hideBar()
            NSCursor.closedHand.set()
            return
        }
        if !edges.isEmpty {
            drag = .resize(rect: selection, edges: edges)
            hideBar()
            return
        }
        if selection.contains(point) {
            drag = .reposition(rect: selection, anchor: point)
            hideBar()
            NSCursor.closedHand.set()
            return
        }
        drag = .select(anchor: point.clamped(to: canvasBounds), window: nil)
        hideBar()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = location(event)
        switch drag {
        case .select(let anchor, _):
            let rect = CGRect(from: anchor, to: point.clamped(to: canvasBounds)).integral
            if rect.width >= 2 && rect.height >= 2 { selection = rect }
        case .resize(let rect, let edges):
            selection = edges.resized(rect, to: point, inside: canvasBounds)
        case .reposition(let rect, let anchor):
            selection = rect.offsetBy(dx: (point.x - anchor.x).rounded(), dy: (point.y - anchor.y).rounded())
                .clampedOrigin(in: canvasBounds)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        defer {
            self.drag = nil
            hover = nil
            syncLayers()
            showBar()
        }
        switch drag {
        case .select(let anchor, let target):
            let point = location(event)
            if point.distance(to: anchor) < 3 {
                selection = target ?? (selection == nil ? canvasBounds : selection)
            } else {
                let rect = CGRect(from: anchor, to: point.clamped(to: canvasBounds)).integral
                if !rect.isEmpty { selection = rect }
            }
        case .reposition:
            NSCursor.openHand.set()
        case .resize:
            break
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == kVK_Space { spaceHeld = false }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == kVK_Escape {
            onCancel?()
            return true
        }
        if event.keyCode == kVK_Space {
            spaceHeld = true
            return true
        }
        if (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter), selection != nil, drag == nil {
            confirmStart()
            return true
        }
        return false
    }
}

// MARK: - Selection Hint Pill & Pre-Flight Glass Bar

private struct RecordHintPill: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(nsColor: NSColor(rgb: 0xFF3B30)))
                .frame(width: 8, height: 8)
            Text(L10n.Record.selectHint)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.94))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(GlassBackdrop(cornerRadius: 18, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
        .fixedSize()
    }
}

private struct RecordPreFlightBar: View {
    @ObservedObject var preferences: Preferences
    let onHoverTip: (String?) -> Void
    let onCancel: () -> Void
    let onStart: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoverStart = false

    var body: some View {
        let dark = colorScheme == .dark
        let rec = preferences.options.record
        HStack(spacing: 4) {
            GlassToolbarButton(
                selected: rec.fps == 60,
                width: 44,
                tooltip: L10n.Record.fpsTip(rec.fps),
                onHoverTip: onHoverTip
            ) {
                preferences.options.record.fps = rec.fps == 60 ? 30 : 60
            } label: {
                Text("\(rec.fps)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }

            GlassToolbarButton(
                selected: rec.captureAudio,
                tooltip: rec.captureAudio ? L10n.Record.audioOnTip : L10n.Record.audioOffTip,
                onHoverTip: onHoverTip
            ) {
                preferences.options.record.captureAudio.toggle()
            } label: {
                Image(systemName: rec.captureAudio ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 13.5, weight: .medium))
            }

            GlassToolbarButton(
                selected: rec.includeCursor,
                tooltip: rec.includeCursor ? L10n.Record.cursorOnTip : L10n.Record.cursorOffTip,
                onHoverTip: onHoverTip
            ) {
                preferences.options.record.includeCursor.toggle()
            } label: {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 13.5, weight: .medium))
            }

            GlassToolbarButton(
                selected: rec.countdown > 0,
                width: rec.countdown > 0 ? 40 : 32,
                tooltip: L10n.Record.countdownTip(rec.countdown),
                onHoverTip: onHoverTip
            ) {
                preferences.options.record.countdown = rec.countdown > 0 ? 0 : 3
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                        .font(.system(size: 13, weight: .medium))
                    if rec.countdown > 0 {
                        Text("\(rec.countdown)s")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                    }
                }
            }

            Rectangle()
                .fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11))
                .frame(width: 1, height: 18)
                .padding(.horizontal, 4)

            GlassToolbarButton(
                destructive: true,
                tooltip: L10n.Editor.closeTip,
                onHoverTip: onHoverTip
            ) {
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
            }

            Button(action: onStart) {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(L10n.Record.start)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(hoverStart ? Color(nsColor: NSColor(rgb: 0xFF4F45)) : Color(nsColor: NSColor(rgb: 0xFF3B30)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoverStart = hovering
                onHoverTip(hovering ? L10n.Record.startTip : nil)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(GlassBackdrop(cornerRadius: 14, blendingMode: .behindWindow, material: .popover))
        .fixedSize()
    }
}
