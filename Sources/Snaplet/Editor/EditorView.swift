import SwiftUI
import Combine
import Carbon.HIToolbox

enum EditorMode {
    case capture(windows: [CGRect])
    case image
    case scan
}

enum GestureState {
    case select(anchor: CGPoint, window: CGRect?)
    case resize(rect: CGRect, edges: Edges)
    case reposition(rect: CGRect, anchor: CGPoint)
    case draw(Mark)
    case adjust(original: Mark, anchor: CGPoint, edges: Edges)
}

@MainActor
final class EditorView: NSView, NSTextViewDelegate {
    let renderer: Renderer
    let preferences: Preferences
    let mode: EditorMode
    let displayOptions: Options
    let box = Toolbox()
    private(set) var imageFrame: CGRect
    /// Limits of `imageFrame.minY` when the image is taller than the window, otherwise nil.
    let scrollRange: ClosedRange<CGFloat>?
    let scale: CGFloat
    let fixed: Bool
    let pipeline: EditorCanvasPipeline

    var crop: CGRect? {
        didSet {
            if crop != oldValue {
                cachedPNG = nil
                if !history.marks.isEmpty { syncCommittedMarks() }
            }
        }
    }
    var hover: CGRect?
    var history = History() {
        didSet {
            cachedPNG = nil
            box.canUndo = history.canUndo
            box.canRedo = history.canRedo
            syncCommittedMarks()
        }
    }
    var cachedPNG: Data?
    var selected: UUID? {
        didSet {
            if selected != oldValue {
                syncSelectionInspector()
                syncOverlay()
            }
        }
    }
    var gesture: GestureState?
    var draft: Mark?
    var spaceHeld = false
    var textInput: NSTextView?
    var textMark: Mark?
    var editingTextID: UUID?
    var colorPanelCommitted = false
    var styleCancellable: AnyCancellable?
    var controls: NSView?
    var options: NSView?
    var optionsTop: NSLayoutConstraint?
    var optionsCenterX: NSLayoutConstraint?
    var headerClose: NSView?
    let hoverTipState = HoverTipState()
    var hoverTipView: PassThroughHostingView<HoverTipPill>?
    var prefersTop = false
    var feedback: NSView?
    var preview: NSView?
    var previewPayload: String?
    var codes: [CodeResult] = [] {
        didSet { syncOverlay() }
    }
    var operation: Task<Void, Never>?
    var operationID: UUID?
    var dismissFeedback: Task<Void, Never>?
    var onExit: (() -> Void)?
    var onBegin: (() -> Void)?
    var onPin: ((CGImage, CGRect) -> Void)?
    var onRecord: ((CGRect) -> Void)?
    var onScroll: ((CGRect) -> Void)?
    var onLive: ((CGRect, LiveShot) -> Void)?
    var onFinish: ((String) -> Void)?

    var canRecord: Bool {
        if case .capture = mode { return true }
        return false
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cancelOperation(_ sender: Any?) { handleEscape() }
    var pixels: CGRect { renderer.image.pixelBounds }
    var waiting: Bool { operationID != nil }

    init(frame: CGRect, image: CGImage, mode: EditorMode, preferences: Preferences, backing: CGFloat,
         isLong: Bool = false) {
        renderer = Renderer(image)
        self.preferences = preferences
        self.mode = mode
        displayOptions = preferences.options
        let size = image.pixelBounds.size
        let isFixed: Bool
        let computedScale: CGFloat
        let computedFrame: CGRect
        var initialCrop: CGRect?
        var range: ClosedRange<CGFloat>?
        if case .image = mode {
            isFixed = true
            let fit = min((frame.width - 64) / size.width, (frame.height - 204) / size.height)
            let readable = min(1 / backing, (frame.width - 64) / size.width)
            if (isLong || size.height >= size.width * 3) && fit < readable * 0.6 {
                // Fitting the whole height would make text illegible. Keep it readable and scroll.
                computedScale = readable
                let top: CGFloat = 60
                let height = size.height * readable
                computedFrame = CGRect(x: (frame.width - size.width * readable) / 2, y: top,
                                       width: size.width * readable, height: height)
                range = (frame.height - 144 - height)...top
            } else {
                computedScale = min(1, max(1 / backing, min(480 / size.width, 280 / size.height)), fit)
                let width = size.width * computedScale
                let height = size.height * computedScale
                computedFrame = CGRect(x: (frame.width - width) / 2, y: (frame.height - height - 68) / 2,
                                       width: width, height: height)
            }
            initialCrop = image.pixelBounds
        } else {
            isFixed = false
            computedScale = frame.width / size.width
            computedFrame = CGRect(origin: .zero, size: frame.size)
            if case .scan = mode { initialCrop = image.pixelBounds }
        }
        fixed = isFixed
        scrollRange = range
        scale = computedScale
        imageFrame = computedFrame
        pipeline = EditorCanvasPipeline(
            bounds: CGRect(origin: .zero, size: frame.size),
            imageFrame: computedFrame,
            renderer: renderer,
            scale: computedScale,
            fixed: isFixed,
            dimming: displayOptions.dimming,
            backingScale: backing
        )
        super.init(frame: frame)
        wantsLayer = true
        addSubview(pipeline.hostView)
        crop = initialCrop
        syncOverlay()
        box.action = { [weak self] in self?.act($0) }
        box.changeTool = { [weak self] in self?.choose($0) }
        box.hoverTip = { [weak self] in self?.showHoverTip($0) }
        box.openColorPicker = { [weak self] in self?.presentColorPanel() }
        styleCancellable = box.$style.dropFirst().removeDuplicates().sink { [weak self] style in
            self?.syncActiveStyle(style)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func begin() {
        switch mode {
        case .capture:
            if let window { updateHover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
            prewarmToolbar()
        case .image:
            showTools()
        case .scan:
            act(.qr)
        }
    }

    func dispose() {
        operationID = nil
        operation?.cancel()
        operation = nil
        dismissFeedback?.cancel()
        styleCancellable?.cancel()
        styleCancellable = nil
        dismissColorPanel()
        onExit = nil
        onBegin = nil
        onPin = nil
        onRecord = nil
        onScroll = nil
        onLive = nil
        onFinish = nil
    }

    // MARK: - GPU Layer Synchronization

    var visibleMarks: [Mark] {
        guard let draft else { return history.marks }
        var marks = history.marks
        if let index = marks.firstIndex(where: { $0.id == draft.id }) {
            marks[index] = draft
        } else {
            marks.append(draft)
        }
        return marks
    }

    private var activeHiddenMarkID: UUID? {
        if let editingTextID { return editingTextID }
        if case .adjust(let original, _, _) = gesture, draft != nil {
            return original.id
        }
        return nil
    }

    func syncCommittedMarks() {
        pipeline.updateCommittedMarks(history.marks, excluding: activeHiddenMarkID, crop: crop)
    }

    func syncDraft() {
        pipeline.updateDraft(draft, crop: crop)
    }

    func syncOverlay() {
        let isSelecting: Bool
        if case .select = gesture { isSelecting = true } else { isSelecting = false }
        let selectedMark: Mark?
        if let selected {
            selectedMark = (draft?.id == selected ? draft : nil) ?? history.marks.first(where: { $0.id == selected })
        } else {
            selectedMark = nil
        }
        pipeline.updateOverlay(
            bounds: bounds,
            crop: crop,
            hover: hover,
            isSelecting: isSelecting,
            displayOptions: displayOptions,
            selectedMark: selectedMark,
            codes: codes
        )
    }

    // MARK: - Coordinate Helpers

    func viewRect(_ rect: CGRect) -> CGRect {
        CGRect(x: imageFrame.minX + rect.minX * scale,
               y: imageFrame.minY + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    func pixelPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - imageFrame.minX) / scale, y: (point.y - imageFrame.minY) / scale)
    }

    func location(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    func updateHover(at point: CGPoint) {
        guard crop == nil, gesture == nil, case .capture(let windows) = mode else { return }
        let pixel = pixelPoint(point)
        let target = pixels.contains(pixel) ? windows.first { $0.contains(pixel) } : nil
        if hover != target {
            hover = target
            syncOverlay()
        }
    }

    // MARK: - Scrolling Tall Images

    override func scrollWheel(with event: NSEvent) {
        guard scrollRange != nil, gesture == nil else {
            super.scrollWheel(with: event)
            return
        }
        scrollImage(by: event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16))
    }

    func scrollImage(by delta: CGFloat) {
        guard let scrollRange else { return }
        let y = min(max((imageFrame.minY + delta).rounded(), scrollRange.lowerBound), scrollRange.upperBound)
        let distance = y - imageFrame.minY
        guard distance != 0 else { return }
        imageFrame.origin.y = y
        pipeline.moveImage(to: imageFrame)
        textInput?.frame.origin.y += distance
        syncOverlay()
    }

    // MARK: - Annotation Hit Testing

    private func hitMark(at point: CGPoint) -> Mark? {
        let marks = history.marks.reversed()
        if let mask = marks.first(where: { $0.tool == .mask && $0.box.expanded(5 / scale).contains(point) }) {
            return mask
        }
        return marks.first { $0.tool != .mask && $0.hit(point, tolerance: 6 / scale) }
    }

    private func resizableEdges(for mark: Mark, at point: CGPoint, alreadySelected: Bool) -> Edges {
        if mark.tool == .mask {
            return .near(point, in: mark.box, radius: 5 / scale)
        }
        let isBoxShape = mark.tool == .rectangle || mark.tool == .ellipse || (mark.tool == .mosaic && mark.path == nil)
        guard isBoxShape, alreadySelected else { return [] }
        let edges = Edges.near(point, in: mark.box, radius: 8 / scale)
        let isCorner = !edges.intersection([.left, .right]).isEmpty && !edges.intersection([.top, .bottom]).isEmpty
        return isCorner ? edges : []
    }

    // MARK: - Mouse & Gesture Handling

    override func mouseMoved(with event: NSEvent) {
        let point = location(event)
        updateHover(at: point)
        let pixel = pixelPoint(point)
        if !codes.isEmpty {
            let overCode = codes.contains { $0.rect.contains(pixel) }
            (overCode ? NSCursor.pointingHand : .arrow).set()
        } else if let crop, !fixed, !Edges.near(pixel, in: crop, radius: 7 / scale).isEmpty {
            let edges = Edges.near(pixel, in: crop, radius: 7 / scale)
            (edges.intersection([.left, .right]).isEmpty ? NSCursor.resizeUpDown : .resizeLeftRight).set()
        } else if let crop, crop.contains(pixel), let hit = hitMark(at: pixel) {
            let edges = resizableEdges(for: hit, at: pixel, alreadySelected: selected == hit.id)
            if !edges.isEmpty {
                (edges.intersection([.left, .right]).isEmpty ? NSCursor.resizeUpDown : .resizeLeftRight).set()
            } else {
                NSCursor.openHand.set()
            }
        } else if box.tool == .text {
            NSCursor.iBeam.set()
        } else if crop == nil || box.tool != nil {
            NSCursor.crosshair.set()
        } else if let crop, !fixed, crop.contains(pixel) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !waiting else { return }
        window?.makeKey()
        if textInput != nil {
            commitText()
            return
        }
        window?.makeFirstResponder(self)
        let point = pixelPoint(location(event))
        if preview != nil && codes.isEmpty {
            closeResults()
            return
        }
        if !codes.isEmpty {
            if let code = codes.first(where: { $0.rect.expanded(4 / scale).contains(point) }) {
                showResult(.code(code))
            } else {
                closeResults()
            }
            return
        }
        guard let crop else {
            onBegin?()
            updateHover(at: location(event))
            gesture = .select(anchor: point.clamped(to: pixels), window: hover)
            syncOverlay()
            return
        }
        let edges = Edges.near(point, in: crop, radius: 5 / scale)
        if (spaceHeld || (box.tool == nil && !fixed && !crop.contains(point) && edges.isEmpty)) && !fixed {
            if spaceHeld {
                gesture = .reposition(rect: crop, anchor: point)
                hideTools()
            } else {
                gesture = .select(anchor: point.clamped(to: pixels), window: nil)
                hideTools()
            }
            syncOverlay()
            return
        }
        if !fixed && !edges.isEmpty && (box.tool == nil || !crop.contains(point)) {
            gesture = .resize(rect: crop, edges: edges)
            hideTools()
            return
        }
        guard crop.contains(point) else { return }
        if let hit = hitMark(at: point) {
            if event.clickCount == 2 && hit.tool == .text {
                editExistingText(hit)
                return
            }
            let wasSelected = selected == hit.id
            selected = hit.id
            let hitEdges = resizableEdges(for: hit, at: point, alreadySelected: wasSelected)
            gesture = .adjust(original: hit, anchor: point, edges: hitEdges)
            if hitEdges.isEmpty { NSCursor.closedHand.set() }
            return
        }
        selected = nil
        guard let tool = box.tool else {
            if !fixed {
                gesture = .reposition(rect: crop, anchor: point)
                hideTools()
                NSCursor.closedHand.set()
            }
            return
        }
        let mark = Mark(tool, box.style, at: point)
        if tool == .text {
            startText(mark)
        } else {
            gesture = .draw(mark)
            draft = mark
            syncDraft()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let gesture, !waiting else { return }
        let point = pixelPoint(location(event))
        let previousCrop = crop
        let hadDraft = draft != nil
        switch gesture {
        case .select(let anchor, _):
            let rect = CGRect(from: anchor, to: point.clamped(to: pixels)).integral
            if rect.width >= 2 && rect.height >= 2 { crop = rect }
        case .resize(let rect, let edges):
            crop = edges.resized(rect, to: point, inside: pixels)
        case .reposition(let rect, let anchor):
            crop = rect.offsetBy(dx: (point.x - anchor.x).rounded(), dy: (point.y - anchor.y).rounded())
                .clampedOrigin(in: pixels)
        case .draw(var mark):
            guard let crop else { return }
            let target = point.clamped(to: crop)
            if mark.path != nil && mark.end.distance(to: target) < 1.5 { return }
            mark.extend(to: target)
            self.gesture = .draw(mark)
            draft = mark
            syncDraft()
            return
        case .adjust(let mark, let anchor, let edges):
            guard let crop else { return }
            if edges.isEmpty {
                let shifted = mark.box.offsetBy(dx: point.x - anchor.x, dy: point.y - anchor.y)
                    .clampedOrigin(in: crop)
                draft = mark.moved(by: CGSize(width: shifted.minX - mark.box.minX,
                                             height: shifted.minY - mark.box.minY))
            } else {
                let rect = edges.resized(mark.box, to: point, inside: crop)
                guard !rect.isEmpty else { return }
                var resized = mark
                resized.start = rect.origin
                resized.end = CGPoint(x: rect.maxX, y: rect.maxY)
                draft = resized
            }
            if !hadDraft { syncCommittedMarks() }
            syncDraft()
            syncOverlay()
            return
        }
        if crop != previousCrop { syncOverlay() }
    }

    override func mouseUp(with event: NSEvent) {
        guard let gesture else { return }
        defer {
            self.gesture = nil
            draft = nil
            hover = nil
            syncDraft()
            syncOverlay()
            showTools()
        }
        switch gesture {
        case .select(let anchor, let target):
            let point = pixelPoint(location(event))
            if point.distance(to: anchor) * scale < 3 {
                crop = target ?? (crop == nil ? pixels : crop)
            } else {
                let rect = CGRect(from: anchor, to: point.clamped(to: pixels)).integral
                if !rect.isEmpty { crop = rect }
            }
        case .adjust(let mark, _, let edges):
            NSCursor.openHand.set()
            if draft != nil {
                let updated = visibleMarks
                draft = nil
                self.gesture = nil
                history.commit(updated)
            } else if mark.automatic && edges.isEmpty {
                deleteSelection()
            }
        case .draw(let mark):
            if mark.path != nil || (mark.start.distance(to: mark.end) >= 2 &&
                                    (!mark.box.isEmpty || mark.tool == .arrow)) {
                history.commit(history.marks + [mark])
            }
        case .resize, .reposition:
            break
        }
    }

    func deleteSelection() {
        guard let selected else { return }
        history.commit(history.marks.filter { $0.id != selected })
        self.selected = nil
    }
}
