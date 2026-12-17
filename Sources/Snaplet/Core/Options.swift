import AppKit
import ServiceManagement
import os

enum DisplayLanguage: String, Codable, CaseIterable {
    case chinese, english, system

    var usesEnglish: Bool {
        switch self {
        case .english: return true
        case .chinese: return false
        case .system: return !(Locale.preferredLanguages.first?.hasPrefix("zh") ?? true)
        }
    }

    func activate() {
        let value = usesEnglish
        Self.englishUI.withLock { $0 = value }
    }

    // Error descriptions may be requested by an image worker off the main thread.
    static let englishUI = OSAllocatedUnfairLock(initialState: false)
}

func localized(_ chinese: String, _ english: String) -> String {
    DisplayLanguage.englishUI.withLock { $0 } ? english : chinese
}

enum Theme: String, Codable, CaseIterable {
    case automatic, light, dark

    var appearance: NSAppearance? {
        switch self {
        case .automatic: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum TextLanguage: String, Codable {
    case simplified, traditional, english

    var identifiers: [String] {
        switch self {
        case .simplified: return ["zh-Hans", "en-US"]
        case .traditional: return ["zh-Hant", "en-US"]
        case .english: return ["en-US"]
        }
    }
}

struct TextOptions: Codable, Equatable {
    var language = TextLanguage.simplified
    var correctWords = false
    var keepLines = true
}

struct Options: Codable, Equatable {
    static let storageKey = "options.v1"
    var hideDock = true
    var hideStatus = false
    var showGuide = true
    var language = DisplayLanguage.chinese
    var theme = Theme.automatic
    var allowExternalCapture = false
    var windowSelection = true
    var includeCursor = false
    var dimming = 48
    var pinOpacity = 100
    var pinShadow = true
    var scrollZoom = true
    var pinHeader = true
    var text = TextOptions()
    var showSize = true
    var usePoints = false
    var showPosition = false

    mutating func validate() {
        if hideDock { hideStatus = false }
        if !(10...85).contains(dimming) { dimming = 48 }
        if ![30, 50, 70, 85, 100].contains(pinOpacity) { pinOpacity = 100 }
    }

    func measurement(_ rect: CGRect, scale: CGFloat) -> String? {
        guard showSize || showPosition else { return nil }
        let multiplier = usePoints ? scale : 1
        func value(_ pixels: CGFloat) -> Int { Int((pixels * multiplier).rounded()) }
        var parts: [String] = []
        if showSize { parts.append("\(value(rect.width)) × \(value(rect.height))") }
        if showPosition { parts.append("(\(value(rect.minX)), \(value(rect.minY)))") }
        return parts.joined(separator: "  ·  ") + (usePoints ? " pt" : " px")
    }

    func accepts(_ url: URL) -> Bool {
        // No arguments, callback, file paths, or automatic export.
        allowExternalCapture && url.absoluteString == "snaplet://capture"
    }
}

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published var error: String?

    var enabled: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func change(_ enable: Bool) {
        error = nil
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            self.error = L10n.Errors.loginItemFailed + error.localizedDescription
        }
        refresh()
    }
}
