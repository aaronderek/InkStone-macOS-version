import AppKit

final class InspectorModule: Plane {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class PanelGrip: NSControl {
    unowned let studio: Studio
    let kind: () -> StudioPanel?
    private var start: CGPoint?
    private var dragKind: StudioPanel?
    private var dragOffset: CGPoint?
    private let floats: Bool

    init(_ studio: Studio, floats: Bool = false, kind: @escaping () -> StudioPanel?) {
        self.studio = studio
        self.kind = kind
        self.floats = floats
        super.init(frame: .zero)
        setAccessibilityRole(.button)
        toolTip = floats ? "拖动面板，拖回侧边栏可停靠" : "拖出或点按以悬浮此面板"
        setAccessibilityLabel(toolTip)
        focusRingType = .default
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        let x = floats ? 16 : round(bounds.midX)
        for dx in [-2.4, 2.4] as [CGFloat] {
            for dy in [-4.8, 0, 4.8] as [CGFloat] {
                NSBezierPath(ovalIn: CGRect(x: x + dx - 1.3, y: bounds.midY + dy - 1.3, width: 2.6, height: 2.6)).fill()
            }
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func accessibilityPerformPress() -> Bool {
        guard let kind = kind() else { return false }
        if floats { studio.panels.dock(kind) } else { studio.panels.detach(kind) }
        return true
    }
    override func keyDown(with event: NSEvent) {
        if [36, 49].contains(event.keyCode) { _ = accessibilityPerformPress() }
        else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        start = window?.convertPoint(toScreen: event.locationInWindow)
        dragKind = kind()
        dragOffset = nil
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let kind = dragKind, let point = event.window?.convertPoint(toScreen: event.locationInWindow),
              start.distance(point) > 5 || dragOffset != nil else { return }
        if dragOffset == nil {
            if floats, let frame = studio.panels.windows[kind]?.frame {
                dragOffset = CGPoint(x: start.x - frame.minX, y: start.y - frame.maxY)
            } else {
                studio.panels.detach(kind)
                dragOffset = CGPoint(x: min(100, kind.size.width / 2), y: -17)
            }
        }
        if let offset = dragOffset {
            studio.panels.move(kind, topLeft: CGPoint(x: point.x - offset.x, y: point.y - offset.y))
        }
    }
    override func mouseUp(with event: NSEvent) {
        defer { start = nil; dragKind = nil; dragOffset = nil }
        guard let kind = dragKind else { return }
        if dragOffset != nil, let point = event.window?.convertPoint(toScreen: event.locationInWindow),
           studio.inspectorShown, studio.inspector.isDockPoint(point) {
            studio.panels.dock(kind)
        } else if dragOffset == nil && (!floats || event.clickCount == 2) {
            _ = accessibilityPerformPress()
        }
    }
}

private final class PaletteWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class PaletteContent: Plane {
    static let verticalInsets: CGFloat = 39
    let glass = FloatingGlassPill()
    let grip: PanelGrip
    let dockButton: ActionButton
    let heading: NSTextField
    let body: NSView
    init(_ studio: Studio, _ kind: StudioPanel, body: NSView) {
        self.body = body
        grip = PanelGrip(studio, floats: true) { kind }
        dockButton = ActionButton("rectangle.righthalf.inset.filled", tip: "将" + kind.title + "收回侧边栏") {
            [weak studio] in studio?.panels.dock(kind)
        }
        heading = Theme.label(kind.title, 13, .semibold)
        super.init(.clear)
        glass.cornerRadiusOverride = 16
        glass.fallbackBlendingMode = .behindWindow
        glass.isInteractiveGlass = false
        addSubview(glass)
        glass.addSubview(grip)
        grip.addSubview(heading)
        glass.addSubview(dockButton)
        glass.addSubview(body)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        glass.frame = bounds
        grip.frame = CGRect(x: 0, y: 0, width: bounds.width - 44, height: 34)
        heading.frame = CGRect(x: 32, y: 8, width: max(60, grip.bounds.width - 36), height: 18)
        dockButton.frame = CGRect(x: bounds.width - 39, y: 3, width: 30, height: 28)
        body.frame = CGRect(x: 3, y: 35, width: max(1, bounds.width - 6), height: max(1, bounds.height - Self.verticalInsets))
    }
}

final class StudioPanels: NSObject, NSWindowDelegate {
    unowned let studio: Studio
    private(set) var windows: [StudioPanel: NSPanel] = [:]
    init(_ studio: Studio) { self.studio = studio }

    @discardableResult func reveal(_ kind: StudioPanel) -> Bool {
        guard let panel = windows[kind] else { return false }
        panel.orderFront(nil)
        studio.stage.input.refreshPointerLocation()
        return true
    }

    func coversCanvas(at point: CGPoint) -> Bool {
        windows.values.contains { $0.isVisible && $0.frame.contains(point) }
    }

    func detach(_ kind: StudioPanel, frame: CGRect? = nil) {
        guard let owner = studio.window, owner.isVisible, !reveal(kind) else { return }
        if kind == .library && studio.inspector.library.table.numberOfRows == 0 { studio.inspector.library.reload() }
        let body = studio.inspector.module(kind)
        let panel = PaletteWindow(contentRect: CGRect(origin: .zero, size: kind.size),
                                  styleMask: [.borderless, .resizable, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.title = kind.title
        panel.appearance = owner.appearance
        panel.isFloatingPanel = true
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = CGSize(width: kind == .parameters ? 284 : 240, height: kind == .strokeOptimization ? 200 : 220)
        panel.setAccessibilityLabel(kind.title)
        windows[kind] = panel
        panel.contentView = PaletteContent(studio, kind, body: body)
        let cascade = CGFloat(windows.count - 1) * 24
        let initial = CGRect(x: owner.frame.maxX - studio.inspector.frame.width - kind.size.width - 16 - cascade,
                             y: owner.frame.maxY - kind.size.height - 64 - cascade,
                             width: kind.size.width, height: kind.size.height)
        var desired = frame ?? initial
        if kind == .color || (kind == .library && frame == nil) {
            let top = desired.maxY
            let height = kind == .color ? studio.inspector.picker.preferredHeight : studio.inspector.library.preferredFloatingHeight
            desired.size.height = height + PaletteContent.verticalInsets
            desired.origin.y = top - desired.height
        }
        let screen = NSScreen.screens.max { intersectionArea($0.visibleFrame, desired) < intersectionArea($1.visibleFrame, desired) }
        let target = screen.flatMap { intersectionArea($0.visibleFrame, desired) > 0 ? $0 : nil } ?? owner.screen ?? NSScreen.main
        panel.setFrame(constrained(desired, to: target, minimum: panel.minSize), display: false)
        studio.workspaceState.floating[kind.rawValue] = panel.frame
        panel.delegate = self
        owner.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        studio.inspector.updatePanelVisibility()
        if kind == .color { fitColorPanel() }
        panel.contentView?.layoutSubtreeIfNeeded()
        studio.stage.input.refreshPointerLocation()
    }

    func move(_ kind: StudioPanel, topLeft: CGPoint) {
        guard let panel = windows[kind] else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: topLeft.x + 1, y: topLeft.y - 1)) } ?? panel.screen
        let frame = CGRect(origin: CGPoint(x: topLeft.x, y: topLeft.y - panel.frame.height), size: panel.frame.size)
        panel.setFrame(constrained(frame, to: screen, minimum: panel.minSize), display: true)
    }

    func fitColorPanel() {
        guard let panel = windows[.color] else { return }
        let height = studio.inspector.picker.preferredHeight + PaletteContent.verticalInsets
        let old = panel.frame
        let frame = CGRect(x: old.minX, y: old.maxY - height, width: old.width, height: height)
        let target = constrained(frame, to: panel.screen, minimum: panel.minSize)
        if panel.maxSize.height != height { panel.maxSize = CGSize(width: panel.maxSize.width, height: height) }
        if panel.frame != target { panel.setFrame(target, display: true) }
    }

    private func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let r = a.intersection(b)
        return r.isNull ? 0 : r.width * r.height
    }

    private func constrained(_ rect: CGRect, to screen: NSScreen?, minimum: CGSize) -> CGRect {
        guard let b = screen?.visibleFrame else { return rect }
        let w = min(b.width, max(minimum.width, rect.width)), h = min(b.height, max(minimum.height, rect.height))
        return CGRect(x: clamp(rect.minX, b.minX, b.maxX - w), y: clamp(rect.minY, b.minY, b.maxY - h),
                      width: w, height: h)
    }

    func dock(_ kind: StudioPanel) {
        guard let panel = windows.removeValue(forKey: kind) else { return }
        panel.delegate = nil
        studio.workspaceState.floating.removeValue(forKey: kind.rawValue)
        studio.inspector.attachModule(kind)
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
        studio.setInspectorShown(true)
        if (kind == .parameters || kind == .strokeOptimization) && !studio.tool.isBrushStroke { studio.use(.brush) }
        switch kind {
        case .color: studio.inspector.selectTab(0)
        case .parameters: studio.inspector.selectTab(1)
        case .strokeOptimization: studio.inspector.selectTab(2)
        case .layers, .library: studio.inspector.selectLower(library: kind == .library)
        }
        studio.window.makeFirstResponder(studio.stage.input)
        studio.stage.input.refreshPointerLocation()
    }

    func restore() {
        for kind in StudioPanel.allCases {
            if let frame = studio.workspaceState.floating[kind.rawValue] { detach(kind, frame: frame) }
        }
    }
    func hideForGallery() {
        windows.values.forEach { $0.orderOut(nil) }
    }

    func windowDidMove(_ notification: Notification) { record(notification) }
    func windowDidResize(_ notification: Notification) { record(notification) }
    private func record(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel,
              let kind = windows.first(where: { $0.value === panel })?.key else { return }
        studio.workspaceState.floating[kind.rawValue] = panel.frame
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let kind = windows.first(where: { $0.value === sender })?.key { dock(kind) }
        return false
    }
}
