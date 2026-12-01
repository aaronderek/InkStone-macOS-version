import AppKit
import MetalKit

private final class ArtboardBackdropView: Plane {
    unowned let stage: CanvasStage
    private let artboardLayer = CAShapeLayer()
    private var lastTransform: CGAffineTransform?
    private var lastDocBounds: CGRect = .zero
    private var lastViewBounds: CGRect = .zero

    init(_ stage: CanvasStage) {
        self.stage = stage
        super.init(Theme.matte)
        artboardLayer.fillRule = .evenOdd
        artboardLayer.shadowOffset = CGSize(width: 0, height: 4)
        artboardLayer.shadowRadius = 14
        layer?.addSublayer(artboardLayer)
        syncAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAppearance()
    }

    override func layout() {
        super.layout()
        syncTransform(force: true)
    }

    func syncAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = Theme.matte.cgColor
            artboardLayer.fillColor = Theme.panel.cgColor
            artboardLayer.strokeColor = (isDark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.12)).cgColor
            artboardLayer.shadowColor = NSColor.black.cgColor
            updateShadowVisibility(isDark: isDark)
            CATransaction.commit()
        }
    }

    func syncTransform(force: Bool = false) {
        let docBounds = stage.engine.doc.bounds
        let xf = stage.docToView
        let viewBounds = bounds
        guard force || lastTransform != xf || lastDocBounds != docBounds || lastViewBounds != viewBounds else { return }
        lastTransform = xf
        lastDocBounds = docBounds
        lastViewBounds = viewBounds

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artboardLayer.frame = viewBounds
        guard docBounds.width > 1, docBounds.height > 1, !viewBounds.isEmpty else {
            artboardLayer.path = nil
            artboardLayer.shadowPath = nil
            artboardLayer.shadowOpacity = 0
            CATransaction.commit()
            return
        }
        var transform = xf
        let quadPath = CGPath(rect: docBounds, transform: &transform)
        artboardLayer.path = quadPath
        artboardLayer.shadowPath = quadPath
        updateShadowVisibility(isDark: isDark, path: quadPath, viewBounds: viewBounds)
        CATransaction.commit()
    }

    private func updateShadowVisibility(isDark: Bool, path: CGPath? = nil, viewBounds: CGRect? = nil) {
        let activePath = path ?? artboardLayer.path
        let b = viewBounds ?? bounds
        let covered: Bool
        if let activePath, !b.isEmpty {
            covered = activePath.contains(CGPoint(x: b.minX, y: b.minY))
                && activePath.contains(CGPoint(x: b.maxX, y: b.minY))
                && activePath.contains(CGPoint(x: b.minX, y: b.maxY))
                && activePath.contains(CGPoint(x: b.maxX, y: b.maxY))
        } else {
            covered = true
        }
        artboardLayer.lineWidth = covered ? 0 : 1
        artboardLayer.shadowOpacity = covered ? 0 : (isDark ? 0.42 : 0.16)
    }
}

final class CanvasHUDOverlayPill: NSView {
    override var isFlipped: Bool { true }
    let pill = FloatingGlassPill()
    var passThroughClicks = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(pill)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        pill.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if passThroughClicks { return nil }
        return super.hitTest(point)
    }
}

final class CanvasStage: NSView, MTKViewDelegate {
    let engine: Engine, metal: MTKView
    unowned let studio: Studio
    lazy var input = CanvasInput(self)
    private lazy var backdrop = ArtboardBackdropView(self)

    let statusHUD = CanvasHUDOverlayPill()
    private let statusLabel = Theme.label("", 11, .medium, color: Theme.chromeText)
    var layerStatusTitle: String { statusLabel.stringValue }
    private let messageHUD = CanvasHUDOverlayPill()
    private let messageLabel = Theme.label("", 12, .medium, color: Theme.text)

    let orientationHUD = CanvasHUDOverlayPill()
    var orientationResetBtn: ActionButton!

    let zoomHUD = CanvasHUDOverlayPill()
    private var flipHButton: ActionButton!
    private let zoomDivider = Plane(Theme.line)
    let zoomButton = ChromePopUpButton()
    var compactZoomButton: ActionButton!
    var compactZoomHUD = false
    var isCompactZoomHUD: Bool { !compactZoomButton.isHidden }

    private let transientHUD = CanvasHUDOverlayPill()
    private let transientLabel = Theme.label("", 11, .medium, color: Theme.text)
    private var transientAnchor: CGPoint?

    private var antsTimer: Timer?
    private var antsPhase: Float = 0
    private var observers: [NSObjectProtocol] = []
    private var lastLayerColorSpace: CanvasColorSpace?
    private var backdropTransform: CGAffineTransform?
    private var backdropDocumentBounds: CGRect?
    private var lastHUDLayerName: String?
    private var lastHUDFlippedH: Bool?
    private var lastHUDFlippedV: Bool?
    private var lastHUDRotationText: String?
    private static let fixedZoomPopWidth: CGFloat = 72

    var zoom: CGFloat = 1
    var offset = CGPoint.zero
    var rotation: CGFloat = 0
    var flippedH: Bool = false
    var flippedV: Bool = false
    var fitted = true
    private var lastViewportSize = CGSize.zero

    var viewport: CGRect {
        CGRect(origin: bounds.origin, size: CGSize(width: max(0, bounds.width - safeAreaInsets.right), height: bounds.height))
    }

    var docToView: CGAffineTransform {
        let sx: CGFloat = flippedH ? -1 : 1
        let sy: CGFloat = flippedV ? -1 : 1
        let c = cos(rotation) * zoom
        let s = sin(rotation) * zoom
        return CGAffineTransform(a: sx * c, b: sy * s, c: -sx * s, d: sy * c, tx: offset.x, ty: offset.y)
    }

    var viewToDoc: CGAffineTransform { docToView.inverted() }
    var screenRotation: CGFloat { (flippedH != flippedV) ? -rotation : rotation }

    var canvasRect: CGRect {
        engine.doc.bounds.applying(docToView)
    }

    override var isFlipped: Bool { true }

    init(_ studio: Studio) {
        self.studio = studio
        engine = studio.engine
        metal = MTKView(frame: .zero, device: engine.gpu.device)
        super.init(frame: .zero)

        metal.colorPixelFormat = .bgra8Unorm
        metal.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        metal.isPaused = true
        metal.enableSetNeedsDisplay = true
        metal.framebufferOnly = true
        metal.delegate = self
        if let layer = metal.layer as? CAMetalLayer {
            layer.colorspace = engine.doc.colorSpace.cgColorSpace
            lastLayerColorSpace = engine.doc.colorSpace
            layer.presentsWithTransaction = false
            layer.isOpaque = false
        }

        addSubview(backdrop)
        addSubview(metal)
        addSubview(input)

        statusHUD.passThroughClicks = true
        statusHUD.pill.isInteractiveGlass = false
        statusHUD.pill.cornerRadiusOverride = 20
        statusLabel.alignment = .center
        statusLabel.usesSingleLineMode = true
        statusLabel.lineBreakMode = .byTruncatingTail
        statusHUD.pill.addSubview(statusLabel)
        addSubview(statusHUD)

        messageHUD.passThroughClicks = true
        messageHUD.pill.isInteractiveGlass = false
        messageHUD.isHidden = true
        messageLabel.alignment = .center
        messageLabel.usesSingleLineMode = true
        messageHUD.pill.addSubview(messageLabel)
        addSubview(messageHUD)

        orientationHUD.passThroughClicks = false
        orientationHUD.pill.cornerRadiusOverride = 20
        orientationHUD.isHidden = true
        orientationResetBtn = ActionButton(
            "arrow.counterclockwise",
            "0°",
            tip: "点击重置画布旋转与翻转 (\\)",
            style: .subtleToggle
        ) { [weak self] in
            self?.resetViewOrientation()
            self?.window?.makeFirstResponder(self?.input)
        }
        orientationResetBtn.titleTextColor = Theme.chromeText
        orientationHUD.pill.addSubview(orientationResetBtn)
        addSubview(orientationHUD)

        zoomHUD.passThroughClicks = false
        zoomHUD.pill.cornerRadiusOverride = 20
        flipHButton = ActionButton(
            "arrow.left.and.right.righttriangle.left.righttriangle.right",
            tip: "水平翻转视图 F",
            style: .subtleToggle
        ) { [weak self] in
            self?.flipHorizontal()
            self?.window?.makeFirstResponder(self?.input)
        }
        zoomHUD.pill.addSubview(flipHButton)
        zoomHUD.pill.addSubview(zoomDivider)

        zoomButton.isBordered = false
        zoomButton.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        zoomButton.controlSize = .small
        zoomButton.addItems(withTitles: ["缩放", "适合窗口", "25%", "50%", "100%", "200%", "400%", "重置旋转与翻转"])
        zoomButton.target = self
        zoomButton.action = #selector(zoomAction)
        zoomButton.toolTip = "画布缩放"
        zoomButton.setAccessibilityLabel("画布缩放")
        zoomHUD.pill.addSubview(zoomButton)

        compactZoomButton = ActionButton(
            "viewfinder",
            tip: "画布缩放与视图",
            style: .subtleToggle
        ) { [weak self] in
            self?.showCompactZoomMenu()
        }
        compactZoomButton.isHidden = true
        zoomHUD.pill.addSubview(compactZoomButton)
        addSubview(zoomHUD)

        transientHUD.passThroughClicks = true
        transientHUD.pill.isInteractiveGlass = false
        transientHUD.isHidden = true
        transientLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        transientLabel.alignment = .center
        transientHUD.pill.addSubview(transientLabel)
        addSubview(transientHUD)
        syncShortcutTooltips()

        let nc = NSWorkspace.shared.notificationCenter
        observers.append(
            nc.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in
                self?.updateAntsAnimation()
            }
        )
        let appNC = NotificationCenter.default
        observers.append(
            appNC.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let self, note.object as? NSWindow === self.window else { return }
                self.updateAntsAnimation()
            }
        )
        observers.append(
            appNC.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let self, note.object as? NSWindow === self.window else { return }
                self.updateAntsAnimation()
            }
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        antsTimer?.invalidate()
        for obs in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAntsAnimation()
    }

    override func layout() {
        super.layout()
        let drawableResized = metal.frame != bounds
        backdrop.frame = bounds
        metal.frame = bounds
        let viewport = self.viewport
        input.frame = viewport
        if viewport.size != lastViewportSize {
            let previousSize = lastViewportSize
            lastViewportSize = viewport.size
            backdrop.syncTransform()
            if fitted {
                fit()
            } else {
                offset.x += (viewport.width - previousSize.width) / 2
                offset.y += (viewport.height - previousSize.height) / 2
                redraw()
            }
        } else if drawableResized {
            redraw()
        }
        if let workspace = superview as? Workspace {
            workspace.layoutBottomRow()
        } else {
            layoutHUD()
        }
    }

    var hasEmptyStatus: Bool { statusLabel.stringValue.isEmpty }
    var rightBottomMinX: CGFloat { orientationHUD.isHidden ? zoomHUD.frame.minX : orientationHUD.frame.minX }

    var statusDesiredWidth: CGFloat {
        let cellW = statusLabel.cell.map { ceil($0.cellSize.width) } ?? ceil(statusLabel.fittingSize.width)
        return clamp(cellW + 32, 72, 260)
    }

    private func orientationHUDWidth() -> CGFloat {
        let hasRotation = abs(screenRotation) >= 0.004
        let hasOrientation = hasRotation || flippedV
        guard hasOrientation else { return 0 }
        let degFloat = screenRotation * 180 / .pi
        var parts: [String] = []
        if hasRotation {
            let degText = abs(degFloat) < 1.0 ? String(format: "%.1f°", degFloat) : "\(Int(degFloat.rounded()))°"
            parts.append(degText)
        }
        if flippedV { parts.append("垂直镜像") }
        let label = parts.joined(separator: " · ")
        if orientationResetBtn.title != label {
            orientationResetBtn.title = label
        }
        let textW = ceil((label as NSString).size(withAttributes: [
            .font: orientationResetBtn.font ?? NSFont.systemFont(ofSize: 11, weight: .medium)
        ]).width)
        return clamp(textW + 36, 62, 136)
    }

    func fullRightBottomMinX() -> CGFloat {
        let pad: CGFloat = 14
        let canvasWidth = viewport.width
        let zoomTotalW = 41 + Self.fixedZoomPopWidth + 6
        let fullZoomMinX = max(pad, canvasWidth - pad - zoomTotalW)
        let hasRotation = abs(screenRotation) >= 0.004
        let hasOrientation = hasRotation || flippedV
        let visibleCanvasW = max(1, canvasWidth - pad - pad)
        if hasOrientation && visibleCanvasW >= 260 {
            let oriW = orientationHUDWidth()
            return max(pad, fullZoomMinX - 8 - oriW)
        }
        return fullZoomMinX
    }

    func layoutStatusLabel() {
        let pillBounds = statusHUD.bounds
        let labelH = ceil(statusLabel.fittingSize.height)
        statusLabel.frame = CGRect(x: 16, y: pillBounds.midY - labelH / 2,
                                  width: max(0, pillBounds.width - 32), height: labelH)
    }

    func layoutHUD() {
        let pad: CGFloat = 14
        let pillH: CGFloat = 40
        let bottomY = max(pad, bounds.height - pad - pillH)
        let canvasWidth = viewport.width
        let rightEdgeInset: CGFloat = pad

        let compact = compactZoomHUD
        flipHButton.isHidden = compact
        zoomDivider.isHidden = compact
        zoomButton.isHidden = compact
        compactZoomButton.isHidden = !compact

        if compact {
            let zoomTotalW: CGFloat = 40
            let zoomFrame = CGRect(
                x: max(pad, canvasWidth - rightEdgeInset - zoomTotalW),
                y: bottomY,
                width: zoomTotalW,
                height: pillH
            )
            if zoomHUD.frame != zoomFrame { zoomHUD.frame = zoomFrame }
            let compactFrame = CGRect(x: 5, y: 5, width: 30, height: 30)
            if compactZoomButton.frame != compactFrame { compactZoomButton.frame = compactFrame }
        } else {
            let zoomPopW = Self.fixedZoomPopWidth
            let zoomTotalW = 41 + zoomPopW + 6
            let zoomFrame = CGRect(
                x: max(pad, canvasWidth - rightEdgeInset - zoomTotalW),
                y: bottomY,
                width: zoomTotalW,
                height: pillH
            )
            if zoomHUD.frame != zoomFrame { zoomHUD.frame = zoomFrame }
            let flipFrame = CGRect(x: 5, y: 5, width: 30, height: 30)
            if flipHButton.frame != flipFrame { flipHButton.frame = flipFrame }
            let dividerFrame = CGRect(x: 38, y: 11, width: 1, height: 18)
            if zoomDivider.frame != dividerFrame { zoomDivider.frame = dividerFrame }
            let popFrame = CGRect(x: 41, y: 7, width: zoomPopW, height: 26)
            if zoomButton.frame != popFrame { zoomButton.frame = popFrame }
        }

        let hasRotation = abs(screenRotation) >= 0.004
        let hasOrientation = hasRotation || flippedV
        let visibleCanvasW = max(1, canvasWidth - rightEdgeInset - pad)
        orientationHUD.isHidden = !hasOrientation || visibleCanvasW < 260
        if !orientationHUD.isHidden {
            let oriW = orientationHUDWidth()
            let oriFrame = CGRect(
                x: max(pad, zoomHUD.frame.minX - 8 - oriW),
                y: bottomY,
                width: oriW,
                height: pillH
            )
            if orientationHUD.frame != oriFrame { orientationHUD.frame = oriFrame }
            let oriBtnFrame = CGRect(x: 5, y: 5, width: oriW - 10, height: 30)
            if orientationResetBtn.frame != oriBtnFrame { orientationResetBtn.frame = oriBtnFrame }
        }

        let rightAnchorX = rightBottomMinX
        let maxStatusW = max(90, rightAnchorX - pad - 10)
        let statusW = clamp(statusDesiredWidth, 72, max(72, maxStatusW))
        statusHUD.isHidden = compact || statusLabel.stringValue.isEmpty || visibleCanvasW < 220
        let statusFrame = CGRect(
            x: pad,
            y: bottomY,
            width: statusW,
            height: pillH
        )
        if statusHUD.frame != statusFrame { statusHUD.frame = statusFrame }
        layoutStatusLabel()

        if !messageHUD.isHidden {
            let w = min(max(1, canvasWidth - pad * 2), ceil(messageLabel.fittingSize.width) + 28)
            messageHUD.frame = CGRect(x: round((canvasWidth - w) / 2), y: bottomY - 40, width: w, height: 30)
            messageLabel.frame = messageHUD.bounds.insetBy(dx: 12, dy: 6)
        }

        if let anchor = transientAnchor, !transientHUD.isHidden {
            let textW = ceil((transientLabel.stringValue as NSString).size(withAttributes: [.font: transientLabel.font!]).width)
            let w = clamp(textW + 20, 58, 120)
            let h: CGFloat = 26
            let px = clamp(anchor.x + 16, 12, max(12, canvasWidth - rightEdgeInset - w))
            let py = clamp(anchor.y - 34, 12, max(12, bounds.height - h - 12))
            transientHUD.frame = CGRect(x: px, y: py, width: w, height: h)
            transientLabel.frame = CGRect(x: 8, y: 5, width: w - 16, height: 16)
        }
    }

    func syncShortcutTooltips() {
        if let resetKey = studio.shortcuts.displayString(for: .viewResetOrientation), !resetKey.isEmpty {
            orientationResetBtn.toolTip = "点击重置画布旋转与翻转 (\(resetKey))"
        } else {
            orientationResetBtn.toolTip = "点击重置画布旋转与翻转"
        }
        flipHButton.toolTip = studio.shortcuts.tooltip("水平翻转视图", for: .viewFlipHorizontal)
    }

    func updateHUD(layerName: String) {
        if statusLabel.stringValue != layerName { statusLabel.stringValue = layerName }
        flipHButton.chosen = flippedH
        let z = String(format: "%.1f%%", pixelZoom * 100)
        if zoomButton.item(at: 0)?.title != z {
            zoomButton.item(at: 0)?.title = z
            zoomButton.selectItem(at: 0)
        }
        let rotText: String? = (abs(screenRotation) >= 0.004 || flippedV)
            ? String(format: "%.2f|%d", screenRotation, flippedV ? 1 : 0)
            : nil
        let layoutAffectingChanged = lastHUDLayerName != layerName
            || lastHUDFlippedH != flippedH
            || lastHUDFlippedV != flippedV
            || lastHUDRotationText != rotText
        guard layoutAffectingChanged else { return }
        lastHUDLayerName = layerName
        lastHUDFlippedH = flippedH
        lastHUDFlippedV = flippedV
        lastHUDRotationText = rotText
        if let workspace = superview as? Workspace {
            workspace.layoutBottomRow()
        } else {
            layoutHUD()
        }
    }

    func showMessage(_ text: String?) {
        messageHUD.isHidden = text == nil
        if let text {
            messageLabel.stringValue = text
            layoutHUD()
        }
    }

    func showWandHUD(tolerance: Int, at point: CGPoint) {
        showTransientHUD(text: "容差 \(tolerance)", at: point)
    }

    func showTransientHUD(text: String, at point: CGPoint) {
        transientLabel.stringValue = text
        transientAnchor = point
        transientHUD.isHidden = false
        layoutHUD()
    }

    func hideWandHUD() {
        hideTransientHUD()
    }

    func hideTransientHUD() {
        transientAnchor = nil
        transientHUD.isHidden = true
    }

    @objc private func zoomAction() {
        let i = zoomButton.indexOfSelectedItem
        if i == 1 {
            fit()
        } else if (2...6).contains(i) {
            setPixelZoom([0.25, 0.5, 1, 2, 4][i - 2])
            zoomButton.selectItem(at: 0)
        } else if i == 7 {
            resetViewOrientation()
            zoomButton.selectItem(at: 0)
        }
        window?.makeFirstResponder(input)
    }

    @objc private func showCompactZoomMenu() {
        let menu = NSMenu(title: "画布缩放与视图")
        menu.autoenablesItems = false
        let z = String(format: "%.1f%%", pixelZoom * 100)
        let info = NSMenuItem(title: z, action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)

        let fitItem = NSMenuItem(title: "适合窗口", action: #selector(compactMenuFit), keyEquivalent: "")
        fitItem.target = self
        menu.addItem(fitItem)

        for pct in [25, 50, 100, 200, 400] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(compactMenuZoom(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let flipItem = NSMenuItem(title: "水平翻转视图", action: #selector(compactMenuFlipH), keyEquivalent: "")
        flipItem.target = self
        flipItem.state = flippedH ? .on : .off
        menu.addItem(flipItem)

        let resetItem = NSMenuItem(title: "重置旋转与翻转", action: #selector(compactMenuResetOrientation), keyEquivalent: "")
        resetItem.target = self
        resetItem.isEnabled = abs(screenRotation) >= 0.004 || flippedH || flippedV
        menu.addItem(resetItem)

        compactZoomButton.chosen = true
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: -4), in: compactZoomButton)
        compactZoomButton.chosen = false
        window?.makeFirstResponder(input)
    }

    @objc private func compactMenuFit() {
        fit()
        window?.makeFirstResponder(input)
    }

    @objc private func compactMenuZoom(_ sender: NSMenuItem) {
        setPixelZoom(CGFloat(sender.tag) / 100.0)
        window?.makeFirstResponder(input)
    }

    @objc private func compactMenuFlipH() {
        flipHorizontal()
        window?.makeFirstResponder(input)
    }

    @objc private func compactMenuResetOrientation() {
        resetViewOrientation()
        window?.makeFirstResponder(input)
    }

    func docPoint(_ p: CGPoint) -> CGPoint { p.applying(viewToDoc) }
    func viewPoint(_ p: CGPoint) -> CGPoint { p.applying(docToView) }

    private func reanchor(_ docPt: CGPoint, to viewAnchor: CGPoint) {
        let lin = CGAffineTransform(a: docToView.a, b: docToView.b, c: docToView.c, d: docToView.d, tx: 0, ty: 0)
        let m = docPt.applying(lin)
        offset = CGPoint(x: viewAnchor.x - m.x, y: viewAnchor.y - m.y)
    }

    private func normalizeAngle(_ a: CGFloat) -> CGFloat {
        var r = a.truncatingRemainder(dividingBy: 2 * .pi)
        if r <= -.pi { r += 2 * .pi }
        if r > .pi { r -= 2 * .pi }
        if abs(r) < 1e-6 { r = 0 }
        return r
    }

    func flipHorizontal(at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        flippedH.toggle()
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    func flipVertical(at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        flippedV.toggle()
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    func rotateBy(_ deltaScreenRadians: CGFloat, at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        let delta = (flippedH != flippedV) ? -deltaScreenRadians : deltaScreenRadians
        rotation = normalizeAngle(rotation + delta)
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    func setScreenRotation(_ screenRadians: CGFloat, at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        rotation = normalizeAngle((flippedH != flippedV) ? -screenRadians : screenRadians)
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    func resetViewOrientation(at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        rotation = 0
        flippedH = false
        flippedV = false
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    func fit() {
        let viewport = self.viewport
        guard viewport.width > 0, viewport.height > 0 else { return }
        let leftPad: CGFloat = 68
        let topPad: CGFloat = 58
        let bottomPad: CGFloat = 68
        let rightPad: CGFloat = 24
        let usableW = max(1, viewport.width - leftPad - rightPad)
        let usableH = max(1, viewport.height - topPad - bottomPad)
        let docW = CGFloat(engine.doc.width)
        let docH = CGFloat(engine.doc.height)
        let absCos = abs(cos(rotation))
        let absSin = abs(sin(rotation))
        let rotW = docW * absCos + docH * absSin
        let rotH = docW * absSin + docH * absCos
        zoom = max(
            0.01,
            min((usableW - 32) / max(1, rotW), (usableH - 16) / max(1, rotH))
        )
        let visualCenter = CGPoint(
            x: leftPad + usableW * 0.5,
            y: topPad + usableH * 0.5
        )
        reanchor(CGPoint(x: docW * 0.5, y: docH * 0.5), to: visualCenter)
        fitted = true
        redraw()
        studio.updateStatus()
    }

    var pixelZoom: CGFloat { zoom * (window?.backingScaleFactor ?? 1) }
    func setPixelZoom(_ z: CGFloat) { setZoom(z / (window?.backingScaleFactor ?? 1)) }

    func setZoom(_ value: CGFloat, at p: CGPoint? = nil) {
        let anchor = p ?? viewport.center
        let docAnchor = docPoint(anchor)
        zoom = clamp(value, 0.0125, 32)
        reanchor(docAnchor, to: anchor)
        fitted = false
        redraw()
        studio.updateStatus()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backdrop.syncAppearance()
        metal.needsDisplay = true
    }

    func syncMetalColorSpace() {
        let target = engine.doc.colorSpace
        if lastLayerColorSpace != target, let layer = metal.layer as? CAMetalLayer {
            layer.colorspace = target.cgColorSpace
            lastLayerColorSpace = target
        }
    }

    func redraw() {
        input.finishLiquifyIfViewChanged()
        syncMetalColorSpace()
        let transform = docToView
        let documentBounds = engine.doc.bounds
        if transform != backdropTransform || documentBounds != backdropDocumentBounds {
            backdropTransform = transform
            backdropDocumentBounds = documentBounds
            backdrop.syncTransform()
            input.updatePointer()
        }
        metal.needsDisplay = true
        input.needsDisplay = true
        if engine.mask != nil || antsTimer != nil {
            updateAntsAnimation()
        }
    }

    func updateAntsAnimation() {
        let shouldAnimate = engine.mask != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && window?.isKeyWindow == true
        if shouldAnimate {
            if antsTimer == nil {
                let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.antsPhase = (self.antsPhase + 0.08).truncatingRemainder(dividingBy: 1.0)
                    self.metal.needsDisplay = true
                }
                antsTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        } else {
            antsTimer?.invalidate()
            antsTimer = nil
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        syncMetalColorSpace()
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard bounds.width > 0, bounds.height > 0, let desc = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable
        else { return }
        let gpu = engine.gpu
        let cb = gpu.command()
        let viewport = bounds.applying(viewToDoc)
        let tiles: [TileKey: MTLTexture], background: MTLTexture
        if engine.soloMask, engine.doc.editingMask, let mask = engine.doc.layers[engine.doc.active]?.layerMask {
            background = mask.base
            if let willow = engine.willow, willow.isCurrent(in: engine) {
                willow.render(in: engine, command: cb, viewport: viewport)
                tiles = mask.tiles.merging(willow.tiles) { _, preview in preview }
            } else if let floating = engine.floating {
                var preview = mask.tiles
                for key in floating.affectedKeys where key.rect.intersects(viewport) {
                    if let tile = engine.transformedTile(floating.id, key, cb) { preview[key] = tile }
                }
                tiles = preview
            } else {
                let predicted = engine.renderPredictionTiles(cb, in: viewport)
                tiles = predicted.isEmpty ? mask.tiles : mask.tiles.merging(predicted) { _, preview in preview }
            }
        } else {
            tiles = engine.displayTiles(cb, in: viewport)
            background = engine.ground!
        }
        guard let e = cb.makeRenderCommandEncoder(descriptor: desc) else { return }
        let scale = max(1, view.drawableSize.width / max(1, bounds.width))
        let opts = V4(1, Float(8 * scale), 0, 0)
        let xf = docToView
        e.setRenderPipelineState(gpu.tilesPipeline)
        gpu.drawQuad(e, background, engine.doc.bounds, bounds.size, transform: xf, options: opts)
        for (key, t) in tiles {
            let area = key.rect.intersection(engine.doc.bounds)
            guard area.applying(xf).intersects(bounds) else { continue }
            gpu.drawQuad(
                e, t, area, bounds.size,
                uv: V4(0, 0, Float(area.width) / Float(tileSide), Float(area.height) / Float(tileSide)),
                transform: xf, options: opts)
        }
        if let mask = engine.mask, !mask.bounds.isNull {
            let rect = mask.bounds
            var mapping = mask.textureMapping
            var dimensions = SIMD2<Int32>(Int32(mask.width), Int32(mask.height))
            e.setRenderPipelineState(gpu.edgePipeline)
            e.setFragmentBytes(&mapping, length: MemoryLayout<SIMD4<Int32>>.stride, index: 1)
            e.setFragmentBytes(&dimensions, length: MemoryLayout<SIMD2<Int32>>.stride, index: 2)
            gpu.drawQuad(
                e, mask.texture, rect, bounds.size,
                uv: V4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
                transform: xf, options: V4(Float(1.25 / zoom), Float(1.25 / zoom), Float(8 * scale), antsPhase))
        }
        e.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

private enum Gesture {
    case idle, paint, liquify, fill, willow, gradient, pan, rotate, rotateReleased, zoom, zoomReleased,
         resizeBrush, resizeReleased, pick, lasso, transform, wander
}

private struct GradientDrag {
    let onMask: Bool
    let start: CGPoint
    var end: CGPoint
    let layer: UUID
    let revision: UUID
    let mask: PixelMask?
}

private final class WandDragSession {
    let id = UUID()
    private var readPixels: (() throws -> [UInt8])?
    private var cachedPixels: [UInt8]?
    // The serial selection queue reads the frozen source once per gesture.
    func pixels() throws -> [UInt8] {
        if let cachedPixels { return cachedPixels }
        guard let readPixels else { throw InkError("选区取样已失效。") }
        let result = try readPixels()
        self.readPixels = nil
        cachedPixels = result
        return result
    }
    let width: Int
    let height: Int
    let seedX: Int
    let seedY: Int
    let op: MaskOp
    let baseMask: PixelMask?
    let baseDocRevision: UUID
    let startX: CGFloat
    let initialTolerance: Int
    var baseOptions: WandOptions

    var currentTolerance: Int
    var didDragPastThreshold = false
    var latestGeneration = 0
    var computedGeneration = 0
    var latestMask: PixelMask?
    var computation: Progress?
    var isComputing: Bool { computation != nil }
    var isFinished = false

    init(
        readPixels: @escaping () throws -> [UInt8],
        width: Int,
        height: Int,
        seedX: Int,
        seedY: Int,
        op: MaskOp,
        baseMask: PixelMask?,
        baseDocRevision: UUID,
        startX: CGFloat,
        options: WandOptions
    ) {
        self.readPixels = readPixels
        self.width = width
        self.height = height
        self.seedX = seedX
        self.seedY = seedY
        self.op = op
        self.baseMask = baseMask
        self.baseDocRevision = baseDocRevision
        self.startX = startX
        self.initialTolerance = options.tolerance
        self.baseOptions = options
        self.currentTolerance = options.tolerance
    }
}

final class CanvasInput: NSView {
    private static let transparentCursor = NSCursor(
        image: NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }, hotSpot: .zero)

    unowned let stage: CanvasStage
    var studio: Studio { stage.studio }
    var engine: Engine { stage.engine }

    private var gesture = Gesture.idle, tracking: NSTrackingArea?, ticker: Timer?
    private var sampler: StrokeSampler?, pending: [Dab] = [], lastSample: Sample?, lastAir = 0.0, lastMoveTime = 0.0, airHolding = false
    private var predictionNeedsSync = false
    private var oldCoalescing = true
    private var press = CGPoint.zero, panStart = CGPoint.zero, hover: CGPoint?, previousColor: InkColor?
    private var previousWasTransparent = false, sampledColor: InkColor?, pickDidSample = false
    private var hoverTilt = V2.zero
    private var canvasCursor: NSCursor?
    private enum ResizeAxisLock { case unlocked, horizontal, vertical }
    private var rotateStartScreen: CGFloat = 0, rotateStartAngle: CGFloat?
    private var rotateTriggerKeyCode: UInt16?
    private var rotationUsesShortcut = false
    private var zoomKeyCode: UInt16?
    private var zoomUsesShortcut = false
    private var zoomUsedDuringHold = false
    private var zoomDidDrag = false
    private var zoomStartValue: CGFloat = 1
    private var zoomAnchor = CGPoint.zero
    private var resizeAnchor = CGPoint.zero
    private var resizeStartSize: CGFloat = 0
    private var resizeStartHardness: CGFloat?
    private var resizeAxisLock: ResizeAxisLock = .unlocked
    private var heldKeyCodes = Set<UInt16>()
    private var heldModifiers = ShortcutModifiers()
    private var path: [CGPoint] = [], maskOp = MaskOp.replace
    private var gradientDrag: GradientDrag?
    private var transformStart = CGAffineTransform.identity, handle = -1
    var spaceHeld: Bool {
        get { heldKeyCodes.contains(KeyCodeMap.space) }
        set {
            if newValue { heldKeyCodes.insert(KeyCodeMap.space) } else { heldKeyCodes.remove(KeyCodeMap.space) }
        }
    }
    var optionHeld: Bool {
        get { heldModifiers.contains(.option) }
        set {
            if newValue { heldModifiers.insert(.option) } else { heldModifiers.remove(.option) }
        }
    }
    var isImageDropTarget = false
    private var eraserDevices = Set<Int>()
    private var ignoreTabletUntilLift = false
    private var liquifyDevice: Int?
    private var interruptedLiquifyDevices = Set<Int>()
    private var liquifyView: CGAffineTransform?
    private var pointerMonitor: Any?

    private var wandSession: WandDragSession?
    var hasCommittedSelection: Bool {
        if let wandSession { return wandSession.baseMask != nil }
        return engine.mask != nil
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(_ stage: CanvasStage) {
        self.stage = stage
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        registerForDraggedTypes([.fileURL])
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.tabletProximity, .tabletPoint, .mouseMoved]) { [weak self] event in
            if event.type == .mouseMoved { self?.trackPointerTarget(event) }
            if event.type == .tabletProximity || (event.type == .mouseMoved && event.subtype == .tabletProximity) {
                self?.trackProximity(event)
            } else if self?.isTabletPoint(event) == true {
                self?.trackPenHover(event)
            }
            return event
        }
    }

    deinit { if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) } }

    private func trackProximity(_ e: NSEvent) {
        let id = Int(e.deviceID)
        if e.isEnteringProximity && e.pointingDeviceType == .eraser {
            eraserDevices.insert(id)
        } else {
            eraserDevices.remove(id)
        }
        if !e.isEnteringProximity, liquifyDevice == id { endContact() }
        if !e.isEnteringProximity || eraserDevices.contains(id) {
            clearLiveTip()
        }
    }

    override func tabletProximity(with e: NSEvent) { trackProximity(e) }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseMoved, .mouseEnteredAndExited],
            owner: self, userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    private var canTrackPointer: Bool {
        guard let window else { return false }
        // A child palette can keep text focus while the pointer returns to the studio.
        return window.isKeyWindow || (window.isMainWindow && NSApp.isActive && NSApp.keyWindow?.parent === window)
    }

    private func receivesPointer(at point: CGPoint) -> Bool {
        guard bounds.contains(point), let window, let content = window.contentView else { return false }
        let location = convert(point, to: nil)
        guard window.contentLayoutRect.contains(location),
              content.hitTest(convert(point, to: content.superview)) === self
        else { return false }
        return !studio.panels.coversCanvas(at: window.convertPoint(toScreen: location))
    }

    private func trackPointerTarget(_ event: NSEvent) {
        guard let window else { return }
        guard canTrackPointer, event.window == nil || event.window === window else {
            leaveCanvas()
            return
        }
        let point = position(event)
        guard receivesPointer(at: point) else {
            leaveCanvas()
            return
        }
        if hover == nil || !window.isKeyWindow { movePointer(to: point) }
    }

    func refreshPointerLocation() {
        guard let window else { return }
        movePointer(to: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func leaveCanvas() {
        if hover != nil {
            hover = nil
            clearLiveTip()
        }
        if let canvasCursor, NSCursor.current === canvasCursor { NSCursor.arrow.set() }
        canvasCursor = nil
    }

    private var toolSupportsBrushResize: Bool {
        [.brush, .eraser, .smudge, .liquify].contains(studio.tool)
    }

    private var toolSupportsTempEyedropper: Bool {
        [.brush, .eraser, .smudge, .willow].contains(studio.tool)
    }

    private func resolvedActiveGesture(modifiers: ShortcutModifiers? = nil) -> ShortcutAction? {
        studio.shortcuts.resolveCanvasGesture(
            heldKeyCodes: heldKeyCodes,
            modifiers: modifiers ?? heldModifiers,
            toolSupportsBrushResize: toolSupportsBrushResize,
            toolSupportsTempEyedropper: toolSupportsTempEyedropper
        )
    }

    private func showsTip(at point: CGPoint) -> Bool {
        guard [.brush, .eraser, .smudge, .liquify].contains(studio.tool) else { return false }
        guard gesture != .zoom, gesture != .zoomReleased, gesture != .rotate, gesture != .rotateReleased,
              gesture != .resizeBrush, gesture != .resizeReleased
        else { return false }
        if gesture == .paint || gesture == .liquify {
            return bounds.contains(point) && engine.doc.bounds.contains(stage.docPoint(point))
        }
        guard gesture == .idle, resolvedActiveGesture() == nil else { return false }
        return bounds.contains(point) && engine.doc.bounds.contains(stage.docPoint(point))
    }

    func updatePointer() {
        guard canTrackPointer, let point = hover, receivesPointer(at: point) else {
            leaveCanvas()
            return
        }
        let cursor: NSCursor
        if gesture == .resizeBrush {
            cursor = resizeAxisLock == .vertical ? .resizeUpDown : .resizeLeftRight
        } else if gesture == .rotate || gesture == .pan {
            cursor = .closedHand
        } else if gesture == .zoom || gesture == .zoomReleased {
            cursor = .crosshair
        } else if gesture == .idle, let active = resolvedActiveGesture() {
            switch active {
            case .gestureResizeBrush: cursor = .resizeLeftRight
            case .gesturePan, .gestureRotate, .gestureRotateAlt: cursor = .openHand
            case .toolZoom, .gestureEyedropper: cursor = .crosshair
            default: cursor = .crosshair
            }
        } else if studio.tool == .hand || studio.tool == .move {
            cursor = .openHand
        } else if studio.tool == .zoom {
            cursor = .crosshair
        } else if showsTip(at: point) {
            cursor = Self.transparentCursor
        } else {
            cursor = .crosshair
        }
        canvasCursor = cursor
        cursor.set()
    }

    func position(_ e: NSEvent) -> CGPoint {
        let point = e.locationInWindow
        let location = e.window == nil ? (window?.convertPoint(fromScreen: point) ?? point) : point
        return convert(location, from: nil)
    }

    private func isTabletPoint(_ e: NSEvent) -> Bool {
        switch e.type {
        case .tabletPoint: return true
        case .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp: return e.subtype == .tabletPoint
        default: return false
        }
    }

    private func documentTilt(_ e: NSEvent) -> V2 {
        let rawTilt = V2(Float(e.tilt.x), -Float(e.tilt.y))
        let sx: Float = stage.flippedH ? -1 : 1
        let sy: Float = stage.flippedV ? -1 : 1
        let c = Float(cos(stage.rotation))
        let s = Float(sin(stage.rotation))
        let a = sx * c, b = sy * s, cc = -sx * s, d = sy * c
        return V2(a * rawTilt.x + b * rawTilt.y, cc * rawTilt.x + d * rawTilt.y)
    }

    func penSample(_ e: NSEvent) -> Sample {
        let tablet = isTabletPoint(e)
        let p = tablet ? e.pressure : 1
        let tilt = tablet ? documentTilt(e) : .zero
        return Sample(point: stage.docPoint(position(e)), pressure: clamp(p, 0.001, 1), tilt: tilt, time: e.timestamp)
    }

    private func trackPenHover(_ e: NSEvent) {
        guard gesture == .idle, studio.tool.isBrushStroke, canTrackPointer,
            let window, e.window == nil || e.window === window
        else { return }
        let point = position(e)
        guard receivesPointer(at: point) else {
            leaveCanvas()
            return
        }
        guard !eraserDevices.contains(Int(e.deviceID)) else {
            clearLiveTip()
            return
        }
        hoverTilt = documentTilt(e)
        syncLiveTip()
    }

    private func syncLiveTip() {
        let settings = sampler?.settings ?? studio.settings
        let tool = sampler?.tool ?? studio.tool
        let direction = tool.isBrushStroke && settings.profile.followDirection
            ? settings.profile.tiltDirection(hoverTilt, for: settings.brush) ?? sampler?.lastAngle
            : nil
        studio.inspector.brushParamsView.showLiveTipDirection(direction)
        needsDisplay = true
    }

    private func clearLiveTip() {
        hoverTilt = .zero
        studio.inspector.brushParamsView.showLiveTipDirection(nil)
        needsDisplay = true
    }

    private func movePointer(to point: CGPoint) {
        hover = point
        updatePointer()
        needsDisplay = true
    }

    override func mouseMoved(with e: NSEvent) {
        movePointer(to: position(e))
    }

    override func mouseEntered(with e: NSEvent) {
        movePointer(to: position(e))
    }

    override func mouseExited(with e: NSEvent) {
        leaveCanvas()
    }

    override func flagsChanged(with e: NSEvent) {
        heldModifiers = ShortcutModifiers(nsFlags: e.modifierFlags)
        updatePointer()
        needsDisplay = true
    }

    private func showBrushResizeHUD(size: CGFloat?, hardness: CGFloat?) {
        let radius = studio.activeTipSize * stage.zoom / 2
        let anchor = CGPoint(x: resizeAnchor.x - 16, y: max(46, resizeAnchor.y - radius + 12))
        let text: String
        if let hardness {
            text = "硬度 \(Int((hardness * 100).rounded()))%"
        } else if let size {
            if studio.tool == .liquify || abs(size.rounded() - size) < 0.05 {
                text = "\(Int(size.rounded())) px"
            } else {
                text = String(format: "%.1f px", size)
            }
        } else {
            return
        }
        stage.showTransientHUD(text: text, at: anchor)
    }

    private func modifiers(_ e: NSEvent) -> MaskOp {
        let f = e.modifierFlags
        if f.contains([.shift, .option]) { return .intersect }
        if f.contains(.shift) { return .add }
        if f.contains(.option) { return .subtract }
        return .replace
    }

    override func mouseDown(with e: NSEvent) {
        guard gesture == .idle else { return }
        if e.type == .leftMouseDown, isTabletPoint(e) { interruptedLiquifyDevices.remove(Int(e.deviceID)) }
        ignoreTabletUntilLift = false
        let v = position(e)
        guard receivesPointer(at: v) else {
            leaveCanvas()
            return
        }
        window?.makeFirstResponder(self)
        let p = stage.docPoint(v)
        let tool = studio.tool
        hover = v
        press = v
        panStart = stage.offset
        let currentMods = ShortcutModifiers(nsFlags: e.modifierFlags)
        heldModifiers = currentMods

        if let activeGesture = resolvedActiveGesture(modifiers: currentMods) {
            switch activeGesture {
            case .gestureResizeBrush:
                gesture = .resizeBrush
                resizeAnchor = v
                resizeStartSize = studio.activeTipSize
                resizeStartHardness = studio.activeTipHardness
                resizeAxisLock = .unlocked
                showBrushResizeHUD(size: resizeStartSize, hardness: nil)
                updatePointer()
                needsDisplay = true
                return
            case .gestureRotate, .gestureRotateAlt:
                gesture = .rotate
                rotateTriggerKeyCode = studio.shortcuts.gestureTrigger(for: activeGesture)?.keyCode
                rotationUsesShortcut = rotateTriggerKeyCode != nil
                rotateStartScreen = stage.screenRotation
                rotateStartAngle = rotationAngle(at: v)
                let deg = Int((stage.screenRotation * 180 / .pi).rounded())
                stage.showTransientHUD(text: "\(deg)°", at: v)
                updatePointer()
                return
            case .gesturePan:
                gesture = .pan
                updatePointer()
                return
            case .toolZoom:
                gesture = .zoom
                zoomUsesShortcut = zoomKeyCode != nil
                if zoomUsesShortcut { zoomUsedDuringHold = true }
                zoomDidDrag = false
                zoomStartValue = stage.zoom
                zoomAnchor = v
                updatePointer()
                return
            case .gestureEyedropper:
                guard engine.doc.bounds.contains(p) else { return }
                startPick(at: p)
                return
            default:
                break
            }
        }

        if tool == .hand {
            gesture = .pan
            updatePointer()
            return
        }
        if tool == .zoom {
            gesture = .zoom
            zoomUsesShortcut = false
            zoomDidDrag = false
            zoomStartValue = stage.zoom
            zoomAnchor = v
            updatePointer()
            return
        }
        if tool == .transform || tool == .move {
            guard engine.startTransform(), let f = engine.floating else { return }
            if e.type == .leftMouseDown && e.clickCount == 2 {
                engine.applyTransform()
                return
            }
            transformStart = f.transform
            handle = -1
            if tool == .transform {
                let hit = handles(f).enumerated().min { $0.element.distance(v) < $1.element.distance(v) }
                if let hit, hit.element.distance(v) < 12 { handle = hit.offset }
            }
            gesture = .transform
            return
        }
        guard engine.doc.bounds.contains(p) else { return }
        if tool == .picker {
            startPick(at: p)
            return
        }
        if tool == .liquify {
            let mode = studio.liquifyMode.displayedWithReflection(stage.flippedH != stage.flippedV)
            guard engine.beginLiquify(liquifySample(e), mode: mode, size: studio.liquifySize) else { return }
            gesture = .liquify
            liquifyView = stage.docToView
            liquifyDevice = isTabletPoint(e) ? Int(e.deviceID) : nil
            if studio.liquifyMode != .push {
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                    guard let self, let state = self.engine.stroke?.liquify else { return }
                    var held = state.previous
                    held.time = ProcessInfo.processInfo.systemUptime
                    if held.time - state.previous.time >= 1.0 / 90 { self.engine.moveLiquify(held) }
                }
                ticker = timer
                RunLoop.main.add(timer, forMode: .common)
            }
            updatePointer()
            needsDisplay = true
            return
        }
        if tool == .willow {
            let eraserEnd = isTabletPoint(e) && eraserDevices.contains(Int(e.deviceID))
            let effectiveMode: WillowMode = (eraserEnd || studio.isTransparentForeground) ? .erase : studio.willowMode
            if engine.beginWillow(at: p, zoom: stage.zoom, color: studio.settings.color,
                                  opacity: studio.willowOpacity, mode: effectiveMode,
                                  pigment: studio.settings.pigment) {
                gesture = .willow
                oldCoalescing = NSEvent.isMouseCoalescingEnabled
                NSEvent.isMouseCoalescingEnabled = false
                if eraserEnd { studio.root.updateOptions() }
            }
            return
        }
        maskOp = modifiers(e)
        if tool == .lasso {
            gesture = .lasso
            path = [p]
            needsDisplay = true
            return
        }
        if tool == .wand {
            beginWand(at: p, viewPoint: v, op: maskOp)
            return
        }
        if tool == .bucket {
            gesture = .fill
            studio.bucketFill(at: p)
            updatePointer()
            return
        }
        if tool == .gradient {
            guard engine.doc.editingMask || engine.doc.layers[engine.doc.active]?.info.kind == .paint, engine.doc.isVisible(engine.doc.active) else {
                studio.note("请选择可见的绘画图层")
                return
            }
            gesture = .gradient
            gradientDrag = GradientDrag(onMask: engine.doc.editingMask, start: p, end: p, layer: engine.doc.active,
                                        revision: engine.doc.revision, mask: engine.mask)
            needsDisplay = true
            return
        }
        let tablet = isTabletPoint(e)
        let t = (tablet && eraserDevices.contains(Int(e.deviceID))) ? Tool.eraser : tool
        let isErasing = t == .eraser || (t == .brush && studio.isTransparentForeground)
        let settings = studio.strokeSettings(for: t)
        guard engine.beginStroke(settings, t, erasing: isErasing) else { return }
        gesture = .paint
        sampler = StrokeSampler(settings, t, viewScale: stage.zoom)
        predictionNeedsSync = false
        oldCoalescing = NSEvent.isMouseCoalescingEnabled
        NSEvent.isMouseCoalescingEnabled = false
        add(e)
        updatePointer()
        flush()
        let now = ProcessInfo.processInfo.systemUptime
        lastAir = now
        lastMoveTime = now
        airHolding = false
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in self?.tick() }
        ticker = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func beginWand(at docPoint: CGPoint, viewPoint: CGPoint, op: MaskOp) {
        if let previous = wandSession {
            previous.computation?.cancel()
            if let preview = previous.latestMask, engine.mask === preview { engine.mask = previous.baseMask }
            wandSession = nil
        }
        let readPixels = engine.wandSourceReader(sampleAllLayers: studio.settings.wandSampleAllLayers)
        let opts = WandOptions(
            tolerance: studio.settings.tolerance,
            contiguous: studio.settings.wandContiguous,
            sampleAllLayers: studio.settings.wandSampleAllLayers,
            antiAlias: studio.settings.wandAntiAlias,
            feather: studio.settings.wandFeather,
            expand: studio.settings.wandExpand
        )
        let session = WandDragSession(
            readPixels: readPixels,
            width: engine.doc.width,
            height: engine.doc.height,
            seedX: clamp(Int(docPoint.x), 0, max(0, engine.doc.width - 1)),
            seedY: clamp(Int(docPoint.y), 0, max(0, engine.doc.height - 1)),
            op: op,
            baseMask: engine.mask,
            baseDocRevision: engine.doc.revision,
            startX: viewPoint.x,
            options: opts
        )
        wandSession = session
        gesture = .wander
        scheduleWandCompute(session)
    }

    private func scheduleWandCompute(_ session: WandDragSession) {
        session.latestGeneration += 1
        if let current = session.computation { current.cancel(); return }
        let progress = Progress(totalUnitCount: 1)
        session.computation = progress
        let targetGen = session.latestGeneration
        var opts = session.baseOptions
        opts.tolerance = session.currentTolerance

        let gpu = engine.gpu
        studio.selectionQueue.async { [weak self, weak session] in
            guard let session else { return }
            let outcome = Result { () throws -> PixelMask? in
                guard !progress.isCancelled else { return nil }
                let bytes = PixelMask.wand(try session.pixels(), session.width, session.height, session.seedX, session.seedY,
                                           options: opts, progress: progress)
                guard !progress.isCancelled else { return nil }
                return PixelMask(PixelMask.combine(session.baseMask, bytes, session.op), session.width, session.height, gpu)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wandSession === session else { return }
                session.computation = nil
                guard self.engine.doc.revision == session.baseDocRevision else {
                    self.wandSession = nil
                    self.stage.hideWandHUD()
                    if let preview = session.latestMask, self.engine.mask === preview {
                        self.engine.mask = session.baseMask
                        self.stage.redraw()
                    }
                    return
                }
                guard session.latestGeneration == targetGen else {
                    self.scheduleWandCompute(session)
                    return
                }
                let result: PixelMask
                do {
                    guard let selection = try outcome.get() else { return }
                    result = selection
                } catch {
                    self.wandSession = nil
                    self.stage.hideWandHUD()
                    if let preview = session.latestMask, self.engine.mask === preview {
                        self.engine.mask = session.baseMask
                        self.stage.redraw()
                    }
                    self.studio.note(error.localizedDescription)
                    return
                }
                session.computedGeneration = targetGen
                session.latestMask = result
                if session.isFinished {
                    self.commitWandSession(session, selection: result)
                } else {
                    self.engine.mask = result
                    self.stage.redraw()
                }
            }
        }
    }

    private func commitWandSession(_ session: WandDragSession, selection: PixelMask) {
        wandSession = nil
        stage.hideWandHUD()
        engine.mask = session.baseMask
        engine.applySelection(selection)
        studio.root.updateWandToleranceUI(studio.settings.tolerance)
    }

    private func add(_ e: NSEvent) {
        if isTabletPoint(e) && e.pressure <= 0 { return }
        let now = penSample(e)
        guard now != lastSample else { return }
        let moved = lastSample.map { now.point.distance($0.point) > 0.5 } ?? true
        pending.append(contentsOf: sampler?.input(now) ?? [])
        predictionNeedsSync = true
        lastSample = now
        hoverTilt = now.tilt
        syncLiveTip()
        if moved {
            let uptime = ProcessInfo.processInfo.systemUptime
            lastMoveTime = uptime
            lastAir = uptime
            airHolding = false
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if sampler?.tool.isBrushStroke == true, sampler?.settings.brush == .air, let sample = lastSample {
            if !airHolding {
                if now - lastMoveTime >= 0.10 {
                    airHolding = true
                    lastAir = now
                    pending.append(contentsOf: sampler!.airHold(sample, elapsed: 1.0 / 55.0))
                    predictionNeedsSync = true
                }
            } else if now - lastAir >= 1.0 / 55.0 {
                pending.append(contentsOf: sampler!.airHold(sample, elapsed: now - lastAir))
                predictionNeedsSync = true
                lastAir = now
            }
        }
        flush(now: now)
        engine.expirePredictionIfNeeded(now: now)
    }

    private func flush(now: TimeInterval = ProcessInfo.processInfo.systemUptime, syncPrediction: Bool = true) {
        if !pending.isEmpty {
            engine.paint(pending)
            pending.removeAll(keepingCapacity: true)
        }
        if syncPrediction && predictionNeedsSync {
            predictionNeedsSync = false
            let predicted = sampler?.predictedDabs() ?? []
            if !predicted.isEmpty, let sampler {
                let ms = sampler.settings.strokeProfile(for: sampler.tool).predictionMs
                let ttl = max(0.035, Double(ms) * 0.0015 + 0.016)
                engine.setPrediction(predicted, expiresIn: ttl, now: now)
            } else {
                engine.clearPrediction()
            }
        }
    }

    func finishLiquifyIfViewChanged() {
        if let view = liquifyView, view != stage.docToView { endContact() }
    }

    private func liquifySample(_ event: NSEvent) -> Sample {
        var sample = penSample(event)
        sample.time = ProcessInfo.processInfo.systemUptime
        if isTabletPoint(event), event.pressure <= 0, let previous = engine.stroke?.liquify?.previous {
            sample.pressure = previous.pressure
        }
        return sample
    }

    @discardableResult func cancelLiquifyContact() -> Bool {
        guard gesture == .liquify else { return false }
        engine.cancelLiquify()
        endContact()
        return true
    }

    func endContact() {
        if gesture == .liquify {
            ticker?.invalidate()
            ticker = nil
            if let device = liquifyDevice { interruptedLiquifyDevices.insert(device) }
            liquifyDevice = nil
            liquifyView = nil
            gesture = .idle
            if engine.stroke?.liquify != nil { engine.endStroke() }
            needsDisplay = true
            return
        }
        if cancelWillowContact() { return }
        guard gesture == .paint else { return }
        ticker?.invalidate()
        ticker = nil
        predictionNeedsSync = false
        engine.clearPrediction()
        pending.append(contentsOf: sampler?.finish() ?? [])
        flush(syncPrediction: false)
        engine.endStroke()
        sampler = nil
        lastSample = nil
        airHolding = false
        NSEvent.isMouseCoalescingEnabled = oldCoalescing
        gesture = .idle
        clearLiveTip()
    }

    @discardableResult func cancelWillowContact() -> Bool {
        guard gesture == .willow else { return false }
        gesture = .idle
        ignoreTabletUntilLift = true
        NSEvent.isMouseCoalescingEnabled = oldCoalescing
        engine.cancelWillow()
        studio.root.updateOptions()
        return true
    }

    func cancelGesture() {
        _ = cancelBrushResize()
        endContact()
        _ = cancelGradient()
        if let session = wandSession {
            session.computation?.cancel()
            wandSession = nil
            engine.mask = session.baseMask
            stage.redraw()
        }
        stage.hideTransientHUD()
        gesture = .idle
        heldKeyCodes.removeAll()
        heldModifiers = []
        rotateTriggerKeyCode = nil
        rotationUsesShortcut = false
        zoomKeyCode = nil
        zoomUsesShortcut = false
        zoomUsedDuringHold = false
        zoomDidDrag = false
        resizeAxisLock = .unlocked
        path = []
        previousColor = nil
        previousWasTransparent = false
        sampledColor = nil
        pickDidSample = false
        clearLiveTip()
        updatePointer()
    }

    private func startPick(at p: CGPoint) {
        gesture = .pick
        updatePointer()
        previousColor = studio.settings.color
        previousWasTransparent = studio.isTransparentForeground
        sampledColor = nil
        pickDidSample = false
        if !engine.doc.editingMask && studio.eyedropperSampleSource == .currentLayer && !engine.doc.isVisible(engine.doc.active) {
            studio.note("当前图层已隐藏")
        }
        pick(p)
    }

    @discardableResult func cancelBrushResize() -> Bool {
        guard gesture == .resizeBrush else { return false }
        studio.applyInteractiveTipResize(size: resizeStartSize, hardness: resizeStartHardness)
        studio.commitInteractiveTipResize()
        gesture = .resizeReleased
        resizeAxisLock = .unlocked
        stage.hideTransientHUD()
        updatePointer()
        needsDisplay = true
        return true
    }

    @discardableResult func cancelGradient() -> Bool {
        guard gradientDrag != nil else { return false }
        gradientDrag = nil
        gesture = .idle
        needsDisplay = true
        updatePointer()
        return true
    }

    private func gradientEnd(_ point: CGPoint, from start: CGPoint, modifiers: NSEvent.ModifierFlags) -> CGPoint {
        guard modifiers.contains(.shift), studio.gradient.shape == .linear else { return point }
        let x = point.x - start.x, y = point.y - start.y
        let length = hypot(x, y)
        let step = CGFloat.pi / 4
        let angle = (atan2(y, x) / step).rounded() * step
        return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
    }

    private func pick(_ p: CGPoint) {
        let color = engine.doc.editingMask
            ? engine.sampleLayerMask(p)
            : engine.sample(p, source: studio.eyedropperSampleSource)
        sampledColor = color
        if let color {
            pickDidSample = true
            studio.setColor(color, remember: false)
        }
        needsDisplay = true
    }

    private func rotationAngle(at position: CGPoint) -> CGFloat? {
        let center = stage.viewport.center
        guard position.distance(center) >= 8 else { return nil }
        return atan2(position.y - center.y, position.x - center.x)
    }

    private func finishRotationContact() {
        gesture = .rotateReleased
        stage.hideTransientHUD()
        updatePointer()
        needsDisplay = true
    }

    func cancelRotation() -> Bool {
        guard gesture == .rotate else { return false }
        stage.setScreenRotation(rotateStartScreen)
        finishRotationContact()
        return true
    }

    override func mouseDragged(with e: NSEvent) {
        finishLiquifyIfViewChanged()
        if let device = liquifyDevice, isTabletPoint(e), device != Int(e.deviceID) { return }
        let v = position(e)
        let p = stage.docPoint(v)
        movePointer(to: v)
        switch gesture {
        case .liquify: engine.moveLiquify(liquifySample(e))
        case .paint: add(e)
        case .gradient:
            if let start = gradientDrag?.start {
                gradientDrag?.end = gradientEnd(p, from: start, modifiers: e.modifierFlags)
                needsDisplay = true
            }
        case .pan:
            stage.fitted = false
            stage.offset = CGPoint(x: panStart.x + v.x - press.x, y: panStart.y + v.y - press.y)
            stage.redraw()
        case .rotate:
            guard let angle = rotationAngle(at: v) else { return }
            let startAngle = rotateStartAngle ?? angle
            rotateStartAngle = startAngle
            var nextScreen = rotateStartScreen + (angle - startAngle)
            if e.modifierFlags.contains(.shift) {
                nextScreen = (nextScreen / (.pi / 12)).rounded() * (.pi / 12)
            }
            stage.setScreenRotation(nextScreen, at: stage.viewport.center)
            let deg = Int((stage.screenRotation * 180 / .pi).rounded())
            stage.showTransientHUD(text: "\(deg)°", at: v)
        case .zoom:
            guard zoomDidDrag || press.distance(v) >= 3 else { return }
            zoomDidDrag = true
            let delta = (v.x - press.x) + (v.y - press.y)
            stage.setZoom(zoomStartValue * exp(clamp(delta * 0.007, -6, 6)), at: zoomAnchor)
        case .resizeBrush:
            let dx = v.x - resizeAnchor.x
            let dy = v.y - resizeAnchor.y
            let canAdjustHardness = studio.shortcuts.resizeGestureAdjustsHardness && resizeStartHardness != nil
            if resizeAxisLock == .unlocked {
                guard hypot(dx, dy) >= 6 else { return }
                resizeAxisLock = (canAdjustHardness && abs(dy) > abs(dx)) ? .vertical : .horizontal
                updatePointer()
            }
            switch resizeAxisLock {
            case .horizontal, .unlocked:
                let minSize: CGFloat = studio.tool == .liquify ? LiquifyStroke.sizes.lowerBound : 1
                let maxSize: CGFloat = studio.tool == .liquify ? LiquifyStroke.sizes.upperBound : 512
                let raw = resizeStartSize + (dx * 2) / max(stage.zoom, 0.05)
                let clamped = clamp(raw, minSize, maxSize)
                let size = studio.tool == .liquify ? clamped.rounded() : (clamped * 10).rounded() / 10
                studio.applyInteractiveTipResize(size: size, hardness: nil)
                showBrushResizeHUD(size: size, hardness: nil)
            case .vertical:
                guard let startHardness = resizeStartHardness else { return }
                // Up (negative dy in flipped coordinates) increases hardness; down decreases hardness.
                let nextHardness = clamp(startHardness - dy / 120, 0, 1)
                studio.applyInteractiveTipResize(size: studio.activeTipSize, hardness: nextHardness)
                showBrushResizeHUD(size: nil, hardness: nextHardness)
            }
            needsDisplay = true
        case .willow:
            engine.willow?.append(p)
            stage.metal.needsDisplay = true
        case .pick: pick(p)
        case .lasso:
            if path.last!.distance(p) * stage.zoom >= 1.5 { path.append(p) }
            needsDisplay = true
        case .transform:
            dragTransform(p, shift: e.modifierFlags.contains(.shift), skew: e.modifierFlags.contains(.option))
        case .wander:
            guard let session = wandSession else { return }
            if !session.didDragPastThreshold && press.distance(v) >= 4 {
                session.didDragPastThreshold = true
            }
            guard session.didDragPastThreshold else { return }
            let dx = v.x - session.startX
            let nextTolerance = clamp(session.initialTolerance + Int((dx / 2.2).rounded()), 0, 255)
            stage.showWandHUD(tolerance: nextTolerance, at: v)
            if nextTolerance != session.currentTolerance {
                session.currentTolerance = nextTolerance
                studio.settings.tolerance = nextTolerance
                studio.root.updateWandToleranceUI(nextTolerance)
                scheduleWandCompute(session)
            }
        default: break
        }
    }

    override func mouseUp(with e: NSEvent) {
        finishLiquifyIfViewChanged()
        if isTabletPoint(e) {
            interruptedLiquifyDevices.remove(Int(e.deviceID))
            if let device = liquifyDevice, device != Int(e.deviceID) { return }
        }
        ignoreTabletUntilLift = false
        let v = position(e)
        let p = stage.docPoint(v)
        hover = v
        switch gesture {
        case .liquify:
            engine.moveLiquify(liquifySample(e))
            liquifyDevice = nil
            endContact()
        case .paint:
            if !isTabletPoint(e) || e.pressure > 0 {
                add(e)
            } else if let last = lastSample, last.point.distance(p) > 0.5 {
                var tail = last
                tail.point = p
                tail.time = e.timestamp
                pending.append(contentsOf: sampler?.input(tail) ?? [])
            }
            endContact()
            if isTabletPoint(e) { trackPenHover(e) }
        case .willow:
            engine.willow?.append(p)
            gesture = .idle
            NSEvent.isMouseCoalescingEnabled = oldCoalescing
            engine.finishWillow()
            studio.root.updateOptions()
        case .gradient:
            if let drag = gradientDrag, engine.doc.editingMask == drag.onMask, engine.doc.active == drag.layer, engine.doc.revision == drag.revision,
               engine.mask === drag.mask, drag.start.distance(p) * stage.zoom >= 2 {
                let end = gradientEnd(p, from: drag.start, modifiers: e.modifierFlags)
                engine.applyGradient(studio.colorGradient, operation: .fill(from: drag.start, to: end, shape: studio.gradient.shape),
                                     opacity: studio.gradient.opacity)
            }
            gradientDrag = nil
        case .lasso:
            path.append(p)
            let polygon = path
            path = []
            studio.lasso(polygon, op: maskOp)
        case .pick:
            pick(p)
            if pickDidSample { studio.rememberColor() }
            previousColor = nil
            previousWasTransparent = false
            sampledColor = nil
            pickDidSample = false
        case .transform:
            if studio.tool == .move { engine.applyTransform() }
        case .rotate:
            stage.hideTransientHUD()
        case .zoom:
            if !zoomDidDrag {
                stage.setZoom(stage.zoom * (e.modifierFlags.contains(.option) ? 0.8 : 1.25), at: v)
            }
            zoomDidDrag = false
            zoomUsesShortcut = false
        case .zoomReleased:
            zoomDidDrag = false
            zoomUsesShortcut = false
        case .resizeBrush:
            stage.hideTransientHUD()
            studio.commitInteractiveTipResize()
            resizeAxisLock = .unlocked
        case .resizeReleased:
            stage.hideTransientHUD()
            resizeAxisLock = .unlocked
        case .wander:
            stage.hideWandHUD()
            if let session = wandSession {
                session.isFinished = true
                if !session.isComputing,
                    session.computedGeneration == session.latestGeneration,
                    let selection = session.latestMask
                {
                    commitWandSession(session, selection: selection)
                }
            }
        default: break
        }
        gesture = .idle
        updatePointer()
        needsDisplay = true
    }

    override func tabletPoint(with e: NSEvent) {
        if isTabletPoint(e), interruptedLiquifyDevices.contains(Int(e.deviceID)) {
            if e.pressure <= 0 { interruptedLiquifyDevices.remove(Int(e.deviceID)) }
            return
        }
        if ignoreTabletUntilLift {
            if e.pressure <= 0 { ignoreTabletUntilLift = false }
            return
        }
        if e.pressure > 0 {
            if gesture == .idle { mouseDown(with: e) } else { mouseDragged(with: e) }
        } else if gesture != .idle && gesture != .pan {
            mouseUp(with: e)
        } else {
            movePointer(to: position(e))
        }
    }

    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.intersection([.command, .option, .control]).isEmpty && e.hasPreciseScrollingDeltas {
            stage.offset.x += e.scrollingDeltaX
            stage.offset.y += e.scrollingDeltaY
            stage.fitted = false
            stage.redraw()
        } else {
            stage.setZoom(stage.zoom * exp(clamp(e.scrollingDeltaY * 0.055, -0.7, 0.7)), at: position(e))
        }
    }

    override func magnify(with e: NSEvent) { stage.setZoom(stage.zoom * (1 + e.magnification), at: position(e)) }
    override func rotate(with event: NSEvent) {
        stage.rotateBy(-CGFloat(event.rotation) * .pi / 180, at: position(event))
        if (event.phase == .ended || event.phase == .cancelled) && abs(stage.screenRotation) < 0.008 {
            stage.setScreenRotation(0, at: position(event))
        }
    }
    private func shouldCaptureGestureKey(_ code: UInt16, modifiers: ShortcutModifiers, event: NSEvent) -> Bool {
        if studio.shortcuts.action(forKeyDown: event, canvasOnly: true) != nil {
            return false
        }
        guard studio.shortcuts.isGestureTriggerKey(code) else { return false }
        let gestureActions: [ShortcutAction] = [.gesturePan, .gestureRotate, .gestureRotateAlt, .gestureResizeBrush, .gestureEyedropper]
        for action in gestureActions {
            guard let trigger = studio.shortcuts.gestureTrigger(for: action), trigger.keyCode == code else { continue }
            if trigger.modifiers == modifiers {
                return true
            }
            if modifiers.isEmpty && !trigger.modifiers.isEmpty {
                return true
            }
        }
        return false
    }

    override func keyDown(with e: NSEvent) {
        let mods = ShortcutModifiers(nsFlags: e.modifierFlags)
        heldModifiers = mods
        if let code = KeyCodeMap.resolvedKeyCode(from: e) {
            if let springZoom = studio.shortcuts.springZoomKeyCode(),
               code == springZoom,
               mods.intersection([.command, .control, .option, .shift]).isEmpty
            {
                if !e.isARepeat && zoomKeyCode == nil && gesture == .idle {
                    heldKeyCodes.insert(code)
                    zoomKeyCode = code
                    zoomUsedDuringHold = false
                    updatePointer()
                    needsDisplay = true
                }
                return
            }
            if shouldCaptureGestureKey(code, modifiers: mods, event: e) {
                if !e.isARepeat {
                    heldKeyCodes.insert(code)
                    updatePointer()
                    needsDisplay = true
                }
                return
            }
        }
        if !studio.key(e) { super.keyDown(with: e) }
    }

    override func keyUp(with e: NSEvent) {
        heldModifiers = ShortcutModifiers(nsFlags: e.modifierFlags)
        let code = KeyCodeMap.resolvedKeyCode(from: e) ?? e.keyCode
        let wasHeld = heldKeyCodes.remove(code) != nil
        if code == zoomKeyCode {
            releaseZoomShortcut(allowToolToggle: true)
            return
        }
        if gesture == .rotate && rotationUsesShortcut && code == rotateTriggerKeyCode {
            rotateTriggerKeyCode = nil
            rotationUsesShortcut = false
            finishRotationContact()
            return
        }
        if wasHeld {
            updatePointer()
            needsDisplay = true
            return
        }
        super.keyUp(with: e)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        heldKeyCodes.removeAll()
        heldModifiers = []
        if cancelBrushResize() || gesture == .resizeReleased {
            gesture = .idle
        }
        if gesture == .rotate && rotationUsesShortcut {
            rotateTriggerKeyCode = nil
            rotationUsesShortcut = false
            finishRotationContact()
        }
        releaseZoomShortcut(allowToolToggle: false)
        updatePointer()
        needsDisplay = true
        return true
    }

    private func releaseZoomShortcut(allowToolToggle: Bool) {
        guard let code = zoomKeyCode else { return }
        zoomKeyCode = nil
        heldKeyCodes.remove(code)
        let used = zoomUsedDuringHold
        zoomUsedDuringHold = false
        if gesture == .zoom && zoomUsesShortcut {
            gesture = .zoomReleased
            zoomUsesShortcut = false
        } else if allowToolToggle && !used && gesture == .idle && studio.tool != .zoom {
            studio.use(.zoom)
        }
        updatePointer()
        needsDisplay = true
    }

    private func handles(_ f: Floating) -> [CGPoint] {
        let c = f.corners.map(stage.viewPoint)
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        let top = mid(c[0], c[1])
        let center = mid(c[0], c[2])
        let len = max(0.1, top.distance(center))
        return [
            c[0], top, c[1], mid(c[1], c[2]), c[2], mid(c[2], c[3]), c[3], mid(c[3], c[0]),
            CGPoint(x: top.x + (top.x - center.x) / len * 25, y: top.y + (top.y - center.y) / len * 25),
        ]
    }

    private func dragTransform(_ p: CGPoint, shift: Bool, skew: Bool) {
        guard let f = engine.floating else { return }
        let initial = stage.docPoint(press)
        let center = f.bounds.center.applying(transformStart)
        if handle < 0 {
            engine.setTransform(
                transformStart.concatenating(CGAffineTransform(translationX: p.x - initial.x, y: p.y - initial.y)))
            return
        }
        if handle == 8 {
            var angle = atan2(p.y - center.y, p.x - center.x) - atan2(initial.y - center.y, initial.x - center.x)
            if shift { angle = (angle / (.pi / 12)).rounded() * (.pi / 12) }
            let r = CGAffineTransform(translationX: -center.x, y: -center.y).concatenating(
                CGAffineTransform(rotationAngle: angle)
            ).concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            engine.setTransform(transformStart.concatenating(r))
            return
        }
        let b = f.bounds
        let nx = [0.0, 0.5, 1, 1, 1, 0.5, 0, 0][handle]
        let ny = [0.0, 0, 0, 0.5, 1, 1, 1, 0.5][handle]
        let anchor = CGPoint(x: b.minX + b.width * (1 - nx), y: b.minY + b.height * (1 - ny))
        let inv = transformStart.inverted()
        let a = initial.applying(inv)
        let d = p.applying(inv)
        if skew && (nx == 0.5 || ny == 0.5) {
            let shear =
                nx == 0.5
                ? CGAffineTransform(a: 1, b: 0, c: (d.x - a.x) / (a.y - anchor.y), d: 1, tx: 0, ty: 0)
                : CGAffineTransform(a: 1, b: (d.y - a.y) / (a.x - anchor.x), c: 0, d: 1, tx: 0, ty: 0)
            guard shear.b.isFinite, shear.c.isFinite else { return }
            let t = CGAffineTransform(translationX: -anchor.x, y: -anchor.y).concatenating(shear).concatenating(
                CGAffineTransform(translationX: anchor.x, y: anchor.y))
            engine.setTransform(t.concatenating(transformStart))
            return
        }
        var sx = nx == 0.5 ? 1 : (d.x - anchor.x) / (a.x - anchor.x)
        var sy = ny == 0.5 ? 1 : (d.y - anchor.y) / (a.y - anchor.y)
        if shift && nx != 0.5 && ny != 0.5 {
            let m = max(abs(sx), abs(sy))
            sx = sx < 0 ? -m : m
            sy = sy < 0 ? -m : m
        }
        guard sx.isFinite, sy.isFinite, abs(sx) > 0.005, abs(sy) > 0.005 else { return }
        let s = CGAffineTransform(translationX: -anchor.x, y: -anchor.y).concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(translationX: anchor.x, y: anchor.y))
        engine.setTransform(s.concatenating(transformStart))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isImageDropTarget {
            let inset = bounds.insetBy(dx: 10, dy: 10)
            if inset.width > 16, inset.height > 16 {
                let path = NSBezierPath(roundedRect: inset, xRadius: 16, yRadius: 16)
                NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
                path.fill()
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 2.5
                path.setLineDash([8, 5], count: 2, phase: 0)
                path.stroke()
            }
        }
        if let drag = gradientDrag {
            let start = stage.viewPoint(drag.start)
            let end = stage.viewPoint(drag.end)
            let path = NSBezierPath()
            path.move(to: start)
            path.line(to: end)
            if studio.gradient.shape == .radial {
                let radius = start.distance(end)
                path.appendOval(in: CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2))
            }
            NSColor.black.withAlphaComponent(0.76).setStroke()
            path.lineWidth = 3
            path.stroke()
            NSColor.white.setStroke()
            path.lineWidth = 1
            path.stroke()
            let colors = [studio.colorGradient.color(at: 0), studio.colorGradient.color(at: 1)]
            for (point, value) in zip([start, end], colors) {
                let handle = NSBezierPath(ovalIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                InkColor(value.x, value.y, value.z).ns.setFill()
                handle.fill()
                handle.stroke()
            }
        }
        if gesture == .lasso, path.count > 1 {
            let line = NSBezierPath()
            line.move(to: stage.viewPoint(path[0]))
            for p in path.dropFirst() { line.line(to: stage.viewPoint(p)) }
            line.close()
            NSColor.black.withAlphaComponent(0.8).setStroke()
            line.lineWidth = 1.6
            line.stroke()
            NSColor.white.setStroke()
            line.setLineDash([4, 4], count: 2, phase: 0)
            line.lineWidth = 1
            line.stroke()
        }
        if let f = engine.floating, studio.tool == .transform {
            let h = handles(f)
            let b = NSBezierPath()
            b.move(to: h[0])
            for i in [2, 4, 6] { b.line(to: h[i]) }
            b.close()
            b.move(to: h[1])
            b.line(to: h[8])
            Theme.accent.setStroke()
            b.lineWidth = 1.5
            b.stroke()
            for (i, p) in h.enumerated() {
                let r = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
                let s = i == 8 ? NSBezierPath(ovalIn: r) : NSBezierPath(rect: r)
                NSColor.white.setFill()
                s.fill()
                Theme.ink.setStroke()
                s.stroke()
            }
        }
        if gesture == .resizeBrush {
            let tool = studio.tool
            let settings = studio.strokeSettings(for: tool)
            let diameter = studio.activeTipSize
            let radius = diameter * stage.zoom / 2
            let isErasing = tool == .eraser || (tool == .brush && studio.isTransparentForeground)
            let tipPath = buildTipPath(at: resizeAnchor, tool: tool, settings: settings, diameter: diameter)

            if radius >= 3.5 {
                let hardness = CGFloat(studio.activeTipHardness ?? 1)
                let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                let tint: NSColor = isErasing ? .systemRed : .controlAccentColor
                NSGraphicsContext.saveGraphicsState()
                tipPath.addClip()
                if reduceTransparency || !tool.isBrushStroke {
                    tint.withAlphaComponent(highContrast ? 0.28 : 0.18).setFill()
                    tipPath.fill()
                } else {
                    let centerAlpha: CGFloat = highContrast ? 0.42 : 0.30
                    let shoulderAlpha: CGFloat = highContrast ? 0.34 : 0.24
                    let innerStop = clamp(hardness * 0.88, 0.05, 0.94)
                    if let grad = NSGradient(
                        colors: [
                            tint.withAlphaComponent(centerAlpha),
                            tint.withAlphaComponent(shoulderAlpha),
                            tint.withAlphaComponent(0.02),
                        ],
                        atLocations: [0, innerStop, 1],
                        colorSpace: .sRGB
                    ) {
                        let b = tipPath.bounds
                        grad.draw(fromCenter: resizeAnchor, radius: 0, toCenter: resizeAnchor, radius: max(b.width, b.height) * 0.5, options: [])
                    }
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            strokeTipPath(tipPath, center: resizeAnchor, radius: radius, isErasing: isErasing)
            return
        }
        guard let p = hover,
            gesture != .rotate, gesture != .rotateReleased, gesture != .zoom, gesture != .zoomReleased,
            gesture != .resizeReleased,
            engine.doc.bounds.contains(stage.docPoint(p))
        else { return }
        if gesture == .pick, let prior = previousColor {
            let c = CGPoint(x: p.x, y: p.y - 31)
            let r = CGRect(x: c.x - 18, y: c.y - 18, width: 36, height: 36)
            let leftHalf = CGRect(x: r.minX, y: r.minY, width: 18, height: 36)
            let rightHalf = CGRect(x: c.x, y: r.minY, width: 18, height: 36)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: r).addClip()
            if previousWasTransparent {
                Theme.drawTransparencyCheckerboard(in: leftHalf, cellSize: 4, appearance: effectiveAppearance)
            } else {
                prior.ns.setFill()
                leftHalf.fill()
            }
            if let live = sampledColor {
                live.ns.setFill()
                rightHalf.fill()
            } else {
                Theme.drawTransparencyCheckerboard(in: rightHalf, cellSize: 4, appearance: effectiveAppearance)
            }
            NSGraphicsContext.restoreGraphicsState()
            let outerRing = NSBezierPath(ovalIn: r.insetBy(dx: -0.75, dy: -0.75))
            NSColor.black.withAlphaComponent(0.35).setStroke()
            outerRing.lineWidth = 1
            outerRing.stroke()
            let ring = NSBezierPath(ovalIn: r)
            NSColor.white.setStroke()
            ring.lineWidth = 2
            ring.stroke()
            if engine.doc.editingMask || studio.eyedropperSampleSource == .currentLayer {
                let badgeText = engine.doc.editingMask ? "蒙版" : "当前图层"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ]
                let textSize = (badgeText as NSString).size(withAttributes: attrs)
                let pillW = ceil(textSize.width) + 10
                let pillH: CGFloat = 15
                let pillRect = CGRect(x: round(c.x - pillW * 0.5), y: round(r.maxY + 4), width: pillW, height: pillH)
                NSColor.black.withAlphaComponent(0.72).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.5, yRadius: pillH * 0.5).fill()
                (badgeText as NSString).draw(
                    at: CGPoint(x: pillRect.minX + 5, y: pillRect.minY + (pillH - textSize.height) * 0.5),
                    withAttributes: attrs
                )
            }
        } else if showsTip(at: p) {
            let tool = sampler?.tool ?? studio.tool
            let settings = sampler?.settings ?? studio.strokeSettings(for: tool)
            let liquifyDiameter = engine.stroke?.liquify.map { 2 * $0.radius } ?? studio.liquifySize
            let diameter = tool == .liquify ? liquifyDiameter : settings.size
            let radius = diameter * stage.zoom / 2
            let isErasing = tool == .eraser || (tool == .brush && studio.isTransparentForeground)
            let tipPath = buildTipPath(at: p, tool: tool, settings: settings, diameter: diameter)
            strokeTipPath(tipPath, center: p, radius: radius, isErasing: isErasing)
        }
    }

    private func buildTipPath(at center: CGPoint, tool: Tool, settings: BrushSettings, diameter: CGFloat) -> NSBezierPath {
        let radius = diameter * stage.zoom / 2
        if tool.isBrushStroke {
            let prof = settings.strokeProfile(for: tool)
            let brush = settings.brush
            let scale = prof.tipScale(for: brush, pressure: lastSample?.pressure ?? 1, tilt: hoverTilt)
            let rx = max(2, radius * CGFloat(scale.width))
            let ry = max(1.5, rx * CGFloat(scale.aspect))
            let rect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
            let tipPath: NSBezierPath
            switch prof.tipShape {
            case .flat:
                let cr = min(rx, ry) * 0.28
                tipPath = NSBezierPath(roundedRect: rect, xRadius: cr, yRadius: cr)
            case .bristle:
                tipPath = NSBezierPath(roundedRect: rect, xRadius: rx * 0.53, yRadius: ry * 0.53)
            case .obtuseTriangle:
                tipPath = BrushTipShape.obtuseTriangleOutline(radius: rx, aspect: ry / rx)
            case .round, .grain:
                tipPath = NSBezierPath(ovalIn: rect)
            }
            let sx: CGFloat = stage.flippedH ? -1 : 1
            let sy: CGFloat = stage.flippedV ? -1 : 1
            let c = cos(stage.rotation)
            let s = sin(stage.rotation)
            let unitDocToView = AffineTransform(m11: sx * c, m12: sy * s, m21: -sx * s, m22: sy * c, tX: 0, tY: 0)
            let direction = prof.tiltDirection(hoverTilt, for: brush) ?? (prof.followDirection ? sampler?.lastAngle ?? 0 : 0)
            tipPath.transform(using: AffineTransform(rotationByRadians: CGFloat(direction) + CGFloat(prof.angle) * .pi / 180))
            tipPath.transform(using: unitDocToView)
            tipPath.transform(using: AffineTransform(translationByX: center.x, byY: center.y))
            return tipPath
        }
        let rx = max(2, radius)
        return NSBezierPath(ovalIn: CGRect(x: center.x - rx, y: center.y - rx, width: rx * 2, height: rx * 2))
    }

    private func strokeTipPath(_ tipPath: NSBezierPath, center: CGPoint, radius: CGFloat, isErasing: Bool) {
        if isErasing && radius >= 6 {
            tipPath.setLineDash([5, 3], count: 2, phase: 0)
        }
        NSColor.black.withAlphaComponent(0.57).setStroke()
        tipPath.lineWidth = 2
        tipPath.stroke()
        NSColor.white.withAlphaComponent(0.92).setStroke()
        tipPath.lineWidth = 0.85
        tipPath.stroke()
        if isErasing && radius < 6 {
            let dot = NSBezierPath(ovalIn: CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3))
            Theme.accent.setFill()
            dot.fill()
        }
    }
}
