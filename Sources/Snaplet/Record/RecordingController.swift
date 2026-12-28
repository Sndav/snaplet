import AppKit
import Carbon.HIToolbox
@preconcurrency import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum RecordingState: Equatable {
    case idle
    case selecting
    case countdown
    case recording
    case paused
    case finishing
}

@MainActor
final class RecordingController {
    let preferences: Preferences

    private(set) var state: RecordingState = .idle {
        didSet {
            if state != oldValue {
                onStateChanged?(state)
            }
        }
    }

    var isBusy: Bool { state != .idle }
    var isRecordingActive: Bool { state == .recording || state == .paused || state == .finishing }
    var isPreviewVisible: Bool { previewPanel?.isVisible == true }

    var onStateChanged: ((RecordingState) -> Void)?
    var onNotify: ((String) -> Void)?
    var onPermissionDenied: (() -> Void)?
    var onActivateApp: (() -> Void)?
    var extraExcludedWindowIDs: (() -> [CGWindowID])?

    // Selection phase
    private(set) var selectionPanels: [KeyPanel] = []
    private var preparingSelection: Task<Void, Never>?

    // Countdown & active recording phase
    private var borderPanel: NSPanel?
    private var frameView: RecordingFrameView?
    private var countdownPanel: NSPanel?
    private var countdownTask: Task<Void, Never>?
    private var hudPanel: NSPanel?
    private var hudState: RecordingHUDState?
    private var timerTask: Task<Void, Never>?
    private var recorder: ScreenVideoRecorder?
    private var activeScreen: NSScreen?
    private var elapsedBeforePause: TimeInterval = 0
    private var segmentStartUptime: TimeInterval = 0

    // Post-recording preview phase
    private(set) var previewPanel: KeyPanel?
    private var previewModel: PreviewPlayerModel?

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    // MARK: - Region Selection (Direct ⌥R / Menu)

    func beginSelection(dismissDelay: Bool) {
        guard state == .idle else {
            if state == .recording || state == .paused {
                stopRecording()
            }
            return
        }
        closePreview()
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            onNotify?(L10n.Errors.recordMissingDisplay)
            return
        }
        state = .selecting
        let detectWindows = preferences.options.windowSelection
        preparingSelection = Task { [weak self] in
            guard let self else { return }
            defer { self.preparingSelection = nil }
            if dismissDelay {
                do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            }
            guard !Task.isCancelled, self.state == .selecting else { return }
            let screenIDs = screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
                guard let id = screen.displayID else { return nil }
                return (screen, id)
            }
            let windowMap: [CGDirectDisplayID: [CGRect]]
            if detectWindows {
                let ids = screenIDs.map(\.1)
                windowMap = await Task.detached(priority: .userInitiated) {
                    var result: [CGDirectDisplayID: [CGRect]] = [:]
                    for id in ids {
                        result[id] = RecordingGeometry.windowRects(for: id)
                    }
                    return result
                }.value
            } else {
                windowMap = [:]
            }
            guard !Task.isCancelled, self.state == .selecting else { return }
            self.onActivateApp?()
            for (screen, id) in screenIDs {
                self.makeSelectionPanel(screen: screen, windows: windowMap[id] ?? [])
            }
            self.preferences.setEscapeHotKey(enabled: !self.selectionPanels.isEmpty)
        }
    }

    private func makeSelectionPanel(screen: NSScreen, windows: [CGRect]) {
        let panel = KeyPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear

        let view = RecordSelectionView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            screen: screen,
            windows: windows,
            preferences: preferences
        )
        view.onBeginSelection = { [weak self, weak panel] in
            guard let self, let panel else { return }
            for other in self.selectionPanels where other !== panel {
                (other.contentView as? RecordSelectionView)?.dispose()
                other.close()
            }
            self.selectionPanels = [panel]
        }
        view.onStartRecording = { [weak self] localRect in
            self?.closeSelectionPanels()
            self?.startRecording(on: screen, localRect: localRect)
        }
        view.onCancel = { [weak self] in
            self?.cancelSelection()
        }

        panel.contentView = view
        panel.setFrame(screen.frame, display: true)
        selectionPanels.append(panel)
        if screen == NSScreen.underCursor {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
        panel.makeFirstResponder(view)
        view.begin()
    }

    func activeSelectionView() -> RecordSelectionView? {
        if let key = selectionPanels.first(where: { $0.isKeyWindow })?.contentView as? RecordSelectionView {
            return key
        }
        let cursor = NSEvent.mouseLocation
        if let hovered = selectionPanels.first(where: { $0.frame.contains(cursor) })?.contentView as? RecordSelectionView {
            return hovered
        }
        return selectionPanels.first?.contentView as? RecordSelectionView
    }

    func cancelSelection() {
        preparingSelection?.cancel()
        preparingSelection = nil
        closeSelectionPanels()
        if state == .selecting {
            state = .idle
        }
    }

    private func closeSelectionPanels() {
        preferences.setEscapeHotKey(enabled: false)
        for panel in selectionPanels {
            (panel.contentView as? RecordSelectionView)?.dispose()
            panel.close()
        }
        selectionPanels.removeAll()
        NSCursor.arrow.set()
    }

    // MARK: - Start Recording (From Editor Toolbar or Direct Selection)

    func startRecording(on screen: NSScreen, localRect: CGRect) {
        guard state == .idle || state == .selecting else { return }
        closePreview()
        closeSelectionPanels()

        guard let displayID = screen.displayID else {
            state = .idle
            onNotify?(L10n.Errors.recordMissingDisplay)
            return
        }

        let options = preferences.options.record
        let spec: RecordingSpec
        do {
            spec = try RecordingGeometry.makeSpec(
                displayID: displayID,
                screenFrame: screen.frame,
                backingScale: screen.backingScaleFactor,
                localRect: localRect,
                options: options
            )
        } catch {
            state = .idle
            onNotify?(error.localizedDescription)
            return
        }

        activeScreen = screen
        let regionScreenRect = RecordingGeometry.appKitScreenRect(localRect: spec.sourceRect, screenFrame: screen.frame)
        showBorderPanel(around: regionScreenRect)

        let countdownSeconds = options.countdown
        if countdownSeconds > 0 {
            state = .countdown
            preferences.setEscapeHotKey(enabled: true)
            let countdownState = CountdownState()
            countdownState.remaining = countdownSeconds
            showCountdownPanel(centeredIn: regionScreenRect, state: countdownState)
            countdownTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.countdownTask = nil
                    self.countdownPanel?.close()
                    self.countdownPanel = nil
                    self.preferences.setEscapeHotKey(enabled: false)
                }
                for remaining in stride(from: countdownSeconds, through: 1, by: -1) {
                    countdownState.remaining = remaining
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
                guard !Task.isCancelled, self.state == .countdown else { return }
                await self.launchRecorder(spec: spec, regionScreenRect: regionScreenRect, screen: screen, options: options)
            }
        } else {
            state = .countdown
            countdownTask = Task { [weak self] in
                guard let self else { return }
                defer { self.countdownTask = nil }
                // Give WindowServer a brief beat so dismissed editor/selection panels vanish before frame 0.
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard !Task.isCancelled else { return }
                await self.launchRecorder(spec: spec, regionScreenRect: regionScreenRect, screen: screen, options: options)
            }
        }
    }

    private func launchRecorder(spec: RecordingSpec, regionScreenRect: CGRect, screen: NSScreen, options: RecordOptions) async {
        let outputURL: URL
        let isTemporary: Bool
        do {
            if options.finishAction == .ask {
                outputURL = RecordingGeometry.temporaryOutputURL()
                isTemporary = true
            } else {
                outputURL = try RecordingGeometry.uniqueOutputURL(in: options.resolvedDirectoryURL)
                isTemporary = false
            }
        } catch {
            tearDownRecordingChrome()
            state = .idle
            onNotify?(L10n.Record.failed(error.localizedDescription))
            return
        }

        showHUDPanel(near: regionScreenRect, on: screen, audioEnabled: spec.captureAudio)

        var excludedIDs = Set<CGWindowID>()
        if let number = borderPanel?.windowNumber, number > 0 { excludedIDs.insert(CGWindowID(number)) }
        if let number = hudPanel?.windowNumber, number > 0 { excludedIDs.insert(CGWindowID(number)) }
        if let extras = extraExcludedWindowIDs?() {
            for id in extras where id > 0 { excludedIDs.insert(id) }
        }

        let engine = ScreenVideoRecorder(spec: spec, outputURL: outputURL, isTemporary: isTemporary)
        engine.onUnexpectedStop = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.handleUnexpectedStreamStop(error)
            }
        }
        recorder = engine

        do {
            try await engine.start(excludingWindowIDs: excludedIDs)
            elapsedBeforePause = 0
            segmentStartUptime = ProcessInfo.processInfo.systemUptime
            state = .recording
            startElapsedTimer()
        } catch RecordingError.denied {
            recorder = nil
            tearDownRecordingChrome()
            state = .idle
            onPermissionDenied?()
        } catch {
            recorder = nil
            tearDownRecordingChrome()
            state = .idle
            onNotify?(L10n.Record.failed(error.localizedDescription))
        }
    }

    // MARK: - Pause / Resume / Stop / Discard

    func togglePause() {
        switch state {
        case .recording:
            recorder?.pause()
            elapsedBeforePause += max(0, ProcessInfo.processInfo.systemUptime - segmentStartUptime)
            hudState?.elapsed = elapsedBeforePause
            hudState?.isPaused = true
            frameView?.isPaused = true
            state = .paused
        case .paused:
            recorder?.resume()
            segmentStartUptime = ProcessInfo.processInfo.systemUptime
            hudState?.isPaused = false
            frameView?.isPaused = false
            state = .recording
        default:
            break
        }
    }

    func stopRecording() {
        guard state == .recording || state == .paused, let activeRecorder = recorder else { return }
        state = .finishing
        hudState?.isFinishing = true
        timerTask?.cancel()
        timerTask = nil
        let targetScreen = activeScreen ?? NSScreen.underCursor
        let finishAction = preferences.options.record.finishAction

        Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await activeRecorder.stop()
                self.recorder = nil
                self.tearDownRecordingChrome()
                self.state = .idle
                self.handleCompletedOutput(output, finishAction: finishAction, screen: targetScreen)
            } catch RecordingError.tooShort {
                self.recorder = nil
                self.tearDownRecordingChrome()
                self.state = .idle
                self.onNotify?(L10n.Record.tooShort)
            } catch {
                self.recorder = nil
                self.tearDownRecordingChrome()
                self.state = .idle
                self.onNotify?(L10n.Record.failed(error.localizedDescription))
            }
        }
    }

    func discardRecording() {
        if state == .selecting {
            cancelSelection()
            return
        }
        if state == .countdown {
            countdownTask?.cancel()
            countdownTask = nil
            preferences.setEscapeHotKey(enabled: false)
            tearDownRecordingChrome()
            state = .idle
            onNotify?(L10n.Record.discarded)
            return
        }
        guard state == .recording || state == .paused else { return }
        let activeRecorder = recorder
        recorder = nil
        state = .finishing
        timerTask?.cancel()
        timerTask = nil
        Task { [weak self] in
            await activeRecorder?.cancel()
            guard let self else { return }
            self.tearDownRecordingChrome()
            self.state = .idle
            self.onNotify?(L10n.Record.discarded)
        }
    }

    func handleEscapeDuringSession() {
        switch state {
        case .selecting:
            cancelSelection()
        case .countdown:
            discardRecording()
        default:
            break
        }
    }

    func handleScreenParametersChanged() {
        switch state {
        case .selecting:
            cancelSelection()
        case .countdown:
            discardRecording()
        case .recording, .paused:
            stopRecording()
        default:
            break
        }
    }

    func terminateImmediately() {
        preparingSelection?.cancel()
        countdownTask?.cancel()
        timerTask?.cancel()
        closeSelectionPanels()
        closePreview()
        tearDownRecordingChrome()
        let activeRecorder = recorder
        recorder = nil
        state = .idle
        if let activeRecorder {
            Task { await activeRecorder.cancel() }
        }
    }

    private func handleUnexpectedStreamStop(_ error: Error) {
        guard state == .recording || state == .paused else { return }
        let nsError = error as NSError
        // If the user or macOS stopped the stream from Control Center, finalize and save what was recorded so far.
        if nsError.domain == SCStreamErrorDomain &&
            (nsError.code == SCStreamError.Code.userStopped.rawValue || nsError.code == -3821) {
            stopRecording()
            return
        }
        let activeRecorder = recorder
        recorder = nil
        timerTask?.cancel()
        timerTask = nil
        Task { [weak self] in
            await activeRecorder?.cancel()
            guard let self else { return }
            self.tearDownRecordingChrome()
            self.state = .idle
            self.onNotify?(L10n.Record.failed(error.localizedDescription))
        }
    }

    // MARK: - Overlays & Timers

    private func showBorderPanel(around regionScreenRect: CGRect) {
        let padding: CGFloat = 5
        let panelRect = regionScreenRect.insetBy(dx: -padding, dy: -padding)
        let panel = NSPanel(contentRect: panelRect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none

        let view = RecordingFrameView(frame: CGRect(origin: .zero, size: panelRect.size), padding: padding)
        panel.contentView = view
        panel.orderFrontRegardless()
        borderPanel = panel
        frameView = view
    }

    private func showCountdownPanel(centeredIn regionScreenRect: CGRect, state: CountdownState) {
        let size = CGSize(width: 96, height: 96)
        let origin = CGPoint(x: regionScreenRect.midX - size.width / 2, y: regionScreenRect.midY - size.height / 2)
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.contentView = NSHostingView(rootView: CountdownBadgeView(state: state))
        panel.orderFrontRegardless()
        countdownPanel = panel
    }

    private func showHUDPanel(near regionScreenRect: CGRect, on screen: NSScreen, audioEnabled: Bool) {
        let hudState = RecordingHUDState()
        hudState.audioEnabled = audioEnabled
        self.hudState = hudState

        let view = RecordingHUDView(
            state: hudState,
            stopShortcut: preferences.shortcuts[.record]?.label,
            onTogglePause: { [weak self] in self?.togglePause() },
            onDiscard: { [weak self] in self?.discardRecording() },
            onStop: { [weak self] in self?.stopRecording() }
        )
        let host = DraggableHUDHostingView(rootView: view)
        host.sizingOptions = .intrinsicContentSize
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let gap: CGFloat = 14
        let belowY = regionScreenRect.minY - gap - size.height
        let aboveY = regionScreenRect.maxY + gap
        let y: CGFloat
        if belowY >= safe.minY {
            y = belowY
        } else if aboveY + size.height <= safe.maxY {
            y = aboveY
        } else {
            y = safe.minY + 12
        }
        let x = min(max(regionScreenRect.midX - size.width / 2, safe.minX), safe.maxX - size.width)
        let frame = CGRect(x: x, y: y, width: size.width, height: size.height)

        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.sharingType = .none
        panel.contentView = host
        panel.orderFrontRegardless()
        hudPanel = panel
    }

    private func startElapsedTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                if self.state == .recording {
                    let current = self.elapsedBeforePause + max(0, ProcessInfo.processInfo.systemUptime - self.segmentStartUptime)
                    self.hudState?.elapsed = current
                }
            }
        }
    }

    private func tearDownRecordingChrome() {
        timerTask?.cancel()
        timerTask = nil
        countdownPanel?.close()
        countdownPanel = nil
        borderPanel?.close()
        borderPanel = nil
        frameView = nil
        hudPanel?.close()
        hudPanel = nil
        hudState = nil
        activeScreen = nil
    }

    // MARK: - Post-Recording Output & Preview Card

    private func handleCompletedOutput(_ output: RecordingOutput, finishAction: RecordFinishAction, screen: NSScreen?) {
        switch finishAction {
        case .preview:
            showPreviewCard(for: output, on: screen ?? NSScreen.underCursor)
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([output.url])
            onNotify?(L10n.Record.savedVideo)
        case .ask:
            promptSaveVideo(output, removeSourceAfterSave: true)
        }
    }

    func showPreviewCard(for output: RecordingOutput, on screen: NSScreen?) {
        closePreview()
        let model = PreviewPlayerModel(output: output)
        previewModel = model

        let card = RecordingPreviewCard(
            model: model,
            onReveal: { [weak self] in self?.revealOutput(output) },
            onCopy: { [weak self] in self?.copyOutput(output) },
            onSaveAs: { [weak self] in self?.promptSaveVideo(output, removeSourceAfterSave: false) },
            onTrash: { [weak self] in self?.trashOutput(output) },
            onClose: { [weak self] in self?.closePreview() }
        )
        let host = FirstMouseHostingView(rootView: card)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let targetScreen = screen ?? NSScreen.main
        let safe = (targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)).insetBy(dx: 20, dy: 20)
        let frame = CGRect(x: safe.maxX - size.width, y: safe.minY, width: size.width, height: size.height)

        let panel = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.contentView = host
        previewPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func closePreview() {
        previewModel?.dispose()
        previewModel = nil
        previewPanel?.close()
        previewPanel = nil
    }

    func handlePreviewKey(_ event: NSEvent) -> Bool {
        guard let previewPanel, previewPanel.isKeyWindow, let model = previewModel else { return false }
        let shortcut = Shortcut(event)
        if event.keyCode == kVK_Escape {
            closePreview()
            return true
        }
        if event.keyCode == kVK_Space {
            model.togglePlay()
            return true
        }
        if shortcut.modifiers == .command && event.keyCode == kVK_ANSI_C {
            copyOutput(model.output)
            return true
        }
        if shortcut.modifiers == .command && event.keyCode == kVK_ANSI_S {
            promptSaveVideo(model.output, removeSourceAfterSave: false)
            return true
        }
        return false
    }

    private func revealOutput(_ output: RecordingOutput) {
        NSWorkspace.shared.activateFileViewerSelecting([output.url])
    }

    private func copyOutput(_ output: RecordingOutput) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.writeObjects([output.url as NSURL]) {
            onNotify?(L10n.Record.copiedVideo)
        } else {
            onNotify?(L10n.Status.clipboardCopyFailed)
        }
    }

    private func trashOutput(_ output: RecordingOutput) {
        closePreview()
        do {
            try FileManager.default.trashItem(at: output.url, resultingItemURL: nil)
            onNotify?(L10n.Record.trashedVideo)
        } catch {
            try? FileManager.default.removeItem(at: output.url)
            onNotify?(L10n.Record.trashedVideo)
        }
    }

    private func promptSaveVideo(_ output: RecordingOutput, removeSourceAfterSave: Bool) {
        onActivateApp?()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = output.isTemporary
            ? RecordingGeometry.defaultFilename()
            : output.url.lastPathComponent
        panel.directoryURL = preferences.options.record.resolvedDirectoryURL
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else {
                if removeSourceAfterSave && output.isTemporary {
                    try? FileManager.default.removeItem(at: output.url)
                }
                return
            }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        if destination.standardizedFileURL == output.url.standardizedFileURL { return }
                        if FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.removeItem(at: destination)
                        }
                        if removeSourceAfterSave {
                            do {
                                try FileManager.default.moveItem(at: output.url, to: destination)
                            } catch {
                                try FileManager.default.copyItem(at: output.url, to: destination)
                                try? FileManager.default.removeItem(at: output.url)
                            }
                        } else {
                            try FileManager.default.copyItem(at: output.url, to: destination)
                        }
                    }.value
                    self.onNotify?(L10n.Record.savedVideo)
                } catch {
                    self.onNotify?(L10n.Status.saveFailed)
                }
            }
        }
    }
}
