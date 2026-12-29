import AppKit
import QuartzCore

/// Non-interactive container hosting all GPU canvas layers underneath HUD subviews.
final class CanvasHostView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Lightweight transparent view that renders ONLY annotation marks (never the base screenshot).
@MainActor
final class MarksLayerView: NSView {
    let renderer: Renderer
    let scale: CGFloat
    var marks: [Mark] = []
    var cropRect: CGRect?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(frame: CGRect, renderer: Renderer, scale: CGFloat) {
        self.renderer = renderer
        self.scale = scale
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func draw(_ dirtyRect: NSRect) {
        guard !marks.isEmpty, let cropRect,
              let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        context.clip(to: cropRect)
        renderer.draw(marks, in: context)
        context.restoreGState()
    }
}

/// GPU-accelerated CoreAnimation layer pipeline for zero-latency 120Hz editing.
/// The 4K/5K screenshot lives once in `baseLayer.contents` on the GPU and is NEVER
/// re-blitted on the CPU during window hover, crop dragging, resizing, or vector drawing.
@MainActor
final class EditorCanvasPipeline {
    let hostView: CanvasHostView
    private let baseLayer = CALayer()
    let committedMarksView: MarksLayerView
    private let draftContainer = CALayer()
    private let draftShapeLayer = CAShapeLayer()
    private let draftMosaicView: MarksLayerView
    private let dimLayer = CAShapeLayer()
    private let cyanTintLayer = CALayer()
    private let borderHaloLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let handleLayers: [CALayer]
    private let selectedHaloLayer = CAShapeLayer()
    private let selectedDashLayer = CAShapeLayer()
    private let codesHaloLayer = CAShapeLayer()
    private let codesLayer = CAShapeLayer()
    private let sizeBadgeLayer = CALayer()
    private let sizeTextLayer = CATextLayer()

    private var imageFrame: CGRect
    private let scale: CGFloat
    private let fixed: Bool
    private let backingScale: CGFloat
    private var lastBadgeText: String?
    private var lastDraftDirtyRect: CGRect?

    init(bounds: CGRect, imageFrame: CGRect, renderer: Renderer, scale: CGFloat,
         fixed: Bool, dimming: Int, backingScale: CGFloat) {
        self.imageFrame = imageFrame
        self.scale = scale
        self.fixed = fixed
        self.backingScale = backingScale

        hostView = CanvasHostView(frame: bounds)
        hostView.wantsLayer = true
        let root = hostView.layer!
        root.backgroundColor = NSColor(rgb: 0x11151F).cgColor
        root.contentsScale = backingScale

        // 1. GPU-resident base screenshot (uploaded once, 0 ms per frame thereafter)
        baseLayer.frame = imageFrame
        baseLayer.contents = renderer.image
        baseLayer.contentsGravity = .resize
        baseLayer.contentsScale = backingScale
        baseLayer.minificationFilter = fixed ? .trilinear : .nearest
        baseLayer.magnificationFilter = .nearest
        if fixed {
            baseLayer.shadowColor = NSColor.black.cgColor
            baseLayer.shadowOpacity = 0.45
            baseLayer.shadowRadius = 24
            baseLayer.shadowOffset = CGSize(width: 0, height: 10)
            baseLayer.shadowPath = CGPath(rect: CGRect(origin: .zero, size: imageFrame.size), transform: nil)
        }
        root.addSublayer(baseLayer)

        // 2. Committed marks (transparent layer, only redrawn on commit/undo/redo)
        committedMarksView = MarksLayerView(frame: imageFrame, renderer: renderer, scale: scale)
        hostView.addSubview(committedMarksView)

        // 3. Draft mosaic view (only visible during active mosaic drag)
        draftMosaicView = MarksLayerView(frame: imageFrame, renderer: renderer, scale: scale)
        draftMosaicView.isHidden = true
        hostView.addSubview(draftMosaicView)

        // 4. Draft vector GPU shape layer (instant 0.005 ms updates during rect/ellipse/arrow/pen/mask drag)
        draftContainer.frame = imageFrame
        draftContainer.masksToBounds = true
        draftShapeLayer.frame = CGRect(origin: .zero, size: imageFrame.size)
        draftShapeLayer.contentsScale = backingScale
        draftShapeLayer.lineCap = .round
        draftShapeLayer.lineJoin = .round
        draftContainer.addSublayer(draftShapeLayer)
        root.addSublayer(draftContainer)

        // 5. GPU even-odd dim overlay
        dimLayer.frame = bounds
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = NSColor.black.withAlphaComponent(CGFloat(dimming) / 100).cgColor
        dimLayer.isHidden = fixed
        root.addSublayer(dimLayer)

        // 6. Active drag cyan tint
        cyanTintLayer.backgroundColor = NSColor.cyanHint.withAlphaComponent(0.08).cgColor
        cyanTintLayer.isHidden = true
        root.addSublayer(cyanTintLayer)

        // 7. Dual-stroke selection border
        borderHaloLayer.frame = bounds
        borderHaloLayer.fillColor = nil
        borderHaloLayer.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        borderHaloLayer.lineWidth = 2.5
        root.addSublayer(borderHaloLayer)

        borderLayer.frame = bounds
        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.brand.cgColor
        borderLayer.lineWidth = 1.5
        root.addSublayer(borderLayer)

        // 8. Eight circular resize handles with cached GPU shadowPath
        let handleShadow = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)
        handleLayers = (0..<8).map { _ in
            let handle = CALayer()
            handle.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            handle.cornerRadius = 4
            handle.backgroundColor = NSColor.white.cgColor
            handle.borderWidth = 1.6
            handle.borderColor = NSColor.brand.cgColor
            handle.shadowColor = NSColor.black.cgColor
            handle.shadowOpacity = 0.30
            handle.shadowRadius = 2.5
            handle.shadowOffset = CGSize(width: 0, height: 1)
            handle.shadowPath = handleShadow
            handle.contentsScale = backingScale
            handle.isHidden = true
            root.addSublayer(handle)
            return handle
        }

        // 9. Selected annotation dashed outline
        selectedHaloLayer.frame = bounds
        selectedHaloLayer.fillColor = nil
        selectedHaloLayer.strokeColor = NSColor.white.cgColor
        selectedHaloLayer.lineWidth = 2.0
        selectedHaloLayer.isHidden = true
        root.addSublayer(selectedHaloLayer)

        selectedDashLayer.frame = bounds
        selectedDashLayer.fillColor = nil
        selectedDashLayer.strokeColor = NSColor.brand.cgColor
        selectedDashLayer.lineWidth = 1.5
        selectedDashLayer.lineDashPattern = [4, 3]
        selectedDashLayer.isHidden = true
        root.addSublayer(selectedDashLayer)

        // 10. QR code highlight overlays
        codesHaloLayer.frame = bounds
        codesHaloLayer.fillColor = nil
        codesHaloLayer.strokeColor = NSColor.ink.cgColor
        codesHaloLayer.lineWidth = 5.0
        codesHaloLayer.isHidden = true
        root.addSublayer(codesHaloLayer)

        codesLayer.frame = bounds
        codesLayer.fillColor = nil
        codesLayer.strokeColor = NSColor.marker.cgColor
        codesLayer.lineWidth = 3.0
        codesLayer.isHidden = true
        root.addSublayer(codesLayer)

        // 11. GPU frosted dimension badge
        sizeBadgeLayer.backgroundColor = NSColor(rgb: 0x0F1524).withAlphaComponent(0.86).cgColor
        sizeBadgeLayer.cornerRadius = 7
        sizeBadgeLayer.borderWidth = 0.75
        sizeBadgeLayer.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        sizeBadgeLayer.shadowColor = NSColor.black.cgColor
        sizeBadgeLayer.shadowOpacity = 0.30
        sizeBadgeLayer.shadowRadius = 6
        sizeBadgeLayer.shadowOffset = CGSize(width: 0, height: 2)
        sizeBadgeLayer.contentsScale = backingScale
        sizeBadgeLayer.isHidden = true

        sizeTextLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        sizeTextLayer.fontSize = 11.5
        sizeTextLayer.foregroundColor = NSColor.white.withAlphaComponent(0.95).cgColor
        sizeTextLayer.contentsScale = backingScale
        sizeTextLayer.alignmentMode = .center
        sizeBadgeLayer.addSublayer(sizeTextLayer)
        root.addSublayer(sizeBadgeLayer)
    }

    /// Scrolls a tall image. Nothing is redrawn, the layers only change position.
    func moveImage(to frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        imageFrame = frame
        baseLayer.frame = frame
        committedMarksView.frame = frame
        draftMosaicView.frame = frame
    }

    /// Re-renders committed marks only when history or hidden-mark selection changes.
    func updateCommittedMarks(_ marks: [Mark], excluding hiddenID: UUID?, crop: CGRect?) {
        let filtered = hiddenID == nil ? marks : marks.filter { $0.id != hiddenID }
        committedMarksView.marks = filtered
        committedMarksView.cropRect = crop
        committedMarksView.needsDisplay = true
    }

    /// Updates live draft annotation at 120Hz via GPU CAShapeLayer (or tiny mosaic dirty rect).
    func updateDraft(_ draft: Mark?, crop: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let draft, let crop else {
            draftShapeLayer.path = nil
            draftShapeLayer.isHidden = true
            if !draftMosaicView.isHidden {
                draftMosaicView.marks = []
                draftMosaicView.isHidden = true
                lastDraftDirtyRect = nil
            }
            return
        }

        // Clip draft container to crop in view space
        let clipInImage = CGRect(x: crop.minX * scale, y: crop.minY * scale,
                                 width: crop.width * scale, height: crop.height * scale)
        draftContainer.frame = clipInImage.offsetBy(dx: imageFrame.minX, dy: imageFrame.minY)
        draftShapeLayer.frame = CGRect(x: -clipInImage.minX, y: -clipInImage.minY,
                                       width: imageFrame.width, height: imageFrame.height)

        if draft.tool == .mosaic || draft.tool == .text {
            draftShapeLayer.isHidden = true
            draftMosaicView.marks = [draft]
            draftMosaicView.cropRect = crop
            draftMosaicView.isHidden = false
            let dirty = CGRect(x: draft.paintBounds.minX * scale, y: draft.paintBounds.minY * scale,
                               width: draft.paintBounds.width * scale, height: draft.paintBounds.height * scale)
                .expanded(8)
            let invalid = lastDraftDirtyRect.map { $0.union(dirty) } ?? dirty
            lastDraftDirtyRect = dirty
            draftMosaicView.setNeedsDisplay(invalid)
            return
        }

        if !draftMosaicView.isHidden {
            draftMosaicView.marks = []
            draftMosaicView.isHidden = true
        }
        draftShapeLayer.isHidden = false
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        let color = draft.tool == .mask ? NSColor.ink.cgColor : NSColor(rgb: draft.style.color).cgColor

        switch draft.tool {
        case .rectangle:
            let box = draft.box
            let path: CGPath
            if !draft.style.filled && min(box.width, box.height) >= 16 {
                let radius = min(max(3, draft.style.width * 0.9), min(box.width, box.height) * 0.16)
                path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: &transform)
            } else {
                path = CGPath(rect: box, transform: &transform)
            }
            draftShapeLayer.path = path
            draftShapeLayer.fillColor = draft.style.filled ? color : nil
            draftShapeLayer.strokeColor = color
            draftShapeLayer.lineWidth = draft.style.width * scale
        case .ellipse:
            draftShapeLayer.path = CGPath(ellipseIn: draft.box, transform: &transform)
            draftShapeLayer.fillColor = draft.style.filled ? color : nil
            draftShapeLayer.strokeColor = color
            draftShapeLayer.lineWidth = draft.style.width * scale
        case .arrow:
            draftShapeLayer.path = Renderer.arrowPath(from: draft.start, to: draft.end,
                                                      width: draft.style.width)?.copy(using: &transform)
            draftShapeLayer.fillColor = color
            draftShapeLayer.strokeColor = nil
            draftShapeLayer.lineWidth = 0
        case .pen:
            draftShapeLayer.path = draft.path?.copy(using: &transform)
            draftShapeLayer.fillColor = nil
            draftShapeLayer.strokeColor = color
            draftShapeLayer.lineWidth = draft.style.width * scale
        case .mask:
            draftShapeLayer.path = draft.angle == 0 ? CGPath(rect: draft.box.integral, transform: &transform)
                : draft.region.path.copy(using: &transform)
            draftShapeLayer.fillColor = color
            draftShapeLayer.strokeColor = nil
            draftShapeLayer.lineWidth = 0
        case .mosaic, .text:
            break
        }
    }

    /// Updates selection dim mask, border, handles, cyan tint, badge, selected outline, and QR boxes on GPU.
    func updateOverlay(bounds: CGRect,
                       crop: CGRect?,
                       hover: CGRect?,
                       isSelecting: Bool,
                       displayOptions: Options,
                       selectedMark: Mark?,
                       codes: [CodeResult]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let target = crop ?? hover
        if !fixed {
            let dimPath = CGMutablePath()
            dimPath.addRect(bounds)
            if let target {
                dimPath.addRect(viewRect(target))
            }
            dimLayer.path = dimPath
            dimLayer.isHidden = false
        } else {
            dimLayer.isHidden = true
        }

        if let target, codes.isEmpty {
            let area = viewRect(target)
            let borderPath = CGPath(rect: area.expanded(1), transform: nil)
            borderHaloLayer.path = borderPath
            borderLayer.path = borderPath
            borderHaloLayer.isHidden = false
            borderLayer.isHidden = false

            let active = crop != nil && !fixed
            cyanTintLayer.isHidden = !(active && isSelecting)
            if active && isSelecting {
                cyanTintLayer.frame = area
            }

            if active {
                let points: [CGPoint] = [
                    CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.midX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                    CGPoint(x: area.minX, y: area.midY),                                       CGPoint(x: area.maxX, y: area.midY),
                    CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.midX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)
                ]
                for (handle, pt) in zip(handleLayers, points) {
                    handle.position = pt
                    handle.isHidden = false
                }
            } else {
                for handle in handleLayers { handle.isHidden = true }
            }

            updateSizeBadge(target: target, area: area, bounds: bounds, displayOptions: displayOptions)
        } else {
            borderHaloLayer.isHidden = true
            borderLayer.isHidden = true
            cyanTintLayer.isHidden = true
            sizeBadgeLayer.isHidden = true
            for handle in handleLayers { handle.isHidden = true }
        }

        if let mark = selectedMark, let crop, codes.isEmpty {
            let path: CGPath
            if mark.angle == 0 {
                path = CGPath(rect: viewRect(mark.paintBounds).expanded(2).intersection(viewRect(crop)), transform: nil)
            } else {
                var region = mark.region
                region.rect = viewRect(region.rect)
                path = region.expanded(2).path
            }
            selectedHaloLayer.path = path
            selectedDashLayer.path = path
            selectedHaloLayer.isHidden = false
            selectedDashLayer.isHidden = false
        } else {
            selectedHaloLayer.isHidden = true
            selectedDashLayer.isHidden = true
        }

        if !codes.isEmpty {
            let codePath = CGMutablePath()
            for code in codes {
                codePath.addRect(viewRect(code.rect).expanded(4))
            }
            codesHaloLayer.path = codePath
            codesLayer.path = codePath
            codesHaloLayer.isHidden = false
            codesLayer.isHidden = false
        } else {
            codesHaloLayer.isHidden = true
            codesLayer.isHidden = true
        }
    }

    private func updateSizeBadge(target: CGRect, area: CGRect, bounds: CGRect, displayOptions: Options) {
        guard let label = displayOptions.measurement(target, scale: scale) else {
            sizeBadgeLayer.isHidden = true
            return
        }
        let width: CGFloat
        if label != lastBadgeText {
            lastBadgeText = label
            sizeTextLayer.string = label
            let measured = (label as NSString).size(withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
            ])
            width = ceil(measured.width) + 20
            sizeBadgeLayer.bounds = CGRect(x: 0, y: 0, width: width, height: 24)
            sizeBadgeLayer.shadowPath = CGPath(roundedRect: sizeBadgeLayer.bounds, cornerWidth: 7, cornerHeight: 7, transform: nil)
            sizeTextLayer.frame = CGRect(x: 0, y: (24 - ceil(measured.height)) / 2, width: width, height: ceil(measured.height))
        } else {
            width = sizeBadgeLayer.bounds.width
        }
        let y = area.minY >= 38 ? area.minY - 34 : area.minY + 10
        let frame = CGRect(x: area.minX, y: y, width: width, height: 24).clampedOrigin(in: bounds.expanded(-8))
        sizeBadgeLayer.frame = frame
        sizeBadgeLayer.isHidden = false
    }

    private func viewRect(_ rect: CGRect) -> CGRect {
        CGRect(x: imageFrame.minX + rect.minX * scale,
               y: imageFrame.minY + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }
}
