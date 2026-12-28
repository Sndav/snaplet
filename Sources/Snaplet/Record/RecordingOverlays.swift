import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

/// Hosting view allowing drag-to-move on non-control areas of a floating borderless HUD pill.
final class DraggableHUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
}

// MARK: - Recording Region Outer Frame (Click-Through & Excluded from Video)

@MainActor
final class RecordingFrameView: NSView {
    private let haloLayer = CAShapeLayer()
    private let strokeLayer = CAShapeLayer()
    private let framePadding: CGFloat
    private let color: NSColor

    var isPaused = false {
        didSet { updateStyle() }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame: CGRect, padding: CGFloat, color: NSColor = NSColor(rgb: 0xFF3B30)) {
        self.framePadding = padding
        self.color = color
        super.init(frame: frame)
        wantsLayer = true
        let root = layer!
        root.backgroundColor = NSColor.clear.cgColor

        let rect = bounds.insetBy(dx: padding - 1.5, dy: padding - 1.5)
        let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)

        haloLayer.frame = bounds
        haloLayer.path = path
        haloLayer.fillColor = nil
        haloLayer.strokeColor = NSColor.black.withAlphaComponent(0.35).cgColor
        haloLayer.lineWidth = 4.0
        root.addSublayer(haloLayer)

        strokeLayer.frame = bounds
        strokeLayer.path = path
        strokeLayer.fillColor = nil
        strokeLayer.lineWidth = 2.0
        root.addSublayer(strokeLayer)

        updateStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func updateStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isPaused {
            strokeLayer.strokeColor = NSColor(rgb: 0xFF9F0A).cgColor
            strokeLayer.lineDashPattern = [6, 4]
        } else {
            strokeLayer.strokeColor = color.cgColor
            strokeLayer.lineDashPattern = nil
        }
        CATransaction.commit()
    }
}

// MARK: - Countdown Overlay

@MainActor
final class CountdownState: ObservableObject {
    @Published var remaining: Int = 3
}

struct CountdownBadgeView: View {
    @ObservedObject var state: CountdownState

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.clear)
                .frame(width: 96, height: 96)
                .background(GlassBackdrop(cornerRadius: 48, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
                .overlay(
                    Circle()
                        .strokeBorder(Color(nsColor: NSColor(rgb: 0xFF3B30)).opacity(0.85), lineWidth: 2.5)
                )
            Text("\(state.remaining)")
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .frame(width: 96, height: 96)
        .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
    }
}

// MARK: - Floating Recording Control HUD Pill

@MainActor
final class RecordingHUDState: ObservableObject {
    @Published var elapsed: TimeInterval = 0
    @Published var isPaused = false
    @Published var isFinishing = false
    @Published var audioEnabled = false
}

struct RecordingHUDView: View {
    @ObservedObject var state: RecordingHUDState
    let stopShortcut: String?
    let onTogglePause: () -> Void
    let onDiscard: () -> Void
    let onStop: () -> Void

    @State private var pulse = false
    @State private var hoverStop = false
    @State private var hoverPause = false
    @State private var hoverDiscard = false

    var body: some View {
        HStack(spacing: 8) {
            // Live indicator dot + monospaced timer
            HStack(spacing: 7) {
                Circle()
                    .fill(state.isPaused ? Color(nsColor: NSColor(rgb: 0xFF9F0A)) : Color(nsColor: NSColor(rgb: 0xFF3B30)))
                    .frame(width: 9, height: 9)
                    .opacity(state.isPaused ? 1.0 : (pulse ? 0.35 : 1.0))
                    .animation(
                        state.isPaused
                            ? .default
                            : .easeInOut(duration: 0.75).repeatForever(autoreverses: true),
                        value: pulse
                    )

                Text(RecordingGeometry.formatDuration(state.elapsed))
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, alignment: .leading)

                if state.isPaused {
                    Text(L10n.Record.pausedBadge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: NSColor(rgb: 0xFF9F0A)))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: NSColor(rgb: 0xFF9F0A)).opacity(0.18), in: Capsule())
                } else if state.audioEnabled {
                    Image(systemName: "waveform")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
            }
            .padding(.leading, 4)

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 16)

            // Pause / Resume
            Button(action: onTogglePause) {
                Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.94))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(hoverPause ? Color.white.opacity(0.18) : Color.white.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(state.isFinishing)
            .onHover { hoverPause = $0 }
            .help(state.isPaused ? L10n.Record.resume : L10n.Record.pause)

            // Discard
            Button(action: onDiscard) {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hoverDiscard ? Color(nsColor: NSColor(rgb: 0xFF453A)) : .white.opacity(0.84))
                    .frame(width: 28, height: 28)
                    .background(
                        Circle().fill(
                            hoverDiscard
                                ? Color(nsColor: NSColor(rgb: 0xFF453A)).opacity(0.22)
                                : Color.white.opacity(0.06)
                        )
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(state.isFinishing)
            .onHover { hoverDiscard = $0 }
            .help(L10n.Record.discardTip)

            // Stop & Save
            Button(action: onStop) {
                HStack(spacing: 5) {
                    if state.isFinishing {
                        ProgressView()
                            .controlSize(.mini)
                            .colorScheme(.dark)
                    } else {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(.white)
                            .frame(width: 9, height: 9)
                    }
                    Text(L10n.Record.stop)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(hoverStop ? Color(nsColor: NSColor(rgb: 0xFF4F45)) : Color(nsColor: NSColor(rgb: 0xFF3B30)))
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(state.isFinishing)
            .onHover { hoverStop = $0 }
            .help(L10n.Record.stopTip(stopShortcut))
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(GlassBackdrop(cornerRadius: 20, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .fixedSize()
        .onAppear {
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                pulse = true
            }
        }
    }
}

// MARK: - Post-Recording Floating Preview Card

@MainActor
final class PreviewPlayerModel: ObservableObject {
    let output: RecordingOutput
    let player: AVPlayer
    @Published var isPlaying = false
    @Published var isMuted = true
    private var endObserver: Any?

    init(output: RecordingOutput) {
        self.output = output
        let item = AVPlayerItem(url: output.url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.isMuted = true
        self.player = avPlayer

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.player.seek(to: .zero)
                self.player.play()
            }
        }
    }

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    func dispose() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}

private struct VideoPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> VideoPlayerHostView {
        let view = VideoPlayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: VideoPlayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

private final class VideoPlayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct RecordingPreviewCard: View {
    @ObservedObject var model: PreviewPlayerModel
    let onReveal: () -> Void
    let onCopy: () -> Void
    let onSaveAs: () -> Void
    let onTrash: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let output = model.output
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "video.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color(nsColor: NSColor(rgb: 0xFF3B30)).gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.Record.previewTitle)
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(RecordingGeometry.formatDuration(output.duration))  ·  \(output.pixelWidth)×\(output.pixelHeight)  ·  \(RecordingGeometry.formatFileSize(output.fileSize))")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                GlassToolbarButton(
                    destructive: true,
                    width: 26,
                    height: 26,
                    cornerRadius: 13,
                    tooltip: L10n.Record.closePreview
                ) {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
            }

            // Inline video preview
            ZStack {
                VideoPlayerSurface(player: model.player)
                    .frame(width: 304, height: 176)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10), lineWidth: 0.75)
                    )
                    .onTapGesture { model.togglePlay() }

                if !model.isPlaying {
                    Button(action: { model.togglePlay() }) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: 1.5)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.55), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.Record.playPause)
                }

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button(action: { model.toggleMute() }) {
                            Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .frame(width: 26, height: 26)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.Record.muteToggle)
                    }
                    .padding(8)
                }
            }
            .frame(width: 304, height: 176)

            // Action row
            HStack(spacing: 6) {
                if !output.isTemporary {
                    GlassToolbarButton(
                        accentHover: true,
                        width: 32,
                        height: 30,
                        cornerRadius: 8,
                        tooltip: L10n.Record.revealInFinder
                    ) {
                        onReveal()
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                }

                GlassToolbarButton(
                    accentHover: true,
                    width: 32,
                    height: 30,
                    cornerRadius: 8,
                    tooltip: L10n.Record.copyFileTip
                ) {
                    onCopy()
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                }

                GlassToolbarButton(
                    accentHover: true,
                    width: 32,
                    height: 30,
                    cornerRadius: 8,
                    tooltip: L10n.Record.saveAsTip
                ) {
                    onSaveAs()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13.5, weight: .medium))
                }

                Spacer()

                GlassToolbarButton(
                    destructive: true,
                    width: 32,
                    height: 30,
                    cornerRadius: 8,
                    tooltip: L10n.Record.moveToTrash
                ) {
                    onTrash()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .medium))
                }

                Button(action: onClose) {
                    Text(L10n.Editor.done)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(Color.snapBlue, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(dark ? Color.white.opacity(0.94) : Color(nsColor: NSColor(rgb: 0x15213B)))
        .padding(12)
        .frame(width: 328)
        .background(GlassBackdrop(cornerRadius: 16, blendingMode: .behindWindow, material: .popover))
    }
}
