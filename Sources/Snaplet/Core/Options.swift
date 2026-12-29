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

enum RecordCodec: String, Codable, CaseIterable {
    case h264, hevc
}

enum RecordFinishAction: String, Codable, CaseIterable {
    case preview, reveal, ask
}

struct RecordOptions: Codable, Equatable {
    var fps = 30
    var codec = RecordCodec.h264
    var includeCursor = true
    var showClicks = false
    var captureAudio = false
    var countdown = 0
    var finishAction = RecordFinishAction.preview
    var saveDirectoryPath = ""

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        codec = try container.decodeIfPresent(RecordCodec.self, forKey: .codec) ?? .h264
        includeCursor = try container.decodeIfPresent(Bool.self, forKey: .includeCursor) ?? true
        showClicks = try container.decodeIfPresent(Bool.self, forKey: .showClicks) ?? false
        captureAudio = try container.decodeIfPresent(Bool.self, forKey: .captureAudio) ?? false
        countdown = try container.decodeIfPresent(Int.self, forKey: .countdown) ?? 0
        finishAction = try container.decodeIfPresent(RecordFinishAction.self, forKey: .finishAction) ?? .preview
        saveDirectoryPath = try container.decodeIfPresent(String.self, forKey: .saveDirectoryPath) ?? ""
    }

    mutating func validate() {
        if ![30, 60].contains(fps) { fps = 30 }
        if ![0, 3].contains(countdown) { countdown = 0 }
    }

    static var defaultDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("Snaplet", isDirectory: true)
    }

    var resolvedDirectoryURL: URL {
        let trimmed = saveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.defaultDirectoryURL }
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
    }

    var displayDirectoryPath: String {
        let path = resolvedDirectoryURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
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
    var record = RecordOptions()
    var showSize = true
    var usePoints = false
    var showPosition = false
    var redactStyle = RedactStyle.mosaic
    var toolbar = ToolbarLayout()

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hideDock = try container.decodeIfPresent(Bool.self, forKey: .hideDock) ?? true
        hideStatus = try container.decodeIfPresent(Bool.self, forKey: .hideStatus) ?? false
        showGuide = try container.decodeIfPresent(Bool.self, forKey: .showGuide) ?? true
        language = try container.decodeIfPresent(DisplayLanguage.self, forKey: .language) ?? .chinese
        theme = try container.decodeIfPresent(Theme.self, forKey: .theme) ?? .automatic
        allowExternalCapture = try container.decodeIfPresent(Bool.self, forKey: .allowExternalCapture) ?? false
        windowSelection = try container.decodeIfPresent(Bool.self, forKey: .windowSelection) ?? true
        includeCursor = try container.decodeIfPresent(Bool.self, forKey: .includeCursor) ?? false
        dimming = try container.decodeIfPresent(Int.self, forKey: .dimming) ?? 48
        pinOpacity = try container.decodeIfPresent(Int.self, forKey: .pinOpacity) ?? 100
        pinShadow = try container.decodeIfPresent(Bool.self, forKey: .pinShadow) ?? true
        scrollZoom = try container.decodeIfPresent(Bool.self, forKey: .scrollZoom) ?? true
        pinHeader = try container.decodeIfPresent(Bool.self, forKey: .pinHeader) ?? true
        text = try container.decodeIfPresent(TextOptions.self, forKey: .text) ?? TextOptions()
        record = try container.decodeIfPresent(RecordOptions.self, forKey: .record) ?? RecordOptions()
        showSize = try container.decodeIfPresent(Bool.self, forKey: .showSize) ?? true
        usePoints = try container.decodeIfPresent(Bool.self, forKey: .usePoints) ?? false
        showPosition = try container.decodeIfPresent(Bool.self, forKey: .showPosition) ?? false
        redactStyle = try container.decodeIfPresent(RedactStyle.self, forKey: .redactStyle) ?? .mosaic
        toolbar = try container.decodeIfPresent(ToolbarLayout.self, forKey: .toolbar) ?? ToolbarLayout()
    }

    mutating func validate() {
        if hideDock { hideStatus = false }
        if !(10...85).contains(dimming) { dimming = 48 }
        if ![30, 50, 70, 85, 100].contains(pinOpacity) { pinOpacity = 100 }
        record.validate()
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
