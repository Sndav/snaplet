import AppKit
import SwiftUI

/// Runs one long screenshot: the user scrolls the region by hand while frames are stitched.
@MainActor
final class ScrollCaptureController {
    /// Smaller regions hold too little content to follow.
    static let minimumSide: CGFloat = 80
    nonisolated static let symbol = "arrow.up.and.down.text.horizontal"

    private let preferences: Preferences
    private(set) var isBusy = false

    var onComplete: ((CGImage) -> Void)?
    var onNotify: ((String) -> Void)?
    var onPermissionDenied: (() -> Void)?

    private var source: ScrollFrameSource?
    private var starting: Task<Void, Never>?
    private var state = ScrollHUDState()
    private var panels: [NSPanel] = []

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// `localRect` is in points from the top left of the screen.
    func start(on screen: NSScreen, localRect: CGRect) {
        guard !isBusy else { return }
        guard let displayID = screen.displayID else {
            onNotify?(L10n.Errors.missingDisplay)
            return
        }
        isBusy = true
        let state = ScrollHUDState()
        self.state = state
        let region = RecordingGeometry.appKitScreenRect(localRect: localRect, screenFrame: screen.frame)
        let previewHeight = showPanels(around: region, on: screen)
        preferences.setEscapeHotKey(enabled: true)

        let source = ScrollFrameSource(
            displayID: displayID, sourceRect: localRect, scale: screen.backingScaleFactor,
            previewSize: (Int(ScrollPreviewView.imageWidth * 2), Int(previewHeight * 2)),
            onProgress: { [weak self] progress in
                Task { @MainActor in self?.update(progress, from: state) }
            },
            onStop: { [weak self] error in
                Task { @MainActor in self?.stopped(error, from: state) }
            }
        )
        self.source = source
        starting = Task { [weak self] in
            do {
                try await source.start()
            } catch {
                guard let self, self.source === source else { return }
                self.close()
                if case CaptureError.denied = error {
                    self.onPermissionDenied?()
                } else {
                    self.onNotify?(L10n.App.captureFailed(error.localizedDescription))
                }
            }
        }
    }

    private func update(_ progress: ScrollProgress, from origin: ScrollHUDState) {
        guard origin === state, isBusy, !state.isFinishing else { return }
        let size = CGSize(width: progress.width, height: progress.height)
        if let previous = state.size, previous != size { state.hasScrolled = true }
        state.size = size
        state.preview = progress.preview
        state.isLost = progress.isLost
        if progress.isFull {
            onNotify?(L10n.Scroll.full(progress.height))
            finish()
        }
    }

    private func stopped(_ error: Error, from origin: ScrollHUDState) {
        guard origin === state, isBusy, !state.isFinishing else { return }
        // Stopped from the system's screen sharing menu, for example. Keep what is there.
        if state.size == nil {
            close()
            onNotify?(L10n.App.captureFailed(error.localizedDescription))
        } else {
            finish()
        }
    }

    func finish() {
        guard isBusy, !state.isFinishing, let source else { return }
        state.isFinishing = true
        Task { [weak self, starting] in
            await starting?.value
            let result: Result<CGImage?, Error>
            do {
                result = .success(try await source.finish())
            } catch {
                result = .failure(error)
            }
            guard let self, self.source === source else { return }
            self.close()
            switch result {
            case .success(let image?): self.onComplete?(image)
            case .success(nil): break
            case .failure(let error): self.onNotify?(L10n.App.captureFailed(error.localizedDescription))
            }
        }
    }

    func cancel() {
        guard isBusy else { return }
        let source = source
        let starting = starting
        close()
        Task {
            await starting?.value
            await source?.cancel()
        }
    }

    private func close() {
        preferences.setEscapeHotKey(enabled: false)
        for panel in panels { panel.close() }
        panels.removeAll()
        source = nil
        starting = nil
        isBusy = false
    }

    // MARK: - Panels

    /// Returns the height available for the live preview.
    private func showPanels(around region: CGRect, on screen: NSScreen) -> CGFloat {
        let padding: CGFloat = 5
        let border = RecordingFrameView(frame: CGRect(origin: .zero, size: region.expanded(padding).size),
                                        padding: padding, color: .brand)
        addPanel(border, frame: region.expanded(padding), interactive: false)

        let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let previewFrame = Self.previewFrame(beside: region, in: safe)
        addPanel(NSHostingView(rootView: ScrollPreviewView(state: state)), frame: previewFrame, interactive: false)

        let controls = DraggableHUDHostingView(rootView: ScrollHUDView(
            state: state,
            onCancel: { [weak self] in self?.cancel() },
            onFinish: { [weak self] in self?.finish() }
        ))
        addPanel(controls, frame: Self.controlsFrame(size: controls.fittingSize, near: region, in: safe),
                 interactive: true)
        return previewFrame.height - 2 * ScrollPreviewView.inset
    }

    private func addPanel(_ view: NSView, frame: CGRect, interactive: Bool) {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = interactive
        panel.ignoresMouseEvents = !interactive
        panel.isMovableByWindowBackground = interactive
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + (interactive ? 1 : 0))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        panels.append(panel)
    }

    /// Beside the region where there is room, otherwise on top of its right edge.
    static func previewFrame(beside region: CGRect, in safe: CGRect) -> CGRect {
        let gap: CGFloat = 14
        let width = ScrollPreviewView.imageWidth + 2 * ScrollPreviewView.inset
        let height = min(safe.height, max(260, min(region.height, 560)))
        let x: CGFloat
        if region.maxX + gap + width <= safe.maxX {
            x = region.maxX + gap
        } else if region.minX - gap - width >= safe.minX {
            x = region.minX - gap - width
        } else {
            x = region.maxX - gap - width
        }
        // A card taller than the region grows upwards and leaves the controls below visible.
        return CGRect(x: x, y: max(region.minY, region.maxY - height), width: width, height: height)
            .clampedOrigin(in: safe)
    }

    static func controlsFrame(size: CGSize, near region: CGRect, in safe: CGRect) -> CGRect {
        let gap: CGFloat = 14
        let y: CGFloat
        if region.minY - gap - size.height >= safe.minY {
            y = region.minY - gap - size.height
        } else if region.maxY + gap + size.height <= safe.maxY {
            y = region.maxY + gap
        } else {
            y = safe.minY + gap
        }
        return CGRect(origin: CGPoint(x: region.midX - size.width / 2, y: y), size: size).clampedOrigin(in: safe)
    }
}
