import SwiftUI
import Carbon.HIToolbox

#if !TESTING
@main
struct SnapletMain {
    @MainActor
    static func main() {
        // Launch through Launch Services so preflight refers to this signed
        // application, including when the editor is already open elsewhere.
        if CommandLine.arguments.contains("--check-screen-access") {
            print(CGPreflightScreenCaptureAccess() ? "granted" : "not-granted")
            return
        }
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let preferences = Preferences()
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var settingsWindow: NSWindow?
    var keyMonitor: Any?
    var didFinishLaunch = false
    var externalRequest = false
    var capturing: Task<Void, Never>?
    var editors: [KeyPanel] = []
    var pins: [UUID: KeyPanel] = [:]
    var toast: NSPanel?
    var hideToast: Task<Void, Never>?
    var restoreSettings = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.optionsChanged = { [weak self] previous, next in
            self?.applyOptions(previous: previous, next: next)
        }
        applyOptions(previous: nil, next: preferences.options)
        setupStatusBar()
        installEditingMenu()
        preferences.handle = { [weak self] command in self?.perform(command) }
        preferences.onEscape = { [weak self] in self?.handleGlobalEscape() }
        preferences.install()
        installKeyMonitor()
        didFinishLaunch = true

        if externalRequest {
            perform(.capture)
            return
        }
        if preferences.warning != nil {
            showSettings(.keys)
        } else if CommandLine.arguments.contains("--capture-settings") {
            showSettings(.capture)
        } else if CommandLine.arguments.contains("--settings") {
            showSettings(.general)
        } else if preferences.options.showGuide && !CGPreflightScreenCaptureAccess() {
            guard status.isVisible else { return }
            let tip = preferences.shortcuts[.capture].map { L10n.App.shortcutCaptureTip($0.label) }
                ?? L10n.App.clickToCaptureTip
            notify(tip + L10n.App.rightClickSettingsSuffix, duration: .seconds(5))
        }
    }

    func applyOptions(previous: Options?, next: Options) {
        let policy: NSApplication.ActivationPolicy = next.hideDock ? .accessory : .regular
        if previous?.hideDock != next.hideDock && NSApp.activationPolicy() != policy {
            if !NSApp.setActivationPolicy(policy) && NSApp.activationPolicy() != policy {
                Task { @MainActor [weak self] in
                    guard let self, self.preferences.options.hideDock == next.hideDock,
                          NSApp.activationPolicy() != policy else { return }
                    self.preferences.options.hideDock = NSApp.activationPolicy() == .accessory
                    self.preferences.settingsError = L10n.Settings.dockToggleFailed
                }
            }
        }
        status.isVisible = !next.hideStatus || NSApp.activationPolicy() == .accessory
        if previous?.theme != next.theme { NSApp.appearance = next.theme.appearance }
        if previous?.language != next.language, previous != nil {
            installEditingMenu()
            settingsWindow?.title = L10n.App.settingsTitle
            status.button?.toolTip = L10n.App.statusTooltip
        }
        if previous?.pinHeader != next.pinHeader && !next.pinHeader {
            for panel in pins.values { (panel.contentView as? PinView)?.hideHeader() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first, preferences.options.accepts(url),
              editors.isEmpty, capturing == nil else { return }
        if didFinishLaunch {
            perform(.capture)
        } else {
            externalRequest = true
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if editors.isEmpty { showSettings(.general) }
        return true
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        Capture.invalidateCache()
        if !editors.isEmpty { endEditing() }
        capturing?.cancel()
    }

    func windowDidResignKey(_ notification: Notification) {
        preferences.recording = nil
    }

    // MARK: - Window & Session Orchestration

    func activateApp() {
        NSApp.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func showSettings(_ page: SettingsPage) {
        guard editors.isEmpty, capturing == nil else { return }
        let window: NSWindow
        if let settingsWindow {
            window = settingsWindow
        } else {
            window = NSWindow(contentRect: CGRect(origin: .zero, size: SettingsView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.title = L10n.App.settingsTitle
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.backgroundColor = .clear
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        preferences.recording = nil
        let view = SettingsView(preferences: preferences, page: page) { [weak self] in
            do {
                try self?.editImage(Sample.receipt())
            } catch {
                self?.notify(error.localizedDescription)
            }
        }
        let host = FirstMouseHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        activateApp()
        window.makeKeyAndOrderFront(nil)
    }

    func perform(_ command: Command, fromMenu: Bool = false) {
        guard capturing == nil else { return }
        if !editors.isEmpty {
            let editor = activeEditor()
            switch command {
            case .pin: editor?.act(.pin)
            case .redact: editor?.act(.redact)
            case .ocr: editor?.act(.ocr)
            case .scan: editor?.act(.qr)
            case .capture: break
            }
            return
        }
        switch command {
        case .capture, .scan: capture(scan: command == .scan, fromMenu: fromMenu)
        case .pin: pastePin()
        case .redact, .ocr: break
        }
    }

    private func hideSettings() {
        restoreSettings = settingsWindow?.isVisible == true
        settingsWindow?.orderOut(nil)
        toast?.orderOut(nil)
    }

    private func capture(scan: Bool, fromMenu: Bool) {
        let dismissUI = fromMenu || settingsWindow?.isVisible == true || toast?.isVisible == true
        hideSettings()
        capturing = Task { [weak self] in
            guard let self else { return }
            defer { capturing = nil }
            do {
                if dismissUI { try await Task.sleep(for: .milliseconds(35)) }
                let shots = try await Capture.screens(scan: scan, options: preferences.options)
                try Task.checkCancellation()
                activateApp()
                for shot in shots {
                    let mode: EditorMode = scan ? .scan : .capture(windows: shot.windows)
                    let editor = makeEditor(shot.image, screen: shot.screen, mode: mode)
                    editor.begin()
                }
                preferences.setEscapeHotKey(enabled: !editors.isEmpty)
            } catch is CancellationError {
                endEditing()
            } catch CaptureError.denied {
                endEditing()
                explainPermission()
            } catch {
                endEditing()
                notify(L10n.App.captureFailed(error.localizedDescription))
            }
        }
    }

    private func explainPermission() {
        activateApp()
        let alert = NSAlert()
        alert.messageText = L10n.App.permissionAlertTitle
        alert.informativeText = L10n.App.permissionAlertBody
        alert.addButton(withTitle: L10n.App.openSystemSettings)
        alert.addButton(withTitle: L10n.App.later)
        if alert.runModal() == .alertFirstButtonReturn { Capture.openSettings() }
    }

    func editImage(_ image: CGImage, action: EditorAction? = nil, original: UUID? = nil) {
        guard editors.isEmpty, capturing == nil, let screen = NSScreen.underCursor else { return }
        hideSettings()
        activateApp()
        let editor = makeEditor(image, screen: screen, mode: .image)
        if let original {
            editor.onPin = { [weak self] image, frame in
                guard let self else { return }
                let target = self.pins[original]?.frame ?? frame
                self.endEditing(restore: false)
                self.closePin(original)
                self.pin(image, frame: target)
            }
        }
        preferences.setEscapeHotKey(enabled: true)
        editor.begin()
        if let action { editor.act(action) }
    }

    private func makeEditor(_ image: CGImage, screen: NSScreen, mode: EditorMode) -> EditorView {
        let panel = KeyPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isOpaque = true
        let editor = EditorView(frame: CGRect(origin: .zero, size: screen.frame.size),
                                image: image, mode: mode, preferences: preferences,
                                backing: screen.backingScaleFactor)
        editor.onExit = { [weak self] in self?.endEditing() }
        editor.onBegin = { [weak self, weak panel] in
            guard let self, let panel else { return }
            for other in self.editors where other !== panel {
                (other.contentView as? EditorView)?.dispose()
                other.close()
            }
            self.editors = [panel]
        }
        editor.onPin = { [weak self] image, frame in
            self?.endEditing(restore: false)
            self?.pin(image, frame: frame)
        }
        editor.onFinish = { [weak self] text in
            self?.endEditing(restore: false)
            self?.notify(text)
        }
        panel.contentView = editor
        panel.setFrame(screen.frame, display: true)
        editors.append(panel)
        if screen == NSScreen.underCursor {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
        panel.makeFirstResponder(editor)
        return editor
    }

    func endEditing(restore: Bool = true) {
        preferences.setEscapeHotKey(enabled: false)
        for panel in editors {
            (panel.contentView as? EditorView)?.dispose()
            panel.close()
        }
        editors.removeAll()
        NSCursor.arrow.set()
        if restore && restoreSettings { settingsWindow?.makeKeyAndOrderFront(nil) }
        restoreSettings = false
    }

    private func pastePin() {
        let board = NSPasteboard.general
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff) else {
            notify(L10n.Status.emptyClipboard)
            return
        }
        Task {
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try CGImage.decode(CGImageSourceCreateWithData(data as CFData, nil))
                }.value
                guard let screen = NSScreen.underCursor, editors.isEmpty else { return }
                let safe = screen.visibleFrame.expanded(-24)
                let scale = min(1 / screen.backingScaleFactor, safe.width / CGFloat(image.width),
                                safe.height / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                let frame = CGRect(x: safe.midX - size.width / 2, y: safe.midY - size.height / 2,
                                   width: size.width, height: size.height)
                pin(image, frame: frame)
            } catch {
                notify(error.localizedDescription)
            }
        }
    }

    func pin(_ image: CGImage, frame: CGRect) {
        let id = UUID()
        let panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = preferences.options.pinShadow
        panel.alphaValue = CGFloat(preferences.options.pinOpacity) / 100
        let view = PinView(image: image, natural: frame.size, preferences: preferences)
        view.close = { [weak self] in self?.closePin(id) }
        view.edit = { [weak self] action in self?.editImage(image, action: action, original: id) }
        view.notify = { [weak self] text in self?.notify(text) }
        panel.contentView = view
        pins[id] = panel
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        notify(L10n.Status.pinned)
    }

    func closePin(_ id: UUID) {
        guard let pin = pins.removeValue(forKey: id) else { return }
        (pin.contentView as? PinView)?.hideHeader()
        pin.close()
    }

    func notify(_ message: String, duration: Duration = .seconds(2)) {
        hideToast?.cancel()
        toast?.orderOut(nil)
        guard let screen = NSScreen.underCursor else { return }
        let view = NSHostingView(rootView: Feedback(message: message, blendingMode: .behindWindow))
        let size = view.fittingSize
        let frame = CGRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - 76,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = view
        panel.orderFrontRegardless()
        toast = panel
        hideToast = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.toast?.orderOut(nil)
            self?.toast = nil
        }
    }
}
