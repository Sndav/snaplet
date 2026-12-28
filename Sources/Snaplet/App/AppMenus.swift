import AppKit

extension Application {
    func setupStatusBar() {
        updateStatusBarAppearance()
        status.button?.target = self
        status.button?.action = #selector(clickStatus(_:))
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func updateStatusBarAppearance() {
        switch recorder.state {
        case .recording:
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: L10n.Record.stop)?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
            status.button?.image = image
            status.button?.toolTip = L10n.App.statusRecordingTooltip
        case .paused:
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemOrange])
            let image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: L10n.Record.pausedBadge)?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
            status.button?.image = image
            status.button?.toolTip = L10n.App.statusPausedTooltip
        default:
            let image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: L10n.App.name)
            image?.isTemplate = true
            status.button?.image = image
            status.button?.toolTip = L10n.App.statusTooltip
        }
    }

    @objc func clickStatus(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if secondary {
            let menu = NSMenu()
            menuNeedsUpdate(menu)
            let bottom = sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: bottom), in: sender)
        } else if recorder.state == .recording || recorder.state == .paused {
            recorder.stopRecording()
        } else if recorder.isBusy {
            recorder.discardRecording()
        } else {
            perform(.capture)
        }
    }

    func installEditingMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        let item = main.addItem(withTitle: "Snaplet", action: nil, keyEquivalent: "")
        item.submenu = appMenu
        appMenu.delegate = self
        menuNeedsUpdate(appMenu)

        let edit = NSMenu(title: L10n.App.editMenu)
        main.addItem(withTitle: L10n.App.editMenu, action: nil, keyEquivalent: "").submenu = edit
        let actions = [
            (L10n.App.undo, "undo:", "z"),
            (L10n.App.redo, "redo:", "Z"),
            (L10n.App.cut, "cut:", "x"),
            (L10n.App.copy, "copy:", "c"),
            (L10n.App.paste, "paste:", "v"),
            (L10n.App.selectAll, "selectAll:", "a"),
            (L10n.App.close, "performClose:", "w")
        ]
        for (name, action, key) in actions {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        NSApp.mainMenu = main
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ selector: Selector, symbol: String? = nil, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            }
            return item
        }
        if recorder.state == .recording || recorder.state == .paused {
            let stop = add(L10n.Record.stop, #selector(stopRecordingFromMenu), symbol: "stop.circle.fill")
            if let shortcut = preferences.shortcuts[.record], let letter = Shortcut.letters[shortcut.code] {
                stop.keyEquivalent = letter.lowercased()
                stop.keyEquivalentModifierMask = shortcut.modifiers
            }
            let isPaused = recorder.state == .paused
            _ = add(isPaused ? L10n.Record.resume : L10n.Record.pause,
                    #selector(togglePauseRecordingFromMenu),
                    symbol: isPaused ? "play.circle" : "pause.circle")
            _ = add(L10n.Record.discard, #selector(discardRecordingFromMenu), symbol: "trash")
            menu.addItem(.separator())
        } else if scroller.isBusy {
            _ = add(L10n.Scroll.finish, #selector(finishScrollFromMenu), symbol: "checkmark.circle")
            _ = add(L10n.Scroll.cancel, #selector(cancelScrollFromMenu), symbol: "xmark.circle")
            menu.addItem(.separator())
        } else {
            let capture = add(Command.capture.title, #selector(captureFromMenu), symbol: Command.capture.symbol)
            if let shortcut = preferences.shortcuts[.capture], let letter = Shortcut.letters[shortcut.code] {
                capture.keyEquivalent = letter.lowercased()
                capture.keyEquivalentModifierMask = shortcut.modifiers
            }
            let record = add(Command.record.title, #selector(recordFromMenu), symbol: Command.record.symbol)
            if let shortcut = preferences.shortcuts[.record], let letter = Shortcut.letters[shortcut.code] {
                record.keyEquivalent = letter.lowercased()
                record.keyEquivalentModifierMask = shortcut.modifiers
            }
        }
        _ = add(L10n.App.openImage, #selector(openFile), symbol: "folder", key: "o")
        if !pins.isEmpty {
            _ = add(L10n.App.closeAllPins(pins.count), #selector(closePins), symbol: "square.stack.3d.up.slash")
        }
        menu.addItem(.separator())
        _ = add(L10n.App.settingsMenu, #selector(openSettings), symbol: "gearshape", key: ",")
        _ = add(L10n.App.quit, #selector(quitApp), key: "q")
    }

    @objc func captureFromMenu() { perform(.capture, fromMenu: true) }
    @objc func recordFromMenu() { perform(.record, fromMenu: true) }
    @objc func stopRecordingFromMenu() { recorder.stopRecording() }
    @objc func togglePauseRecordingFromMenu() { recorder.togglePause() }
    @objc func discardRecordingFromMenu() { recorder.discardRecording() }
    @objc func finishScrollFromMenu() { scroller.finish() }
    @objc func cancelScrollFromMenu() { scroller.cancel() }
    @objc func openSettings() { showSettings(.general) }
    @objc func quitApp() { NSApp.terminate(nil) }

    @objc func closePins() {
        for id in Array(pins.keys) { closePin(id) }
    }

    @objc func openFile() {
        guard isIdle else { return }
        activateApp()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .webP, .bmp, .gif]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let image = try await Task.detached(priority: .userInitiated) {
                        try CGImage.decode(CGImageSourceCreateWithURL(url as CFURL, nil))
                    }.value
                    self?.editImage(image)
                } catch {
                    self?.notify(error.localizedDescription)
                }
            }
        }
    }
}
