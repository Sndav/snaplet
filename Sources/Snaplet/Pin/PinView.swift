import SwiftUI
import Carbon.HIToolbox

@MainActor
final class PinView: NSView {
    let image: CGImage
    private let preferences: Preferences
    private let natural: CGSize
    private let status = PinStatus()
    private var zoom: CGFloat = 1
    private let header = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
    private var hideTask: Task<Void, Never>?
    private var area: NSTrackingArea?
    private var headerArea: NSTrackingArea?
    private var exportTask: Task<Void, Never>?
    var close: (() -> Void)?
    var edit: ((EditorAction?) -> Void)?
    var notify: ((String) -> Void)?

    init(image: CGImage, natural: CGSize, preferences: Preferences) {
        self.image = image
        self.preferences = preferences
        self.natural = natural
        super.init(frame: CGRect(origin: .zero, size: natural))
        header.isOpaque = false
        header.backgroundColor = .clear
        header.hasShadow = true
        header.hidesOnDeactivate = false
        header.isReleasedWhenClosed = false
        header.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bar = FirstMouseHostingView(rootView: PinBar(
            status: status,
            resetZoom: { [weak self] in self?.resize(to: 1) },
            menu: { [weak self] in self?.showMenu() },
            close: { [weak self] in self?.close?() }
        ))
        header.setContentSize(bar.fittingSize)
        header.contentView = bar
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
        headerArea = tracking
        bar.addTrackingArea(tracking)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        layer?.magnificationFilter = .nearest
        layer?.borderWidth = 0.75
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cancelOperation(_ sender: Any?) { close?() }

    override func keyDown(with event: NSEvent) {
        // AppKit only guarantees performKeyEquivalent for ⌘ combinations, not for a bare F key.
        if !handleKey(event) { super.keyDown(with: event) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
        area = tracking
        addTrackingArea(tracking)
    }

    override func mouseEntered(with event: NSEvent) { showHeader() }
    override func mouseExited(with event: NSEvent) { scheduleHide() }

    private func showHeader() {
        guard preferences.options.pinHeader, let window else { return }
        hideTask?.cancel()
        let percent = Int((zoom * 100).rounded())
        if status.percent != percent { status.percent = percent }
        let size = header.frame.size
        let frame = window.frame
        let safe = window.screen?.visibleFrame ?? frame
        let y = frame.maxY + 6 + size.height <= safe.maxY ? frame.maxY + 6 : frame.maxY - size.height - 8
        let rect = CGRect(x: frame.maxX - size.width, y: y, width: size.width, height: size.height)
        header.setFrame(rect.clampedOrigin(in: safe), display: true)
        if header.parent == nil { window.addChildWindow(header, ordered: .above) }
        header.orderFront(nil)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                guard let self, let window = self.window else { return }
                let cursor = NSEvent.mouseLocation
                let pinZone = window.frame.expanded(10)
                let barZone = self.header.frame.expanded(14)
                if pinZone.contains(cursor) || barZone.contains(cursor) { continue }
                self.hideHeader()
                return
            }
        }
    }

    func hideHeader() {
        hideTask?.cancel()
        header.parent?.removeChildWindow(header)
        header.orderOut(nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(self)
        if event.clickCount == 2 {
            resize(to: 1)
        } else {
            window.performDrag(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard preferences.options.scrollZoom else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.006 : 0.08)
        guard delta != 0 else { return }
        resize(to: zoom * exp(max(-0.3, min(0.3, delta))))
    }

    override func magnify(with event: NSEvent) { resize(to: zoom * (1 + event.magnification)) }

    private func resize(to value: CGFloat) {
        guard let window else { return }
        let frame = window.frame
        let maximum = min(8, 16_384 / max(natural.width, natural.height))
        zoom = min(maximum, max(0.1, value))
        let size = CGSize(width: max(1, natural.width * zoom), height: max(1, natural.height * zoom))
        let mouse = NSEvent.mouseLocation
        let cursor = frame.contains(mouse) ? mouse : CGPoint(x: frame.midX, y: frame.midY)
        let x = cursor.x - (cursor.x - frame.minX) * size.width / frame.width
        let y = cursor.y - (cursor.y - frame.minY) * size.height / frame.height
        window.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
        showHeader()
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        showMenu()
    }

    private func showMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        let opacity = NSMenu()
        for percent in [100, 85, 70, 50, 30] {
            let item = opacity.addItem(withTitle: "\(percent)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            if window?.alphaValue == CGFloat(percent) / 100 { item.state = .on }
        }
        let parent = menu.addItem(withTitle: L10n.Pin.opacity, action: nil, keyEquivalent: "")
        parent.submenu = opacity
        add(L10n.Pin.actualSize, #selector(resetZoom))
        menu.addItem(.separator())
        add(L10n.Pin.annotate, #selector(annotate))
        add(Command.ocr.title, #selector(extractText))
        add(Command.redact.title, #selector(redact))
        add(L10n.Editor.scanQR, #selector(scan))
        menu.addItem(.separator())
        add(L10n.Pin.copy, #selector(copyImage))
        add(L10n.Pin.save, #selector(saveImage))
        add(L10n.Pin.close, #selector(closeImage))
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        scheduleHide()
    }

    @objc private func setOpacity(_ sender: NSMenuItem) { window?.alphaValue = CGFloat(sender.tag) / 100 }
    @objc private func resetZoom() { resize(to: 1) }
    @objc private func annotate() { edit?(nil) }
    @objc private func extractText() { edit?(.ocr) }
    @objc private func redact() { edit?(.redact) }
    @objc private func scan() { edit?(.qr) }
    @objc private func copyImage() { output(save: false) }
    @objc private func saveImage() { output(save: true) }
    @objc private func closeImage() { close?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKey(event) || super.performKeyEquivalent(with: event)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == kVK_Escape {
            closeImage()
            return true
        }
        let key = Shortcut(event)
        if key == preferences.shortcuts[.ocr] {
            extractText()
        } else if key == preferences.shortcuts[.redact] {
            redact()
        } else if key.modifiers == .command && key.code == kVK_ANSI_C {
            copyImage()
        } else if key.modifiers == .command && key.code == kVK_ANSI_S {
            saveImage()
        } else if key.modifiers == .command && key.code == kVK_ANSI_W {
            closeImage()
        } else {
            return false
        }
        return true
    }

    private func output(save: Bool) {
        guard exportTask == nil else { return }
        let image = image
        exportTask = Task { [weak self] in
            defer { self?.exportTask = nil }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try image.png() }.value
                guard let self, let window else { return }
                if save {
                    Export.save(data, level: window.level) { [weak self] status in
                        if let status { self?.notify?(status) }
                    }
                } else {
                    try Export.copy(data)
                    notify?(L10n.Status.copied)
                }
            } catch {
                self?.notify?(error.localizedDescription)
            }
        }
    }
}
