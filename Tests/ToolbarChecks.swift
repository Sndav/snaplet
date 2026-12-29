import SwiftUI

/// The user chooses the buttons of the editor toolbar and their order.
func checkToolbarLayout() throws {
    let standard = ToolbarLayout()
    let buttons = { (rows: [[BarItem]]) in rows.flatMap { $0 }.filter { !$0.isLine } }
    try expect(standard.rows(canRecord: true, width: 750) == [BarItem.allCases], "Standard toolbar in one row")
    for width in [40, 200, 420, 600, 741] as [CGFloat] {
        for canRecord in [false, true] {
            let rows = standard.rows(canRecord: canRecord, width: width)
            try expect(buttons(rows) == BarItem.allCases.filter { !$0.isLine && (canRecord || !$0.needsScreen) }, "Buttons at \(width): \(rows)")
            try expect(rows.allSatisfy { ToolbarLayout.width(of: $0) <= max(width, 52) }, "Rows wider than \(width): \(rows)")
            try expect(rows.allSatisfy { !$0.first!.isLine && !$0.last!.isLine }, "Dividers at the end of a row: \(rows)")
        }
    }

    var layout = standard
    layout.show(.done, at: 0)
    layout.show(.copy, at: 1)
    layout.hide(.pen)
    layout.hide(.line1)
    try expect(Array(layout.shown.prefix(3)) == [.done, .copy, .rectangle] && layout.hidden == [.pen, .line1], "Moved and hidden: \(layout)")
    layout.show(.pen)
    try expect(layout.shown.firstIndex(of: .pen) == layout.shown.firstIndex(of: .arrow)! + 1, "Restored next to its neighbor: \(layout.shown)")
    for item in [.scroll, .live, .record] as [BarItem] { layout.hide(item) }
    // Without the three buttons in between, their dividers do not pile up.
    var bare = standard
    for item in [.undo, .redo] as [BarItem] { bare.hide(item) }
    let row = bare.rows(canRecord: true, width: 900)[0]
    try expect(!zip(row, row.dropFirst()).contains { $0.isLine && $1.isLine }, "Neighboring dividers: \(row)")

    // One button that also works for opened images always remains.
    var last = standard
    for item in BarItem.allCases where item != .copy { last.hide(item) }
    try expect(!last.hide(.copy) && last.shown == [.copy], "Last button: \(last.shown)")
    last.show(.live)
    try expect(!last.hide(.copy) && last.rows(canRecord: false, width: 500) == [[.copy]], "Live Photo alone is not enough")

    // Settings survive a restart and items of other versions.
    var options = Options()
    options.toolbar = layout
    options.redactStyle = .solid
    let stored = try PropertyListEncoder().encode(options)
    try expect(try PropertyListDecoder().decode(Options.self, from: stored) == options, "Toolbar settings round-trip")
    let decode = { (text: String) in try JSONDecoder().decode(ToolbarLayout.self, from: Data(text.utf8)) }
    let old = try decode(#"{"shown":["save","unknown","save","text"],"hidden":["pen","save","unknown"]}"#)
    try expect(old.hidden == [.pen] && Set(old.shown).count == BarItem.allCases.count - 1 && old.shown.count == BarItem.allCases.count - 1,
               "Incomplete settings: \(old)")
    try expect(old.shown.firstIndex(of: .save)! < old.shown.firstIndex(of: .text)!, "Stored order: \(old.shown)")
    let names = BarItem.allCases.filter { $0 != .live }.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    try expect(try decode("{\"shown\":[],\"hidden\":[\(names)]}") == ToolbarLayout(), "An unusable toolbar is reset")

    // Dropping a tile on the center of another one takes its place, below the panel it is hidden.
    let width: CGFloat = 451
    let board = ToolbarBoard(standard, width: width)
    try expect(board.frames.values.allSatisfy { board.shown.contains($0) } && board.frames.count == BarItem.allCases.count, "Tiles inside the panel")
    for item in [.rectangle, .redact, .line2, .done] as [BarItem] {
        for target in BarItem.allCases where target != item {
            var others = standard
            others.hide(item)
            let place = ToolbarBoard(others, width: width).frames[target]!
            let dropped = ToolbarBoard.dropping(item, at: CGPoint(x: place.minX + 1, y: place.midY), in: standard, width: width).shown
            try expect(dropped.firstIndex(of: item)! + 1 == dropped.firstIndex(of: target)!, "\(item) before \(target): \(dropped)")
        }
    }
    let end = ToolbarBoard.dropping(.rectangle, at: CGPoint(x: 440, y: board.shown.maxY - 10), in: standard, width: width)
    try expect(end.shown.last == .rectangle, "Dropped behind the last tile: \(end.shown)")
    let away = ToolbarBoard.dropping(.pen, at: CGPoint(x: 200, y: board.tray.midY), in: standard, width: width)
    try expect(away.hidden == [.pen] && !away.shown.contains(.pen), "Dropped into the tray: \(away)")
    try expect(ToolbarBoard.dropping(.pen, at: ToolbarBoard(away, width: width).frames[.arrow]!.origin, in: away, width: width).shown.contains(.pen),
               "Dragged back from the tray")
}

/// Real mouse events on the settings view, and the toolbar that follows from them.
@MainActor
func checkToolbarCustomizer() async throws {
    let name = "SnapletTests-toolbar-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: name) else { throw Failure("Test defaults") }
    defer { defaults.removePersistentDomain(forName: name) }
    let preferences = Preferences(defaults: defaults)
    let width: CGFloat = 451
    // The same kind of window as in the app, which moves when its background is dragged.
    let size = SettingsView.size
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.titled, .closable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isMovableByWindowBackground = true
    defer { window.close() }
    let host = FirstMouseHostingView(rootView: SettingsView(preferences: preferences, page: .toolbar, sample: {}))
    host.sizingOptions = []
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.orderFrontRegardless()
    try await Task.sleep(for: .milliseconds(100))
    try expect(!window.isMovableByWindowBackground, "Dragging a button must not move the window")
    // Where the page places the panel of shown buttons.
    let origin = CGPoint(x: 202.5, y: 85)
    func send(_ type: NSEvent.EventType, _ point: CGPoint) async throws {
        let location = CGPoint(x: origin.x + point.x, y: size.height - origin.y - point.y)
        try expect(type != .leftMouseDown || host.hitTest(location) === host, "Tiles receive the mouse at \(point)")
        guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { throw Failure("Synthetic event") }
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(20))
    }
    func drag(_ item: BarItem, to end: CGPoint) async throws {
        guard let frame = ToolbarBoard(preferences.options.toolbar, width: width).frames[item] else { throw Failure("No tile") }
        let start = CGPoint(x: frame.midX, y: frame.midY)
        try await send(.leftMouseDown, start)
        for step in 1...6 {
            let part = CGFloat(step) / 6
            try await send(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            if step == 5, item == .redact {
                try await Task.sleep(for: .milliseconds(200))
                try snapshot(host, name: "Toolbar-Drag")
            }
        }
        try await send(.leftMouseUp, end)
    }
    try await drag(.redact, to: CGPoint(x: 8, y: 20))
    try expect(preferences.options.toolbar.shown.first == .redact, "Dragged to the front: \(preferences.options.toolbar.shown)")
    try await drag(.pen, to: CGPoint(x: 200, y: ToolbarBoard(preferences.options.toolbar, width: width).tray.midY))
    try expect(preferences.options.toolbar.hidden == [.pen], "Dragged out: \(preferences.options.toolbar)")
    guard let tile = ToolbarBoard(preferences.options.toolbar, width: width).frames[.ellipse] else { throw Failure("No tile") }
    try await send(.leftMouseDown, CGPoint(x: tile.midX, y: tile.midY))
    try await send(.leftMouseUp, CGPoint(x: tile.midX, y: tile.midY))
    try expect(preferences.options.toolbar.hidden == [.ellipse, .pen], "Clicked away: \(preferences.options.toolbar)")

    let other = FirstMouseHostingView(rootView: SettingsView(preferences: preferences, page: .capture, sample: {}))
    other.sizingOptions = []
    window.contentView = other
    other.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    try expect(window.isMovableByWindowBackground, "Other pages move the window again")

    let reloaded = Preferences(defaults: defaults)
    try expect(reloaded.options.toolbar == preferences.options.toolbar, "Toolbar settings saved")
    let editor = EditorView(frame: CGRect(x: 0, y: 0, width: 980, height: 650), image: try Sample.receipt(), mode: .image, preferences: reloaded, backing: 2)
    editor.begin()
    let row = reloaded.options.toolbar.rows(canRecord: false, width: 960)
    try expect(row.count == 1 && row[0].first == .redact && !row[0].contains(.pen) && !row[0].contains(.record), "Editor buttons: \(row)")
    try expect(editor.controls?.frame.width == ToolbarLayout.width(of: row[0]), "Editor toolbar: \(String(describing: editor.controls?.frame))")
    // Keys of hidden tools keep working.
    guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35) else { throw Failure("Synthetic key") }
    try expect(editor.handleKey(key) && editor.box.tool == .pen, "Key of a hidden tool")
    editor.dispose()
}
