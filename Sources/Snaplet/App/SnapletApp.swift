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
    let recorder: RecordingController
    let scroller: ScrollCaptureController
    let live: LiveCaptureController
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
    /// The app in front before the capture overlay, which gets the keyboard back for scrolling.
    private var previousApp: NSRunningApplication?

    /// No capture, editor, recording, long screenshot or Live Photo is in progress.
    var isIdle: Bool {
        editors.isEmpty && capturing == nil && !recorder.isBusy && !scroller.isBusy && !live.isBusy
    }

    override init() {
        recorder = RecordingController(preferences: preferences)
        scroller = ScrollCaptureController(preferences: preferences)
        live = LiveCaptureController(preferences: preferences)
        super.init()
    }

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
        recorder.onStateChanged = { [weak self] _ in self?.updateStatusBarAppearance() }
        recorder.onNotify = { [weak self] text in self?.notify(text) }
        recorder.onPermissionDenied = { [weak self] in self?.explainPermission() }
        recorder.onActivateApp = { [weak self] in self?.activateApp() }
        recorder.extraExcludedWindowIDs = { [weak self] in
            guard let number = self?.toast?.windowNumber, number > 0 else { return [] }
            return [CGWindowID(number)]
        }
        scroller.onNotify = { [weak self] text in self?.notify(text) }
        scroller.onPermissionDenied = { [weak self] in self?.explainPermission() }
        scroller.onComplete = { [weak self] image in self?.editImage(image, isLong: true) }
        live.onNotify = { [weak self] text in self?.notify(text) }
        live.onPermissionDenied = { [weak self] in self?.explainPermission() }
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
            updateStatusBarAppearance()
        }
        if previous?.pinHeader != next.pinHeader && !next.pinHeader {
            for panel in pins.values { (panel.contentView as? PinView)?.hideHeader() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first, preferences.options.accepts(url), isIdle else { return }
        if didFinishLaunch {
            perform(.capture)
        } else {
            externalRequest = true
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isIdle { showSettings(.general) }
        return true
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        Capture.invalidateCache()
        if !editors.isEmpty { endEditing() }
        capturing?.cancel()
        recorder.handleScreenParametersChanged()
        scroller.finish()
        live.cancel()
    }

    func applicationWillTerminate(_ notification: Notification) {
        recorder.terminateImmediately()
        scroller.cancel()
        live.cancel()
        live.closePreview()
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
        guard isIdle else { return }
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
            case .record: editor?.act(.record)
            case .redact: editor?.act(.redact)
            case .ocr: editor?.act(.ocr)
            case .scan: editor?.act(.qr)
            case .capture: break
            }
            return
        }
        if scroller.isBusy {
            switch command {
            case .capture: scroller.finish()
            case .pin: pastePin()
            case .record, .scan, .redact, .ocr: break
            }
            return
        }
        if live.isBusy {
            if command == .pin { pastePin() }
            return
        }
        if recorder.isRecordingActive {
            switch command {
            case .record: recorder.stopRecording()
            case .pin: pastePin()
            case .capture, .scan: notify(L10n.Record.alreadyRecording)
            case .redact, .ocr: break
            }
            return
        }
        if recorder.isBusy {
            if command == .record { recorder.discardRecording() }
            return
        }
        switch command {
        case .capture, .scan: capture(scan: command == .scan, fromMenu: fromMenu)
        case .record:
            let dismissUI = fromMenu || settingsWindow?.isVisible == true || toast?.isVisible == true
            hideSettings()
            recorder.beginSelection(dismissDelay: dismissUI)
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
                previousApp = NSWorkspace.shared.frontmostApplication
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

    private func startScrolling(on screen: NSScreen, localRect: CGRect) {
        endEditing(restore: false)
        scroller.start(on: screen, localRect: localRect)
        returnToPreviousApp()
    }

    private func startLive(on screen: NSScreen, localRect: CGRect, shot: LiveShot) {
        endEditing(restore: false)
        live.start(on: screen, localRect: localRect, shot: shot)
        returnToPreviousApp()
    }

    private func returnToPreviousApp() {
        if let previousApp, previousApp != .current, !previousApp.isTerminated {
            NSApp.yieldActivation(to: previousApp)
            previousApp.activate(from: .current)
        }
    }

    func editImage(_ image: CGImage, action: EditorAction? = nil, original: UUID? = nil, isLong: Bool = false) {
        guard isIdle, let screen = NSScreen.underCursor else { return }
        hideSettings()
        activateApp()
        let editor = makeEditor(image, screen: screen, mode: .image, isLong: isLong)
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

    private func makeEditor(_ image: CGImage, screen: NSScreen, mode: EditorMode,
                            isLong: Bool = false) -> EditorView {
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
                                backing: screen.backingScaleFactor, isLong: isLong)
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
        editor.onRecord = { [weak self] localRect in
            guard let self else { return }
            self.endEditing(restore: false)
            self.recorder.startRecording(on: screen, localRect: localRect)
        }
        editor.onScroll = { [weak self] localRect in
            self?.startScrolling(on: screen, localRect: localRect)
        }
        editor.onLive = { [weak self] localRect, shot in
            self?.startLive(on: screen, localRect: localRect, shot: shot)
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
