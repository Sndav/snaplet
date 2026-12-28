import SwiftUI
import Carbon.HIToolbox

extension EditorView {
    func mount<Content: View>(_ content: Content) -> FirstMouseHostingView<Content> {
        let host = FirstMouseHostingView(rootView: content)
        let size = host.fittingSize
        host.frame.size = size
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layer?.shadowColor = NSColor.black.cgColor
        host.layer?.shadowOpacity = 0.28
        host.layer?.shadowRadius = 14
        host.layer?.shadowOffset = CGSize(width: 0, height: -5)
        addSubview(host)
        return host
    }

    func prewarmToolbar() {
        Task { @MainActor [weak self] in
            guard let self, self.controls == nil else { return }
            let bar = self.mount(EditorToolbar(box: self.box, preferences: self.preferences,
                                               wraps: self.bounds.width < EditorToolbar.rowWidth, canRecord: self.canRecord))
            bar.isHidden = true
            self.controls = bar
        }
    }

    func choose(_ tool: Tool?) {
        commitText()
        selected = nil
        box.tool = tool
        showTools()
        syncOverlay()
    }

    func hideTools() {
        controls?.isHidden = true
        options?.isHidden = true
        showHoverTip(nil)
    }

    func showHoverTip(_ text: String?) {
        guard let text, !text.isEmpty, let controls, !controls.isHidden else {
            hoverTipView?.isHidden = true
            return
        }
        if hoverTipState.text != text {
            hoverTipState.text = text
        }
        let host: PassThroughHostingView<HoverTipPill>
        if let existing = hoverTipView {
            host = existing
        } else {
            let created = PassThroughHostingView(rootView: HoverTipPill(state: hoverTipState))
            created.wantsLayer = true
            created.layer?.backgroundColor = NSColor.clear.cgColor
            created.layer?.shadowColor = NSColor.black.cgColor
            created.layer?.shadowOpacity = 0.25
            created.layer?.shadowRadius = 8
            created.layer?.shadowOffset = CGSize(width: 0, height: -3)
            addSubview(created)
            hoverTipView = created
            host = created
        }
        host.layoutSubtreeIfNeeded()
        host.frame.size = host.fittingSize
        let mouseX = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil).x } ?? controls.frame.midX
        let clampedX = min(max(mouseX - host.frame.width / 2, 10), bounds.width - host.frame.width - 10)
        let aboveY = controls.frame.minY - host.frame.height - 6
        let belowBase = (options?.isHidden == false ? options?.frame.maxY : nil) ?? controls.frame.maxY
        let y = aboveY >= 8 ? aboveY : min(belowBase + 6, bounds.maxY - host.frame.height - 8)
        host.frame.origin = CGPoint(x: clampedX, y: y)
        host.isHidden = false
    }

    func showTools() {
        if fixed && headerClose == nil {
            let closePill = mount(ImageModeHeader { [weak self] in
                self?.act(.cancel)
            })
            closePill.frame.origin = CGPoint(x: bounds.maxX - closePill.frame.width - 18, y: 18)
            headerClose = closePill
        }
        guard let crop, !waiting, codes.isEmpty else { return }
        if box.canUndo != history.canUndo { box.canUndo = history.canUndo }
        if box.canRedo != history.canRedo { box.canRedo = history.canRedo }
        if controls == nil {
            controls = mount(EditorToolbar(box: box, preferences: preferences,
                                           wraps: bounds.width < EditorToolbar.rowWidth, canRecord: canRecord))
        }
        guard let controls else { return }
        controls.isHidden = false
        let area = viewRect(crop)
        let safe = bounds.expanded(-10)
        let toolbarHeight = controls.frame.height
        let styleBarGap: CGFloat = 8
        let styleBarHeight: CGFloat = 40
        let hasStyleBar = box.styleTool != nil
        let room = toolbarHeight + (hasStyleBar ? styleBarGap + styleBarHeight : 0)
        // Next to a scrolling image the toolbar would move along, so it floats instead.
        let below = scrollRange == nil && area.maxY + 10 + room <= safe.maxY
        let above = scrollRange == nil && area.minY - 10 - room >= safe.minY
        let y: CGFloat
        if below {
            y = area.maxY + 10
        } else if above {
            y = area.minY - 10 - toolbarHeight
        } else {
            y = prefersTop ? safe.minY + 34 : safe.maxY - room
        }
        controls.frame.origin = CGPoint(x: area.midX - controls.frame.width / 2, y: y)
        controls.frame = controls.frame.clampedOrigin(in: safe)
        guard hasStyleBar else {
            options?.isHidden = true
            return
        }
        let barY = !below && above ? controls.frame.minY - styleBarGap - styleBarHeight : controls.frame.maxY + styleBarGap
        if options == nil {
            let bar = mount(StyleBar(box: box))
            options = bar
            bar.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
            bar.translatesAutoresizingMaskIntoConstraints = false
            let position = bar.topAnchor.constraint(equalTo: topAnchor, constant: barY)
            let center = bar.centerXAnchor.constraint(equalTo: controls.centerXAnchor)
            center.priority = .defaultHigh
            optionsTop = position
            optionsCenterX = center
            NSLayoutConstraint.activate([
                center,
                position,
                bar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 10),
                bar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
            ])
        }
        optionsTop?.constant = barY
        let wasHidden = options?.isHidden ?? true
        options?.isHidden = false
        if wasHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let options {
            options.alphaValue = 0
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.12
                options.animator().alphaValue = 1
            }
        }
    }

    func message(_ text: String, cancellable: Bool = false) {
        dismissFeedback?.cancel()
        feedback?.removeFromSuperview()
        let cancel: (() -> Void)? = cancellable ? { [weak self] in self?.cancelOperation() } : nil
        let host = mount(Feedback(message: text, cancel: cancel))
        host.frame.origin = CGPoint(x: bounds.midX - host.frame.width / 2, y: 56)
        feedback = host
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            host.alphaValue = 0
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.12
                host.animator().alphaValue = 1
            }
        }
        if !cancellable {
            dismissFeedback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                self?.feedback?.removeFromSuperview()
                self?.feedback = nil
            }
        }
    }

    private static let textInsetX: CGFloat = 6
    private static let textInsetY: CGFloat = 4

    func startText(_ mark: Mark) {
        guard let crop else { return }
        let area = viewRect(crop)
        let origin = viewRect(CGRect(origin: mark.start, size: .zero)).origin
        let fontPt = max(10, mark.style.fontSize * scale)
        let input = NSTextView(frame: CGRect(
            x: max(area.minX, origin.x - Self.textInsetX),
            y: max(area.minY, origin.y - Self.textInsetY),
            width: max(48, fontPt * 2.2 + Self.textInsetX * 2),
            height: ceil(fontPt * 1.35) + Self.textInsetY * 2
        ))
        input.font = NSFont.systemFont(ofSize: fontPt, weight: .semibold)
        input.textColor = NSColor(rgb: mark.style.color)
        input.insertionPointColor = .brand
        input.drawsBackground = false
        input.backgroundColor = .clear
        input.wantsLayer = true
        input.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
        input.layer?.cornerRadius = 6
        input.layer?.borderWidth = 1.5
        input.layer?.borderColor = NSColor.brand.cgColor
        input.layer?.shadowColor = NSColor.white.cgColor
        input.layer?.shadowOpacity = 0.65
        input.layer?.shadowRadius = 1.5
        input.layer?.shadowOffset = .zero
        input.textContainerInset = NSSize(width: Self.textInsetX, height: Self.textInsetY)
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isContinuousSpellCheckingEnabled = false
        input.allowsUndo = true
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.widthTracksTextView = false
        input.textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                    height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = false
        input.isHorizontallyResizable = false
        input.string = mark.text
        input.delegate = self
        textMark = mark
        textInput = input
        addSubview(input)
        resizeTextInput()
        window?.makeFirstResponder(input)
    }

    func editExistingText(_ mark: Mark) {
        selected = nil
        editingTextID = mark.id
        box.style.color = mark.style.color
        box.style.fontSize = mark.style.fontSize
        syncCommittedMarks()
        startText(mark)
    }

    func syncSelectionInspector() {
        if let selected, let mark = history.marks.first(where: { $0.id == selected }) {
            box.isSyncingSelection = true
            box.inspectedTool = mark.tool
            box.style = mark.style
            box.isSyncingSelection = false
        } else {
            box.inspectedTool = nil
        }
        if gesture == nil { showTools() }
    }

    func syncActiveStyle(_ style: Style) {
        guard !box.isSyncingSelection else { return }
        if let input = textInput, var mark = textMark {
            mark.style.color = style.color
            mark.style.fontSize = style.fontSize
            textMark = mark
            input.font = NSFont.systemFont(ofSize: max(10, style.fontSize * scale), weight: .semibold)
            input.textColor = NSColor(rgb: style.color)
            resizeTextInput()
            return
        }
        guard let selected,
              let index = history.marks.firstIndex(where: { $0.id == selected }),
              history.marks[index].style != style else { return }
        var updated = history.marks
        updated[index].style = style
        if NSColorPanel.shared.isVisible {
            if colorPanelCommitted {
                history.replaceCurrent(updated)
            } else {
                colorPanelCommitted = true
                history.commit(updated)
            }
        } else {
            history.commit(updated)
        }
        syncOverlay()
    }

    func presentColorPanel() {
        colorPanelCommitted = false
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(rgb: box.style.color)
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        if let editorLevel = window?.level {
            panel.level = NSWindow.Level(rawValue: editorLevel.rawValue + 1)
        }
        panel.orderFront(nil)
    }

    func dismissColorPanel() {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        let picked = sender.color.rgbInt
        if box.style.color != picked {
            box.style.color = picked
        }
    }

    func textDidChange(_ notification: Notification) {
        resizeTextInput()
    }

    func resizeTextInput() {
        guard let input = textInput, let mark = textMark, let crop else { return }
        let area = viewRect(crop)
        let fontPt = max(10, mark.style.fontSize * scale)
        let font = NSFont.systemFont(ofSize: fontPt, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let minWidth = max(44, ceil(fontPt * 1.8) + Self.textInsetX * 2)
        let maxWidth = max(minWidth, area.maxX - input.frame.minX - 4)
        let lineHeight = ceil(font.ascender - font.descender + font.leading + 2)

        let raw = input.string
        let lines = raw.components(separatedBy: "\n")
        var maxLineWidth: CGFloat = 0
        for line in lines {
            let measured = (line as NSString).size(withAttributes: attrs).width
            if measured > maxLineWidth { maxLineWidth = measured }
        }

        let targetWidth = min(maxWidth, max(minWidth, ceil(maxLineWidth) + Self.textInsetX * 2 + 12))
        let wraps = ceil(maxLineWidth) + Self.textInsetX * 2 + 12 > maxWidth
        input.textContainer?.containerSize = CGSize(
            width: wraps ? max(20, targetWidth - Self.textInsetX * 2) : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        let contentHeight: CGFloat
        if wraps, let lm = input.layoutManager, let tc = input.textContainer {
            lm.ensureLayout(for: tc)
            contentHeight = max(lineHeight, ceil(lm.usedRect(for: tc).height))
        } else {
            contentHeight = max(lineHeight, CGFloat(max(1, lines.count)) * lineHeight)
        }
        let maxHeight = max(lineHeight + Self.textInsetY * 2, area.maxY - input.frame.minY - 4)
        let targetHeight = min(maxHeight, contentHeight + Self.textInsetY * 2)
        input.frame.size = CGSize(width: targetWidth, height: targetHeight)
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitText()
            return true
        }
        return false
    }

    func commitText() {
        guard let input = textInput, var mark = textMark else { return }
        mark.text = input.string
        let textPixelOrigin = pixelPoint(CGPoint(
            x: input.frame.minX + Self.textInsetX,
            y: input.frame.minY + Self.textInsetY
        ))
        mark.start = textPixelOrigin
        mark.end = textPixelOrigin
        let editedID = editingTextID
        editingTextID = nil
        textInput = nil
        textMark = nil
        input.removeFromSuperview()
        window?.makeFirstResponder(self)
        if let editedID {
            if mark.text.isEmpty {
                history.commit(history.marks.filter { $0.id != editedID })
            } else {
                var updated = history.marks
                if let idx = updated.firstIndex(where: { $0.id == editedID }) {
                    updated[idx] = mark
                    history.commit(updated)
                } else {
                    history.commit(history.marks + [mark])
                }
            }
        } else if !mark.text.isEmpty {
            history.commit(history.marks + [mark])
        } else {
            syncCommittedMarks()
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == kVK_Space { spaceHeld = false }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard textInput == nil else { return super.performKeyEquivalent(with: event) }
        return handleKey(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleKey(event) { super.keyDown(with: event) }
    }

    func handleEscape() {
        if waiting {
            cancelOperation()
        } else if NSColorPanel.shared.isVisible {
            dismissColorPanel()
        } else if textInput != nil {
            commitText()
        } else if !codes.isEmpty || preview != nil {
            closeResults()
        } else if box.tool != nil || selected != nil {
            choose(nil)
        } else {
            onExit?()
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == kVK_Escape {
            handleEscape()
            return true
        }
        guard !waiting, textInput == nil else { return false }
        if event.keyCode == kVK_Space {
            spaceHeld = true
            return true
        }
        guard crop != nil, gesture == nil else { return false }
        if !codes.isEmpty || preview != nil {
            let shortcut = Shortcut(event)
            if shortcut.modifiers == .command && event.keyCode == kVK_ANSI_C,
               let payload = previewPayload {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(payload, forType: .string) {
                    message(L10n.Status.copied)
                }
                return true
            }
            return false
        }
        let shortcut = Shortcut(event)
        if event.keyCode == kVK_Tab {
            prefersTop.toggle()
            showTools()
        } else if shortcut == preferences.shortcuts[.pin] {
            act(.pin)
        } else if canRecord && shortcut == preferences.shortcuts[.record] {
            act(.record)
        } else if shortcut == preferences.shortcuts[.scan] {
            act(.qr)
        } else if shortcut == preferences.shortcuts[.ocr] {
            act(.ocr)
        } else if shortcut == preferences.shortcuts[.redact] {
            act(.redact)
        } else if shortcut.modifiers == .command && event.keyCode == kVK_ANSI_C {
            act(.copy)
        } else if shortcut.modifiers == .command && event.keyCode == kVK_ANSI_S {
            act(.save)
        } else if event.keyCode == kVK_ANSI_Z && shortcut.modifiers == [.shift, .command] {
            act(.redo)
        } else if event.keyCode == kVK_ANSI_Z && shortcut.modifiers == .command {
            act(.undo)
        } else if event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter {
            act(.finish)
        } else if event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete {
            deleteSelection()
        } else if shortcut.modifiers.isEmpty, let tool = toolForKey(Int(event.keyCode)) {
            choose(box.tool == tool ? nil : tool)
        } else {
            return false
        }
        return true
    }

    private func toolForKey(_ keyCode: Int) -> Tool? {
        switch keyCode {
        case kVK_ANSI_R, kVK_ANSI_1: return .rectangle
        case kVK_ANSI_O, kVK_ANSI_2: return .ellipse
        case kVK_ANSI_A, kVK_ANSI_3: return .arrow
        case kVK_ANSI_P, kVK_ANSI_4: return .pen
        case kVK_ANSI_T, kVK_ANSI_5: return .text
        case kVK_ANSI_M, kVK_ANSI_6: return .mosaic
        case kVK_ANSI_B, kVK_ANSI_7: return .mask
        default: return nil
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard crop != nil, !waiting, codes.isEmpty, preview == nil else { return }
        let menu = NSMenu()
        var actions = [(Command.ocr.title, #selector(ocrFromMenu)),
                       (Command.redact.title, #selector(redactFromMenu)),
                       (L10n.Editor.scanQR, #selector(scanFromMenu))]
        if canRecord {
            actions.append((L10n.Scroll.action, #selector(scrollFromMenu)))
            actions.append((L10n.Live.action, #selector(liveFromMenu)))
            actions.append((L10n.Editor.recordSelection, #selector(recordFromMenu)))
        }
        for (title, selector) in actions {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func ocrFromMenu() { act(.ocr) }
    @objc private func redactFromMenu() { act(.redact) }
    @objc private func scanFromMenu() { act(.qr) }
    @objc private func recordFromMenu() { act(.record) }
    @objc private func scrollFromMenu() { act(.scroll) }
    @objc private func liveFromMenu() { act(.live) }

    func closeResults() {
        preview?.removeFromSuperview()
        preview = nil
        previewPayload = nil
        codes.removeAll()
        if case .scan = mode {
            onExit?()
        } else {
            showTools()
            window?.makeFirstResponder(self)
            syncOverlay()
        }
    }

    func showResult(_ result: ScanResult) {
        preview?.removeFromSuperview()
        previewPayload = result.payload
        let host = mount(ResultPreview(result: result, copy: { [weak self] in
            guard let payload = result.payload else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(payload, forType: .string) {
                self?.message(L10n.Status.copied)
            } else {
                self?.message(L10n.Status.clipboardCopyFailed)
            }
        }, close: { [weak self] in
            self?.closeResults()
        }, open: { [weak self] url in
            if NSWorkspace.shared.open(url) {
                self?.onExit?()
            } else {
                self?.message(L10n.Status.openLinkFailed)
            }
        }))
        let rect = viewRect(result.rect)
        let right = rect.maxX + 14
        let left = rect.minX - host.frame.width - 14
        let useBottom = right + host.frame.width > bounds.maxX && left < 0
        let x = right + host.frame.width <= bounds.maxX ? right : left
        host.frame.origin = CGPoint(x: useBottom ? rect.midX - host.frame.width / 2 : x,
                                    y: useBottom ? rect.maxY + 12 : rect.midY - host.frame.height / 2)
        host.frame = host.frame.clampedOrigin(in: bounds.expanded(-16))
        preview = host
    }
}
