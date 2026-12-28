import PhotosUI
import SwiftUI

@MainActor
final class LiveHUDState: ObservableObject {
    @Published var progress = 0.0
}

/// Compact pill next to the region while the moving part is captured.
struct LiveHUDView: View {
    @ObservedObject var state: LiveHUDState
    let onCancel: () -> Void

    @State private var hoverCancel = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: LiveCaptureController.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.gold)
            Text(state.progress < 1 ? L10n.Live.capturing : L10n.Live.finishing)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
            Capsule()
                .fill(.white.opacity(0.18))
                .frame(width: 96, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.gold).frame(width: 96 * min(1, max(0, state.progress)), height: 4)
                }
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(hoverCancel ? Color(nsColor: NSColor(rgb: 0xFF453A)) : .white.opacity(0.84))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(hoverCancel
                        ? Color(nsColor: NSColor(rgb: 0xFF453A)).opacity(0.22)
                        : Color.white.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoverCancel = $0 }
            .help(L10n.Editor.cancelTip)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 40)
        .background(GlassBackdrop(cornerRadius: 20, blendingMode: .behindWindow, material: .hudWindow, forcedDark: true))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .fixedSize()
    }
}

/// The system's own Live Photo player, so the preview shows exactly what Photos will show.
private struct LivePhotoPlayer: NSViewRepresentable {
    let photo: PHLivePhoto
    let plays: Int

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.livePhoto = photo
        view.contentMode = .aspectFit
        return view
    }

    func updateNSView(_ view: PHLivePhotoView, context: Context) {
        if plays > 0 { view.startPlayback(with: .full) }
    }
}

struct LivePreviewCard: View {
    let photo: PHLivePhoto
    let onAddToPhotos: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var plays = 0

    var body: some View {
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: LiveCaptureController.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(nsColor: NSColor(rgb: 0xF59E0B)))
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.Live.previewTitle).font(.system(size: 13, weight: .semibold))
                    Text(L10n.Live.previewNote)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                GlassToolbarButton(destructive: true, width: 26, height: 26, cornerRadius: 13,
                                   tooltip: L10n.Live.discardTip) {
                    onClose()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                }
            }

            LivePhotoPlayer(photo: photo, plays: plays)
                .frame(width: 304, height: 190)
                .background(dark ? Color.white.opacity(0.05) : Color.black.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { plays += 1 }

            HStack(spacing: 8) {
                Button(L10n.Live.saveFiles, action: onSave)
                    .buttonStyle(.bordered)
                Spacer()
                Button(action: onAddToPhotos) {
                    Text(L10n.Live.addToPhotos)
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
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            plays += 1
        }
    }
}
