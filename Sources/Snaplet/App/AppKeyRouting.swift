import AppKit
import Carbon.HIToolbox

extension Application {
    /// Installs an app-wide local monitor so Esc, Space, and editor keys work reliably
    /// regardless of which subview or SwiftUI hosting view currently holds first responder.
    func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp {
                if event.keyCode == kVK_Space {
                    self.activeEditor()?.spaceHeld = false
                    self.recorder.activeSelectionView()?.spaceHeld = false
                }
                return event
            }
            if let command = self.preferences.recording, event.window === self.settingsWindow {
                if event.keyCode == kVK_Escape {
                    self.preferences.recording = nil
                } else {
                    self.preferences.assign(Shortcut(event), to: command)
                }
                return nil
            }
            if event.keyCode == kVK_Escape {
                if let savePanel = NSApp.windows.first(where: { $0 is NSSavePanel && $0.isVisible }) as? NSSavePanel {
                    savePanel.cancel(nil)
                    return nil
                }
                if let editor = self.activeEditor() {
                    editor.handleEscape()
                    return nil
                }
                if self.recorder.state == .selecting || self.recorder.state == .countdown {
                    self.recorder.handleEscapeDuringSession()
                    return nil
                }
                if self.scroller.isBusy {
                    self.scroller.cancel()
                    return nil
                }
                if self.live.isBusy {
                    self.live.cancel()
                    return nil
                }
                if self.live.previewPanel?.isKeyWindow == true {
                    self.live.closePreview()
                    return nil
                }
                if self.recorder.previewPanel?.isKeyWindow == true {
                    self.recorder.closePreview()
                    return nil
                }
                if let pinPanel = self.pins.values.first(where: { $0.isKeyWindow }),
                   let pinView = pinPanel.contentView as? PinView {
                    pinView.close?()
                    return nil
                }
                if let settings = self.settingsWindow, settings.isVisible && settings.isKeyWindow {
                    settings.close()
                    return nil
                }
            }
            if let editor = self.activeEditor(),
               self.editors.contains(where: { $0 === event.window }),
               editor.textInput == nil {
                if editor.handleKey(event) { return nil }
            }
            if let selectionView = self.recorder.activeSelectionView(),
               self.recorder.selectionPanels.contains(where: { $0 === event.window }) {
                if selectionView.handleKey(event) { return nil }
            }
            if self.recorder.handlePreviewKey(event) {
                return nil
            }
            return event
        }
    }

    func activeEditor() -> EditorView? {
        if let key = editors.first(where: { $0.isKeyWindow })?.contentView as? EditorView {
            return key
        }
        let cursor = NSEvent.mouseLocation
        if let hovered = editors.first(where: { $0.frame.contains(cursor) })?.contentView as? EditorView {
            return hovered
        }
        return editors.first?.contentView as? EditorView
    }

    func handleGlobalEscape() {
        if let savePanel = NSApp.windows.first(where: { $0 is NSSavePanel && $0.isVisible }) as? NSSavePanel {
            savePanel.cancel(nil)
            return
        }
        if recorder.state == .selecting || recorder.state == .countdown {
            recorder.handleEscapeDuringSession()
            return
        }
        if scroller.isBusy {
            scroller.cancel()
            return
        }
        if live.isBusy {
            live.cancel()
            return
        }
        activeEditor()?.handleEscape()
    }
}
