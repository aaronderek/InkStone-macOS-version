import AppKit

// MARK: - Artboard Illustration Renderer

enum CanvasArtboardRenderer {
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func pageRect(width: Int, height: Int, in box: CGRect) -> CGRect {
        let aspect = CGFloat(max(1, width)) / CGFloat(max(1, height))
        let boxAspect = box.width / max(1, box.height)
        var w: CGFloat
        var h: CGFloat
        if aspect >= boxAspect {
            w = box.width
            h = w / aspect
        } else {
            h = box.height
            w = h * aspect
        }
        w = max(8, w)
        h = max(8, h)
        return CGRect(x: round(box.midX - w * 0.5), y: round(box.midY - h * 0.5), width: round(w), height: round(h))
    }

    /// Draws a proportional artboard page (white paper or transparent checkerboard) with an
    /// optional category motif or Pixelmator-style dimension annotations. Returns the page rect.
    @discardableResult
    static func drawPage(
        width: Int,
        height: Int,
        category: String?,
        in box: CGRect,
        paper: Bool = true,
        selected: Bool,
        hover: Bool,
        showsDimensions: Bool,
        isDark: Bool
    ) -> CGRect {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return .zero }
        let page = pageRect(width: width, height: height, in: box)
        let radius = max(2, min(5, min(page.width, page.height) * 0.05))
        let path = NSBezierPath(roundedRect: page, xRadius: radius, yRadius: radius)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: hover ? -3 : -2),
            blur: hover ? 10 : 6,
            color: NSColor.black.withAlphaComponent(isDark ? 0.55 : 0.16).cgColor
        )
        NSColor.white.setFill()
        path.fill()
        ctx.restoreGState()

        ctx.saveGState()
        path.addClip()
        if !paper {
            drawCheckerboard(in: page)
        }
        if showsDimensions && page.width >= 72 && page.height >= 56 {
            drawDimensions(width: width, height: height, in: page)
        } else if let category {
            drawMotif(category: category, in: page)
        }
        ctx.restoreGState()

        (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.14)).setStroke()
        let edge = NSBezierPath(roundedRect: page.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        edge.lineWidth = 0.5
        edge.stroke()

        if selected {
            let ring = NSBezierPath(roundedRect: page.insetBy(dx: -4, dy: -4), xRadius: radius + 4, yRadius: radius + 4)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 2.5
            ring.stroke()
        } else if hover {
            let ring = NSBezierPath(roundedRect: page.insetBy(dx: -3.5, dy: -3.5), xRadius: radius + 3.5, yRadius: radius + 3.5)
            NSColor.labelColor.withAlphaComponent(0.24).setStroke()
            ring.lineWidth = 1
            ring.stroke()
        }
        return page
    }

    static func drawCheckerboard(in rect: CGRect) {
        NSColor.white.setFill()
        rect.fill()
        InkColor(hex: 0xE3E4E7).ns.setFill()
        let step = max(3, round(min(rect.width, rect.height) / 10))
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : step)
            while x < rect.maxX {
                CGRect(x: x, y: y, width: step, height: step).fill()
                x += step * 2
            }
            y += step
            row += 1
        }
    }

    private static func drawDimensions(width: Int, height: Int, in page: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ink = NSColor.black.withAlphaComponent(0.62)
        let tick = NSColor.black.withAlphaComponent(0.22)
        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: ink,
        ]

        // Top width annotation
        let wText = "\(width)" as NSString
        let wSize = wText.size(withAttributes: attr)
        let lineY = page.minY + 8.5
        tick.setFill()
        let leftEnd = page.midX - wSize.width * 0.5 - 4
        let rightStart = page.midX + wSize.width * 0.5 + 4
        CGRect(x: page.minX + 4, y: lineY, width: max(0, leftEnd - page.minX - 4), height: 0.75).fill()
        CGRect(x: rightStart, y: lineY, width: max(0, page.maxX - 4 - rightStart), height: 0.75).fill()
        CGRect(x: page.minX + 4, y: lineY - 2.5, width: 0.75, height: 6).fill()
        CGRect(x: page.maxX - 4.75, y: lineY - 2.5, width: 0.75, height: 6).fill()
        wText.draw(
            at: CGPoint(x: round(page.midX - wSize.width * 0.5), y: round(lineY - wSize.height * 0.5)),
            withAttributes: attr
        )

        // Left height annotation (rotated, reads bottom-to-top)
        let hText = "\(height)" as NSString
        let hSize = hText.size(withAttributes: attr)
        let lineX = page.minX + 8.5
        let topEnd = page.midY - hSize.width * 0.5 - 4
        let bottomStart = page.midY + hSize.width * 0.5 + 4
        CGRect(x: lineX, y: page.minY + 16, width: 0.75, height: max(0, topEnd - page.minY - 16)).fill()
        CGRect(x: lineX, y: bottomStart, width: 0.75, height: max(0, page.maxY - 4 - bottomStart)).fill()
        CGRect(x: lineX - 2.5, y: page.maxY - 4.75, width: 6, height: 0.75).fill()

        ctx.saveGState()
        ctx.translateBy(x: lineX, y: page.midY)
        ctx.rotate(by: -.pi / 2)
        hText.draw(at: CGPoint(x: -hSize.width * 0.5, y: -hSize.height * 0.5), withAttributes: attr)
        ctx.restoreGState()
    }

    private static func drawMotif(category: String, in p: CGRect) {
        guard min(p.width, p.height) >= 26 else { return }
        let accent = NSColor.controlAccentColor
        let neutral = NSColor.black.withAlphaComponent(0.11)
        let minSide = min(p.width, p.height)

        switch category {
        case "插画":
            let sunR = minSide * 0.10
            accent.withAlphaComponent(0.28).setFill()
            NSBezierPath(ovalIn: CGRect(
                x: p.minX + p.width * 0.70 - sunR, y: p.minY + p.height * 0.26 - sunR,
                width: sunR * 2, height: sunR * 2
            )).fill()

            let stroke = NSBezierPath()
            stroke.move(to: CGPoint(x: p.minX + p.width * 0.12, y: p.minY + p.height * 0.72))
            stroke.curve(
                to: CGPoint(x: p.minX + p.width * 0.88, y: p.minY + p.height * 0.52),
                controlPoint1: CGPoint(x: p.minX + p.width * 0.36, y: p.minY + p.height * 0.40),
                controlPoint2: CGPoint(x: p.minX + p.width * 0.58, y: p.minY + p.height * 0.92)
            )
            stroke.lineWidth = max(1.5, minSide * 0.05)
            stroke.lineCapStyle = .round
            accent.withAlphaComponent(0.78).setStroke()
            stroke.stroke()

            neutral.setFill()
            CGRect(x: p.minX, y: p.minY + p.height * 0.86, width: p.width, height: p.height * 0.14).fill()

        case "屏幕":
            let barH = max(3, p.height * 0.09)
            NSColor.black.withAlphaComponent(0.07).setFill()
            CGRect(x: p.minX, y: p.minY, width: p.width, height: barH).fill()
            let dotR = max(1, barH * 0.22)
            for i in 0..<3 {
                NSColor.black.withAlphaComponent(0.22).setFill()
                NSBezierPath(ovalIn: CGRect(
                    x: p.minX + barH * 0.6 + CGFloat(i) * dotR * 3.2, y: p.minY + barH * 0.5 - dotR,
                    width: dotR * 2, height: dotR * 2
                )).fill()
            }
            let win = CGRect(
                x: p.minX + p.width * 0.18, y: p.minY + barH + p.height * 0.14,
                width: p.width * 0.64, height: p.height * 0.56
            )
            let winPath = NSBezierPath(roundedRect: win, xRadius: max(1.5, minSide * 0.04), yRadius: max(1.5, minSide * 0.04))
            accent.withAlphaComponent(0.18).setFill()
            winPath.fill()
            accent.withAlphaComponent(0.55).setStroke()
            winPath.lineWidth = 0.75
            winPath.stroke()

        case "印刷":
            let margin = p.insetBy(dx: p.width * 0.11, dy: p.height * 0.09)
            let guide = NSBezierPath(rect: margin)
            guide.setLineDash([2, 2], count: 2, phase: 0)
            guide.lineWidth = 0.75
            accent.withAlphaComponent(0.55).setStroke()
            guide.stroke()

            accent.withAlphaComponent(0.62).setFill()
            CGRect(x: margin.minX + 3, y: margin.minY + 4, width: margin.width * 0.55, height: max(2, p.height * 0.05)).fill()
            neutral.setFill()
            let lineH = max(1, p.height * 0.022)
            var y = margin.minY + 4 + p.height * 0.11
            var i = 0
            while y + lineH < margin.maxY - 3 && i < 6 {
                let w = margin.width * (i % 3 == 2 ? 0.6 : 0.86)
                CGRect(x: margin.minX + 3, y: y, width: w - 6, height: lineH).fill()
                y += lineH * 3.2
                i += 1
            }

        case "社媒":
            let r = minSide * 0.17
            accent.withAlphaComponent(0.34).setFill()
            NSBezierPath(ovalIn: CGRect(
                x: p.midX - r, y: p.minY + p.height * 0.36 - r, width: r * 2, height: r * 2
            )).fill()
            neutral.setFill()
            let lineH = max(1.5, p.height * 0.03)
            CGRect(x: p.minX + p.width * 0.22, y: p.minY + p.height * 0.62, width: p.width * 0.56, height: lineH).fill()
            CGRect(x: p.minX + p.width * 0.30, y: p.minY + p.height * 0.62 + lineH * 2.4, width: p.width * 0.40, height: lineH).fill()
            accent.withAlphaComponent(0.62).setFill()
            NSBezierPath(
                roundedRect: CGRect(x: p.midX - p.width * 0.18, y: p.minY + p.height * 0.80, width: p.width * 0.36, height: max(3, p.height * 0.06)),
                xRadius: max(1.5, p.height * 0.03), yRadius: max(1.5, p.height * 0.03)
            ).fill()

        default:
            break
        }
    }
}

// MARK: - Template Card

/// Graphic miniature template card (proportional artboard + title + dimensions subtitle).
final class CanvasTemplateCard: NSControl {
    enum Direction { case left, right, up, down }

    let preset: CanvasPreset
    let index: Int
    var showsDimensions = false { didSet { needsDisplay = true } }
    var isSelected = false {
        didSet {
            guard oldValue != isSelected else { return }
            setAccessibilityValue(isSelected ? "已选择" : nil)
            needsDisplay = true
        }
    }

    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onNavigate: ((Int, Direction) -> Void)?

    static let textBlockHeight: CGFloat = 40

    private var hover = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { previewRect() }

    init(preset: CanvasPreset, index: Int) {
        self.preset = preset
        self.index = index
        super.init(frame: .zero)
        focusRingType = .default
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(preset.title)，\(preset.width) 乘 \(preset.height) 像素，\(preset.dpi) DPI")
        toolTip = "\(preset.title) · \(preset.width)×\(preset.height) px · \(preset.dpi) DPI · \(preset.colorSpace.title)"
    }

    required init?(coder: NSCoder) { fatalError() }

    func previewRect() -> CGRect {
        CGRect(x: 2, y: 2, width: max(10, bounds.width - 4), height: max(10, bounds.height - Self.textBlockHeight - 4))
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 12, yRadius: 12).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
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

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect?(index)
        if event.clickCount == 2 {
            onActivate?(index)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: onSelect?(index) // Space selects; Return bubbles to the default button
        case 123: onNavigate?(index, .left)
        case 124: onNavigate?(index, .right)
        case 125: onNavigate?(index, .down)
        case 126: onNavigate?(index, .up)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?(index)
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = CanvasArtboardRenderer.isDark(effectiveAppearance)
        let preview = previewRect()

        if hover || isSelected {
            let alpha: CGFloat = isSelected ? (isDark ? 0.08 : 0.05) : (isDark ? 0.06 : 0.035)
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: preview, xRadius: 12, yRadius: 12).fill()
        }

        CanvasArtboardRenderer.drawPage(
            width: preset.width,
            height: preset.height,
            category: preset.category,
            in: preview.insetBy(dx: max(10, preview.width * 0.1), dy: max(10, preview.height * 0.1)),
            selected: isSelected,
            hover: hover && !isSelected,
            showsDimensions: showsDimensions,
            isDark: isDark
        )

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: Theme.text,
            .paragraphStyle: para,
        ]
        (preset.title as NSString).draw(
            in: CGRect(x: 4, y: preview.maxY + 5, width: max(10, bounds.width - 8), height: 17),
            withAttributes: titleAttr
        )
        let subAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: Theme.secondary,
            .paragraphStyle: para,
        ]
        ("\(preset.width) × \(preset.height)" as NSString).draw(
            in: CGRect(x: 4, y: preview.maxY + 22, width: max(10, bounds.width - 8), height: 15),
            withAttributes: subAttr
        )
    }
}

// MARK: - Orientation Card

/// Clickable Portrait / Landscape graphic card (Pixelmator "Image Orientation" style).
final class CanvasOrientationCard: NSControl {
    let isPortrait: Bool
    var isSelected = false {
        didSet {
            guard oldValue != isSelected else { return }
            setAccessibilityValue(isSelected ? "已选择" : "未选择")
            needsDisplay = true
        }
    }
    var onSelect: (() -> Void)?

    private var hover = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }

    init(portrait: Bool) {
        isPortrait = portrait
        super.init(frame: .zero)
        focusRingType = .default
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(portrait ? "竖向画布" : "横向画布")
        setAccessibilityValue("未选择")
        toolTip = portrait ? "竖向画布（高 ≥ 宽）" : "横向画布（宽 ≥ 高）"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 10, yRadius: 10).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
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

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            onSelect?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = CanvasArtboardRenderer.isDark(effectiveAppearance)
        let labelH: CGFloat = 18
        let well = CGRect(x: 0, y: 0, width: bounds.width, height: max(10, bounds.height - labelH - 2))
        NSColor.labelColor.withAlphaComponent(hover ? (isDark ? 0.09 : 0.06) : (isDark ? 0.055 : 0.035)).setFill()
        NSBezierPath(roundedRect: well, xRadius: 10, yRadius: 10).fill()

        let box = well.insetBy(dx: well.width * 0.24, dy: 12)
        CanvasArtboardRenderer.drawPage(
            width: isPortrait ? 3 : 4,
            height: isPortrait ? 4 : 3,
            category: nil,
            in: box,
            selected: isSelected,
            hover: hover && !isSelected,
            showsDimensions: false,
            isDark: isDark
        )

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .medium),
            .foregroundColor: isSelected ? Theme.text : Theme.secondary,
            .paragraphStyle: para,
        ]
        ((isPortrait ? "竖向" : "横向") as NSString).draw(
            in: CGRect(x: 0, y: well.maxY + 3, width: bounds.width, height: 16),
            withAttributes: attr
        )
    }
}

// MARK: - Seamless Canvas Properties Panel

/// Full-height, borderless canvas-properties inspector (no boxed cards, hairline dividers only).
/// Shared by `NewCanvasSheetController` and the Gallery's 新建与模板 studio.
final class CanvasPropertiesPanel: NSView, NSTextFieldDelegate {
    static let preferredWidth: CGFloat = 276
    static let actionBarHeight: CGFloat = 60

    override var isFlipped: Bool { true }

    let mode: NewCanvasSheetController.Mode
    private(set) var spec: CanvasSpec
    private let presetGroups: [CanvasTemplateGroup]
    private let flatPresets: [CanvasPreset]
    private let showsPresetPicker: Bool

    var topInset: CGFloat = 16 { didSet { needsLayout = true } }

    var onSpecChange: ((CanvasSpec) -> Void)?
    var onConfirm: ((CanvasSpec) -> Void)?
    var onCancel: (() -> Void)?

    private let backgroundSurface: VisualSurface?
    private let leadingHairline = Plane(Theme.line)
    private let scroll = NSScrollView()
    private let doc = Plane(.clear)
    private let actionBar = Plane()
    private let actionBarHairline = Plane(Theme.line)

    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let portraitCard = CanvasOrientationCard(portrait: true)
    let landscapeCard = CanvasOrientationCard(portrait: false)

    private let widthField = NSTextField()
    private let heightField = NSTextField()
    private var swapButton: ActionButton!
    private let warningIcon = NSImageView()
    private let warningLabel = Theme.label("", 11, .medium, color: .systemRed)

    private var dpiSegment: NSSegmentedControl!
    private let dpiField = NSTextField()

    private let colorSpacePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let colorSpaceSubtitle = Theme.label("", 11, .regular, color: Theme.secondary)

    private var paperSegment: NSSegmentedControl!

    private let titleField = NSTextField()
    private let readoutPrimary = Theme.label("", 11.5, .medium, color: Theme.text)
    private let readoutSecondary = Theme.label("", 11, .regular, color: Theme.secondary)

    private(set) var cancelButton: NSButton!
    private(set) var confirmButton: NSButton!

    private var isSyncing = false
    private var contentHeight: CGFloat = 0

    var firstKeyView: NSView { showsPresetPicker ? presetPopup : portraitCard }
    var lastKeyView: NSView { confirmButton }
    var isValid: Bool { confirmButton.isEnabled }

    init(
        mode: NewCanvasSheetController.Mode,
        spec: CanvasSpec,
        presetGroups: [CanvasTemplateGroup],
        showsPresetPicker: Bool,
        showsMaterial: Bool
    ) {
        self.mode = mode
        self.spec = spec
        self.presetGroups = presetGroups
        self.flatPresets = presetGroups.flatMap(\.presets)
        self.showsPresetPicker = showsPresetPicker
        self.backgroundSurface = showsMaterial ? VisualSurface(material: .popover, blendingMode: .withinWindow) : nil
        super.init(frame: CGRect(x: 0, y: 0, width: Self.preferredWidth, height: 560))

        if let backgroundSurface { addSubview(backgroundSurface) }
        addSubview(leadingHairline)

        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = doc
        addSubview(scroll)

        addSubview(actionBar)
        actionBar.addSubview(actionBarHairline)

        buildControls()
        buildActionBar()
        configureKeyLoop()
        syncControlsFromSpec()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Construction

    private func sectionLabel(_ text: String) -> NSTextField {
        let l = Theme.label(text, 12, .semibold, color: Theme.text)
        doc.addSubview(l)
        return l
    }

    private func hairline() -> Plane {
        let p = Plane(Theme.line)
        doc.addSubview(p)
        return p
    }

    private func unitLabel(_ text: String) -> NSTextField {
        let l = Theme.label(text, 11, .medium, color: Theme.secondary)
        doc.addSubview(l)
        return l
    }

    private static func makeSegmented(_ labels: [String], target: AnyObject, action: Selector, label: String) -> NSSegmentedControl {
        let s = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: target, action: action)
        s.controlSize = .small
        s.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        s.segmentDistribution = .fillEqually
        s.setAccessibilityLabel(label)
        if #available(macOS 26.0, *) {
            s.borderShape = .capsule
        }
        return s
    }

    private func configureNumericField(_ field: NSTextField, placeholder: String, accessibilityLabel: String) {
        field.bezelStyle = .roundedBezel
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        field.placeholderString = placeholder
        field.delegate = self
        field.setAccessibilityLabel(accessibilityLabel)
        doc.addSubview(field)
    }

    private func buildControls() {
        let W = Self.preferredWidth
        let pad: CGFloat = 16
        let innerW = W - pad * 2
        var y: CGFloat = 12

        // 预设
        if showsPresetPicker {
            sectionLabel("预设").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            y += 22
            presetPopup.target = self
            presetPopup.action = #selector(presetChosen)
            presetPopup.setAccessibilityLabel("画布预设")
            presetPopup.font = .systemFont(ofSize: 12.5)
            populatePresetPopup()
            presetPopup.frame = CGRect(x: pad - 2, y: y, width: innerW + 4, height: 26)
            doc.addSubview(presetPopup)
            y += 26 + 14
            hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
            y += 13
        }

        // 方向
        sectionLabel("方向").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        let cardW = floor((innerW - 10) * 0.5)
        let cardH: CGFloat = 82
        portraitCard.frame = CGRect(x: pad, y: y, width: cardW, height: cardH)
        landscapeCard.frame = CGRect(x: pad + cardW + 10, y: y, width: cardW, height: cardH)
        portraitCard.onSelect = { [weak self] in self?.setOrientation(portrait: true) }
        landscapeCard.onSelect = { [weak self] in self?.setOrientation(portrait: false) }
        doc.addSubview(portraitCard)
        doc.addSubview(landscapeCard)
        y += cardH + 14
        hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
        y += 13

        // 尺寸
        sectionLabel("尺寸").frame = CGRect(x: pad, y: y, width: innerW - 40, height: 16)
        swapButton = ActionButton("arrow.left.arrow.right", tip: "交换画布宽高", style: .subtleToggle) { [weak self] in
            self?.swapDimensions()
        }
        swapButton.frame = CGRect(x: W - pad - 26, y: y - 4, width: 26, height: 24)
        doc.addSubview(swapButton)
        y += 22

        let halfW = floor((innerW - 14) * 0.5)
        let letterW: CGFloat = 16
        let unitW: CGFloat = 18
        let fieldW = halfW - letterW - unitW - 4

        let wLetter = unitLabel("W")
        wLetter.frame = CGRect(x: pad, y: y + 4, width: letterW, height: 16)
        configureNumericField(widthField, placeholder: "宽", accessibilityLabel: "画布宽度（像素）")
        widthField.frame = CGRect(x: pad + letterW, y: y, width: fieldW, height: 24)
        unitLabel("px").frame = CGRect(x: widthField.frame.maxX + 4, y: y + 4, width: unitW, height: 16)

        let hx = pad + halfW + 14
        let hLetter = unitLabel("H")
        hLetter.frame = CGRect(x: hx, y: y + 4, width: letterW, height: 16)
        configureNumericField(heightField, placeholder: "高", accessibilityLabel: "画布高度（像素）")
        heightField.frame = CGRect(x: hx + letterW, y: y, width: fieldW, height: 24)
        unitLabel("px").frame = CGRect(x: heightField.frame.maxX + 4, y: y + 4, width: unitW, height: 16)
        y += 24 + 6

        warningIcon.image = symbol("exclamationmark.triangle.fill", 11, weight: .semibold)
        warningIcon.contentTintColor = .systemRed
        warningIcon.frame = CGRect(x: pad, y: y + 1, width: 14, height: 14)
        warningIcon.isHidden = true
        doc.addSubview(warningIcon)
        warningLabel.frame = CGRect(x: pad + 18, y: y, width: innerW - 18, height: 16)
        warningLabel.isHidden = true
        doc.addSubview(warningLabel)
        y += 16 + 10
        hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
        y += 13

        // 分辨率
        sectionLabel("分辨率").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        dpiSegment = Self.makeSegmented(["72", "144", "300"], target: self, action: #selector(dpiSegmentChanged), label: "分辨率预设")
        let segW: CGFloat = 132
        dpiSegment.frame = CGRect(x: pad, y: y + 1, width: segW, height: 22)
        doc.addSubview(dpiSegment)
        configureNumericField(dpiField, placeholder: "DPI", accessibilityLabel: "分辨率 DPI")
        let dpiUnitW: CGFloat = 26
        dpiField.frame = CGRect(x: pad + segW + 10, y: y, width: innerW - segW - 10 - dpiUnitW - 4, height: 24)
        unitLabel("DPI").frame = CGRect(x: dpiField.frame.maxX + 4, y: y + 4, width: dpiUnitW, height: 16)
        y += 24 + 14
        hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
        y += 13

        // 色彩空间
        sectionLabel("色彩空间").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        colorSpacePopup.removeAllItems()
        colorSpacePopup.addItems(withTitles: CanvasColorSpace.allCases.map(\.title))
        colorSpacePopup.font = .systemFont(ofSize: 12.5)
        colorSpacePopup.target = self
        colorSpacePopup.action = #selector(colorSpaceChanged)
        colorSpacePopup.setAccessibilityLabel("色彩空间")
        colorSpacePopup.frame = CGRect(x: pad - 2, y: y, width: innerW + 4, height: 26)
        doc.addSubview(colorSpacePopup)
        y += 26 + 4
        colorSpaceSubtitle.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        doc.addSubview(colorSpaceSubtitle)
        y += 16 + 14
        hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
        y += 13

        // 画布背景
        sectionLabel("画布背景").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        paperSegment = Self.makeSegmented(["白色纸张", "透明画布"], target: self, action: #selector(paperSegmentChanged), label: "画布背景")
        paperSegment.frame = CGRect(x: pad, y: y + 1, width: innerW, height: 22)
        doc.addSubview(paperSegment)
        y += 24 + 14
        hairline().frame = CGRect(x: pad, y: y, width: innerW, height: 1)
        y += 13

        // 作品名称 + live readout
        sectionLabel("作品名称").frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        y += 22
        titleField.bezelStyle = .roundedBezel
        titleField.font = .systemFont(ofSize: 12.5)
        titleField.placeholderString = "输入作品名称"
        titleField.delegate = self
        titleField.setAccessibilityLabel("作品名称")
        titleField.frame = CGRect(x: pad, y: y, width: innerW, height: 24)
        doc.addSubview(titleField)
        y += 24 + 10
        readoutPrimary.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        readoutPrimary.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        doc.addSubview(readoutPrimary)
        y += 18
        readoutSecondary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        readoutSecondary.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
        doc.addSubview(readoutSecondary)
        y += 16 + 18

        contentHeight = y
    }

    private func populatePresetPopup() {
        presetPopup.removeAllItems()
        guard let menu = presetPopup.menu else { return }
        menu.autoenablesItems = false

        let custom = NSMenuItem(title: "自定义", action: nil, keyEquivalent: "")
        custom.tag = -1
        menu.addItem(custom)

        var flatIndex = 0
        for group in presetGroups {
            // Separators and headers default to tag 0, which would collide with preset index 0.
            let separator = NSMenuItem.separator()
            separator.tag = -3
            menu.addItem(separator)
            if #available(macOS 14.0, *) {
                let header = NSMenuItem.sectionHeader(title: group.title)
                header.tag = -2
                menu.addItem(header)
            } else {
                let header = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
                header.isEnabled = false
                header.tag = -2
                menu.addItem(header)
            }
            for preset in group.presets {
                let item = NSMenuItem(title: "\(preset.title)  ·  \(preset.width)×\(preset.height)", action: nil, keyEquivalent: "")
                item.tag = flatIndex
                item.isEnabled = true
                menu.addItem(item)
                flatIndex += 1
            }
        }
    }

    private func buildActionBar() {
        cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelAction))
        cancelButton.bezelStyle = .push
        cancelButton.controlSize = .large
        cancelButton.font = .systemFont(ofSize: 13, weight: .medium)
        actionBar.addSubview(cancelButton)

        confirmButton = NSButton(
            title: mode == .create ? "创建画布" : "应用属性",
            target: self,
            action: #selector(confirmAction)
        )
        confirmButton.bezelStyle = .push
        confirmButton.controlSize = .large
        confirmButton.bezelColor = .controlAccentColor
        confirmButton.font = .systemFont(ofSize: 13, weight: .semibold)
        actionBar.addSubview(confirmButton)

        if #available(macOS 26.0, *) {
            cancelButton.borderShape = .capsule
            confirmButton.borderShape = .capsule
        }
        setKeyEquivalentsEnabled(true)
    }

    /// Return → confirm, Esc → cancel. Disable while the panel is hidden so it never steals keys.
    func setKeyEquivalentsEnabled(_ enabled: Bool) {
        confirmButton.keyEquivalent = enabled ? "\r" : ""
        cancelButton.keyEquivalent = enabled ? "\u{1b}" : ""
    }

    private func configureKeyLoop() {
        if showsPresetPicker {
            presetPopup.nextKeyView = portraitCard
        }
        portraitCard.nextKeyView = landscapeCard
        landscapeCard.nextKeyView = widthField
        widthField.nextKeyView = heightField
        heightField.nextKeyView = swapButton
        swapButton.nextKeyView = dpiSegment
        dpiSegment.nextKeyView = dpiField
        dpiField.nextKeyView = colorSpacePopup
        colorSpacePopup.nextKeyView = paperSegment
        paperSegment.nextKeyView = titleField
        titleField.nextKeyView = cancelButton
        cancelButton.nextKeyView = confirmButton
        confirmButton.nextKeyView = firstKeyView
    }

    var preferredInitialResponder: NSView { mode == .create ? widthField : titleField }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        backgroundSurface?.frame = bounds
        leadingHairline.frame = CGRect(x: 0, y: 0, width: 1, height: h)

        let barH = Self.actionBarHeight
        actionBar.frame = CGRect(x: 0, y: max(0, h - barH), width: w, height: barH)
        actionBarHairline.frame = CGRect(x: 0, y: 0, width: w, height: 1)
        let pad: CGFloat = 16
        let gap: CGFloat = 10
        let btnW = floor((w - pad * 2 - gap) * 0.5)
        cancelButton.frame = CGRect(x: pad, y: 13, width: btnW, height: 34)
        confirmButton.frame = CGRect(x: pad + btnW + gap, y: 13, width: btnW, height: 34)

        let scrollY = topInset
        let scrollH = max(40, h - scrollY - barH)
        scroll.frame = CGRect(x: 1, y: scrollY, width: max(1, w - 1), height: scrollH)
        doc.frame = CGRect(x: 0, y: 0, width: max(1, w - 1), height: max(scrollH, contentHeight))
    }

    // MARK: Public API

    func setSpec(_ newSpec: CanvasSpec) {
        spec = newSpec
        syncControlsFromSpec()
        onSpecChange?(spec)
    }

    func apply(preset: CanvasPreset) {
        spec.width = preset.width
        spec.height = preset.height
        spec.dpi = preset.dpi
        spec.colorSpace = preset.colorSpace
        syncControlsFromSpec()
        onSpecChange?(spec)
    }

    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Sync

    private func syncControlsFromSpec() {
        isSyncing = true
        titleField.stringValue = spec.title
        widthField.stringValue = "\(spec.width)"
        heightField.stringValue = "\(spec.height)"
        dpiField.stringValue = "\(spec.dpi)"
        syncDPISegment(for: spec.dpi)
        if let idx = CanvasColorSpace.allCases.firstIndex(of: spec.colorSpace) {
            colorSpacePopup.selectItem(at: idx)
        }
        paperSegment.selectedSegment = spec.paper ? 0 : 1
        isSyncing = false
        refreshDerived()
    }

    private func syncDPISegment(for dpi: Int) {
        switch dpi {
        case 72: dpiSegment.selectedSegment = 0
        case 144: dpiSegment.selectedSegment = 1
        case 300: dpiSegment.selectedSegment = 2
        default: dpiSegment.selectedSegment = -1
        }
    }

    private func refreshDerived() {
        colorSpaceSubtitle.stringValue = spec.colorSpace.subtitle
        portraitCard.isSelected = spec.height > spec.width
        landscapeCard.isSelected = spec.width > spec.height

        if showsPresetPicker {
            if let idx = flatPresets.firstIndex(where: { $0.matches(spec) }) {
                presetPopup.selectItem(withTag: idx)
            } else {
                if let custom = presetPopup.menu?.item(withTag: -1) {
                    custom.title = "自定义  ·  \(spec.width)×\(spec.height)"
                }
                presetPopup.selectItem(withTag: -1)
            }
        }
        validateAndUpdateReadout()
    }

    private func parsedDimensions() -> (width: Int?, height: Int?, dpi: Int?) {
        let w = Int(widthField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        let h = Int(heightField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        let d = Int(dpiField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        return (w, h, d)
    }

    private func validateAndUpdateReadout() {
        let (parsedW, parsedH, parsedD) = parsedDimensions()
        let maxDim = PaintingFile.maxSize
        let sizeValid = parsedW.map { (1...maxDim).contains($0) } == true
            && parsedH.map { (1...maxDim).contains($0) } == true
        let dpiValid = parsedD.map { (1...2400).contains($0) } == true

        if !sizeValid {
            warningIcon.isHidden = false
            warningLabel.isHidden = false
            warningLabel.stringValue = "宽高须在 1 至 \(maxDim) px 之间"
        } else if !dpiValid {
            warningIcon.isHidden = false
            warningLabel.isHidden = false
            warningLabel.stringValue = "分辨率须在 1 至 2400 DPI 之间"
        } else {
            warningIcon.isHidden = true
            warningLabel.isHidden = true
        }
        confirmButton.isEnabled = sizeValid && dpiValid

        let displayW = parsedW ?? spec.width
        let displayH = parsedH ?? spec.height
        let displayDPI = max(1, parsedD ?? spec.dpi)
        let paperText = spec.paper ? "白色纸张" : "透明画布"

        if sizeValid {
            let megabytes = Double(displayW) * Double(displayH) * 4.0 / (1024.0 * 1024.0)
            let inchW = Double(displayW) / Double(displayDPI)
            let inchH = Double(displayH) / Double(displayDPI)
            readoutPrimary.stringValue = String(format: "单层铺满 %.1f MiB · %.1f × %.1f 英寸", megabytes, inchW, inchH)
            readoutSecondary.stringValue = String(
                format: "%.1f × %.1f cm · %@ · %@",
                inchW * 2.54, inchH * 2.54, spec.colorSpace.title, paperText
            )
        } else {
            readoutPrimary.stringValue = "等待有效的像素尺寸 (1–\(maxDim) px)"
            readoutSecondary.stringValue = "\(spec.colorSpace.title) · \(paperText)"
        }
    }

    // MARK: Actions

    private func setOrientation(portrait: Bool) {
        let (pw, ph, _) = parsedDimensions()
        let w = pw ?? spec.width
        let h = ph ?? spec.height
        if (portrait && w > h) || (!portrait && h > w) {
            spec.width = h
            spec.height = w
        } else {
            spec.width = w
            spec.height = h
        }
        syncControlsFromSpec()
        onSpecChange?(spec)
    }

    private func swapDimensions() {
        let (pw, ph, _) = parsedDimensions()
        let w = pw ?? spec.width
        let h = ph ?? spec.height
        spec.width = h
        spec.height = w
        syncControlsFromSpec()
        onSpecChange?(spec)
    }

    @objc private func presetChosen() {
        let tag = presetPopup.selectedTag()
        guard flatPresets.indices.contains(tag) else {
            refreshDerived()
            return
        }
        apply(preset: flatPresets[tag])
    }

    @objc private func dpiSegmentChanged() {
        let values = [72, 144, 300]
        guard values.indices.contains(dpiSegment.selectedSegment) else { return }
        spec.dpi = values[dpiSegment.selectedSegment]
        isSyncing = true
        dpiField.stringValue = "\(spec.dpi)"
        isSyncing = false
        refreshDerived()
        onSpecChange?(spec)
    }

    @objc private func colorSpaceChanged() {
        let idx = clamp(colorSpacePopup.indexOfSelectedItem, 0, CanvasColorSpace.allCases.count - 1)
        spec.colorSpace = CanvasColorSpace.allCases[idx]
        refreshDerived()
        onSpecChange?(spec)
    }

    @objc private func paperSegmentChanged() {
        spec.paper = (paperSegment.selectedSegment == 0)
        refreshDerived()
        onSpecChange?(spec)
    }

    /// Validates the fields and returns the finished spec, or `nil` (with a beep) when invalid.
    func finalizedSpec() -> CanvasSpec? {
        let (parsedW, parsedH, parsedD) = parsedDimensions()
        let maxDim = PaintingFile.maxSize
        guard let w = parsedW, let h = parsedH, let d = parsedD,
              (1...maxDim).contains(w), (1...maxDim).contains(h), (1...2400).contains(d)
        else {
            NSSound.beep()
            validateAndUpdateReadout()
            return nil
        }
        let trimmedTitle = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        spec.title = trimmedTitle.isEmpty ? "未命名作品" : trimmedTitle
        spec.width = w
        spec.height = h
        spec.dpi = d
        spec.paper = (paperSegment.selectedSegment == 0)
        return spec
    }

    @objc func confirmAction() {
        window?.makeFirstResponder(nil)
        guard let result = finalizedSpec() else { return }
        onConfirm?(result)
    }

    @objc func cancelAction() {
        onCancel?()
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !isSyncing, let field = obj.object as? NSTextField else { return }
        if field === titleField {
            spec.title = titleField.stringValue
            return
        }
        let (parsedW, parsedH, parsedD) = parsedDimensions()
        if field === widthField, let w = parsedW {
            spec.width = w
        } else if field === heightField, let h = parsedH {
            spec.height = h
        } else if field === dpiField, let d = parsedD {
            spec.dpi = d
            syncDPISegment(for: d)
        }
        refreshDerived()
        onSpecChange?(spec)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard !isSyncing, let field = obj.object as? NSTextField else { return }
        if field === titleField {
            spec.title = titleField.stringValue
        } else {
            validateAndUpdateReadout()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if confirmButton.isEnabled {
                confirmAction()
            } else {
                NSSound.beep()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelAction()
            return true
        }
        return false
    }
}

// MARK: - New Canvas Sheet

final class NewCanvasSheetController: NSWindowController, NSWindowDelegate {
    enum Mode {
        case create
        case editProperties
    }

    private let mode: Mode
    private let onConfirm: (CanvasSpec) -> Void
    private let presets = CanvasPreset.defaults

    private let rootSurface = VisualSurface(material: .popover, blendingMode: .behindWindow)
    private let panel: CanvasPropertiesPanel

    private let headerTitle: NSTextField
    private let headerSubtitle = Theme.label("从常用预设开始，或在右侧精确设置画布规格", 12, .regular, color: Theme.secondary)
    private let presetsHeader = Theme.label("常用预设", 12, .semibold, color: Theme.text)
    private let presetsMeta = Theme.label("", 11, .medium, color: Theme.secondary)
    private let presetsDivider = Plane(Theme.line)
    private let presetsScroll = NSScrollView()
    private let presetsDoc = Plane(.clear)
    private var presetCards: [CanvasTemplateCard] = []
    private let footerHint = Theme.label("像素范围 1–8192 px · 分辨率 1–2400", 11, .regular, color: Theme.secondary)

    private var isFinished = false
    private var activeRetain: NewCanvasSheetController?

    private static let sheetSize = CGSize(width: 740, height: 600)
    private static let gridColumns = 3

    init(mode: Mode = .create, initial: CanvasSpec, onConfirm: @escaping (CanvasSpec) -> Void) {
        self.mode = mode
        self.onConfirm = onConfirm
        self.headerTitle = Theme.label(mode == .create ? "新建画布" : "画布属性", 17, .bold, color: Theme.text)
        self.panel = CanvasPropertiesPanel(
            mode: mode,
            spec: initial,
            presetGroups: [CanvasTemplateGroup(id: "sheet", title: "常用预设", presets: CanvasPreset.defaults, showsDimensions: false)],
            showsPresetPicker: false,
            showsMaterial: true
        )

        let rect = NSRect(origin: .zero, size: Self.sheetSize)
        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = mode == .create ? "新建画布" : "画布属性"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.setContentSize(rect.size)

        super.init(window: win)
        win.delegate = self

        buildUI(in: win, size: rect.size)
        syncCardSelection(panel.spec)
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(over parentWindow: NSWindow?) {
        guard let sheetWindow = window else { return }
        isFinished = false
        activeRetain = self
        if let parent = parentWindow {
            parent.beginSheet(sheetWindow) { [weak self] _ in
                self?.activeRetain = nil
            }
        } else {
            sheetWindow.center()
            NSApp.runModal(for: sheetWindow)
        }
    }

    private func buildUI(in win: NSWindow, size: CGSize) {
        rootSurface.frame = CGRect(origin: .zero, size: size)
        win.contentView = rootSurface

        let panelW = CanvasPropertiesPanel.preferredWidth
        let leftW = size.width - panelW
        let pad: CGFloat = 24

        headerTitle.frame = CGRect(x: pad, y: 22, width: leftW - pad * 2, height: 22)
        rootSurface.addSubview(headerTitle)
        headerSubtitle.frame = CGRect(x: pad, y: 47, width: leftW - pad * 2, height: 16)
        rootSurface.addSubview(headerSubtitle)

        presetsHeader.frame = CGRect(x: pad, y: 80, width: 160, height: 16)
        rootSurface.addSubview(presetsHeader)
        presetsMeta.stringValue = "\(presets.count) 项"
        presetsMeta.alignment = .right
        presetsMeta.frame = CGRect(x: leftW - pad - 80, y: 80, width: 80, height: 16)
        rootSurface.addSubview(presetsMeta)
        presetsDivider.frame = CGRect(x: pad, y: 103, width: leftW - pad * 2, height: 1)
        rootSurface.addSubview(presetsDivider)

        let footerH: CGFloat = 40
        let scrollY: CGFloat = 108
        let scrollH = size.height - scrollY - footerH
        presetsScroll.frame = CGRect(x: 0, y: scrollY, width: leftW, height: scrollH)
        presetsScroll.drawsBackground = false
        presetsScroll.borderType = .noBorder
        presetsScroll.hasVerticalScroller = true
        presetsScroll.autohidesScrollers = true
        presetsScroll.scrollerStyle = .overlay

        let cols = Self.gridColumns
        let gap: CGFloat = 10
        let gridPad: CGFloat = 18
        let cardW = floor((leftW - gridPad * 2 - CGFloat(cols - 1) * gap) / CGFloat(cols))
        let cardH = round(cardW * 0.74) + CanvasTemplateCard.textBlockHeight
        let rows = (presets.count + cols - 1) / cols
        let docH = max(scrollH, 10 + CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap + 14)
        presetsDoc.frame = CGRect(x: 0, y: 0, width: leftW, height: docH)

        for (idx, preset) in presets.enumerated() {
            let card = CanvasTemplateCard(preset: preset, index: idx)
            let row = idx / cols
            let col = idx % cols
            card.frame = CGRect(
                x: gridPad + CGFloat(col) * (cardW + gap),
                y: 10 + CGFloat(row) * (cardH + gap),
                width: cardW,
                height: cardH
            )
            card.onSelect = { [weak self] i in self?.applyPreset(at: i) }
            card.onActivate = { [weak self] i in
                self?.applyPreset(at: i)
                self?.panel.confirmAction()
            }
            card.onNavigate = { [weak self] index, direction in
                self?.navigatePreset(from: index, direction: direction)
            }
            presetsDoc.addSubview(card)
            presetCards.append(card)
        }
        presetsScroll.documentView = presetsDoc
        rootSurface.addSubview(presetsScroll)

        footerHint.frame = CGRect(x: pad, y: size.height - 28, width: leftW - pad * 2, height: 16)
        rootSurface.addSubview(footerHint)

        panel.topInset = 16
        panel.frame = CGRect(x: leftW, y: 0, width: panelW, height: size.height)
        panel.autoresizingMask = [.height, .minXMargin]
        panel.onSpecChange = { [weak self] spec in self?.syncCardSelection(spec) }
        panel.onConfirm = { [weak self] spec in self?.finish(with: spec) }
        panel.onCancel = { [weak self] in self?.cancelAction() }
        rootSurface.addSubview(panel)

        // Key loop: preset cards → properties panel → back to the first card
        for (i, card) in presetCards.enumerated() {
            card.nextKeyView = i + 1 < presetCards.count ? presetCards[i + 1] : panel.firstKeyView
        }
        panel.lastKeyView.nextKeyView = presetCards.first ?? panel.firstKeyView
        win.initialFirstResponder = panel.preferredInitialResponder
    }

    private func applyPreset(at index: Int) {
        guard presets.indices.contains(index) else { return }
        panel.apply(preset: presets[index])
    }

    private func navigatePreset(from index: Int, direction: CanvasTemplateCard.Direction) {
        guard !presets.isEmpty else { return }
        let offset: Int
        switch direction {
        case .left: offset = -1
        case .right: offset = 1
        case .up: offset = -Self.gridColumns
        case .down: offset = Self.gridColumns
        }
        let idx = clamp(index + offset, 0, presets.count - 1)
        applyPreset(at: idx)
        let card = presetCards[idx]
        window?.makeFirstResponder(card)
        card.scrollToVisible(card.bounds.insetBy(dx: -6, dy: -6))
    }

    private func syncCardSelection(_ spec: CanvasSpec) {
        for card in presetCards {
            card.isSelected = card.preset.matches(spec)
        }
    }

    private func finish(with spec: CanvasSpec) {
        guard !isFinished else { return }
        dismissSheet(returnCode: .OK)
        onConfirm(spec)
    }

    @objc private func cancelAction() {
        guard !isFinished else { return }
        dismissSheet(returnCode: .cancel)
    }

    private func dismissSheet(returnCode: NSApplication.ModalResponse) {
        isFinished = true
        guard let sheetWindow = window else {
            activeRetain = nil
            return
        }
        if let parent = sheetWindow.sheetParent {
            parent.endSheet(sheetWindow, returnCode: returnCode)
        } else {
            if NSApp.modalWindow === sheetWindow {
                NSApp.stopModal(withCode: returnCode)
            }
            sheetWindow.orderOut(nil)
            activeRetain = nil
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if !isFinished {
            isFinished = true
            if let sheetWindow = window, NSApp.modalWindow === sheetWindow {
                NSApp.stopModal(withCode: .cancel)
            }
            activeRetain = nil
        }
    }
}
