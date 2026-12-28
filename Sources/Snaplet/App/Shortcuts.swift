import AppKit
import Carbon.HIToolbox

enum Command: Int, CaseIterable {
    case capture = 1, record = 6, pin = 2, scan = 3, redact = 4, ocr = 5

    var global: Bool { self != .redact && self != .ocr }

    var title: String {
        switch self {
        case .capture: return L10n.Command.capture
        case .record: return L10n.Command.record
        case .pin: return L10n.Command.pin
        case .scan: return L10n.Command.scanScreen
        case .redact: return L10n.Command.redact
        case .ocr: return L10n.Command.ocr
        }
    }

    var symbol: String {
        switch self {
        case .capture: return "viewfinder"
        case .record: return "record.circle"
        case .pin: return "pin"
        case .scan: return "qrcode.viewfinder"
        case .redact: return "shield.lefthalf.filled"
        case .ocr: return "text.viewfinder"
        }
    }

    var standard: Shortcut {
        switch self {
        case .capture: return Shortcut(code: kVK_ANSI_A, modifiers: .option)
        case .record: return Shortcut(code: kVK_ANSI_R, modifiers: .option)
        case .pin: return Shortcut(code: kVK_ANSI_S, modifiers: .option)
        case .scan: return Shortcut(code: kVK_ANSI_Q, modifiers: .option)
        case .ocr: return Shortcut(code: kVK_ANSI_T, modifiers: [.command, .shift])
        case .redact: return Shortcut(code: kVK_ANSI_M, modifiers: [.command, .shift])
        }
    }

    var key: String { "shortcut.\(rawValue)" }
}

struct Shortcut: Equatable {
    static let letters = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
        11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2",
        20:"3", 21:"4", 22:"6", 23:"5", 25:"9", 26:"7", 28:"8", 29:"0", 31:"O",
        32:"U", 34:"I", 35:"P", 37:"L", 38:"J", 40:"K", 45:"N", 46:"M"
    ]
    static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ]
    let code: Int
    let modifiers: NSEvent.ModifierFlags

    init(code: Int, modifiers: NSEvent.ModifierFlags) {
        self.code = code
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
    }

    init(_ event: NSEvent) {
        self.init(code: Int(event.keyCode), modifiers: event.modifierFlags)
    }

    private var functionIndex: Int? { Self.functionKeys.firstIndex(of: code) }

    /// Function keys work on their own; letters and numbers would block typing without a modifier.
    var valid: Bool {
        functionIndex != nil
            || Self.letters[code] != nil && !modifiers.intersection([.command, .control, .option]).isEmpty
    }

    /// The character AppKit expects as a menu item's key equivalent.
    var menuKey: String? {
        if let functionIndex {
            return UnicodeScalar(NSF1FunctionKey + functionIndex).map { String(Character($0)) }
        }
        return Self.letters[code]?.lowercased()
    }

    var label: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + (Self.letters[code] ?? functionIndex.map { "F\($0 + 1)" } ?? "?")
    }

    var carbonFlags: UInt32 {
        var result = 0
        if modifiers.contains(.command) { result |= cmdKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    var reserved: Bool {
        let editKeys = ["Z", "C", "V", "A", "X", "W", "Q", "S", "O"]
        if modifiers == .command, let letter = Self.letters[code] {
            return editKeys.contains(letter)
        }
        return modifiers == [.command, .shift] && code == kVK_ANSI_Z
    }
}

@MainActor
final class Preferences: ObservableObject {
    @Published var options = Options() {
        didSet {
            guard oldValue != options else { return }
            if oldValue.language != options.language {
                options.language.activate()
            }
            do {
                let data = try PropertyListEncoder().encode(options)
                defaults.set(data, forKey: Options.storageKey)
                optionsChanged?(oldValue, options)
            } catch {
                settingsError = L10n.Errors.settingsSaveFailed + error.localizedDescription
            }
        }
    }
    @Published var settingsError: String?
    var optionsChanged: ((Options, Options) -> Void)?
    @Published private(set) var shortcuts: [Command: Shortcut] = [:]
    @Published private(set) var enabled: Set<PrivacyKind> = []
    @Published var recording: Command?
    @Published var warning: String?
    var handle: ((Command) -> Void)?
    var onEscape: (() -> Void)?

    private let defaults: UserDefaults
    private var registrations: [Command: EventHotKeyRef] = [:]
    private var escapeHotKey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x534E4150 // SNAP
    private static let escapeID: UInt32 = 999

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Options.storageKey) {
            do {
                var stored = try PropertyListDecoder().decode(Options.self, from: data)
                stored.validate()
                options = stored
            } catch {
                settingsError = L10n.Errors.settingsCorrupt
            }
        }
        options.language.activate()
        for kind in PrivacyKind.allCases where !defaults.bool(forKey: "disabled.\(kind.rawValue)") {
            enabled.insert(kind)
        }
        for command in Command.allCases {
            if let values = defaults.array(forKey: command.key) as? [Int] {
                if values.isEmpty { continue }
                if values.count == 2, let raw = UInt(exactly: values[1]) {
                    let saved = Shortcut(code: values[0], modifiers: .init(rawValue: raw))
                    if saved.valid && !saved.reserved {
                        shortcuts[command] = saved
                        continue
                    }
                }
            }
            shortcuts[command] = command.standard
        }
    }

    func toggle(_ kind: PrivacyKind) {
        if enabled.contains(kind) {
            enabled.remove(kind)
        } else {
            enabled.insert(kind)
        }
        defaults.set(!enabled.contains(kind), forKey: "disabled.\(kind.rawValue)")
    }

    func install() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let signature = key.signature
            let keyID = key.id
            return MainActor.assumeIsolated {
                guard signature == Preferences.signature else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<Preferences>.fromOpaque(context).takeUnretainedValue()
                if keyID == Preferences.escapeID {
                    owner.onEscape?()
                    return noErr
                }
                guard let command = Command(rawValue: Int(keyID)) else { return OSStatus(eventNotHandledErr) }
                if let recording = owner.recording {
                    owner.assign(owner.shortcuts[command], to: recording)
                } else {
                    owner.handle?(command)
                }
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard status == noErr else {
            warning = L10n.Errors.hotKeyUnavailable
            return
        }
        var conflicts: [String] = []
        for command in Command.allCases where command.global {
            if let shortcut = shortcuts[command] {
                registrations[command] = register(shortcut, for: command)
                if registrations[command] == nil { conflicts.append(shortcut.label) }
            }
        }
        if !conflicts.isEmpty {
            warning = L10n.Errors.hotKeysInUse(conflicts)
        }
    }

    func setEscapeHotKey(enabled: Bool) {
        if enabled {
            guard escapeHotKey == nil else { return }
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: Self.signature, id: Self.escapeID)
            if RegisterEventHotKey(UInt32(kVK_Escape), 0, identifier,
                                   GetApplicationEventTarget(), 0, &reference) == noErr {
                escapeHotKey = reference
            }
        } else if let ref = escapeHotKey {
            UnregisterEventHotKey(ref)
            escapeHotKey = nil
        }
    }

    private func register(_ shortcut: Shortcut, for command: Command) -> EventHotKeyRef? {
        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.signature, id: UInt32(command.rawValue))
        let status = RegisterEventHotKey(UInt32(shortcut.code), shortcut.carbonFlags, identifier,
                                         GetApplicationEventTarget(), 0, &reference)
        return status == noErr ? reference : nil
    }

    func assign(_ shortcut: Shortcut?, to command: Command) {
        recording = nil
        warning = nil
        let previous = registrations[command]
        if shortcut == shortcuts[command], previous != nil || !command.global { return }
        var next: EventHotKeyRef?
        if let shortcut {
            guard shortcut.valid else {
                warning = L10n.Errors.invalidShortcut
                return
            }
            guard !shortcut.reserved,
                  !shortcuts.contains(where: { $0.key != command && $0.value == shortcut }) else {
                warning = L10n.Errors.conflictShortcut(shortcut.label)
                return
            }
            if command.global {
                next = register(shortcut, for: command)
                guard next != nil else {
                    warning = L10n.Errors.registerShortcutFailed(shortcut.label)
                    return
                }
            }
        }
        // Keep the current binding active until the replacement succeeds.
        if let previous, UnregisterEventHotKey(previous) != noErr {
            if let next { UnregisterEventHotKey(next) }
            warning = L10n.Errors.unregisterShortcutFailed
            return
        }
        registrations[command] = next
        shortcuts[command] = shortcut
        defaults.set(shortcut.map { [$0.code, Int($0.modifiers.rawValue)] } ?? [], forKey: command.key)
    }
}
