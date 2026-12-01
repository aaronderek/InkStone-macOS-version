import AppKit
import Metal

enum Theme {
    static let ink = NSColor.windowBackgroundColor

    static let panel = NSColor(name: "InkstonePanel") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x1B1C1E).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xFFFFFF).ns
        case .darkAqua: return InkColor(hex: 0x28292C).ns
        default: return InkColor(hex: 0xF7F8FA).ns
        }
    }

    static let card = NSColor(name: "InkstoneCard") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x1B1C1E).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xFFFFFF).ns
        case .darkAqua: return InkColor(hex: 0x28292C).ns
        default: return InkColor(hex: 0xF7F8FA).ns
        }
    }

    static let cardBorder = NSColor(name: "InkstoneCardBorder") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return NSColor.white.withAlphaComponent(0.28)
        case .accessibilityHighContrastAqua: return NSColor.black.withAlphaComponent(0.24)
        case .darkAqua: return NSColor.white.withAlphaComponent(0.09)
        default: return NSColor.black.withAlphaComponent(0.08)
        }
    }

    static let raised = NSColor.unemphasizedSelectedContentBackgroundColor
    static let line = NSColor.separatorColor
    static let text = NSColor.labelColor
    static let chromeText = NSColor(name: "InkstoneChromeText") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
    }

    static let secondary = NSColor(name: "InkstoneInspectorDetail") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0xE2E5E9).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0x34393E).ns
        case .darkAqua: return InkColor(hex: 0xB6BBC2).ns
        default: return InkColor(hex: 0x52575E).ns
        }
    }

    static let muted = secondary
    static let accent = NSColor.controlAccentColor

    static let selected = NSColor(name: "InkstoneSelected") { appearance in
        let highContrast = appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ])
        let alpha: CGFloat = (highContrast == .accessibilityHighContrastAqua || highContrast == .accessibilityHighContrastDarkAqua) ? 0.24 : 0.15
        return NSColor.controlAccentColor.withAlphaComponent(alpha)
    }

    static let matte = NSColor(name: "InkstoneMatte") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x161719).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xDCDDE0).ns
        case .darkAqua: return InkColor(hex: 0x1F2022).ns
        default: return InkColor(hex: 0xE5E6E8).ns
        }
    }

    static let opaqueChrome = NSColor(name: "InkstoneOpaqueChrome") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x202124).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xF2F3F5).ns
        case .darkAqua: return InkColor(hex: 0x2A2B2E).ns
        default: return InkColor(hex: 0xECEEF0).ns
        }
    }

    static func configureSegments(_ control: NSSegmentedControl, tabs: Bool = true,
                                  distribution: NSSegmentedControl.Distribution = .fillEqually) {
        control.controlSize = .small
        control.segmentStyle = .automatic
        control.segmentDistribution = distribution
        if #available(macOS 27.0, *) { control.role = tabs ? .tabs : .valueSelection }
        if #available(macOS 26.0, *) { control.borderShape = .capsule }
    }

    static func label(_ text: String, _ size: CGFloat = 12, _ weight: NSFont.Weight = .regular, color: NSColor = textColor)
        -> NSTextField
    {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    static var textColor: NSColor { text }

    static func drawTransparencyCheckerboard(
        in rect: CGRect,
        clipPath: NSBezierPath? = nil,
        cellSize: CGFloat = 4.5,
        appearance: NSAppearance? = nil
    ) {
        guard rect.width > 0, rect.height > 0, cellSize > 0 else { return }
        let effective = appearance ?? NSAppearance.currentDrawing()
        let match = effective.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ])
        let lightCell: NSColor
        let darkCell: NSColor
        switch match {
        case .accessibilityHighContrastDarkAqua:
            lightCell = InkColor(hex: 0x4E525A).ns
            darkCell = InkColor(hex: 0x1D1F22).ns
        case .accessibilityHighContrastAqua:
            lightCell = InkColor(hex: 0xFFFFFF).ns
            darkCell = InkColor(hex: 0xAEB3BC).ns
        case .darkAqua:
            lightCell = InkColor(hex: 0x3B3E44).ns
            darkCell = InkColor(hex: 0x26282C).ns
        default:
            lightCell = InkColor(hex: 0xFFFFFF).ns
            darkCell = InkColor(hex: 0xD4D7DC).ns
        }

        NSGraphicsContext.saveGraphicsState()
        if let clipPath {
            clipPath.addClip()
        } else {
            NSBezierPath(rect: rect).addClip()
        }
        lightCell.setFill()
        rect.fill()
        darkCell.setFill()
        let cols = Int(ceil(rect.width / cellSize))
        let rows = Int(ceil(rect.height / cellSize))
        for row in 0..<rows {
            for col in 0..<cols where (row + col) % 2 == 1 {
                CGRect(
                    x: rect.minX + CGFloat(col) * cellSize,
                    y: rect.minY + CGFloat(row) * cellSize,
                    width: cellSize,
                    height: cellSize
                ).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

class Plane: NSView {
    override var isFlipped: Bool { true }
    let surfaceColor: NSColor
    init(_ color: NSColor = .clear) {
        surfaceColor = color
        super.init(frame: .zero)
        wantsLayer = true
        updateSurface()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
        needsDisplay = true
    }
    private func updateSurface() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = surfaceColor.cgColor }
    }
}

final class VisualSurface: NSVisualEffectView {
    override var isFlipped: Bool { true }
    private var accessibilityObserver: NSObjectProtocol?
    private let fallbackColor: NSColor

    init(
        material: NSVisualEffectView.Material,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        fallbackColor: NSColor = Theme.opaqueChrome
    ) {
        self.fallbackColor = fallbackColor
        super.init(frame: .zero)
        self.material = material
        self.blendingMode = blendingMode
        self.state = .followsWindowActiveState
        wantsLayer = true
        updateTransparencyMode()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateTransparencyMode()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTransparencyMode()
    }

    private func updateTransparencyMode() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        state = reduce ? .inactive : .followsWindowActiveState
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = reduce ? fallbackColor.cgColor : NSColor.clear.cgColor
        }
    }
}

final class FloatingGlassPill: NSView {
    override var isFlipped: Bool { true }
    let contentHost = Plane()
    private var glassEffectView: NSView?
    private var fallbackEffectView: NSVisualEffectView?
    private let innerHighlightLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private var accessibilityObserver: NSObjectProtocol?

    var fallbackBlendingMode: NSVisualEffectView.BlendingMode = .withinWindow {
        didSet { fallbackEffectView?.blendingMode = fallbackBlendingMode }
    }
    var cornerRadiusOverride: CGFloat? {
        didSet { needsLayout = true }
    }
    var isInteractiveGlass: Bool = true {
        didSet { updateAppearance() }
    }
    var drawsContentAboveGlass = false {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        contentHost.autoresizingMask = [.width, .height]

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = isInteractiveGlass
            }
            glass.contentView = contentHost
            glassEffectView = glass
            super.addSubview(glass)
        } else {
            let effect = NSVisualEffectView(frame: .zero)
            effect.autoresizingMask = [.width, .height]
            effect.material = .popover
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.masksToBounds = true
            fallbackEffectView = effect
            super.addSubview(effect)
            super.addSubview(contentHost)
        }

        innerHighlightLayer.fillColor = NSColor.clear.cgColor
        innerHighlightLayer.lineWidth = 1
        layer?.addSublayer(innerHighlightLayer)

        borderLayer.fillColor = NSColor.clear.cgColor
        borderLayer.lineWidth = 1
        layer?.addSublayer(borderLayer)

        updateAppearance()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAppearance()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    override func addSubview(_ view: NSView) {
        if view === contentHost || view === glassEffectView || view === fallbackEffectView {
            super.addSubview(view)
            return
        }
        contentHost.addSubview(view)
    }

    override func addSubview(_ view: NSView, positioned place: NSWindow.OrderingMode, relativeTo otherView: NSView?) {
        if view === contentHost || view === glassEffectView || view === fallbackEffectView {
            super.addSubview(view, positioned: place, relativeTo: otherView)
            return
        }
        contentHost.addSubview(view, positioned: place, relativeTo: otherView)
    }

    override func layout() {
        super.layout()
        let radius = cornerRadiusOverride ?? (bounds.height * 0.5)
        if #available(macOS 26.0, *), let glass = glassEffectView as? NSGlassEffectView {
            glass.frame = bounds
            glass.cornerRadius = radius
            contentHost.frame = bounds
        } else if let effect = fallbackEffectView {
            effect.frame = bounds
            effect.layer?.cornerRadius = radius
            contentHost.frame = bounds
        }

        layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)

        innerHighlightLayer.frame = bounds
        innerHighlightLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 1.25, dy: 1.25),
            cornerWidth: max(0, radius - 1.25),
            cornerHeight: max(0, radius - 1.25),
            transform: nil
        )

        borderLayer.frame = bounds
        borderLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            cornerWidth: max(0, radius - 0.5),
            cornerHeight: max(0, radius - 0.5),
            transform: nil
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        if #available(macOS 26.0, *), let glass = glassEffectView as? NSGlassEffectView {
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = isInteractiveGlass
            }
            if reduceTransparency || drawsContentAboveGlass {
                if glass.contentView === contentHost {
                    glass.contentView = nil
                }
                if contentHost.superview !== self {
                    super.addSubview(contentHost)
                }
                contentHost.frame = bounds
            } else {
                if glass.contentView !== contentHost {
                    if contentHost.superview === self {
                        contentHost.removeFromSuperview()
                    }
                    glass.contentView = contentHost
                }
                contentHost.frame = glass.bounds
            }
            glass.isHidden = reduceTransparency

            effectiveAppearance.performAsCurrentDrawingAppearance {
                let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                if reduceTransparency {
                    layer?.backgroundColor = Theme.panel.cgColor
                    borderLayer.isHidden = false
                    innerHighlightLayer.isHidden = true
                    borderLayer.strokeColor = (
                        increaseContrast
                            ? (isDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.28))
                            : (isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))
                    ).cgColor
                    layer?.shadowColor = NSColor.black.cgColor
                    layer?.shadowOpacity = isDark ? 0.34 : 0.10
                    layer?.shadowRadius = isDark ? 8 : 6
                    layer?.shadowOffset = CGSize(width: 0, height: isDark ? -2 : -1.5)
                } else {
                    layer?.backgroundColor = NSColor.clear.cgColor
                    borderLayer.isHidden = true
                    innerHighlightLayer.isHidden = true
                    layer?.shadowOpacity = 0
                }
            }
            needsLayout = true
            return
        }

        let opaque = reduceTransparency || increaseContrast
        fallbackEffectView?.isHidden = opaque
        borderLayer.isHidden = false
        innerHighlightLayer.isHidden = false
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            fallbackEffectView?.material = isDark ? .hudWindow : .popover
            if opaque {
                layer?.backgroundColor = Theme.panel.cgColor
            } else {
                layer?.backgroundColor = (isDark ? NSColor.clear : NSColor.white.withAlphaComponent(0.32)).cgColor
            }
            if increaseContrast {
                borderLayer.strokeColor = (isDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.28)).cgColor
                innerHighlightLayer.strokeColor = NSColor.clear.cgColor
            } else {
                borderLayer.strokeColor = (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.09)).cgColor
                innerHighlightLayer.strokeColor = (isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.white.withAlphaComponent(0.65)).cgColor
            }
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = isDark ? 0.34 : 0.09
            layer?.shadowRadius = isDark ? 8 : 6
            layer?.shadowOffset = CGSize(width: 0, height: isDark ? -2 : -1.5)
        }
    }
}

func symbol(_ name: String, _ size: CGFloat = 15, weight: NSFont.Weight = .regular) -> NSImage? {
    if name == "inkstone.fillBucket" {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / 20, y: rect.height / 20)
            context.setLineWidth(1.65)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.move(to: CGPoint(x: 2, y: 10.6))
            context.addLine(to: CGPoint(x: 8.6, y: 4))
            context.addLine(to: CGPoint(x: 15.3, y: 10.6))
            context.addLine(to: CGPoint(x: 9.7, y: 16.2))
            context.addQuadCurve(to: CGPoint(x: 7.5, y: 16.2), control: CGPoint(x: 8.6, y: 17.3))
            context.closePath()
            context.move(to: CGPoint(x: 2.2, y: 10.6))
            context.addLine(to: CGPoint(x: 15.1, y: 10.6))
            context.move(to: CGPoint(x: 8.6, y: 4))
            context.addLine(to: CGPoint(x: 6.2, y: 1.6))
            context.strokePath()
            context.move(to: CGPoint(x: 16.5, y: 12.3))
            context.addQuadCurve(to: CGPoint(x: 16.5, y: 18.1), control: CGPoint(x: 21.3, y: 18.1))
            context.addQuadCurve(to: CGPoint(x: 16.5, y: 12.3), control: CGPoint(x: 11.7, y: 18.1))
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
        NSImage.SymbolConfiguration(pointSize: size, weight: weight))
}

final class ActionButton: NSButton {
    enum Style { case subtleToggle, prominent, tool }

    let actionBlock: () -> Void
    let buttonStyle: Style
    private let baseGlyph: String
    private let activeGlyph: String?
    var chosen = false { didSet { if chosen != oldValue { refresh() } } }
    var titleTextColor: NSColor? { didSet { refresh() } }
    private var hover = false, tracking: NSTrackingArea?
    private var accessibilityObserver: NSObjectProtocol?

    init(
        _ glyph: String,
        _ label: String = "",
        tip: String,
        style: Style = .subtleToggle,
        activeGlyph: String? = nil,
        action: @escaping () -> Void
    ) {
        actionBlock = action
        buttonStyle = style
        baseGlyph = glyph
        self.activeGlyph = activeGlyph
        super.init(frame: .zero)
        title = label
        image = symbol(glyph, label.isEmpty ? 15.5 : 12, weight: .regular)
        imagePosition = label.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        setButtonType(.momentaryPushIn)
        bezelStyle = .flexiblePush
        isBordered = false
        target = self
        self.action = #selector(go)
        toolTip = tip
        setAccessibilityLabel(label.isEmpty ? tip : label)
        focusRingType = .default
        wantsLayer = true
        layer?.borderWidth = 0
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }
    @objc func go() { actionBlock() }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
    override func drawFocusRingMask() {
        let r = min(focusRingMaskBounds.width, focusRingMaskBounds.height) * 0.5
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: r, yRadius: r).fill()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) * 0.5
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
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
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        refresh()
    }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let pointSize: CGFloat
            if !title.isEmpty {
                pointSize = 12
            } else if buttonStyle == .tool {
                pointSize = 14.5
            } else {
                pointSize = 13
            }
            let weight: NSFont.Weight = chosen ? .semibold : .regular
            let glyphName = chosen ? (activeGlyph ?? baseGlyph) : baseGlyph
            let baseImage = symbol(glyphName, pointSize, weight: weight)

            layer?.borderWidth = 0
            layer?.borderColor = NSColor.clear.cgColor

            var titleColor: NSColor = .labelColor

            switch buttonStyle {
            case .prominent:
                if chosen {
                    if highContrast {
                        titleColor = .white
                        contentTintColor = .white
                        image = baseImage?.tinted(.white)
                        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    } else {
                        titleColor = .labelColor
                        contentTintColor = .labelColor
                        image = baseImage?.tinted(.controlAccentColor)
                        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.28 : 0.16).cgColor
                    }
                } else {
                    titleColor = .labelColor
                    contentTintColor = .labelColor
                    image = baseImage?.tinted(.labelColor)
                    layer?.backgroundColor = (hover ? NSColor.labelColor.withAlphaComponent(0.08) : .clear).cgColor
                }

            case .tool:
                if chosen {
                    if highContrast {
                        contentTintColor = .white
                        image = baseImage?.tinted(.white)
                        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    } else if isDark {
                        let darkIcon = NSColor(calibratedWhite: 0.08, alpha: 1)
                        contentTintColor = darkIcon
                        image = baseImage?.tinted(darkIcon)
                        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.94).cgColor
                    } else {
                        contentTintColor = .white
                        image = baseImage?.tinted(.white)
                        layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 0.92).cgColor
                    }
                } else {
                    let idleIcon = NSColor.labelColor.withAlphaComponent(0.84)
                    contentTintColor = idleIcon
                    image = baseImage?.tinted(idleIcon)
                    layer?.backgroundColor = (hover ? NSColor.labelColor.withAlphaComponent(0.08) : .clear).cgColor
                }

            case .subtleToggle:
                if chosen {
                    if highContrast {
                        titleColor = .white
                        contentTintColor = .white
                        image = baseImage?.tinted(.white)
                        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    } else {
                        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.24 : 0.14).cgColor
                        if title.isEmpty {
                            contentTintColor = .controlAccentColor
                            image = baseImage?.tinted(.controlAccentColor)
                        } else {
                            titleColor = .labelColor
                            contentTintColor = .labelColor
                            image = baseImage?.tinted(.controlAccentColor)
                        }
                    }
                } else {
                    titleColor = .labelColor
                    contentTintColor = .labelColor
                    image = baseImage?.tinted(.labelColor)
                    layer?.backgroundColor = (hover ? NSColor.labelColor.withAlphaComponent(0.08) : .clear).cgColor
                }

            }

            if !title.isEmpty {
                let titleFont = font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
                attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [
                        .font: titleFont,
                        .foregroundColor: highContrast && chosen ? titleColor : (titleTextColor ?? titleColor),
                    ]
                )
            }
        }
        if chosen { setAccessibilityValue("已选择") } else { setAccessibilityValue(nil) }
        needsDisplay = true
    }
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let original = self
        return NSImage(size: size, flipped: false) { r in
            original.draw(in: r)
            color.setFill()
            r.fill(using: .sourceAtop)
            return true
        }
    }
}

final class ChromePopUpButton: NSPopUpButton {
    init() {
        super.init(frame: .zero, pullsDown: false)
        cell = ChromePopUpButtonCell(textCell: "", pullsDown: false)
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class ChromePopUpButtonCell: NSPopUpButtonCell {
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        guard isEnabled, title.length > 0 else { return super.drawTitle(title, withFrame: frame, in: controlView) }
        let colored = NSMutableAttributedString(attributedString: title)
        colored.addAttribute(.foregroundColor, value: Theme.chromeText, range: NSRange(location: 0, length: title.length))
        return super.drawTitle(colored, withFrame: frame, in: controlView)
    }
}

final class Metric: Plane, NSTextFieldDelegate {
    let label: NSTextField, field: NSTextField, slider: NSSlider
    private let unitLabel: NSTextField
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    let action: (Double) -> Void, minVal: Double, maxVal: Double, logScale: Bool
    let decimals: Int, signed: Bool
    var value: Double = 0

    init(
        _ name: String,
        min: Double,
        max: Double,
        suffix: String = "",
        log: Bool = false,
        decimals: Int = 0,
        signed: Bool = false,
        labelColor: NSColor = Theme.secondary,
        valueColor: NSColor = Theme.text,
        action: @escaping (Double) -> Void
    ) {
        self.action = action
        minVal = min
        maxVal = max
        logScale = log
        self.decimals = decimals
        self.signed = signed || min < 0
        label = Theme.label(name, 10.5, .medium, color: labelColor)
        unitLabel = NSTextField(labelWithString: suffix)
        field = NSTextField()
        slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
        if min < 0 && max > 0 {
            if #available(macOS 26.0, *) {
                slider.neutralValue = (0 - min) / (max - min)
            }
        }
        super.init(.clear)
        addSubview(label)
        addSubview(field)
        if !suffix.isEmpty {
            unitLabel.font = valueFont
            unitLabel.textColor = valueColor
            unitLabel.setAccessibilityElement(false)
            field.setAccessibilityHelp("单位\(suffix.trimmingCharacters(in: .whitespaces))")
            addSubview(unitLabel)
        }
        addSubview(slider)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.alignment = .right
        field.textColor = valueColor
        field.font = valueFont
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(entered)
        slider.controlSize = .small
        slider.setAccessibilityLabel(name)
        field.setAccessibilityLabel(name + "数值")
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slid)
        slider.toolTip = name
        field.toolTip = "输入" + name
    }

    required init?(coder: NSCoder) { fatalError() }

    private var unitWidth: CGFloat {
        unitLabel.stringValue.isEmpty ? 0 : ceil(unitLabel.fittingSize.width)
    }

    var minimumReadableWidth: CGFloat {
        let widestValue = max(numberWidth(formattedValue(minVal)), numberWidth(formattedValue(maxVal)))
        return ceil(label.fittingSize.width) + widestValue + unitWidth + 2
    }

    private func numberWidth(_ text: String) -> CGFloat {
        let textWidth = (text as NSString).size(withAttributes: [.font: valueFont]).width
        return max(10, ceil(textWidth) + 4)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let unitWidth = min(w, self.unitWidth)
        let unitX = w - unitWidth
        let text = field.currentEditor()?.string ?? field.stringValue
        let fieldWidth = min(unitX, numberWidth(text))
        let fieldX = unitX - fieldWidth
        label.frame = CGRect(x: 0, y: 0, width: min(fieldX, ceil(label.fittingSize.width)), height: 13)
        field.frame = CGRect(x: fieldX, y: -1, width: fieldWidth, height: 15)
        unitLabel.frame = CGRect(x: unitX, y: -1, width: unitWidth, height: 15)
        slider.frame = CGRect(x: 2, y: 13, width: max(16, w - 4), height: 19)
    }

    func show(_ v: Double) {
        value = clamp(v, minVal, maxVal)
        slider.doubleValue = logScale
            ? log(max(1e-6, value) / minVal) / log(maxVal / minVal)
            : (value - minVal) / max(1e-6, maxVal - minVal)
        field.stringValue = formattedValue(value)
        needsLayout = true
    }

    private func formattedValue(_ value: Double) -> String {
        if decimals == 0 {
            let rounded = Int(value.rounded())
            let prefix = (signed && rounded > 0) ? "+" : ""
            return "\(prefix)\(rounded)"
        }
        let prefix = (signed && value > 0) ? "+" : ""
        return prefix + String(format: "%.\(decimals)f", value)
    }

    @objc func slid() {
        let f = slider.doubleValue
        let raw = logScale ? minVal * pow(maxVal / minVal, f) : minVal + (maxVal - minVal) * f
        let step = pow(10.0, Double(decimals))
        let rounded = (raw * step).rounded() / step
        show(rounded)
        action(value)
    }

    @objc func entered() { finish() }
    func controlTextDidChange(_ obj: Notification) { needsLayout = true }
    func controlTextDidEndEditing(_ obj: Notification) { finish() }

    private func finish() {
        let allowed = signed ? "0123456789.-" : "0123456789."
        let v = Double(field.stringValue.filter { allowed.contains($0) }) ?? value
        show(clamp(v, minVal, maxVal))
        action(value)
    }
}

extension NSColor {
    convenience init(srgbHue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat) {
        let h = srgbHue * 6
        let sector = Int(floor(h)) % 6
        let f = h - floor(h)
        let v = brightness
        let p = v * (1 - saturation)
        let q = v * (1 - saturation * f)
        let t = v * (1 - saturation * (1 - f))
        let c = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][sector]
        self.init(srgbRed: c.0, green: c.1, blue: c.2, alpha: alpha)
    }
}
