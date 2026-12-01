import AppKit
import Metal

extension Engine {
    func thumbnail(_ id: UUID, deliver: @escaping (NSImage) -> Void) {
        let size = CGSize(width: 64, height: 64)
        thumbnailCGImage(id) { img in
            deliver(NSImage(cgImage: img, size: size))
        }
    }
}

private let layerPasteboard = NSPasteboard.PasteboardType("studio.inkstone.local-layer")

final class LayerRow: Plane, NSDraggingSource {
    let id: UUID, depth: Int
    unowned let panel: Inspector
    var thumb: NSImage?, start: CGPoint?, dropPosition: Int?
    var maskThumb: NSImage?
    var maskThumbVersion: UUID?
    private var hover = false
    private var tracking: NSTrackingArea?
    var engine: Engine { panel.studio.engine }

    init(_ id: UUID, _ depth: Int, _ panel: Inspector) {
        self.id = id
        self.depth = depth
        self.panel = panel
        super.init(.clear)
        registerForDraggedTypes([layerPasteboard])
        toolTip = "双击改名 · 拖动排序 · Control 点缩略图载入像素"
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel(engine.doc.layers[id]?.info.name)
        setAccessibilitySelected(engine.doc.active == id)
        setAccessibilityHelp("按空格选择图层，使用图层菜单管理内容")
        focusRingType = .default
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 6, dy: 2) }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hover = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
        engine.active(id)
        return true
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 49 || e.keyCode == 36 {
            _ = accessibilityPerformPress()
            return
        }
        if [125, 126].contains(e.keyCode), let idx = panel.rows.firstIndex(where: { $0 === self }) {
            let next = clamp(idx + (e.keyCode == 125 ? 1 : -1), 0, panel.rows.count - 1)
            let id = panel.rows[next].id
            engine.active(id)
            window?.makeFirstResponder(panel.rows.first(where: { $0.id == id }))
            return
        }
        super.keyDown(with: e)
    }

    var eyeBox: CGRect { CGRect(x: 18, y: 12, width: 16, height: 14) }
    var eyeHitBox: CGRect { CGRect(x: 0, y: 0, width: 37, height: bounds.height) }
    var thumbBox: CGRect { CGRect(x: 52 + CGFloat(min(depth, 6)) * 12, y: 5, width: 32, height: 28) }
    var chevronBox: CGRect { CGRect(x: thumbBox.minX - 13, y: 12, width: 10, height: 14) }
    var chevronHitBox: CGRect {
        let maxX = engine.doc.layers[id]?.layerMask == nil ? thumbBox.maxX : thumbBox.minX
        return CGRect(x: eyeHitBox.maxX, y: 0, width: max(0, maxX - eyeHitBox.maxX), height: bounds.height)
    }

    var maskBox: CGRect { thumbBox.offsetBy(dx: thumbBox.width + 5, dy: 0) }

    override func viewWillDraw() {
        super.viewWillDraw()
        if !visibleRect.isEmpty { panel.requestThumbnail(for: self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let l = engine.doc.layers[id]?.info else { return }
        let isActive = id == engine.doc.active
        let pill = bounds.insetBy(dx: 6, dy: 2)

        if isActive {
            Theme.selected.setFill()
            let path = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.28).setStroke()
            path.lineWidth = 0.75
            path.stroke()

            Theme.accent.setFill()
            NSBezierPath(
                roundedRect: CGRect(x: pill.minX + 2.5, y: pill.minY + 7, width: 2.5, height: max(8, pill.height - 14)),
                xRadius: 1.25,
                yRadius: 1.25
            ).fill()
        } else if hover {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        }

        func icon(_ n: String, _ r: CGRect, _ color: NSColor = Theme.secondary, weight: NSFont.Weight = .medium) {
            guard let img = symbol(n, 11.5, weight: weight)?.tinted(color) else { return }
            let sz = img.size
            let drawRect = CGRect(x: r.midX - sz.width * 0.5, y: r.midY - sz.height * 0.5, width: sz.width, height: sz.height)
            img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        icon(
            l.visible ? "eye" : "eye.slash",
            eyeBox,
            l.visible ? Theme.secondary : Theme.muted
        )

        let box = thumbBox
        if l.kind == .group {
            icon(
                panel.folded.contains(id) ? "chevron.right" : "chevron.down",
                chevronBox
            )
            icon("folder.fill", CGRect(x: box.minX + 4, y: 10, width: 24, height: 18), Theme.accent)
        } else {
            NSGraphicsContext.saveGraphicsState()
            let roundedThumb = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            roundedThumb.addClip()
            Theme.line.withAlphaComponent(0.4).setFill()
            box.fill()
            for y in 0..<6 {
                for x in 0..<7 where (x + y) % 2 == 0 {
                    Theme.panel.setFill()
                    CGRect(x: box.minX + CGFloat(x) * 5, y: box.minY + CGFloat(y) * 5, width: 5, height: 5).fill()
                }
            }
            thumb?.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()

            let border = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            NSColor.labelColor.withAlphaComponent(0.16).setStroke()
            border.lineWidth = 0.75
            border.stroke()
        }

        let plane = engine.doc.layers[id]?.layerMask
        if let plane {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: maskBox, xRadius: 4, yRadius: 4).addClip()
            NSColor(white: CGFloat(plane.background) / 255, alpha: 1).setFill()
            maskBox.fill()
            maskThumb?.draw(in: maskBox, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if !plane.enabled {
                let slash = NSBezierPath()
                slash.move(to: CGPoint(x: maskBox.minX, y: maskBox.maxY))
                slash.line(to: CGPoint(x: maskBox.maxX, y: maskBox.minY))
                NSColor.systemRed.setStroke()
                slash.lineWidth = 2
                slash.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
            if isActive {
                let activeBox = engine.doc.editingMask ? maskBox : box
                let ring = NSBezierPath(roundedRect: activeBox.insetBy(dx: -1, dy: -1), xRadius: 5, yRadius: 5)
                Theme.accent.setStroke()
                ring.lineWidth = 2
                ring.stroke()
            }
        }
        var right = pill.maxX - 8
        if l.alphaLock || l.kind == .paper {
            right -= 13
            icon("lock.fill", CGRect(x: right, y: 13, width: 11, height: 12), Theme.muted)
        }
        if l.clipped {
            right -= 15
            icon("arrow.turn.down.right", CGRect(x: right, y: 13, width: 12, height: 12), Theme.accent)
        }

        var subtitleParts: [String] = []
        if let plane, !plane.enabled { subtitleParts.append("蒙版已停用") }
        else if plane != nil && isActive && engine.doc.editingMask { subtitleParts.append("正在编辑蒙版") }
        if l.blend != .normal { subtitleParts.append(l.blend.title) }
        let pct = Int((l.opacity * 100).rounded())
        if pct < 100 { subtitleParts.append("\(pct)%") }
        let subtitle = subtitleParts.joined(separator: " · ")

        let textX = (plane == nil ? box.maxX : maskBox.maxX) + 9
        let textW = max(5, right - textX - 6)
        let titleAtt: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: isActive ? .semibold : .regular),
            .foregroundColor: l.visible ? Theme.text : Theme.muted,
        ]
        if subtitle.isEmpty {
            (l.name as NSString).draw(
                in: CGRect(x: textX, y: 11, width: textW, height: 16),
                withAttributes: titleAtt
            )
        } else {
            (l.name as NSString).draw(
                in: CGRect(x: textX, y: 5, width: textW, height: 15),
                withAttributes: titleAtt
            )
            let subAtt: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                .foregroundColor: Theme.secondary,
            ]
            (subtitle as NSString).draw(
                in: CGRect(x: textX, y: 21, width: textW, height: 13),
                withAttributes: subAtt
            )
        }

        if let pos = dropPosition {
            Theme.accent.setFill()
            if pos == 0 {
                let p = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
                Theme.accent.setStroke()
                p.lineWidth = 1.5
                p.stroke()
            } else {
                CGRect(x: 8, y: pos > 0 ? 0 : bounds.height - 2, width: bounds.width - 16, height: 2).fill()
            }
        }
    }

    func click(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if engine.doc.layers[id]?.layerMask != nil, maskBox.insetBy(dx: -2, dy: 0).contains(p) {
            let flags = e.modifierFlags
            if flags.contains(.command) || flags.contains(.control) {
                let op: MaskOp = flags.contains([.shift, .option]) ? .intersect :
                    flags.contains(.option) ? .subtract : flags.contains(.shift) ? .add : .replace
                engine.selectLayerMask(id, op: op)
            } else {
                engine.active(id, mask: true)
                if flags.contains(.option) { engine.toggleMaskPreview() }
                else if flags.contains(.shift) { engine.toggleLayerMask() }
            }
            return
        }
        if (e.modifierFlags.contains(.control) || e.modifierFlags.contains(.command))
            && thumbBox.insetBy(dx: -2, dy: 0).contains(p)
        {
            engine.selectAlpha(id, e.modifierFlags.contains(.shift) ? .add : .replace)
            return
        }
        if p.x < eyeHitBox.maxX {
            engine.attribute(id, "图层可见性") { $0.visible.toggle() }
            return
        }
        if engine.doc.layers[id]?.info.kind == .group && p.x >= eyeHitBox.maxX
            && p.x <= (engine.doc.layers[id]?.layerMask == nil ? thumbBox.maxX : thumbBox.minX)
        {
            panel.toggleFold(id)
            return
        }
        if e.clickCount == 2 {
            panel.studio.rename(id)
            return
        }
        start = p
    }

    override func mouseDown(with e: NSEvent) { click(e) }
    override func mouseUp(with e: NSEvent) {
        if start != nil {
            start = nil
            engine.active(id)
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        let point = convert(e.locationInWindow, from: nil)
        let onMask = engine.doc.layers[id]?.layerMask != nil && maskBox.contains(point)
        if e.modifierFlags.contains(.control), onMask || thumbBox.insetBy(dx: -2, dy: 0).contains(point)
        {
            click(e)
            return
        }
        engine.active(id, mask: onMask)
        NSMenu.popUpContextMenu(
            onMask ? panel.studio.layerMaskMenu() : panel.studio.layerMenu(), with: e, for: panel.rows.first(where: { $0.id == id }) ?? self)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let start, start.distance(convert(e.locationInWindow, from: nil)) > 3 else { return }
        self.start = nil
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: layerPasteboard)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let img = NSImage(size: bounds.size, flipped: true) { r in
            Theme.raised.setFill()
            r.fill()
            self.draw(r)
            return true
        }
        drag.setDraggingFrame(bounds, contents: img)
        beginDraggingSession(with: [drag], event: e, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation
    { .move }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let s = sender.draggingPasteboard.string(forType: layerPasteboard), let from = UUID(uuidString: s),
            from != id, !engine.doc.descendants(from).contains(id)
        else { return [] }
        let y = convert(sender.draggingLocation, from: nil).y
        dropPosition =
            engine.doc.layers[id]?.info.kind == .group && y > 8 && y < bounds.height - 8 ? 0 : (y < bounds.midY ? 1 : -1)
        needsDisplay = true
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropPosition = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let s = sender.draggingPasteboard.string(forType: layerPasteboard), let from = UUID(uuidString: s),
            let pos = dropPosition
        else { return false }
        dropPosition = nil
        if pos == 0 {
            panel.folded.remove(id)
            engine.moveLayer(from, into: id, at: engine.doc.children(id).count)
        } else {
            let p = engine.doc.parent(of: id)
            let list = engine.doc.children(p)
            engine.moveLayer(from, into: p, at: (list.firstIndex(of: id) ?? 0) + (pos > 0 ? 1 : 0))
        }
        return true
    }
}

final class LayerOpacitySlider: NSSlider {
    var beginTracking: (() -> Void)?
    var finishTracking: (() -> Void)?
    private(set) var trackingDrag = false

    override func mouseDown(with event: NSEvent) {
        beginTracking?()
        trackingDrag = true
        super.mouseDown(with: event)
        trackingDrag = false
        finishTracking?()
    }
}

private final class ToolOptionRows: Plane {
    init() { super.init(.clear) }
    required init?(coder: NSCoder) { fatalError() }

    private func height(of view: NSView) -> CGFloat {
        if view is Metric { return 32 }
        if view is NSTextField { return 36 }
        return 28
    }

    var preferredHeight: CGFloat {
        subviews.reduce(12) { $0 + height(of: $1) + 8 }
    }

    override func layout() {
        super.layout()
        let width = max(1, bounds.width - 28)
        var y: CGFloat = 10
        for view in subviews {
            let h = height(of: view)
            view.frame = CGRect(x: 14, y: y, width: width, height: h)
            y += h + 8
        }
    }
}

final class InspectorSectionsSplit: NSSplitView {
    private(set) var trackingDivider = false
    override func mouseDown(with event: NSEvent) {
        trackingDivider = true
        defer { trackingDivider = false }
        super.mouseDown(with: event)
    }
}

final class Inspector: Plane, NSSplitViewDelegate, NSMenuDelegate {
    private static let brushPreviewQueue = DispatchQueue(label: "com.inkstone.brush-preview", qos: .userInitiated)
    private struct ToolOptionsLayout: Equatable {
        let tool: Tool
        let showsSmudgeDrag: Bool
    }

    unowned let studio: Studio
    let fallbackSurface: VisualSurface?
    private let leftBorder = Plane(Theme.line)
    let split = InspectorSectionsSplit()

    private let topHost = Plane()
    private let bottomHost = Plane()
    private let tabDivider = Plane(Theme.line)
    let sectionHeaderView = InspectorModule()
    private let colorHeading = Theme.label("颜色", 12.5, .semibold)

    let tabControl: NSSegmentedControl
    let picker: ColorStudioView
    let colorScroll = NSScrollView()
    let gradientScroll = NSScrollView()
    let gradientPanel: GradientPanel
    let toolScroll = NSScrollView()
    private let gradientDoc = Plane(.clear)
    private let gradientOptions = ToolOptionRows()
    private let toolOptions = ToolOptionRows()
    private var toolOptionsLayout: ToolOptionsLayout?
    private var toolOptionUpdates = [() -> Void]()
    private let colorBody = InspectorModule()
    private let parameterBody = InspectorModule()
    private let strokeOptBody = InspectorModule()
    private let layerBody = InspectorModule()
    let library: BrushLibraryView
    let lowerTabs = NSSegmentedControl(labels: ["图层", "笔刷库"], trackingMode: .selectOne, target: nil, action: nil)
    private var topGrip: PanelGrip!
    private var bottomGrip: PanelGrip!
    private var topReturn: ActionButton!
    private var bottomReturn: ActionButton!
    private var topKind: StudioPanel? {
        if tabControl.selectedSegment == 0 { return .color }
        if tabControl.selectedSegment == 2 && studio.tool.isBrushStroke { return .strokeOptimization }
        return studio.tool.isBrushStroke ? .parameters : nil
    }
    private var lowerKind: StudioPanel { studio.workspaceState.showsLibrary ? .library : .layers }

    private let brushHeader = Plane()
    private let presetName = Theme.label("", 12, .semibold)
    private let brushMiniBox = Plane(.clear)
    private let brushMiniPreview = NSImageView()
    private var brushPresetsToggle: ActionButton!
    let brushScroll = NSScrollView()
    let brushParamsView: BrushParametersView
    let strokeOptScroll = NSScrollView()
    let strokeOptView: StrokeOptimizationView

    let layerList = Plane()
    let scroll = NSScrollView()
    let blend = NSPopUpButton(frame: .zero, pullsDown: false)
    let alpha: LayerOpacitySlider
    let alphaText = Theme.label("100%", 11, .medium, color: Theme.secondary)
    let opacityLabel = Theme.label("不透明度", 11, .medium, color: Theme.secondary)
    let actionDivider = Plane(Theme.line)

    var rows = [LayerRow]()
    var actions = [ActionButton]()
    var folded = Set<UUID>() { didSet { studio.workspaceState.foldedLayers = folded } }
    var thumbs = [UUID: NSImage]()
    var thumbVersions = [UUID: UUID]()
    private var thumbnailColorSpace: CanvasColorSpace?
    var pendingThumbs = [UUID: UUID]()
    var opacityStart: Snapshot?
    private var blendPreviewLayer: UUID?
    var moreButton: ActionButton!

    private var adjustingSplit = false
    private var rawMiniPreview: NSImage?
    private var miniPreviewKey: BrushPreviewKey?
    private var miniPreviewTask: DispatchWorkItem?
    private let titlebarSafeTop: CGFloat = 10
    private var accessibilityObserver: NSObjectProtocol?

    init(_ studio: Studio) {
        self.studio = studio
        if #available(macOS 26.0, *) {
            // The split view already supplies the inspector's edge-to-edge glass.
            fallbackSurface = nil
        } else {
            fallbackSurface = VisualSurface(material: .sidebar, blendingMode: .behindWindow)
        }
        library = BrushLibraryView(studio)
        picker = ColorStudioView(studio, showsTitle: false)
        brushParamsView = BrushParametersView(studio)
        strokeOptView = StrokeOptimizationView(studio)
        gradientPanel = GradientPanel(studio)
        alpha = LayerOpacitySlider(value: 100, minValue: 0, maxValue: 100, target: nil, action: nil)
        tabControl = NSSegmentedControl(
            labels: ["颜色", "笔刷"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        super.init(.clear)
        wantsLayer = true
        layer?.cornerRadius = 0
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0

        leftBorder.isHidden = true

        if let fallbackSurface { addSubview(fallbackSurface) }
        addSubview(split)
        addSubview(leftBorder)

        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        split.addArrangedSubview(topHost)
        split.addArrangedSubview(bottomHost)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        Theme.configureSegments(tabControl)
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged)
        tabControl.setAccessibilityLabel("检查器选项卡")
        sectionHeaderView.frame.size = CGSize(width: 80, height: 24)
        tabControl.frame = sectionHeaderView.bounds
        tabControl.autoresizingMask = [.width, .height]
        sectionHeaderView.addSubview(tabControl)
        colorHeading.frame = CGRect(x: 0, y: 3, width: 80, height: 18)
        colorHeading.autoresizingMask = [.width]
        colorHeading.isHidden = true
        sectionHeaderView.addSubview(colorHeading)
        topHost.addSubview(sectionHeaderView)
        topHost.addSubview(tabDivider)
        topHost.addSubview(colorBody)
        topHost.addSubview(parameterBody)
        topHost.addSubview(strokeOptBody)
        bottomHost.addSubview(layerBody)
        bottomHost.addSubview(library)
        topGrip = PanelGrip(studio) { [weak self] in self?.topKind }
        bottomGrip = PanelGrip(studio) { [weak self] in self?.lowerKind }
        sectionHeaderView.addSubview(topGrip)
        sectionHeaderView.onLayout = { [weak self] in
            guard let self else { return }
            let w = self.sectionHeaderView.bounds.width
            self.tabControl.frame = CGRect(x: 0, y: 0, width: max(20, w - (self.topGrip.isHidden ? 0 : 29)), height: 24)
            self.topGrip.frame = CGRect(x: w - 25, y: 0, width: 25, height: 24)
        }
        bottomHost.addSubview(bottomGrip)
        Theme.configureSegments(lowerTabs)
        lowerTabs.target = self
        lowerTabs.action = #selector(lowerChanged)
        lowerTabs.setAccessibilityLabel("图层和笔刷库")
        bottomHost.addSubview(lowerTabs)
        topReturn = ActionButton("rectangle.righthalf.inset.filled", "收回面板", tip: "将悬浮面板收回侧边栏") { [weak self] in
            if let self, let kind = self.topKind { self.studio.panels.dock(kind) }
        }
        bottomReturn = ActionButton("rectangle.righthalf.inset.filled", "收回面板", tip: "将悬浮面板收回侧边栏") { [weak self] in
            if let self { self.studio.panels.dock(self.lowerKind) }
        }
        topHost.addSubview(topReturn)
        bottomHost.addSubview(bottomReturn)

        colorScroll.drawsBackground = false
        colorScroll.borderType = .noBorder
        colorScroll.hasVerticalScroller = true
        colorScroll.autohidesScrollers = true
        colorScroll.scrollerStyle = .overlay
        colorScroll.documentView = picker
        colorBody.addSubview(colorScroll)

        gradientDoc.addSubview(gradientOptions)
        gradientDoc.addSubview(gradientPanel)
        for (scroll, document) in [(gradientScroll, gradientDoc), (toolScroll, toolOptions)] {
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = document
            scroll.isHidden = true
            topHost.addSubview(scroll)
        }

        picker.onPreferredHeightChange = { [weak self] in
            self?.studio.panels.fitColorPanel()
            self?.colorBody.needsLayout = true
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }

        brushHeader.isHidden = true
        parameterBody.addSubview(brushHeader)
        brushHeader.addSubview(presetName)

        brushMiniBox.wantsLayer = true
        brushMiniBox.layer?.cornerRadius = 6
        brushMiniBox.layer?.borderWidth = 0.75
        brushMiniPreview.imageScaling = .scaleProportionallyDown
        brushMiniPreview.setAccessibilityLabel("当前笔刷的笔触预览")
        brushMiniBox.addSubview(brushMiniPreview)
        brushHeader.addSubview(brushMiniBox)

        brushPresetsToggle = ActionButton("books.vertical", tip: "打开笔刷库") { [weak studio] in
            studio?.showBrushLibrary()
        }
        brushHeader.addSubview(brushPresetsToggle)

        brushScroll.drawsBackground = false
        brushScroll.borderType = .noBorder
        brushScroll.hasVerticalScroller = true
        brushScroll.autohidesScrollers = true
        brushScroll.scrollerStyle = .overlay
        brushScroll.documentView = brushParamsView
        brushScroll.isHidden = true
        parameterBody.addSubview(brushScroll)

        brushParamsView.onChange = { [weak self] in
            self?.studio.syncBrushUI()
        }

        strokeOptScroll.drawsBackground = false
        strokeOptScroll.borderType = .noBorder
        strokeOptScroll.hasVerticalScroller = true
        strokeOptScroll.autohidesScrollers = true
        strokeOptScroll.scrollerStyle = .overlay
        strokeOptScroll.documentView = strokeOptView
        strokeOptScroll.isHidden = true
        strokeOptBody.addSubview(strokeOptScroll)

        strokeOptView.onChange = { [weak self] in
            self?.studio.syncBrushUI()
        }

        let more = ActionButton("ellipsis", tip: "图层操作") { [weak self] in
            guard let self else { return }
            self.studio.layerMenu().popUp(
                positioning: nil,
                at: CGPoint(x: 0, y: self.moreButton.bounds.height),
                in: self.moreButton
            )
        }
        moreButton = more
        layerBody.addSubview(more)

        blend.addItems(withTitles: Blend.allCases.map(\.title))
        blend.font = .systemFont(ofSize: 11)
        blend.controlSize = .small
        blend.target = self
        blend.action = #selector(modeChanged)
        blend.menu?.delegate = self
        blend.setAccessibilityLabel("图层混合模式")

        alpha.minValue = 0
        alpha.maxValue = 100
        alpha.doubleValue = 100
        alpha.setAccessibilityLabel("图层不透明度")
        alpha.controlSize = .small
        alpha.isContinuous = true
        alpha.target = self
        alpha.action = #selector(opacityChanged)
        alpha.beginTracking = { [weak self] in
            guard let self else { return }
            self.studio.stage.input.endContact()
            if self.studio.engine.floating != nil { self.studio.engine.applyTransform() }
            self.opacityStart = self.studio.engine.snapshot
            self.studio.engine.beginOpacityAdjustment(self.studio.engine.doc.active)
        }
        alpha.finishTracking = { [weak self] in self?.finishOpacity() }

        alphaText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        alphaText.alignment = .right

        for v in [blend, alpha, alphaText, opacityLabel, scroll, actionDivider] as [NSView] {
            layerBody.addSubview(v)
        }

        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = layerList

        let items: [(String, String, () -> Void)] = [
            ("plus.square", "新建图层", { studio.engine.add(.paint) }),
            ("folder.badge.plus", "新建图层组", { studio.engine.add(.group) }),
            ("arrow.turn.down.right", "剪切蒙版", { studio.engine.toggleClip() }),
            ("lock", "锁定透明像素", { studio.engine.toggleLock() }),
            ("square.on.square", "复制图层", { studio.engine.duplicate() }),
            ("rectangle.inset.filled", "添加或编辑图层蒙版", {
                let engine = studio.engine
                if engine.doc.layers[engine.doc.active]?.layerMask != nil { engine.active(engine.doc.active, mask: true) }
                else { engine.createLayerMask(engine.mask == nil ? .white : .revealSelection) }
            }),
            ("trash", "删除图层", { studio.engine.removeLayer() }),
        ]
        for (i, t) in items.enumerated() {
            let b = ActionButton(t.0, tip: t.1, action: t.2)
            b.tag = i
            actions.append(b)
            layerBody.addSubview(b)
        }

        colorBody.onLayout = { [weak self] in self?.layoutColor() }
        parameterBody.onLayout = { [weak self] in self?.layoutParameters() }
        strokeOptBody.onLayout = { [weak self] in self?.layoutStrokeOptimization() }
        layerBody.onLayout = { [weak self] in self?.layoutLayerBody() }
        folded = studio.workspaceState.foldedLayers ?? []
        updateBrushMiniAppearance()
        updateChromeAppearance()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateChromeAppearance()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        miniPreviewTask?.cancel()
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    private func updateChromeAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            layer?.shadowOpacity = 0
            if highContrast {
                tabControl.selectedSegmentBezelColor = .controlAccentColor
            } else {
                tabControl.selectedSegmentBezelColor = isDark
                    ? NSColor(calibratedWhite: 0.30, alpha: 0.92)
                    : NSColor.white
            }
            lowerTabs.selectedSegmentBezelColor = tabControl.selectedSegmentBezelColor
        }
    }

    private func updateBrushMiniAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            brushMiniBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.08 : 0.05).cgColor
            brushMiniBox.layer?.borderColor = Theme.line.cgColor
            if let rawMiniPreview {
                brushMiniPreview.image = rawMiniPreview.tinted(Theme.text)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBrushMiniAppearance()
        updateChromeAppearance()
    }

    func selectTab(_ index: Int) {
        let tab = clamp(index, 0, tabControl.segmentCount - 1)
        if tabControl.segmentCount > 1 { studio.workspaceState.toolTabs[studio.tool.rawValue] = tab }
        displayTab(tab)
    }

    private func displayTab(_ tab: Int) {
        tabControl.selectedSegment = tab
        updatePanelVisibility()
        if !gradientScroll.isHidden {
            syncGradient()
        } else if !brushScroll.isHidden || !strokeOptScroll.isHidden {
            syncBrushParams()
        } else if !colorScroll.isHidden {
            picker.sync()
        }
        syncToolOptions()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func toolDidChange() {
        let tool = studio.tool
        let labels: [String]
        switch tool {
        case .brush, .eraser: labels = ["颜色", "笔刷设置", "笔迹优化"]
        case .gradient, .smudge, .wand: labels = ["颜色", tool.title]
        default: labels = ["颜色"]
        }
        tabControl.segmentCount = labels.count
        tabControl.segmentDistribution = labels.count > 2 ? .fillProportionally : .fillEqually
        tabControl.isHidden = labels.count == 1
        colorHeading.isHidden = labels.count != 1
        for (index, label) in labels.enumerated() { tabControl.setLabel(label, forSegment: index) }
        displayTab(labels.count == 1 ? 0 : studio.workspaceState.toolTabs[tool.rawValue] ?? (tool == .gradient ? 1 : 0))
    }

    func restoreSectionHeader() {
        topHost.addSubview(sectionHeaderView, positioned: .above, relativeTo: nil)
        needsLayout = true
    }

    func syncToolOptions() {
        guard !toolScroll.isHidden || !gradientScroll.isHidden else { return }
        let tool = studio.tool
        let layout = ToolOptionsLayout(tool: tool, showsSmudgeDrag: tool == .smudge && !studio.settings.axisLock)
        if layout != toolOptionsLayout {
            let switchedTool = toolOptionsLayout?.tool != tool
            toolOptionsLayout = layout
            let pane = tool == .gradient ? gradientOptions : toolOptions
            pane.subviews = []
            toolOptionUpdates = []
            studio.root.makeInspectorOptions(add: { pane.addSubview($0) }, update: { toolOptionUpdates.append($0) })
            if switchedTool {
                let scroll = tool == .gradient ? gradientScroll : toolScroll
                scroll.contentView.scroll(to: .zero)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            needsLayout = true
        }
        for update in toolOptionUpdates { update() }
    }

    func syncGradient() {
        if !gradientScroll.isHidden { gradientPanel.sync() }
    }

    func showBrushParameters() { selectTab(1) }

    @objc private func tabChanged() { selectTab(tabControl.selectedSegment) }
    @objc private func lowerChanged() { selectLower(library: lowerTabs.selectedSegment == 1) }
    func selectLower(library shown: Bool) {
        studio.workspaceState.showsLibrary = shown
        updatePanelVisibility()
    }

    func module(_ kind: StudioPanel) -> NSView {
        switch kind {
        case .color: return colorBody
        case .parameters: return parameterBody
        case .strokeOptimization: return strokeOptBody
        case .layers: return layerBody
        case .library: return library
        }
    }

    func attachModule(_ kind: StudioPanel) {
        let host = (kind == .color || kind == .parameters || kind == .strokeOptimization) ? topHost : bottomHost
        host.addSubview(module(kind))
        updatePanelVisibility()
    }

    func isDockPoint(_ point: CGPoint) -> Bool {
        guard let window else { return false }
        return bounds.contains(convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func updatePanelVisibility() {
        let floating = studio.panels.windows
        let tool = studio.tool
        let isTool = tabControl.selectedSegment == 1
        lowerTabs.selectedSegment = lowerKind == .library ? 1 : 0
        let libraryWasHidden = library.isHidden || library.table.numberOfRows == 0
        for kind in StudioPanel.allCases {
            module(kind).isHidden = floating[kind] == nil && kind != topKind && kind != lowerKind
        }
        colorScroll.isHidden = colorBody.isHidden
        brushHeader.isHidden = parameterBody.isHidden
        brushScroll.isHidden = parameterBody.isHidden
        strokeOptScroll.isHidden = strokeOptBody.isHidden
        gradientScroll.isHidden = !isTool || tool != .gradient
        toolScroll.isHidden = !isTool || tool.isBrushStroke || tool == .gradient
        topGrip.isHidden = topKind == nil
        sectionHeaderView.needsLayout = true
        topReturn.isHidden = topKind.flatMap { floating[$0] } == nil
        bottomReturn.isHidden = floating[lowerKind] == nil
        if !library.isHidden && libraryWasHidden { library.reload() }
        if !brushScroll.isHidden || !strokeOptScroll.isHidden { syncBrushParams() }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func refreshBrushPreview() {
        guard !brushHeader.isHidden else { return }
        var current = studio.settings
        studio.activeBrushRecipe.apply(to: &current)
        let settings = current
        let key = BrushPreviewKey(settings, height: 34)
        guard miniPreviewKey != key else { return }
        miniPreviewKey = key
        miniPreviewTask?.cancel()
        let gpu = studio.engine.gpu
        let task = DispatchWorkItem { [weak self] in
            let image = Engine.brushPreviewImage(settings: settings, gpu: gpu, width: 168, height: 34)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.miniPreviewKey == key else { return }
                self.rawMiniPreview = image.map { NSImage(cgImage: $0, size: NSSize(width: 84, height: 17)) }
                self.updateBrushMiniAppearance()
            }
        }
        miniPreviewTask = task
        Self.brushPreviewQueue.asyncAfter(deadline: .now() + .milliseconds(16), execute: task)
    }

    func syncBrushParams() {
        presetName.stringValue = (studio.tool == .eraser ? "橡皮 · " : "") + studio.activeBrushPreset.title
        library.syncSelection()
        refreshBrushPreview()
        let oldHeight = brushParamsView.intrinsicContentSize.height
        brushParamsView.sync()
        strokeOptView.sync()
        if oldHeight != brushParamsView.intrinsicContentSize.height {
            parameterBody.needsLayout = true
            needsLayout = true
        }
    }

    func toggleFold(_ id: UUID) {
        if folded.contains(id) { folded.remove(id) } else { folded.insert(id) }
        refresh()
    }

    private func idealTopHeight(usable: CGFloat) -> CGFloat {
        if let ratio = studio.workspaceState.splitRatio {
            return clamp(round(usable * ratio), 180, max(180, usable - 170))
        }
        let desired: CGFloat
        if studio.panels.windows[topKind ?? .color] != nil && topKind != nil {
            desired = 92
        } else if topKind == .color {
            desired = 42 + picker.preferredHeight + 8
        } else if !gradientScroll.isHidden {
            desired = 42 + gradientOptions.preferredHeight + GradientPanel.preferredHeight
        } else if topKind == .parameters {
            desired = 88 + brushParamsView.intrinsicContentSize.height
        } else if topKind == .strokeOptimization {
            desired = 42 + strokeOptView.intrinsicContentSize.height
        } else {
            desired = 42 + toolOptions.preferredHeight
        }
        return clamp(desired, 180, max(180, usable - 190))
    }

    override func layout() {
        super.layout()
        fallbackSurface?.frame = bounds
        layer?.shadowPath = nil
        leftBorder.frame = CGRect(x: 0, y: 0, width: 0.5, height: bounds.height)

        let splitFrame = CGRect(
            x: 0,
            y: titlebarSafeTop,
            width: max(1, bounds.width),
            height: max(1, bounds.height - titlebarSafeTop)
        )
        let usable = max(1, splitFrame.height - split.dividerThickness)
        let desiredTop = idealTopHeight(usable: usable)

        adjustingSplit = true
        if split.frame != splitFrame {
            split.frame = splitFrame
        }
        if abs(topHost.frame.height - desiredTop) > 1 {
            split.setPosition(desiredTop, ofDividerAt: 0)
        }
        adjustingSplit = false

        layoutTopSection()
        layoutBottomSection()
    }

    private func layoutTopSection() {
        let tw = topHost.bounds.width
        let th = topHost.bounds.height
        if sectionHeaderView.superview === topHost {
            sectionHeaderView.frame = CGRect(x: 14, y: 6, width: max(80, tw - 28), height: 24)
        }
        tabDivider.frame = CGRect(x: 0, y: 38, width: tw, height: 1)

        let colorRect = CGRect(x: 0, y: 40, width: max(40, tw), height: max(1, th - 40))
        if colorBody.superview === topHost { colorBody.frame = colorRect }
        if parameterBody.superview === topHost { parameterBody.frame = colorRect }
        if strokeOptBody.superview === topHost { strokeOptBody.frame = colorRect }
        topReturn.frame = CGRect(x: (tw - 116) / 2, y: colorRect.minY + 12, width: 116, height: 30)
        gradientScroll.frame = colorRect
        toolScroll.frame = colorRect

        let gradientWidth = max(120, gradientScroll.contentSize.width)
        let gradientOptionsHeight = gradientOptions.preferredHeight
        gradientDoc.frame = CGRect(x: 0, y: 0, width: gradientWidth,
                                   height: max(colorRect.height, gradientOptionsHeight + GradientPanel.preferredHeight))
        gradientOptions.frame = CGRect(x: 0, y: 0, width: gradientWidth, height: gradientOptionsHeight)
        gradientPanel.frame = CGRect(x: 0, y: gradientOptionsHeight, width: gradientWidth,
                                     height: GradientPanel.preferredHeight)
        toolOptions.frame = CGRect(x: 0, y: 0, width: max(120, toolScroll.contentSize.width),
                                   height: max(colorRect.height, toolOptions.preferredHeight))

    }

    private func layoutColor() {
        colorScroll.frame = colorBody.bounds
        picker.frame = CGRect(x: 0, y: 0, width: max(120, colorScroll.contentSize.width),
                              height: max(colorBody.bounds.height, picker.preferredHeight))
    }

    private func layoutParameters() {
        let tw = parameterBody.bounds.width, th = parameterBody.bounds.height
        brushHeader.frame = CGRect(x: 14, y: 3, width: max(80, tw - 28), height: 30)
        let bhW = brushHeader.bounds.width
        let listBtnW: CGFloat = 26
        let popupW = clamp(bhW * 0.44, 86, 140)
        presetName.frame = CGRect(x: 0, y: 6, width: popupW, height: 18)
        let miniX = popupW + 6
        let miniW = max(32, bhW - miniX - listBtnW - 6)
        brushMiniBox.frame = CGRect(x: miniX, y: 3, width: miniW, height: 24)
        brushMiniPreview.frame = brushMiniBox.bounds.insetBy(dx: 4, dy: 2)
        brushPresetsToggle.frame = CGRect(x: bhW - listBtnW, y: 2, width: listBtnW, height: 26)

        let brushRect = CGRect(x: 0, y: 38, width: max(40, tw), height: max(1, th - 38))
        brushScroll.frame = brushRect
        let bw = max(120, brushScroll.contentSize.width)

        let paramsH = brushParamsView.intrinsicContentSize.height
        brushParamsView.frame = CGRect(x: 0, y: 0, width: bw, height: max(brushRect.height, paramsH))
    }

    private func layoutStrokeOptimization() {
        strokeOptScroll.frame = strokeOptBody.bounds
        let w = max(120, strokeOptScroll.contentSize.width)
        let h = strokeOptView.intrinsicContentSize.height
        strokeOptView.frame = CGRect(x: 0, y: 0, width: w, height: max(strokeOptBody.bounds.height, h))
    }

    private func layoutBottomSection() {
        let w = bottomHost.bounds.width, h = bottomHost.bounds.height
        lowerTabs.frame = CGRect(x: 14, y: 6, width: max(80, w - 58), height: 24)
        bottomGrip.frame = CGRect(x: w - 39, y: 6, width: 25, height: 24)
        let body = CGRect(x: 0, y: 36, width: w, height: max(1, h - 36))
        if layerBody.superview === bottomHost { layerBody.frame = body }
        if library.superview === bottomHost { library.frame = body }
        bottomReturn.frame = CGRect(x: (w - 116) / 2, y: 50, width: 116, height: 30)
        layerBody.needsLayout = true
    }

    private func layoutLayerBody() {
        let lw = layerBody.bounds.width, lh = layerBody.bounds.height
        moreButton.frame = CGRect(x: lw - 37, y: 10, width: 28, height: 26)
        blend.frame = CGRect(x: 12, y: 12, width: 84, height: 22)
        opacityLabel.frame = CGRect(x: 102, y: 3, width: 54, height: 15)
        alphaText.frame = CGRect(x: lw - 78, y: 3, width: 37, height: 15)
        alpha.frame = CGRect(x: 102, y: 19, width: max(34, lw - 143), height: 19)

        let bottomBarH: CGFloat = 38
        let listY: CGFloat = 45
        scroll.frame = CGRect(x: 4, y: listY, width: max(40, lw - 8), height: max(1, lh - listY - bottomBarH))
        let docW = max(100, scroll.contentSize.width)
        layerList.frame = CGRect(x: 0, y: 0, width: docW, height: max(scroll.bounds.height, CGFloat(rows.count) * 38))
        for (i, r) in rows.enumerated() {
            r.frame = CGRect(x: 0, y: CGFloat(i) * 38, width: docW, height: 38)
        }

        actionDivider.frame = CGRect(x: 0, y: lh - bottomBarH, width: lw, height: 1)
        let btnW = (lw - 20) / CGFloat(actions.count)
        for (i, b) in actions.enumerated() {
            b.frame = CGRect(x: 10 + CGFloat(i) * btnW, y: lh - bottomBarH + 6, width: btnW, height: 26)
        }
    }

    func splitView(
        _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        180
    }

    func splitView(
        _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        max(180, splitView.bounds.height - splitView.dividerThickness - 170)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        if !adjustingSplit && split.trackingDivider {
            let usable = max(1, split.bounds.height - split.dividerThickness)
            studio.workspaceState.splitRatio = topHost.frame.height / usable
        }
        layoutTopSection()
        layoutBottomSection()
    }

    func refresh() {
        picker.sync()
        if !brushScroll.isHidden || !strokeOptScroll.isHidden { syncBrushParams() }
        syncToolOptions()
        guard let active = studio.engine.doc.layers[studio.engine.doc.active]?.info else { return }
        blend.selectItem(at: active.blend.rawValue)
        alpha.doubleValue = Double(active.opacity) * 100
        alphaText.stringValue = "\(Int(alpha.doubleValue.rounded()))%"
        actions[2].chosen = active.clipped
        actions[3].chosen = active.alphaLock
        actions[5].chosen = studio.engine.doc.editingMask
        actions[5].isEnabled = active.kind != .paper

        let colorSpace = studio.engine.doc.colorSpace
        if thumbnailColorSpace != colorSpace {
            thumbnailColorSpace = colorSpace
            thumbs.removeAll()
            thumbVersions.removeAll()
            pendingThumbs.removeAll()
        }
        var previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        rows.removeAll(keepingCapacity: true)
        let doc = studio.engine.doc
        func walk(_ ids: [UUID], _ depth: Int) {
            for id in ids.reversed() {
                let row: LayerRow
                if let existing = previous[id], existing.depth == depth {
                    previous.removeValue(forKey: id)
                    row = existing
                    row.setAccessibilityLabel(doc.layers[id]?.info.name)
                    row.setAccessibilitySelected(doc.active == id)
                    row.needsDisplay = true
                } else {
                    row = LayerRow(id, depth, self)
                    layerList.addSubview(row)
                }
                let hasMask = doc.layers[id]?.layerMask != nil
                row.toolTip = hasMask ? "点缩略图切换内容或蒙版 · ⌘ 点蒙版载入选区 · ⌥ 点单独查看 · ⇧ 点停用" : "双击改名 · 拖动排序 · ⌘ 点缩略图载入像素"
                if hasMask {
                    let target = doc.active == id && doc.editingMask ? "，正在编辑蒙版" : ""
                    row.setAccessibilityLabel((doc.layers[id]?.info.name ?? "") + "，有图层蒙版" + target)
                } else { row.maskThumb = nil; row.maskThumbVersion = nil }
                row.thumb = thumbs[id]
                rows.append(row)
                if !folded.contains(id) { walk(doc.children(id), depth + 1) }
            }
        }
        walk(doc.roots, 0)
        for row in previous.values { row.removeFromSuperview() }
        thumbs = thumbs.filter { doc.layers[$0.key] != nil }
        thumbVersions = thumbVersions.filter { doc.layers[$0.key] != nil }
        pendingThumbs = pendingThumbs.filter { doc.layers[$0.key] != nil }
        layerBody.needsLayout = true
        needsLayout = true
    }

    func requestThumbnail(for row: LayerRow) {
        let id = row.id
        guard let layer = studio.engine.doc.layers[id] else { return }
        if layer.layerMask != nil, row.maskThumbVersion != layer.contentID {
            row.maskThumbVersion = layer.contentID
            let version = layer.contentID
            studio.engine.thumbnailCGImage(id, mask: true) { [weak row] image in
                guard let row, row.maskThumbVersion == version else { return }
                row.maskThumb = NSImage(cgImage: image, size: NSSize(width: 64, height: 64))
                row.needsDisplay = true
            }
        }
        guard layer.info.kind != .group else { return }
        let version = layer.contentID
        guard thumbVersions[id] != version, pendingThumbs[id] != version else { return }
        let space = studio.engine.doc.colorSpace
        pendingThumbs[id] = version
        studio.engine.thumbnail(id) { [weak self] image in
            guard let self, self.pendingThumbs[id] == version, self.thumbnailColorSpace == space else { return }
            self.pendingThumbs.removeValue(forKey: id)
            guard self.studio.engine.doc.layers[id]?.contentID == version else { return }
            self.thumbs[id] = image
            self.thumbVersions[id] = version
            if let visible = self.rows.first(where: { $0.id == id }) {
                visible.thumb = image
                visible.needsDisplay = true
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === blend.menu else { return }
        blendPreviewLayer = studio.engine.doc.active
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard menu === blend.menu, let id = blendPreviewLayer else { return }
        let mode = item.flatMap { Blend(rawValue: menu.index(of: $0)) }
        if studio.engine.previewBlend(mode, on: id) { studio.stage.metal.draw() }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === blend.menu else { return }
        blendPreviewLayer = nil
        studio.engine.previewBlend(nil)
    }

    @objc func modeChanged() {
        let engine = studio.engine
        let id = blendPreviewLayer ?? engine.doc.active
        engine.previewBlend(nil)
        guard let mode = Blend(rawValue: blend.indexOfSelectedItem), let info = engine.doc.layers[id]?.info,
              mode != info.blend else { return }
        engine.attribute(id, "混合模式") { $0.blend = mode }
    }

    @objc func opacityChanged() {
        let engine = studio.engine
        if opacityStart == nil { opacityStart = engine.snapshot }
        let v = alpha.floatValue / 100
        engine.doc.layers[engine.doc.active]!.info.opacity = v
        alphaText.stringValue = "\(Int(alpha.doubleValue.rounded()))%"
        engine.invalidateAppearance(of: engine.doc.active)
        if !alpha.trackingDrag { finishOpacity() }
    }

    @objc func finishOpacity() {
        guard let before = opacityStart else { return }
        studio.engine.endOpacityAdjustment()
        opacityStart = nil
        guard
            before.doc.layers[before.doc.active]?.info.opacity != studio.engine.doc.layers[before.doc.active]?.info.opacity
        else { return }
        studio.engine.record(before, "图层不透明度")
        studio.stateChanged()
    }
}
