import SwiftUI

enum SettingsPage: CaseIterable {
    case general, capture, toolbar, record, pin, ocr, measure, keys, privacy, about

    var title: String {
        switch self {
        case .general: return L10n.Settings.pageGeneral
        case .capture: return L10n.Settings.pageCapture
        case .toolbar: return L10n.Settings.pageToolbar
        case .record: return L10n.Settings.pageRecord
        case .pin: return L10n.Settings.pagePin
        case .ocr: return L10n.Settings.pageOCR
        case .measure: return L10n.Settings.pageMeasure
        case .keys: return L10n.Settings.pageKeys
        case .privacy: return L10n.Settings.pagePrivacy
        case .about: return L10n.Settings.pageAbout
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .capture: return "viewfinder"
        case .toolbar: return "slider.horizontal.3"
        case .record: return "record.circle.fill"
        case .pin: return "pin.fill"
        case .ocr: return "text.viewfinder"
        case .measure: return "ruler.fill"
        case .keys: return "command"
        case .privacy: return "shield.lefthalf.filled"
        case .about: return "info"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Color(nsColor: NSColor(rgb: 0x6E7781))
        case .capture: return Color.snapBlue
        case .toolbar: return Color(nsColor: NSColor(rgb: 0x14B8A6))
        case .record: return Color(nsColor: NSColor(rgb: 0xFF3B30))
        case .pin: return Color(nsColor: NSColor(rgb: 0xF59E0B))
        case .ocr: return Color(nsColor: NSColor(rgb: 0x5856D6))
        case .measure: return Color(nsColor: NSColor(rgb: 0x0EA5E9))
        case .keys: return Color(nsColor: NSColor(rgb: 0xAF52DE))
        case .privacy: return Color(nsColor: NSColor(rgb: 0x22C55E))
        case .about: return Color(nsColor: NSColor(rgb: 0x3B82F6))
        }
    }
}

struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    @State var page: SettingsPage
    let sample: () -> Void
    static let size = CGSize(width: 680, height: 496)

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredTab: SettingsPage?

    var body: some View {
        let dark = colorScheme == .dark
        HStack(spacing: 0) {
            sidebar(dark: dark)
            Rectangle()
                .fill(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
                .frame(width: 0.5)
            detailPane(dark: dark)
        }
        .id(preferences.options.language)
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .onChange(of: page) { preferences.recording = nil }
        .onExitCommand {
            if preferences.recording != nil {
                preferences.recording = nil
            } else {
                NSApp.keyWindow?.close()
            }
        }
        .alert(L10n.Settings.settingsTitleAlert, isPresented: Binding(
            get: { preferences.settingsError != nil },
            set: { if !$0 { preferences.settingsError = nil } }
        )) {
            Button(L10n.App.ok) { preferences.settingsError = nil }
        } message: {
            Text(preferences.settingsError ?? "")
        }
    }

    private func sidebar(dark: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow, state: .active)
            VStack(alignment: .leading, spacing: 2) {
                Spacer().frame(height: 38)
                ForEach(SettingsPage.allCases, id: \.self) { tab in
                    sidebarItem(tab, dark: dark)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .frame(width: 176)
    }

    private func sidebarItem(_ tab: SettingsPage, dark: Bool) -> some View {
        let selected = page == tab
        let hovered = hoveredTab == tab
        return Button {
            page = tab
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(tab.badgeColor.gradient)
                        .frame(width: 22, height: 22)
                    Image(systemName: tab.symbol)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Text(tab.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.primary.opacity(selected ? 1.0 : 0.85))
                Spacer()
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected
                          ? (dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                          : (hovered ? (dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04)) : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            hoveredTab = isHovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
        }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func detailPane(dark: Bool) -> some View {
        ZStack {
            VisualEffectSurface(material: .underWindowBackground, blendingMode: .behindWindow, state: .active)
            Color(nsColor: .windowBackgroundColor).opacity(dark ? 0.55 : 0.65)
            VStack(alignment: .leading, spacing: 0) {
                if page != .about {
                    HStack {
                        Text(page.title)
                            .font(.system(size: 18, weight: .bold))
                        Spacer()
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, 26)
                    .padding(.bottom, 14)
                }

                let content = SettingsPages(preferences: preferences, page: page, sample: sample)
                    .padding(.horizontal, 26)
                    .padding(.top, page == .about ? 46 : 4)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if page == .toolbar {
                    // Fits without scrolling, which would compete with dragging the buttons.
                    content
                    Spacer(minLength: 0)
                } else {
                    ScrollView(.vertical, showsIndicators: false) { content }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
