import AppKit
@preconcurrency import Photos
import SwiftUI

/// Turns a framed screenshot into a Live Photo: the screenshot is the still image and the
/// next three seconds of the same region are the movie.
@MainActor
final class LiveCaptureController {
    nonisolated static let symbol = "livephoto"

    private let preferences: Preferences
    private(set) var isBusy = false
    private(set) var previewPanel: KeyPanel?

    var onNotify: ((String) -> Void)?
    var onPermissionDenied: (() -> Void)?

    private var capturing: Task<Void, Never>?
    private var panels: [NSPanel] = []
    private var finished: LivePhotoFiles?

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// `localRect` is in points from the top left of the screen.
    func start(on screen: NSScreen, localRect: CGRect, shot: LiveShot) {
        guard !isBusy else { return }
        guard let displayID = screen.displayID else {
            onNotify?(L10n.Errors.missingDisplay)
            return
        }
        closePreview()
        isBusy = true
        let state = LiveHUDState()
        showPanels(around: RecordingGeometry.appKitScreenRect(localRect: localRect, screenFrame: screen.frame),
                   on: screen, state: state)
        preferences.setEscapeHotKey(enabled: true)
        let hidden = Set(panels.map(\.windowNumber).filter { $0 > 0 }.map { CGWindowID($0) })
        let scale = screen.backingScaleFactor
        let includeCursor = preferences.options.includeCursor

        capturing = Task { [weak self] in
            var files: LivePhotoFiles?
            do {
                // Let the closed editor disappear from the screen before the first frame.
                try await Task.sleep(for: .milliseconds(45))
                let output = try LivePhotoFiles()
                files = output
                let recorder = try LiveRecorder(
                    displayID: displayID, sourceRect: localRect, scale: scale, includeCursor: includeCursor,
                    shot: shot, files: output,
                    onProgress: { progress in Task { @MainActor in state.progress = progress } }
                )
                async let still: Void = Task.detached(priority: .userInitiated) { try output.write(shot.still()) }.value
                try await recorder.record(excluding: hidden)
                try await still
                let photo = await output.load()
                try Task.checkCancellation()
                guard let photo else { throw PictureError.encoding }
                self?.close()
                self?.showPreview(photo, files: output, on: screen)
            } catch {
                files?.remove()
                // cancel() has already closed the panels, and a new capture may own them by now.
                guard let self, !Task.isCancelled else { return }
                self.close()
                if case CaptureError.denied = error {
                    self.onPermissionDenied?()
                } else {
                    self.onNotify?(L10n.App.captureFailed(error.localizedDescription))
                }
            }
        }
    }

    func cancel() {
        guard isBusy else { return }
        capturing?.cancel()
        close()
    }

    private func close() {
        preferences.setEscapeHotKey(enabled: false)
        for panel in panels { panel.close() }
        panels.removeAll()
        capturing = nil
        isBusy = false
    }

    // MARK: - Panels

    private func showPanels(around region: CGRect, on screen: NSScreen, state: LiveHUDState) {
        let padding: CGFloat = 5
        let border = RecordingFrameView(frame: CGRect(origin: .zero, size: region.expanded(padding).size),
                                        padding: padding, color: NSColor(rgb: 0xFFD34D))
        addPanel(border, frame: region.expanded(padding), interactive: false)
        let controls = DraggableHUDHostingView(rootView: LiveHUDView(state: state) { [weak self] in self?.cancel() })
        let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        addPanel(controls, frame: ScrollCaptureController.controlsFrame(size: controls.fittingSize, near: region, in: safe),
                 interactive: true)
    }

    private func addPanel(_ view: NSView, frame: CGRect, interactive: Bool) {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = interactive
        panel.ignoresMouseEvents = !interactive
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + (interactive ? 1 : 0))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.contentView = view
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        panels.append(panel)
    }

    // MARK: - Preview

    private func showPreview(_ photo: PHLivePhoto, files: LivePhotoFiles, on screen: NSScreen) {
        finished = files
        let host = FirstMouseHostingView(rootView: LivePreviewCard(
            photo: photo,
            onAddToPhotos: { [weak self] in self?.addToPhotos(files) },
            onSave: { [weak self] in self?.save(files) },
            onClose: { [weak self] in self?.closePreview() }
        ))
        let size = host.fittingSize
        let safe = screen.visibleFrame.insetBy(dx: 20, dy: 20)
        let panel = KeyPanel(contentRect: CGRect(x: safe.maxX - size.width, y: safe.minY,
                                                 width: size.width, height: size.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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

    /// Like a screenshot, a Live Photo that was not saved is discarded.
    func closePreview() {
        previewPanel?.close()
        previewPanel = nil
        finished?.remove()
        finished = nil
    }

    private func addToPhotos(_ files: LivePhotoFiles) {
        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                self?.onNotify?(L10n.Live.photosDenied)
                return
            }
            do {
                try await files.addToPhotos()
                self?.complete(files, message: L10n.Live.addedToPhotos)
            } catch {
                self?.onNotify?(L10n.Live.addFailed(error.localizedDescription))
            }
        }
    }

    private func save(_ files: LivePhotoFiles) {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = L10n.Live.saveNote
        panel.prompt = L10n.Editor.save
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        panel.begin { [weak self] response in
            guard response == .OK, let directory = panel.url else { return }
            do {
                NSWorkspace.shared.activateFileViewerSelecting(try files.copy(to: directory))
                self?.complete(files, message: L10n.Status.saved)
            } catch {
                self?.onNotify?(L10n.Status.saveFailed)
            }
        }
    }

    private func complete(_ files: LivePhotoFiles, message: String) {
        // Another capture may have replaced the card while this one was being saved.
        if finished?.folder == files.folder { closePreview() }
        onNotify?(message)
    }
}
