import AppKit
import UniformTypeIdentifiers

enum WorkResult {
    case pin(CGImage)
    case png(Data)
    case masks(Recognition.Redaction)
    case codes([CodeResult])
    case text(String)
}

// Core Graphics paths are not Sendable. Deep-copy them at the queue boundary,
// keep the copies private and never mutate them during rendering.
struct ImageWork: @unchecked Sendable {
    private let image: CGImage
    private let crop: CGRect
    private let marks: [Mark]
    private let kinds: Set<PrivacyKind>
    private let textOptions: TextOptions

    init(image: CGImage, crop: CGRect, marks: [Mark], kinds: Set<PrivacyKind>,
         textOptions: TextOptions = TextOptions()) {
        self.image = image
        self.crop = crop
        self.marks = marks.map { $0.snapshot() }
        self.kinds = kinds
        self.textOptions = textOptions
    }

    func run(_ action: EditorAction) throws -> WorkResult {
        try Task.checkCancellation()
        let flat: CGImage
        if marks.isEmpty && image.pixelBounds == crop && (action == .redact || action == .qr || action == .ocr) {
            flat = image
        } else {
            flat = try Renderer(image).flatten(crop, marks: marks)
        }
        try Task.checkCancellation()
        switch action {
        case .redact:
            let masks = try Recognition.masks(in: flat, kinds: kinds)
            let move = { (region: Region) in region.offsetBy(dx: crop.minX, dy: crop.minY) }
            return .masks(Recognition.Redaction(content: masks.content.map(move), watermark: masks.watermark.map(move)))
        case .ocr:
            return .text(try Recognition.text(in: flat, options: textOptions))
        case .qr:
            let codes = try Recognition.codes(in: flat).map {
                CodeResult(rect: $0.rect.offsetBy(dx: crop.minX, dy: crop.minY), payload: $0.payload)
            }
            return .codes(codes)
        case .pin: return .pin(flat)
        case .finish, .copy, .save: return .png(try flat.png())
        case .cancel, .undo, .redo, .record, .scroll, .live: throw CancellationError()
        }
    }
}

@MainActor
enum Export {
    static func copy(_ data: Data) throws {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setData(data, forType: .png) else { throw PictureError.clipboard }
    }

    static func save(_ data: Data, level: NSWindow.Level, completion: @escaping (String?) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Snaplet-\(Int(Date().timeIntervalSince1970)).png"
        panel.level = NSWindow.Level(rawValue: level.rawValue + 1)
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                completion(nil)
                return
            }
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: url, options: .atomic)
                    }.value
                    completion(L10n.Status.saved)
                } catch {
                    completion(L10n.Status.saveFailed)
                }
            }
        }
    }
}

extension EditorView {
    func act(_ action: EditorAction) {
        if action == .cancel {
            if waiting {
                operation?.cancel()
                operationID = nil
                operation = nil
            }
            if textInput != nil {
                textInput?.removeFromSuperview()
                textInput = nil
                textMark = nil
            }
            onExit?()
            return
        }
        guard !waiting, gesture == nil, codes.isEmpty, preview == nil else { return }
        if (action == .redact || action == .ocr) && textInput != nil { return }
        commitText()
        guard let crop else { return }
        if action == .record || action == .scroll || action == .live {
            guard canRecord else { return }
            let scrolling = action == .scroll
            let minimum = scrolling ? ScrollCaptureController.minimumSide : RecordingGeometry.minimumSidePoints
            guard let normalized = RecordingGeometry.normalizedSourceRect(viewRect(crop), in: bounds.size,
                                                                          minSide: minimum) else {
                message(scrolling ? L10n.Scroll.areaTooSmall : L10n.Record.areaTooSmall)
                return
            }
            if action == .live {
                // The still image covers exactly the region that the movie will show.
                let area = normalized.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
                    .integral.intersection(pixels)
                guard let shot = LiveShot(image: renderer.image, crop: area, marks: history.marks) else { return }
                onLive?(normalized, shot)
            } else {
                (scrolling ? onScroll : onRecord)?(normalized)
            }
            return
        }
        if action == .undo {
            history.undo()
            selected = nil
            return
        }
        if action == .redo {
            history.redo()
            selected = nil
            return
        }
        if (action == .copy || action == .finish || action == .save), let cachedPNG {
            apply(.png(cachedPNG), action: action, crop: crop)
            return
        }
        let id = UUID()
        operationID = id
        hideTools()
        let recognition = action == .redact || action == .qr || action == .ocr
        if recognition { message(L10n.Status.recognizing, cancellable: true) }
        let work = ImageWork(image: renderer.image, crop: crop, marks: history.marks,
                             kinds: preferences.enabled, textOptions: preferences.options.text)
        let worker = Task.detached(priority: .userInitiated) { try work.run(action) }
        operation = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, self.operationID == id else { return }
                self.finishWork()
                self.apply(result, action: action, crop: crop)
            } catch {
                guard let self, self.operationID == id else { return }
                self.finishWork()
                self.message(recognition ? L10n.Status.recognitionFailed : error.localizedDescription)
                self.enableReselection()
            }
        }
    }

    func cancelOperation() {
        operation?.cancel()
        finishWork()
        enableReselection()
    }

    private func enableReselection() {
        if case .scan = mode {
            crop = nil
            hideTools()
            syncOverlay()
        }
    }

    private func finishWork() {
        operationID = nil
        operation = nil
        feedback?.removeFromSuperview()
        feedback = nil
        showTools()
    }

    private func apply(_ result: WorkResult, action: EditorAction, crop: CGRect) {
        switch result {
        case .pin(let image):
            var area = viewRect(crop)
            if scrollRange != nil {
                // A pin larger than the screen could not be moved or closed.
                let safe = bounds.insetBy(dx: 40, dy: 60)
                let fit = min(1, safe.width / area.width, safe.height / area.height)
                let size = CGSize(width: area.width * fit, height: area.height * fit)
                area = CGRect(x: safe.midX - size.width / 2, y: safe.midY - size.height / 2,
                              width: size.width, height: size.height)
            }
            let local = convert(area, to: nil)
            onPin?(image, window?.convertToScreen(local) ?? local)
        case .png(let data):
            // Avoid encoding a second time for Copy followed by Save. Crop and
            // history changes invalidate the cache, including edits to masks.
            if data.count <= 16 * 1024 * 1024 { cachedPNG = data }
            if action == .save {
                Export.save(data, level: window?.level ?? .floating) { [weak self] status in
                    if let status { self?.message(status) }
                    self?.window?.makeKey()
                }
            } else {
                do {
                    try Export.copy(data)
                    if action == .finish {
                        onFinish?(L10n.Status.copied)
                    } else {
                        message(L10n.Status.copied)
                    }
                } catch {
                    message(error.localizedDescription)
                }
            }
        case .masks(let areas):
            let style = preferences.options.redactStyle
            if areas.all.isEmpty {
                message(L10n.Status.noSensitiveMatches)
            } else {
                // Watermark blocks may cover content. As a step of their own they
                // can be undone while everything else stays hidden.
                for part in [areas.content, areas.watermark] where !part.isEmpty {
                    history.commit(history.marks + part.map { Mark.redaction($0, style: style) })
                }
                message(areas.watermark.isEmpty ? L10n.Status.redactedCount(areas.content.count)
                    : L10n.Status.redactedWatermark(areas.content.count, copies: areas.watermark.count))
            }
            choose(style.tool)
        case .text(let result):
            if result.isEmpty {
                message(L10n.Status.noTextFound)
            } else {
                hideTools()
                showResult(.text(result, crop))
            }
        case .codes(let found):
            codes = found
            if found.isEmpty {
                enableReselection()
                message(L10n.Status.noQRFound)
            } else {
                hideTools()
                if found.count == 1, let code = found.first {
                    showResult(.code(code))
                } else {
                    message(L10n.Status.multipleQRsFound(found.count))
                }
            }
        }
    }
}
