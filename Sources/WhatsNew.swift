import AppKit
import QuartzCore

// MARK: - Data Model & State

struct WhatsNewKeycap: Equatable {
    let keys: String
    let label: String
}

struct WhatsNewChapter: Equatable {
    enum ID: Int, CaseIterable {
        case eraser = 0
        case eyedropper = 1
        case shortcuts = 2
    }

    let id: ID
    let iconName: String
    let railTitle: String
    let railSubtitle: String
    let stageHeadline: String
    let stageBody: String
    let keycaps: [WhatsNewKeycap]
    let screenshotBaseName: String
    let accessibilityImageDescription: String
    let actionTitle: String?
}

enum WhatsNewCatalog {
    static let currentVersion = "1.2.0"
    static let displayVersion = "1.2"
    static let heroEyebrow = "砚绘 InkStone"
    static let heroTitle = "1.2 新特性"
    static let footerHint = "随时可在「帮助 → 砚绘新特性」重温"

    static let chapters: [WhatsNewChapter] = [
        WhatsNewChapter(
            id: .eraser,
            iconName: "eraser.fill",
            railTitle: "透明色与笔刷橡皮",
            railSubtitle: "任意笔刷瞬切擦除，橡皮直选笔刷库",
            stageHeadline: "画笔即橡皮，质感无缝衔接",
            stageBody: "支持将背景色设为透明色或一键切换透明绘制，用当前笔刷的完整纹理与压感直接擦除；使用橡皮工具时亦可直接选用笔刷库中的任意笔刷。",
            keycaps: [
                WhatsNewKeycap(keys: "C", label: "透明色"),
                WhatsNewKeycap(keys: "X", label: "交换前背景"),
                WhatsNewKeycap(keys: "E", label: "笔刷橡皮"),
            ],
            screenshotBaseName: "whatsnew-eraser",
            accessibilityImageDescription: "透明色色块与笔刷库橡皮擦除效果预览",
            actionTitle: nil
        ),
        WhatsNewChapter(
            id: .eyedropper,
            iconName: "eyedropper.halffull",
            railTitle: "吸管单层精准取色",
            railSubtitle: "所有图层或当前图层，底栏一键切换",
            stageHeadline: "只取当前层本色，不受叠色干扰",
            stageBody: "在吸管底部工具栏自由切换「所有图层」与「当前图层」取样模式，在正片叠底、阴影或氛围层下也能精准拾取底层原色。",
            keycaps: [
                WhatsNewKeycap(keys: "I", label: "吸管"),
                WhatsNewKeycap(keys: "⇧I", label: "切换取样"),
                WhatsNewKeycap(keys: "⌥", label: "临时取色"),
            ],
            screenshotBaseName: "whatsnew-eyedropper",
            accessibilityImageDescription: "吸管当前图层取样切换与放大镜取色效果预览",
            actionTitle: nil
        ),
        WhatsNewChapter(
            id: .shortcuts,
            iconName: "command.square.fill",
            railTitle: "自定义快捷键与拖动调笔",
            railSubtitle: "左手预设、冲突检测与按住拖动调笔尖",
            stageHeadline: "顺手键位随心定，左右手皆得心应手",
            stageBody: "全新快捷键管理器支持即时搜索、实时按键录制、冲突一键解决与内置左手预设；画布内支持按住快捷键水平拖动，实时调节笔刷大小。",
            keycaps: [
                WhatsNewKeycap(keys: "⌘,", label: "快捷键管理"),
                WhatsNewKeycap(keys: "⌃⌥ + 拖动", label: "调笔尖"),
            ],
            screenshotBaseName: "whatsnew-shortcuts",
            accessibilityImageDescription: "自定义快捷键管理器、左手预设与拖动调节笔尖大小预览",
            actionTitle: "打开快捷键管理…"
        ),
    ]
}

enum WhatsNewState {
    static let lastSeenVersionKey = "Inkstone.WhatsNew.LastSeenVersion"

    static func lastSeenVersion(in defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: lastSeenVersionKey)
    }

    static func shouldPresent(
        currentVersion: String = WhatsNewCatalog.currentVersion,
        defaults: UserDefaults = .standard
    ) -> Bool {
        defaults.string(forKey: lastSeenVersionKey) != currentVersion
    }

    static func markSeen(
        version: String = WhatsNewCatalog.currentVersion,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(version, forKey: lastSeenVersionKey)
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: lastSeenVersionKey)
    }
}

// MARK: - Palette & Media Loader

private enum WhatsNewPalette {
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func isHighContrast(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ])
        return match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua
    }

    /// Cobalt -> Jade mineral inkstone brand gradient (content-layer accent only).
    static let mineralCobalt = NSColor(name: "InkstoneWhatsNewCobalt") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x73A4FF).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0x1240C4).ns
        case .darkAqua: return InkColor(hex: 0x4F8BFF).ns
        default: return InkColor(hex: 0x1D54E8).ns
        }
    }

    static let mineralJade = NSColor(name: "InkstoneWhatsNewJade") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x5EEAD4).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0x0C8C7E).ns
        case .darkAqua: return InkColor(hex: 0x2DD4BF).ns
        default: return InkColor(hex: 0x14B8A6).ns
        }
    }

    static let stageMat = NSColor(name: "InkstoneWhatsNewStageMat") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x101214).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xE2E5EA).ns
        case .darkAqua: return InkColor(hex: 0x181A1D).ns
        default: return InkColor(hex: 0xECEEF2).ns
        }
    }

    static let keycapFill = NSColor(name: "InkstoneWhatsNewKeycapFill") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return NSColor.white.withAlphaComponent(0.18)
        case .accessibilityHighContrastAqua: return NSColor.black.withAlphaComponent(0.10)
        case .darkAqua: return NSColor.white.withAlphaComponent(0.09)
        default: return NSColor.black.withAlphaComponent(0.055)
        }
    }

    static let keycapBorder = NSColor(name: "InkstoneWhatsNewKeycapBorder") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return NSColor.white.withAlphaComponent(0.36)
        case .accessibilityHighContrastAqua: return NSColor.black.withAlphaComponent(0.28)
        case .darkAqua: return NSColor.white.withAlphaComponent(0.15)
        default: return NSColor.black.withAlphaComponent(0.12)
        }
    }

    static let rowHover = NSColor(name: "InkstoneWhatsNewRowHover") { appearance in
        isDark(appearance) ? NSColor.white.withAlphaComponent(0.055) : NSColor.black.withAlphaComponent(0.04)
    }

    static let rowIconIdleFill = NSColor(name: "InkstoneWhatsNewRowIconIdle") { appearance in
        isDark(appearance) ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.06)
    }

    static let hudSurface = NSColor(name: "InkstoneWhatsNewHUDSurface") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x16181C).ns.withAlphaComponent(0.97)
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xFFFFFF).ns.withAlphaComponent(0.97)
        case .darkAqua: return InkColor(hex: 0x222428).ns.withAlphaComponent(0.92)
        default: return InkColor(hex: 0xFFFFFF).ns.withAlphaComponent(0.93)
        }
    }

    static func drawCheckerboard(in rect: CGRect, cellSize: CGFloat, appearance: NSAppearance, context: CGContext) {
        let dark = isDark(appearance)
        let hc = isHighContrast(appearance)
        let lightCell: NSColor
        let darkCell: NSColor
        if dark {
            lightCell = hc ? InkColor(hex: 0x4E525A).ns : InkColor(hex: 0x3B3E44).ns
            darkCell = hc ? InkColor(hex: 0x1D1F22).ns : InkColor(hex: 0x26282C).ns
        } else {
            lightCell = InkColor(hex: 0xFFFFFF).ns
            darkCell = hc ? InkColor(hex: 0xAEB3BC).ns : InkColor(hex: 0xD4D7DC).ns
        }

        context.saveGState()
        context.clip(to: rect)
        context.setFillColor(lightCell.cgColor)
        context.fill(rect)
        context.setFillColor(darkCell.cgColor)

        let step = max(2, cellSize)
        let cols = Int(ceil(rect.width / step))
        let rows = Int(ceil(rect.height / step))
        for row in 0..<rows {
            for col in 0..<cols where (row + col) % 2 == 1 {
                let cell = CGRect(
                    x: rect.minX + CGFloat(col) * step,
                    y: rect.minY + CGFloat(row) * step,
                    width: step,
                    height: step
                )
                context.fill(cell)
            }
        }
        context.restoreGState()
    }
}

enum WhatsNewMediaLoader {
    static func screenshotURL(
        named baseName: String,
        appearance: NSAppearance,
        bundle: Bundle = .main
    ) -> URL? {
        let dark = WhatsNewPalette.isDark(appearance)
        let candidates = [
            "\(baseName)-\(dark ? "dark" : "light")",
            baseName,
        ]
        for candidate in candidates {
            if let url = bundle.url(forResource: candidate, withExtension: "png", subdirectory: "WhatsNew") {
                return url
            }
            if let url = bundle.url(forResource: candidate, withExtension: "png") {
                return url
            }
        }
        return nil
    }

    static func loadScreenshot(
        named baseName: String,
        appearance: NSAppearance,
        bundle: Bundle = .main
    ) -> NSImage? {
        guard let url = screenshotURL(named: baseName, appearance: appearance, bundle: bundle) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

// MARK: - Mineral Badge & Keycap Chips

private final class MineralVersionBadge: Plane {
    private let gradientLayer = CAGradientLayer()
    private let label: NSTextField

    init(version: String) {
        label = Theme.label("v\(version)", 10.5, .semibold, color: .white)
        label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        label.alignment = .center
        super.init(.clear)
        wantsLayer = true
        layer?.masksToBounds = true
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(gradientLayer)
        addSubview(label)
        updateColors()
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("版本 \(version)")
    }

    required init?(coder: NSCoder) { fatalError() }

    var badgeText: String { label.stringValue }

    override var intrinsicContentSize: NSSize {
        let textW = ceil(label.fittingSize.width)
        return NSSize(width: textW + 14, height: 18)
    }

    override func layout() {
        super.layout()
        gradientLayer.frame = bounds
        layer?.cornerRadius = bounds.height * 0.5
        let lh = ceil(label.fittingSize.height)
        label.frame = CGRect(x: 0, y: round((bounds.height - lh) * 0.5), width: bounds.width, height: lh)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = WhatsNewPalette.isDark(effectiveAppearance)
            let start = dark ? InkColor(hex: 0x2563EB).ns : InkColor(hex: 0x1D54E8).ns
            let end = dark ? InkColor(hex: 0x0D9488).ns : InkColor(hex: 0x0F9F92).ns
            gradientLayer.colors = [start.cgColor, end.cgColor]
        }
    }
}

private final class KeycapChipView: Plane {
    private let keyBox = Plane(WhatsNewPalette.keycapFill)
    private let keyLabel: NSTextField
    private let descLabel: NSTextField

    init(_ keycap: WhatsNewKeycap) {
        keyLabel = Theme.label(keycap.keys, 11, .semibold, color: Theme.text)
        descLabel = Theme.label(keycap.label, 11.5, .medium, color: Theme.secondary)
        super.init(.clear)

        keyBox.layer?.cornerRadius = 5.5
        keyBox.layer?.borderWidth = 1
        keyBox.addSubview(keyLabel)
        addSubview(keyBox)
        addSubview(descLabel)

        updateChrome()
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(keycap.label)，快捷键 \(keycap.keys)")
    }

    required init?(coder: NSCoder) { fatalError() }

    var idealSize: CGSize {
        let kw = max(22, ceil(keyLabel.fittingSize.width) + 12)
        let dw = ceil(descLabel.fittingSize.width)
        return CGSize(width: kw + 6 + dw, height: 24)
    }

    override func layout() {
        super.layout()
        let kw = max(22, ceil(keyLabel.fittingSize.width) + 12)
        keyBox.frame = CGRect(x: 0, y: 1, width: kw, height: 22)
        let klh = ceil(keyLabel.fittingSize.height)
        keyLabel.frame = CGRect(x: 0, y: round((22 - klh) * 0.5), width: kw, height: klh)
        keyLabel.alignment = .center

        let dlh = ceil(descLabel.fittingSize.height)
        let dw = max(0, bounds.width - kw - 6)
        descLabel.frame = CGRect(x: kw + 6, y: round((bounds.height - dlh) * 0.5), width: dw, height: dlh)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
    }

    private func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            keyBox.layer?.borderColor = WhatsNewPalette.keycapBorder.cgColor
        }
    }
}

private final class FlippedSurfaceView: NSView {
    override var isFlipped: Bool { true }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Left Rail Chapter Selector

private final class ChapterRowControl: NSControl {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }

    let chapter: WhatsNewChapter
    var isSelectedRow = false {
        didSet {
            if isSelectedRow != oldValue {
                updateVisualState()
            }
        }
    }
    var onSelect: (() -> Void)?

    private let iconTile = FlippedSurfaceView()
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private var isHovered = false
    private var tracking: NSTrackingArea?

    init(chapter: WhatsNewChapter) {
        self.chapter = chapter
        titleLabel = Theme.label(chapter.railTitle, 13.5, .semibold, color: Theme.text)
        subtitleLabel = Theme.label(chapter.railSubtitle, 11.5, .regular, color: Theme.secondary)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        focusRingType = .default

        iconTile.layer?.cornerRadius = 8
        iconView.image = symbol(chapter.iconName, 14.5, weight: .semibold)
        iconView.imageScaling = .scaleProportionallyDown
        iconTile.addSubview(iconView)
        addSubview(iconTile)

        titleLabel.usesSingleLineMode = true
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        setAccessibilityRole(.radioButton)
        setAccessibilityLabel("\(chapter.railTitle)，\(chapter.railSubtitle)")
        updateVisualState()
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
        isHovered = true
        updateVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualState()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space selects focused chapter row
            onSelect?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func layout() {
        super.layout()
        iconTile.frame = CGRect(x: 14, y: round((bounds.height - 32) * 0.5), width: 32, height: 32)
        iconView.frame = CGRect(x: 6, y: 6, width: 20, height: 20)

        let textX: CGFloat = 56
        let textW = max(20, bounds.width - textX - 12)
        titleLabel.frame = CGRect(x: textX, y: 17, width: textW, height: 19)
        subtitleLabel.frame = CGRect(x: textX, y: 39, width: textW, height: 16)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    private func updateVisualState() {
        setAccessibilityValue(isSelectedRow ? 1 : 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelectedRow {
                layer?.backgroundColor = NSColor.clear.cgColor
                iconTile.layer?.backgroundColor = Theme.accent.withAlphaComponent(0.16).cgColor
                iconView.contentTintColor = Theme.accent
                titleLabel.textColor = Theme.text
            } else {
                layer?.backgroundColor = isHovered ? WhatsNewPalette.rowHover.cgColor : NSColor.clear.cgColor
                iconTile.layer?.backgroundColor = WhatsNewPalette.rowIconIdleFill.cgColor
                iconView.contentTintColor = Theme.secondary
                titleLabel.textColor = Theme.text
            }
        }
    }
}

private final class RailSelectionPill: Plane {
    private let accentBar = CAGradientLayer()

    init() {
        super.init(Theme.selected)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1

        accentBar.cornerRadius = 1.5
        accentBar.startPoint = CGPoint(x: 0.5, y: 0)
        accentBar.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.addSublayer(accentBar)
        updateChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accentBar.frame = CGRect(x: 3, y: 15, width: 3, height: max(12, bounds.height - 30))
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
    }

    private func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.selected.cgColor
            layer?.borderColor = Theme.accent.withAlphaComponent(
                WhatsNewPalette.isHighContrast(effectiveAppearance) ? 0.55 : 0.24
            ).cgColor
            accentBar.colors = [
                WhatsNewPalette.mineralCobalt.cgColor,
                WhatsNewPalette.mineralJade.cgColor,
            ]
        }
    }
}

// MARK: - Bespoke CoreGraphics Studio Preview Illustrations (Fallback)

private final class WhatsNewStudioArtView: Plane {
    var chapterID: WhatsNewChapter.ID = .eraser {
        didSet {
            if chapterID != oldValue {
                needsDisplay = true
            }
        }
    }

    init() {
        super.init(.clear)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = WhatsNewPalette.isDark(effectiveAppearance)
            // Studio mat surface
            ctx.setFillColor(WhatsNewPalette.stageMat.cgColor)
            ctx.fill(bounds)

            // Subtle ambient radial sheen (mineral cobalt/jade glow at top-left, content-layer depth)
            let glowColors = [
                WhatsNewPalette.mineralCobalt.withAlphaComponent(dark ? 0.14 : 0.08).cgColor,
                WhatsNewPalette.mineralJade.withAlphaComponent(dark ? 0.06 : 0.03).cgColor,
                NSColor.clear.cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 0.45, 1]) {
                ctx.drawRadialGradient(
                    gradient,
                    startCenter: CGPoint(x: bounds.width * 0.2, y: bounds.height * 0.15),
                    startRadius: 10,
                    endCenter: CGPoint(x: bounds.width * 0.3, y: bounds.height * 0.25),
                    endRadius: bounds.width * 0.85,
                    options: []
                )
            }

            switch chapterID {
            case .eraser:
                drawEraserStudioPreview(ctx, dark: dark)
            case .eyedropper:
                drawEyedropperStudioPreview(ctx, dark: dark)
            case .shortcuts:
                drawShortcutsStudioPreview(ctx, dark: dark)
            }
        }
    }

    private func drawCanvasCard(_ rect: CGRect, ctx: CGContext, dark: Bool) {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -4),
            blur: 18,
            color: NSColor.black.withAlphaComponent(dark ? 0.45 : 0.14).cgColor
        )
        let cardPath = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setFillColor((dark ? InkColor(hex: 0x22252A).ns : InkColor(hex: 0xFAFBFD).ns).cgColor)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(Theme.cardBorder.cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()
    }

    private func drawEraserStudioPreview(_ ctx: CGContext, dark: Bool) {
        let canvasRect = CGRect(x: 20, y: 18, width: 296, height: 224)
        drawCanvasCard(canvasRect, ctx: ctx, dark: dark)

        // Subtle checkerboard artboard clipped inside canvasRect
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: canvasRect.insetBy(dx: 1, dy: 1), cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.clip()

        WhatsNewPalette.drawCheckerboard(in: canvasRect, cellSize: 10, appearance: effectiveAppearance, context: ctx)

        // Painted pigment composition (mineral cobalt, warm ochre, jade green strokes)
        func strokeRibbon(points: [(CGPoint, CGPoint, CGPoint)], start: CGPoint, width: CGFloat, color: NSColor) {
            ctx.saveGState()
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: start)
            for seg in points {
                ctx.addCurve(to: seg.2, control1: seg.0, control2: seg.1)
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        strokeRibbon(
            points: [(CGPoint(x: 92, y: 58), CGPoint(x: 188, y: 120), CGPoint(x: 286, y: 72))],
            start: CGPoint(x: 42, y: 112),
            width: 44,
            color: InkColor(hex: 0x225BE0).ns.withAlphaComponent(0.88)
        )
        strokeRibbon(
            points: [(CGPoint(x: 112, y: 162), CGPoint(x: 200, y: 92), CGPoint(x: 284, y: 158))],
            start: CGPoint(x: 46, y: 156),
            width: 40,
            color: InkColor(hex: 0x16B4A2).ns.withAlphaComponent(0.82)
        )
        strokeRibbon(
            points: [(CGPoint(x: 120, y: 184), CGPoint(x: 206, y: 206), CGPoint(x: 274, y: 188))],
            start: CGPoint(x: 68, y: 198),
            width: 28,
            color: InkColor(hex: 0xE89B3C).ns.withAlphaComponent(0.84)
        )

        // Textured brush-eraser slash cleanly revealing transparency checkerboard underneath
        ctx.saveGState()
        let erasePath = CGMutablePath()
        erasePath.move(to: CGPoint(x: 96, y: 42))
        erasePath.addCurve(
            to: CGPoint(x: 234, y: 214),
            control1: CGPoint(x: 146, y: 98),
            control2: CGPoint(x: 174, y: 158)
        )
        let strokedErase = erasePath.copy(strokingWithWidth: 26, lineCap: .round, lineJoin: .round, miterLimit: 4)
        ctx.addPath(strokedErase)
        ctx.clip()
        WhatsNewPalette.drawCheckerboard(in: canvasRect, cellSize: 10, appearance: effectiveAppearance, context: ctx)
        ctx.restoreGState()

        // Dashed brush-eraser outline cursor resting on the carved path
        let cursorCenter = CGPoint(x: 224, y: 200)
        let cursorRect = CGRect(x: cursorCenter.x - 14, y: cursorCenter.y - 14, width: 28, height: 28)
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [4.5, 3])
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(2.2)
        ctx.strokeEllipse(in: cursorRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: cursorRect)
        ctx.restoreGState()

        ctx.restoreGState()

        // Right floating miniature Brush Library card (Eraser Mode)
        let panelRect = CGRect(x: 328, y: 18, width: 124, height: 174)
        drawCanvasCard(panelRect, ctx: ctx, dark: dark)

        // Top eraser banner inside mini library
        let bannerRect = CGRect(x: panelRect.minX + 8, y: panelRect.minY + 8, width: panelRect.width - 16, height: 24)
        ctx.setFillColor(Theme.accent.withAlphaComponent(dark ? 0.22 : 0.13).cgColor)
        ctx.addPath(CGPath(roundedRect: bannerRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        drawMiniText("橡皮 · 笔刷库", in: bannerRect.insetBy(dx: 8, dy: 5), size: 9.5, weight: .semibold, color: Theme.accent)

        // 4 brush preset rows
        let presets = [("19 号笔刷", false), ("实感鬃毛", true), ("软炭条", false), ("喷枪", false)]
        for (idx, preset) in presets.enumerated() {
            let rowRect = CGRect(
                x: panelRect.minX + 8,
                y: panelRect.minY + 39 + CGFloat(idx) * 31,
                width: panelRect.width - 16,
                height: 26
            )
            if preset.1 {
                ctx.setFillColor(Theme.selected.cgColor)
                ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }
            drawMiniText(
                preset.0,
                in: CGRect(x: rowRect.minX + 7, y: rowRect.minY + 6, width: 64, height: 14),
                size: 9.5,
                weight: preset.1 ? .semibold : .regular,
                color: preset.1 ? Theme.text : Theme.secondary
            )
            // Mini stroke preview curve
            ctx.saveGState()
            ctx.setStrokeColor((preset.1 ? Theme.text : Theme.secondary).withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(preset.1 ? 2.4 : 1.7)
            ctx.setLineCap(.round)
            let sx = rowRect.maxX - 36
            let sy = rowRect.midY
            ctx.move(to: CGPoint(x: sx, y: sy + 2))
            ctx.addCurve(
                to: CGPoint(x: rowRect.maxX - 7, y: sy - 1),
                control1: CGPoint(x: sx + 10, y: sy - 5),
                control2: CGPoint(x: sx + 20, y: sy + 5)
            )
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func drawEyedropperStudioPreview(_ ctx: CGContext, dark: Bool) {
        let canvasRect = CGRect(x: 20, y: 18, width: 432, height: 214)
        drawCanvasCard(canvasRect, ctx: ctx, dark: dark)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: canvasRect.insetBy(dx: 1, dy: 1), cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.clip()

        // Base artwork layer: bright cobalt & jade botanical composition
        let bgGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                (dark ? InkColor(hex: 0x1E2533).ns : InkColor(hex: 0xF3F6FB).ns).cgColor,
                (dark ? InkColor(hex: 0x1A2C30).ns : InkColor(hex: 0xEAF4F2).ns).cgColor,
            ] as CFArray,
            locations: [0, 1]
        )
        if let bgGrad {
            ctx.drawLinearGradient(
                bgGrad,
                start: CGPoint(x: canvasRect.minX, y: canvasRect.minY),
                end: CGPoint(x: canvasRect.maxX, y: canvasRect.maxY),
                options: []
            )
        }

        // Pure vibrant shapes on the active base paint layer
        ctx.setFillColor(InkColor(hex: 0x2362F0).ns.cgColor)
        ctx.fillEllipse(in: CGRect(x: 78, y: 50, width: 150, height: 150))

        ctx.setFillColor(InkColor(hex: 0x14B8A6).ns.cgColor)
        ctx.fillEllipse(in: CGRect(x: 184, y: 74, width: 132, height: 132))

        ctx.setFillColor(InkColor(hex: 0xF59E0B).ns.withAlphaComponent(0.9).cgColor)
        ctx.fillEllipse(in: CGRect(x: 266, y: 42, width: 102, height: 102))

        // Translucent diagonal multiply/shadow overlay layer across the right two-thirds
        ctx.saveGState()
        let shadowPath = CGMutablePath()
        shadowPath.move(to: CGPoint(x: 148, y: canvasRect.minY))
        shadowPath.addLine(to: CGPoint(x: canvasRect.maxX, y: canvasRect.minY))
        shadowPath.addLine(to: CGPoint(x: canvasRect.maxX, y: canvasRect.maxY))
        shadowPath.addLine(to: CGPoint(x: 92, y: canvasRect.maxY))
        shadowPath.closeSubpath()
        ctx.addPath(shadowPath)
        ctx.setFillColor(InkColor(hex: 0x3B1D5E).ns.withAlphaComponent(0.46).cgColor)
        ctx.fillPath()

        // Diagonal dashed boundary hint separating bare layer vs shadowed overlap
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 148, y: canvasRect.minY))
        ctx.addLine(to: CGPoint(x: 92, y: canvasRect.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        // Label tag on shadow layer
        let tagRect = CGRect(x: 344, y: 30, width: 94, height: 22)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.addPath(CGPath(roundedRect: tagRect, cornerWidth: 11, cornerHeight: 11, transform: nil))
        ctx.fillPath()
        drawMiniText("阴影叠层 · 正片叠底", in: tagRect.insetBy(dx: 7, dy: 4), size: 8.5, weight: .medium, color: .white)

        ctx.restoreGState()

        // Floating miniature Liquid Glass bottom options pill preview
        let pillRect = CGRect(x: 34, y: 244, width: 256, height: 34)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 10,
            color: NSColor.black.withAlphaComponent(dark ? 0.35 : 0.12).cgColor
        )
        ctx.setFillColor(WhatsNewPalette.hudSurface.cgColor)
        ctx.addPath(CGPath(roundedRect: pillRect, cornerWidth: 17, cornerHeight: 17, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(Theme.cardBorder.cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: pillRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 17, cornerHeight: 17, transform: nil))
        ctx.strokePath()

        drawMiniText("吸管", in: CGRect(x: pillRect.minX + 16, y: pillRect.minY + 10, width: 34, height: 15), size: 10.5, weight: .semibold, color: Theme.text)

        // Divider
        ctx.setFillColor(Theme.line.cgColor)
        ctx.fill(CGRect(x: pillRect.minX + 56, y: pillRect.minY + 9, width: 1, height: 16))

        // Segmented control capsule: [ 所有图层 | 当前图层 (active) ]
        let segTrack = CGRect(x: pillRect.minX + 68, y: pillRect.minY + 5, width: 174, height: 24)
        ctx.setFillColor(WhatsNewPalette.keycapFill.cgColor)
        ctx.addPath(CGPath(roundedRect: segTrack, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.fillPath()

        let activeSeg = CGRect(x: segTrack.midX + 1, y: segTrack.minY + 2, width: segTrack.width * 0.5 - 3, height: segTrack.height - 4)
        ctx.setFillColor(Theme.accent.cgColor)
        ctx.addPath(CGPath(roundedRect: activeSeg, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()

        drawMiniText("所有图层", in: CGRect(x: segTrack.minX + 18, y: segTrack.minY + 5, width: 58, height: 14), size: 10, weight: .medium, color: Theme.secondary)
        drawMiniText("当前图层", in: CGRect(x: activeSeg.minX + 18, y: activeSeg.minY + 3, width: 58, height: 14), size: 10, weight: .semibold, color: .white)
    }

    private func drawShortcutsStudioPreview(_ ctx: CGContext, dark: Bool) {
        // Left miniature Shortcut Manager window card
        let winRect = CGRect(x: 18, y: 18, width: 274, height: 258)
        drawCanvasCard(winRect, ctx: ctx, dark: dark)

        // Top mini toolbar strip
        let topBar = CGRect(x: winRect.minX + 1, y: winRect.minY + 1, width: winRect.width - 2, height: 34)
        ctx.setFillColor((dark ? NSColor.white.withAlphaComponent(0.03) : NSColor.black.withAlphaComponent(0.025)).cgColor)
        ctx.fill(topBar)
        ctx.setFillColor(Theme.line.cgColor)
        ctx.fill(CGRect(x: winRect.minX + 1, y: topBar.maxY, width: winRect.width - 2, height: 1))

        // Preset capsule pill ("方案：左手绘图")
        let presetPill = CGRect(x: winRect.minX + 10, y: winRect.minY + 8, width: 102, height: 19)
        ctx.setFillColor(Theme.accent.withAlphaComponent(dark ? 0.22 : 0.13).cgColor)
        ctx.addPath(CGPath(roundedRect: presetPill, cornerWidth: 9.5, cornerHeight: 9.5, transform: nil))
        ctx.fillPath()
        drawMiniText("方案：左手绘图 ▾", in: CGRect(x: presetPill.minX + 8, y: presetPill.minY + 3, width: 88, height: 14), size: 9, weight: .semibold, color: Theme.accent)

        // Mini search field pill
        let searchPill = CGRect(x: winRect.maxX - 102, y: winRect.minY + 8, width: 92, height: 19)
        ctx.setFillColor(WhatsNewPalette.keycapFill.cgColor)
        ctx.addPath(CGPath(roundedRect: searchPill, cornerWidth: 9.5, cornerHeight: 9.5, transform: nil))
        ctx.fillPath()
        drawMiniText("搜索快捷键…", in: CGRect(x: searchPill.minX + 9, y: searchPill.minY + 3, width: 76, height: 14), size: 9, weight: .regular, color: Theme.secondary)

        // Mini sidebar divider + category pills
        let sidebarW: CGFloat = 72
        ctx.setFillColor(Theme.line.cgColor)
        ctx.fill(CGRect(x: winRect.minX + sidebarW, y: topBar.maxY + 1, width: 1, height: winRect.height - 36))

        let cats = [("全部", false), ("工具", true), ("笔刷颜色", false), ("画布手势", false), ("视图", false)]
        for (i, cat) in cats.enumerated() {
            let r = CGRect(x: winRect.minX + 7, y: topBar.maxY + 10 + CGFloat(i) * 26, width: sidebarW - 14, height: 21)
            if cat.1 {
                ctx.setFillColor(Theme.selected.cgColor)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }
            drawMiniText(
                cat.0,
                in: CGRect(x: r.minX + 7, y: r.minY + 4, width: r.width - 8, height: 14),
                size: 9.5,
                weight: cat.1 ? .semibold : .regular,
                color: cat.1 ? Theme.accent : Theme.secondary
            )
        }

        // Shortcut rows on right detail pane
        let rows: [(String, String, Bool)] = [
            ("画笔", "J", false),
            ("透明色擦除", "L", true),
            ("切换吸管取样", "⇧;", false),
            ("拖动调笔尖", "⌘⌥ + 拖动", true),
            ("撤销", "⌘⌫", false),
        ]
        for (i, row) in rows.enumerated() {
            let rx = winRect.minX + sidebarW + 9
            let rw = winRect.width - sidebarW - 18
            let rowRect = CGRect(x: rx, y: topBar.maxY + 10 + CGFloat(i) * 40, width: rw, height: 34)
            ctx.setFillColor((dark ? NSColor.white.withAlphaComponent(0.04) : NSColor.black.withAlphaComponent(0.025)).cgColor)
            ctx.addPath(CGPath(roundedRect: rowRect, cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.fillPath()

            drawMiniText(row.0, in: CGRect(x: rowRect.minX + 9, y: rowRect.minY + 10, width: 88, height: 15), size: 10, weight: .medium, color: Theme.text)

            // Keycap capsule
            let capW: CGFloat = row.1.count > 3 ? 68 : 30
            let capRect = CGRect(x: rowRect.maxX - capW - 8, y: rowRect.minY + 6, width: capW, height: 22)
            ctx.setFillColor(row.2 ? Theme.accent.withAlphaComponent(dark ? 0.22 : 0.14).cgColor : WhatsNewPalette.keycapFill.cgColor)
            ctx.addPath(CGPath(roundedRect: capRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.setStrokeColor(row.2 ? Theme.accent.withAlphaComponent(0.55).cgColor : WhatsNewPalette.keycapBorder.cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: capRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.strokePath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: row.2 ? Theme.accent : Theme.text,
            ]
            let measured = (row.1 as NSString).size(withAttributes: attrs)
            (row.1 as NSString).draw(
                at: CGPoint(x: capRect.midX - measured.width * 0.5, y: capRect.midY - measured.height * 0.5),
                withAttributes: attrs
            )
        }

        // Right matte canvas preview corner (aligned cleanly above the live Brush Resize HUD!)
        let rightCanvas = CGRect(x: 304, y: 18, width: 150, height: 158)
        drawCanvasCard(rightCanvas, ctx: ctx, dark: dark)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rightCanvas.insetBy(dx: 1, dy: 1), cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.clip()
        // Soft pigment swirl on the mini canvas
        ctx.setStrokeColor(WhatsNewPalette.mineralCobalt.withAlphaComponent(0.42).cgColor)
        ctx.setLineWidth(20)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: rightCanvas.minX + 20, y: rightCanvas.minY + 56))
        ctx.addCurve(
            to: CGPoint(x: rightCanvas.maxX - 18, y: rightCanvas.maxY - 32),
            control1: CGPoint(x: rightCanvas.midX + 14, y: rightCanvas.minY + 22),
            control2: CGPoint(x: rightCanvas.midX - 18, y: rightCanvas.maxY - 10)
        )
        ctx.strokePath()
        ctx.setStrokeColor(WhatsNewPalette.mineralJade.withAlphaComponent(0.36).cgColor)
        ctx.setLineWidth(14)
        ctx.move(to: CGPoint(x: rightCanvas.minX + 26, y: rightCanvas.maxY - 28))
        ctx.addCurve(
            to: CGPoint(x: rightCanvas.maxX - 22, y: rightCanvas.minY + 46),
            control1: CGPoint(x: rightCanvas.midX - 10, y: rightCanvas.midY + 26),
            control2: CGPoint(x: rightCanvas.midX + 22, y: rightCanvas.midY - 20)
        )
        ctx.strokePath()
        ctx.restoreGState()

        drawMiniText("实时笔尖预览", in: CGRect(x: rightCanvas.minX + 10, y: rightCanvas.minY + 10, width: 100, height: 14), size: 9, weight: .medium, color: Theme.secondary)
    }

    private func drawMiniText(_ text: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }
}

// MARK: - Live CoreAnimation Micro-Overlays

private final class CheckerboardLayerView: Plane {
    let cellSize: CGFloat
    init(cellSize: CGFloat = 5) {
        self.cellSize = cellSize
        super.init(.clear)
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            WhatsNewPalette.drawCheckerboard(in: bounds, cellSize: cellSize, appearance: effectiveAppearance, context: ctx)
        }
    }
}

private final class WhatsNewLiveOverlayView: Plane {
    private var activeChapter: WhatsNewChapter.ID = .eraser
    private var isReducedMotion = false

    // Chapter 1: Dual-swatch flip + animated erase ribbon
    private let eraserPill = Plane(WhatsNewPalette.hudSurface)
    private let swatchBack = Plane(WhatsNewPalette.mineralCobalt)
    private let swatchFront = CheckerboardLayerView(cellSize: 4.5)
    private let eraseRibbonTrack = CheckerboardLayerView(cellSize: 4)
    private let eraseRibbonPigment = CAGradientLayer()
    private let eraseMaskLayer = CAShapeLayer()
    private let eraserCaption = Theme.label("透明擦除", 10, .semibold, color: Theme.text)

    // Chapter 2: Loupe reticle + 2-layer stack dimming badge
    private let loupeHost = Plane()
    private let loupePulseRing = CAShapeLayer()
    private let loupeOuterRim = CAShapeLayer()
    private let loupeMainRing = CAShapeLayer()
    private let loupeSampleDot = CAShapeLayer()
    private let layersPill = Plane(WhatsNewPalette.hudSurface)
    private let upperLayerCard = Plane(WhatsNewPalette.keycapFill)
    private let upperLayerLabel = Theme.label("阴影叠层", 9.5, .medium, color: Theme.secondary)
    private let lowerLayerCard = Plane(Theme.selected)
    private let lowerLayerLabel = Theme.label("当前图层", 9.5, .semibold, color: Theme.accent)

    // Chapter 3: Brush-size ring HUD + horizontal drag trace
    private let resizePill = Plane(WhatsNewPalette.hudSurface)
    private let resizeRingOuter = CAShapeLayer()
    private let resizeRingInner = CAShapeLayer()
    private let resizeTrackLine = CAShapeLayer()
    private let resizeKnobDot = CAShapeLayer()
    private let resizeReadout = Theme.label("64 px", 11, .semibold, color: Theme.text)
    private let resizeHint = Theme.label("⌃⌥ + 拖动", 9.5, .medium, color: Theme.secondary)
    private var resizeTimer: Timer?
    private var resizeStepIndex = 1

    init() {
        super.init(.clear)
        wantsLayer = true
        setupEraserOverlay()
        setupEyedropperOverlay()
        setupShortcutsOverlay()
        updateChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stop()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func styleHUDCard(_ card: Plane, radius: CGFloat = 12) {
        card.wantsLayer = true
        card.layer?.cornerRadius = radius
        card.layer?.borderWidth = 1
        card.layer?.shadowColor = NSColor.black.cgColor
        card.layer?.shadowOffset = CGSize(width: 0, height: -2)
        card.layer?.shadowRadius = 10
    }

    private func setupEraserOverlay() {
        styleHUDCard(eraserPill, radius: 12)
        addSubview(eraserPill)

        swatchBack.layer?.cornerRadius = 5.5
        swatchBack.layer?.borderWidth = 1
        eraserPill.addSubview(swatchBack)

        swatchFront.layer?.cornerRadius = 6
        swatchFront.layer?.borderWidth = 1.6
        eraserPill.addSubview(swatchFront)

        eraseRibbonTrack.layer?.cornerRadius = 6
        eraseRibbonTrack.layer?.masksToBounds = true
        eraseRibbonTrack.layer?.borderWidth = 0.75
        eraserPill.addSubview(eraseRibbonTrack)

        eraseRibbonPigment.startPoint = CGPoint(x: 0, y: 0.5)
        eraseRibbonPigment.endPoint = CGPoint(x: 1, y: 0.5)
        eraseMaskLayer.fillColor = NSColor.clear.cgColor
        eraseMaskLayer.strokeColor = NSColor.white.cgColor
        eraseMaskLayer.lineWidth = 24
        eraseMaskLayer.lineCap = .round
        eraseRibbonPigment.mask = eraseMaskLayer
        eraseRibbonTrack.layer?.addSublayer(eraseRibbonPigment)

        eraserPill.addSubview(eraserCaption)
    }

    private func setupEyedropperOverlay() {
        loupeHost.wantsLayer = true
        addSubview(loupeHost)

        loupePulseRing.fillColor = NSColor.clear.cgColor
        loupePulseRing.lineWidth = 2
        loupeHost.layer?.addSublayer(loupePulseRing)

        loupeOuterRim.fillColor = NSColor.clear.cgColor
        loupeOuterRim.lineWidth = 7.5
        loupeHost.layer?.addSublayer(loupeOuterRim)

        loupeMainRing.fillColor = NSColor.clear.cgColor
        loupeMainRing.lineWidth = 5
        loupeHost.layer?.addSublayer(loupeMainRing)

        loupeSampleDot.lineWidth = 1.5
        loupeHost.layer?.addSublayer(loupeSampleDot)

        styleHUDCard(layersPill, radius: 12)
        addSubview(layersPill)

        upperLayerCard.layer?.cornerRadius = 6
        upperLayerCard.layer?.borderWidth = 1
        upperLayerCard.addSubview(upperLayerLabel)
        layersPill.addSubview(upperLayerCard)

        lowerLayerCard.layer?.cornerRadius = 6
        lowerLayerCard.layer?.borderWidth = 1.25
        lowerLayerCard.addSubview(lowerLayerLabel)
        layersPill.addSubview(lowerLayerCard)
    }

    private func setupShortcutsOverlay() {
        styleHUDCard(resizePill, radius: 12)
        addSubview(resizePill)

        resizeRingOuter.fillColor = NSColor.clear.cgColor
        resizeRingOuter.lineWidth = 2.4
        resizePill.layer?.addSublayer(resizeRingOuter)

        resizeRingInner.fillColor = NSColor.clear.cgColor
        resizeRingInner.lineWidth = 1.2
        resizePill.layer?.addSublayer(resizeRingInner)

        resizeTrackLine.fillColor = NSColor.clear.cgColor
        resizeTrackLine.lineWidth = 2
        resizeTrackLine.lineCap = .round
        resizePill.layer?.addSublayer(resizeTrackLine)

        resizePill.layer?.addSublayer(resizeKnobDot)

        resizeReadout.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        resizeReadout.alignment = .left
        resizePill.addSubview(resizeReadout)

        resizeHint.font = .systemFont(ofSize: 9.5, weight: .medium)
        resizePill.addSubview(resizeHint)
    }

    override func layout() {
        super.layout()

        // Chapter 1 layout (bottom-right of 472x296 stage)
        eraserPill.frame = CGRect(x: bounds.width - 178, y: bounds.height - 68, width: 162, height: 54)
        swatchBack.frame = CGRect(x: 24, y: 20, width: 22, height: 22)
        swatchFront.frame = CGRect(x: 12, y: 10, width: 24, height: 24)
        eraseRibbonTrack.frame = CGRect(x: 58, y: 25, width: 92, height: 18)
        eraserCaption.frame = CGRect(x: 58, y: 8, width: 92, height: 14)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        eraseRibbonPigment.frame = eraseRibbonTrack.bounds
        let maskPath = CGMutablePath()
        maskPath.move(to: CGPoint(x: 4, y: eraseRibbonTrack.bounds.midY))
        maskPath.addLine(to: CGPoint(x: eraseRibbonTrack.bounds.width - 4, y: eraseRibbonTrack.bounds.midY))
        eraseMaskLayer.path = maskPath
        CATransaction.commit()

        // Chapter 2 layout
        loupeHost.frame = CGRect(x: 150, y: 90, width: 64, height: 64)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        loupePulseRing.frame = loupeHost.bounds
        loupePulseRing.path = CGPath(ellipseIn: loupeHost.bounds.insetBy(dx: 5, dy: 5), transform: nil)
        loupeOuterRim.frame = loupeHost.bounds
        loupeOuterRim.path = CGPath(ellipseIn: loupeHost.bounds.insetBy(dx: 12, dy: 12), transform: nil)
        loupeMainRing.frame = loupeHost.bounds
        loupeMainRing.path = CGPath(ellipseIn: loupeHost.bounds.insetBy(dx: 12, dy: 12), transform: nil)
        loupeSampleDot.frame = loupeHost.bounds
        loupeSampleDot.path = CGPath(ellipseIn: CGRect(x: 28, y: 28, width: 8, height: 8), transform: nil)
        CATransaction.commit()

        layersPill.frame = CGRect(x: bounds.width - 150, y: bounds.height - 74, width: 134, height: 60)
        upperLayerCard.frame = CGRect(x: 10, y: 8, width: 114, height: 20)
        upperLayerLabel.frame = CGRect(x: 8, y: 3, width: 98, height: 14)
        lowerLayerCard.frame = CGRect(x: 10, y: 32, width: 114, height: 20)
        lowerLayerLabel.frame = CGRect(x: 8, y: 3, width: 98, height: 14)

        // Chapter 3 layout (aligned cleanly below rightCanvas at x: 304, width: 150)
        resizePill.frame = CGRect(x: bounds.width - 168, y: bounds.height - 106, width: 150, height: 88)
        let ringCenter = CGPoint(x: 38, y: 35)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ringBounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        resizeRingOuter.bounds = ringBounds
        resizeRingOuter.position = ringCenter
        resizeRingOuter.path = CGPath(ellipseIn: ringBounds.insetBy(dx: 3, dy: 3), transform: nil)
        resizeRingInner.bounds = ringBounds
        resizeRingInner.position = ringCenter
        resizeRingInner.path = CGPath(ellipseIn: ringBounds.insetBy(dx: 4.2, dy: 4.2), transform: nil)

        let trackPath = CGMutablePath()
        trackPath.move(to: CGPoint(x: 16, y: 71))
        trackPath.addLine(to: CGPoint(x: 134, y: 71))
        resizeTrackLine.path = trackPath

        resizeKnobDot.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        resizeKnobDot.position = CGPoint(x: 75, y: 71)
        resizeKnobDot.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
        CATransaction.commit()

        resizeReadout.frame = CGRect(x: 72, y: 17, width: 70, height: 18)
        resizeHint.frame = CGRect(x: 72, y: 37, width: 72, height: 15)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
    }

    private func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = WhatsNewPalette.isDark(effectiveAppearance)
            let shadowOpacity: Float = dark ? 0.36 : 0.14
            for card in [eraserPill, layersPill, resizePill] {
                card.layer?.borderColor = Theme.cardBorder.cgColor
                card.layer?.shadowOpacity = shadowOpacity
            }

            swatchBack.layer?.borderColor = Theme.cardBorder.cgColor
            swatchFront.layer?.borderColor = Theme.accent.cgColor
            eraseRibbonTrack.layer?.borderColor = Theme.cardBorder.cgColor
            eraseRibbonPigment.colors = [
                WhatsNewPalette.mineralCobalt.cgColor,
                WhatsNewPalette.mineralJade.cgColor,
            ]

            loupePulseRing.strokeColor = NSColor.white.withAlphaComponent(0.75).cgColor
            loupeOuterRim.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
            loupeMainRing.strokeColor = InkColor(hex: 0x2362F0).ns.cgColor
            loupeSampleDot.fillColor = NSColor.white.cgColor
            loupeSampleDot.strokeColor = NSColor.black.withAlphaComponent(0.7).cgColor

            upperLayerCard.layer?.borderColor = Theme.cardBorder.cgColor
            lowerLayerCard.layer?.borderColor = Theme.accent.withAlphaComponent(0.65).cgColor

            resizeRingOuter.strokeColor = (dark ? NSColor.black.withAlphaComponent(0.75) : NSColor.black.withAlphaComponent(0.30)).cgColor
            resizeRingInner.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.95) : WhatsNewPalette.mineralCobalt).cgColor
            resizeTrackLine.strokeColor = Theme.line.cgColor
            resizeKnobDot.fillColor = Theme.accent.cgColor
        }
    }

    func activate(chapter: WhatsNewChapter.ID, reducedMotion: Bool) {
        stop()
        activeChapter = chapter
        isReducedMotion = reducedMotion

        eraserPill.isHidden = chapter != .eraser
        loupeHost.isHidden = chapter != .eyedropper
        layersPill.isHidden = chapter != .eyedropper
        resizePill.isHidden = chapter != .shortcuts

        switch chapter {
        case .eraser:
            configureEraserAnimation(reducedMotion: reducedMotion)
        case .eyedropper:
            configureEyedropperAnimation(reducedMotion: reducedMotion)
        case .shortcuts:
            configureShortcutsAnimation(reducedMotion: reducedMotion)
        }
    }

    func stop() {
        resizeTimer?.invalidate()
        resizeTimer = nil
        for view in [swatchFront, swatchBack, upperLayerCard, lowerLayerCard] {
            view.layer?.removeAllAnimations()
        }
        for sublayer in [eraseMaskLayer, loupePulseRing, resizeRingOuter, resizeRingInner, resizeKnobDot] {
            sublayer.removeAllAnimations()
        }
    }

    private func configureEraserAnimation(reducedMotion: Bool) {
        swatchFront.layer?.transform = CATransform3DIdentity
        swatchBack.layer?.transform = CATransform3DIdentity
        eraseMaskLayer.strokeEnd = 0.45

        guard !reducedMotion else { return }

        // Smooth dual-swatch swap pulse
        let frontShift = CAKeyframeAnimation(keyPath: "transform.translation")
        frontShift.values = [
            NSValue(size: .zero),
            NSValue(size: .zero),
            NSValue(size: NSSize(width: 8, height: 6)),
            NSValue(size: NSSize(width: 8, height: 6)),
            NSValue(size: .zero),
        ]
        frontShift.keyTimes = [0, 0.35, 0.50, 0.85, 1.0]
        frontShift.duration = 3.4
        frontShift.repeatCount = .infinity
        frontShift.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        swatchFront.layer?.add(frontShift, forKey: "swatchSwapFront")

        let backShift = CAKeyframeAnimation(keyPath: "transform.translation")
        backShift.values = [
            NSValue(size: .zero),
            NSValue(size: .zero),
            NSValue(size: NSSize(width: -8, height: -6)),
            NSValue(size: NSSize(width: -8, height: -6)),
            NSValue(size: .zero),
        ]
        backShift.keyTimes = [0, 0.35, 0.50, 0.85, 1.0]
        backShift.duration = 3.4
        backShift.repeatCount = .infinity
        backShift.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        swatchBack.layer?.add(backShift, forKey: "swatchSwapBack")

        // Pigment ribbon smoothly erases from 100% -> 35% -> 100%
        let eraseReveal = CAKeyframeAnimation(keyPath: "strokeEnd")
        eraseReveal.values = [1.0, 0.32, 0.32, 1.0]
        eraseReveal.keyTimes = [0, 0.42, 0.78, 1.0]
        eraseReveal.duration = 3.4
        eraseReveal.repeatCount = .infinity
        eraseReveal.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        eraseMaskLayer.add(eraseReveal, forKey: "eraseRibbonReveal")
    }

    private func configureEyedropperAnimation(reducedMotion: Bool) {
        upperLayerCard.layer?.opacity = 0.34
        loupePulseRing.opacity = 0.55
        loupePulseRing.transform = CATransform3DIdentity

        guard !reducedMotion else { return }

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.92
        scale.toValue = 1.24
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.75
        fade.toValue = 0.0
        let pulse = CAAnimationGroup()
        pulse.animations = [scale, fade]
        pulse.duration = 2.4
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        loupePulseRing.add(pulse, forKey: "loupePulse")

        let dim = CAKeyframeAnimation(keyPath: "opacity")
        dim.values = [0.92, 0.28, 0.28, 0.92]
        dim.keyTimes = [0, 0.35, 0.75, 1.0]
        dim.duration = 3.2
        dim.repeatCount = .infinity
        dim.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        upperLayerCard.layer?.add(dim, forKey: "upperLayerDim")
    }

    private func configureShortcutsAnimation(reducedMotion: Bool) {
        resizeRingOuter.transform = CATransform3DIdentity
        resizeRingInner.transform = CATransform3DIdentity
        resizeKnobDot.transform = CATransform3DIdentity
        resizeReadout.stringValue = "64 px"

        guard !reducedMotion else { return }

        let ringScale = CAKeyframeAnimation(keyPath: "transform.scale")
        ringScale.values = [0.46, 1.05, 0.46]
        ringScale.keyTimes = [0, 0.5, 1.0]
        ringScale.duration = 2.8
        ringScale.repeatCount = .infinity
        ringScale.timingFunctions = [
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        resizeRingOuter.add(ringScale, forKey: "resizeRingScale")
        resizeRingInner.add(ringScale, forKey: "resizeRingScale")

        let dragSlide = CAKeyframeAnimation(keyPath: "transform.translation.x")
        dragSlide.values = [-44.0, 44.0, -44.0]
        dragSlide.keyTimes = [0, 0.5, 1.0]
        dragSlide.duration = 2.8
        dragSlide.repeatCount = .infinity
        dragSlide.timingFunctions = [
            CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        resizeKnobDot.add(dragSlide, forKey: "resizeKnobSlide")

        let steps = ["24 px", "48 px", "72 px", "96 px", "72 px", "48 px"]
        resizeStepIndex = 0
        resizeReadout.stringValue = steps[0]
        resizeTimer = Timer.scheduledTimer(withTimeInterval: 2.8 / Double(steps.count), repeats: true) { [weak self] _ in
            guard let self else { return }
            self.resizeStepIndex = (self.resizeStepIndex + 1) % steps.count
            self.resizeReadout.stringValue = steps[self.resizeStepIndex]
        }
    }
}

// MARK: - Pager Control (‹ ● ○ ○ ›)

private final class PagerDotButton: NSButton {
    var isCurrent = false {
        didSet {
            if isCurrent != oldValue { needsDisplay = true }
        }
    }
    private let chapterIndex: Int
    private let onSelect: (Int) -> Void

    init(index: Int, title: String, onSelect: @escaping (Int) -> Void) {
        self.chapterIndex = index
        self.onSelect = onSelect
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        focusRingType = .default
        target = self
        action = #selector(pressed)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel("第 \(index + 1) 项：\(title)")
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() {
        onSelect(chapterIndex)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dotW: CGFloat = isCurrent ? 18 : 7
        let dotH: CGFloat = 7
        let rect = CGRect(
            x: round((bounds.width - dotW) * 0.5),
            y: round((bounds.height - dotH) * 0.5),
            width: dotW,
            height: dotH
        )
        let path = NSBezierPath(roundedRect: rect, xRadius: dotH * 0.5, yRadius: dotH * 0.5)
        if isCurrent {
            Theme.accent.setFill()
        } else {
            Theme.secondary.withAlphaComponent(0.35).setFill()
        }
        path.fill()
    }
}

// MARK: - Stage View (Screenshot Plinth + Editorial Copy + Pager)

private final class WhatsNewStageView: Plane {
    private let bundle: Bundle

    let plinth = Plane(WhatsNewPalette.stageMat)
    private let studioArtView = WhatsNewStudioArtView()
    private let screenshotView = NSImageView()
    private let liveOverlay = WhatsNewLiveOverlayView()

    private let copyContainer = Plane()
    let headlineLabel = Theme.label("", 20, .semibold, color: Theme.text)
    let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let keycapContainer = Plane()
    private var keycapChips: [KeycapChipView] = []
    let actionButton = NSButton(title: "", target: nil, action: nil)

    private let prevButton = NSButton(frame: .zero)
    private let nextButton = NSButton(frame: .zero)
    private var dotButtons: [PagerDotButton] = []

    private var currentChapter: WhatsNewChapter = WhatsNewCatalog.chapters[0]
    private(set) var usesBundledScreenshot = false

    var onSelectChapter: ((Int) -> Void)?
    var onStepChapter: ((Int) -> Void)?
    var onActionButton: (() -> Void)?

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init(.clear)

        plinth.wantsLayer = true
        plinth.layer?.cornerRadius = 14
        plinth.layer?.masksToBounds = true
        plinth.layer?.borderWidth = 1
        addSubview(plinth)

        studioArtView.wantsLayer = true
        plinth.addSubview(studioArtView)

        screenshotView.wantsLayer = true
        screenshotView.imageScaling = .scaleProportionallyUpOrDown
        screenshotView.imageAlignment = .alignCenter
        screenshotView.isHidden = true
        plinth.addSubview(screenshotView)

        plinth.addSubview(liveOverlay)

        addSubview(copyContainer)

        headlineLabel.wantsLayer = true
        headlineLabel.usesSingleLineMode = true
        headlineLabel.lineBreakMode = .byTruncatingTail
        copyContainer.addSubview(headlineLabel)

        bodyLabel.wantsLayer = true
        bodyLabel.isEditable = false
        bodyLabel.isSelectable = false
        bodyLabel.drawsBackground = false
        bodyLabel.isBordered = false
        bodyLabel.maximumNumberOfLines = 3
        bodyLabel.cell?.truncatesLastVisibleLine = true
        copyContainer.addSubview(bodyLabel)

        keycapContainer.wantsLayer = true
        copyContainer.addSubview(keycapContainer)

        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .regular
        actionButton.font = .systemFont(ofSize: 12.5, weight: .medium)
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        actionButton.isHidden = true
        copyContainer.addSubview(actionButton)

        configureChevronButton(prevButton, symbolName: "chevron.left", tip: "上一项", selector: #selector(prevPressed))
        configureChevronButton(nextButton, symbolName: "chevron.right", tip: "下一项", selector: #selector(nextPressed))
        addSubview(prevButton)
        addSubview(nextButton)

        for (index, chapter) in WhatsNewCatalog.chapters.enumerated() {
            let dot = PagerDotButton(index: index, title: chapter.railTitle) { [weak self] idx in
                self?.onSelectChapter?(idx)
            }
            dotButtons.append(dot)
            addSubview(dot)
        }

        updateChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func configureChevronButton(_ button: NSButton, symbolName: String, tip: String, selector: Selector) {
        button.bezelStyle = .inline
        button.isBordered = false
        button.title = ""
        button.image = symbol(symbolName, 12.5, weight: .semibold)
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = Theme.secondary
        button.toolTip = tip
        button.setAccessibilityLabel(tip)
        button.target = self
        button.action = selector
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
    }

    @objc private func prevPressed() { onStepChapter?(-1) }
    @objc private func nextPressed() { onStepChapter?(1) }
    @objc private func actionPressed() { onActionButton?() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let plinthH: CGFloat = 296
        plinth.frame = CGRect(x: 0, y: 0, width: w, height: plinthH)
        studioArtView.frame = plinth.bounds
        screenshotView.frame = plinth.bounds
        liveOverlay.frame = plinth.bounds

        let copyY = plinthH + 16
        let pagerH: CGFloat = 28
        let copyH = max(110, bounds.height - copyY - pagerH - 6)
        copyContainer.frame = CGRect(x: 0, y: copyY, width: w, height: copyH)

        headlineLabel.frame = CGRect(x: 2, y: 0, width: w - 4, height: 26)
        bodyLabel.frame = CGRect(x: 2, y: 32, width: w - 4, height: 48)

        let rowY: CGFloat = 88
        var actionW: CGFloat = 0
        if !actionButton.isHidden {
            actionW = max(124, ceil(actionButton.fittingSize.width) + 4)
            actionButton.frame = CGRect(x: w - actionW, y: rowY - 2, width: actionW, height: 28)
        }
        let chipAreaW = actionW > 0 ? max(80, w - actionW - 10) : w
        keycapContainer.frame = CGRect(x: 2, y: rowY, width: chipAreaW, height: 26)
        layoutKeycaps()

        // Compact bottom pager (hit targets >= 28x28 pt per HIG Accessibility)
        let pagerY = bounds.height - pagerH
        let dotStep: CGFloat = 28
        let dotsTotalW = CGFloat(dotButtons.count) * dotStep
        let navW = 28 + 6 + dotsTotalW + 6 + 28
        let navX = round((w - navW) * 0.5)
        prevButton.frame = CGRect(x: navX, y: pagerY, width: 28, height: 28)
        for (idx, dot) in dotButtons.enumerated() {
            dot.frame = CGRect(x: navX + 34 + CGFloat(idx) * dotStep, y: pagerY, width: 28, height: 28)
        }
        nextButton.frame = CGRect(x: navX + 34 + dotsTotalW + 6, y: pagerY, width: 28, height: 28)
    }

    private func layoutKeycaps() {
        var x: CGFloat = 0
        for chip in keycapChips {
            let sz = chip.idealSize
            chip.frame = CGRect(x: x, y: 1, width: sz.width, height: sz.height)
            x += sz.width + 12
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
        refreshMedia()
    }

    private func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            plinth.layer?.backgroundColor = WhatsNewPalette.stageMat.cgColor
            plinth.layer?.borderColor = Theme.cardBorder.cgColor
        }
    }

    private func refreshMedia() {
        if let image = WhatsNewMediaLoader.loadScreenshot(
            named: currentChapter.screenshotBaseName,
            appearance: effectiveAppearance,
            bundle: bundle
        ) {
            screenshotView.image = image
            screenshotView.setAccessibilityLabel(currentChapter.accessibilityImageDescription)
            screenshotView.isHidden = false
            studioArtView.isHidden = true
            usesBundledScreenshot = true
        } else {
            screenshotView.image = nil
            screenshotView.isHidden = true
            studioArtView.chapterID = currentChapter.id
            studioArtView.setAccessibilityLabel(currentChapter.accessibilityImageDescription)
            studioArtView.isHidden = false
            usesBundledScreenshot = false
        }
    }

    func display(
        chapter: WhatsNewChapter,
        direction: Int,
        animated: Bool,
        reducedMotion: Bool,
        hasActionHandler: Bool,
        startOverlay: Bool = true
    ) {
        currentChapter = chapter
        refreshMedia()

        headlineLabel.stringValue = chapter.stageHeadline

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4.5
        paragraph.lineBreakMode = .byWordWrapping
        bodyLabel.attributedStringValue = NSAttributedString(
            string: chapter.stageBody,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
                .foregroundColor: Theme.secondary,
                .paragraphStyle: paragraph,
            ]
        )

        for chip in keycapChips { chip.removeFromSuperview() }
        keycapChips = chapter.keycaps.map { KeycapChipView($0) }
        for chip in keycapChips { keycapContainer.addSubview(chip) }

        if let title = chapter.actionTitle, hasActionHandler {
            actionButton.title = title
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }

        let index = chapter.id.rawValue
        for (i, dot) in dotButtons.enumerated() {
            dot.isCurrent = (i == index)
            dot.setAccessibilityValue(i == index ? 1 : 0)
        }
        prevButton.isEnabled = index > 0
        nextButton.isEnabled = index < WhatsNewCatalog.chapters.count - 1
        prevButton.alphaValue = prevButton.isEnabled ? 1 : 0.35
        nextButton.alphaValue = nextButton.isEnabled ? 1 : 0.35

        needsLayout = true
        layoutSubtreeIfNeeded()

        cancelTransitionAnimations()

        if animated {
            let now = CACurrentMediaTime()
            if reducedMotion {
                for target in [plinth, headlineLabel, bodyLabel, keycapContainer] {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = 0.2
                    fade.toValue = 1.0
                    fade.duration = 0.10
                    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    target.layer?.add(fade, forKey: "whatsNewCrossfade")
                }
            } else {
                let drift: CGFloat = direction >= 0 ? 12 : -12
                animateSlideFade(plinth.layer, dx: drift, dy: 0, delay: 0, duration: 0.26, now: now)
                animateSlideFade(headlineLabel.layer, dx: 0, dy: 8, delay: 0.025, duration: 0.24, now: now)
                animateSlideFade(bodyLabel.layer, dx: 0, dy: 8, delay: 0.055, duration: 0.24, now: now)
                animateSlideFade(keycapContainer.layer, dx: 0, dy: 6, delay: 0.085, duration: 0.22, now: now)
            }
        }

        if startOverlay {
            liveOverlay.activate(chapter: chapter.id, reducedMotion: reducedMotion)
        }
    }

    func activateOverlay(reducedMotion: Bool) {
        liveOverlay.activate(chapter: currentChapter.id, reducedMotion: reducedMotion)
    }

    func stopOverlay() {
        liveOverlay.stop()
    }

    func cancelTransitionAnimations() {
        for view in [plinth, headlineLabel, bodyLabel, keycapContainer] {
            view.layer?.removeAllAnimations()
        }
    }

    private func animateSlideFade(
        _ layer: CALayer?,
        dx: CGFloat,
        dy: CGFloat,
        delay: CFTimeInterval,
        duration: CFTimeInterval,
        now: CFTimeInterval
    ) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = duration * 0.85

        let move = CASpringAnimation(keyPath: dx != 0 ? "transform.translation.x" : "transform.translation.y")
        move.fromValue = dx != 0 ? dx : dy
        move.toValue = 0.0
        move.mass = 1.0
        move.stiffness = 300
        move.damping = 28
        move.duration = max(duration, move.settlingDuration)

        let group = CAAnimationGroup()
        group.animations = [fade, move]
        group.duration = move.duration
        group.beginTime = now + delay
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "whatsNewSwitch")
    }
}

// MARK: - Window & Controller

private final class WhatsNewWindow: NSWindow {
    var onStepChapter: ((Int) -> Void)?
    var onSelectChapter: ((Int) -> Void)?
    var onReturnPressed: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        switch event.keyCode {
        case 53: // Esc
            close()
            return
        case 36, 76: // Return / keypad Enter
            if mods.isEmpty {
                onReturnPressed?()
                return
            }
        case 123, 126: // Left / Up
            if mods.isEmpty {
                onStepChapter?(-1)
                return
            }
        case 124, 125: // Right / Down
            if mods.isEmpty {
                onStepChapter?(1)
                return
            }
        case 18: // 1
            if mods.isEmpty { onSelectChapter?(0); return }
        case 19: // 2
            if mods.isEmpty { onSelectChapter?(1); return }
        case 20: // 3
            if mods.isEmpty { onSelectChapter?(2); return }
        default:
            break
        }
        super.keyDown(with: event)
    }
}

/// Non-blocking macOS showcase window introducing InkStone v1.2.0 highlights.
final class WhatsNewWindowController: NSWindowController, NSWindowDelegate {
    static let shared = WhatsNewWindowController()

    private static let windowSize = CGSize(width: 820, height: 540)

    private let bundle: Bundle
    private let rootView: VisualSurface
    private let heroContainer = Plane()
    private let heroIconView = NSImageView()
    private let eyebrowLabel = Theme.label(WhatsNewCatalog.heroEyebrow, 11.5, .semibold, color: Theme.secondary)
    private let titleLabel = Theme.label(WhatsNewCatalog.heroTitle, 22, .bold, color: Theme.text)
    private let versionBadge = MineralVersionBadge(version: WhatsNewCatalog.currentVersion)

    private let railListContainer = Plane()
    private let selectionPill = RailSelectionPill()
    private var chapterRows: [ChapterRowControl] = []

    private let railDivider = Plane(Theme.line)
    private let primaryButton: NSButton
    private let footerHintLabel = Theme.label(WhatsNewCatalog.footerHint, 11, .regular, color: Theme.secondary)

    private let stageView: WhatsNewStageView

    private var onOpenShortcutSettings: (() -> Void)?
    private var accessibilityObserver: NSObjectProtocol?
    private var pendingOverlayStart: DispatchWorkItem?
    private var hasPositioned = false

    private(set) var selectedIndex: Int = 0
    var forceReduceMotionForTesting: Bool?

    var currentChapter: WhatsNewChapter { WhatsNewCatalog.chapters[selectedIndex] }
    var isVisible: Bool { window?.isVisible == true }
    var headlineText: String { stageView.headlineLabel.stringValue }
    var bodyText: String { stageView.bodyLabel.stringValue }
    var versionBadgeText: String { versionBadge.badgeText }
    var currentStageUsesBundledScreenshot: Bool { stageView.usesBundledScreenshot }
    var isChapterActionVisible: Bool { !stageView.actionButton.isHidden }

    var effectiveReduceMotion: Bool {
        forceReduceMotionForTesting ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init(bundle: Bundle = .main) {
        self.bundle = bundle

        let size = Self.windowSize
        let win = WhatsNewWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "砚绘 \(WhatsNewCatalog.displayVersion) 新特性"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed

        rootView = VisualSurface(
            material: .windowBackground,
            blendingMode: .behindWindow,
            fallbackColor: Theme.ink
        )
        rootView.frame = CGRect(origin: .zero, size: size)
        win.contentView = rootView

        primaryButton = NSButton(title: "开始创作", target: nil, action: nil)
        primaryButton.bezelStyle = .push
        primaryButton.controlSize = .large
        primaryButton.font = .systemFont(ofSize: 13.5, weight: .semibold)
        primaryButton.keyEquivalent = "\r"
        primaryButton.setAccessibilityLabel("开始创作并关闭新特性窗口")

        stageView = WhatsNewStageView(bundle: bundle)

        super.init(window: win)
        win.delegate = self

        win.onStepChapter = { [weak self] delta in
            self?.stepChapter(delta)
        }
        win.onSelectChapter = { [weak self] index in
            self?.selectChapter(index, animated: true)
        }
        win.onReturnPressed = { [weak self] in
            self?.dismissClicked()
        }

        setupHierarchy()
        layoutContent()
        selectChapter(0, animated: false, startOverlay: false)

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isVisible else { return }
            self.stageView.activateOverlay(reducedMotion: self.effectiveReduceMotion)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        pendingOverlayStart?.cancel()
        stageView.stopOverlay()
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    private func setupHierarchy() {
        heroContainer.wantsLayer = true
        rootView.addSubview(heroContainer)

        heroIconView.image = NSApp.applicationIconImage
        heroIconView.imageScaling = .scaleProportionallyUpOrDown
        heroIconView.wantsLayer = true
        heroIconView.layer?.shadowColor = NSColor.black.cgColor
        heroIconView.layer?.shadowOpacity = 0.22
        heroIconView.layer?.shadowRadius = 6
        heroIconView.layer?.shadowOffset = CGSize(width: 0, height: -2)
        heroContainer.addSubview(heroIconView)

        heroContainer.addSubview(eyebrowLabel)
        heroContainer.addSubview(titleLabel)
        heroContainer.addSubview(versionBadge)

        railListContainer.wantsLayer = true
        rootView.addSubview(railListContainer)

        railListContainer.addSubview(selectionPill)

        for (idx, chapter) in WhatsNewCatalog.chapters.enumerated() {
            let row = ChapterRowControl(chapter: chapter)
            row.onSelect = { [weak self] in
                self?.selectChapter(idx, animated: true)
            }
            chapterRows.append(row)
            railListContainer.addSubview(row)
        }

        rootView.addSubview(railDivider)

        primaryButton.target = self
        primaryButton.action = #selector(dismissClicked)
        rootView.addSubview(primaryButton)

        footerHintLabel.alignment = .center
        rootView.addSubview(footerHintLabel)

        stageView.wantsLayer = true
        stageView.onSelectChapter = { [weak self] idx in
            self?.selectChapter(idx, animated: true)
        }
        stageView.onStepChapter = { [weak self] delta in
            self?.stepChapter(delta)
        }
        stageView.onActionButton = { [weak self] in
            self?.triggerChapterAction()
        }
        rootView.addSubview(stageView)
    }

    private func layoutContent() {
        let marginX: CGFloat = 24
        let topSafeY: CGFloat = 40
        let railW: CGFloat = 284
        let gap: CGFloat = 16
        let stageX = marginX + railW + gap
        let stageW = Self.windowSize.width - stageX - marginX
        let bodyH = Self.windowSize.height - topSafeY - 24

        // Hero block (top of left rail)
        heroContainer.frame = CGRect(x: marginX, y: topSafeY, width: railW, height: 84)
        heroIconView.frame = CGRect(x: 0, y: 8, width: 44, height: 44)
        eyebrowLabel.frame = CGRect(x: 56, y: 6, width: railW - 56, height: 16)
        titleLabel.frame = CGRect(x: 56, y: 24, width: 142, height: 28)
        let badgeSz = versionBadge.intrinsicContentSize
        versionBadge.frame = CGRect(x: 56 + ceil(titleLabel.fittingSize.width) + 8, y: 30, width: badgeSz.width, height: badgeSz.height)

        // Chapter rows list (3 x 76 pt + 8 pt gaps = 244 pt)
        let listY = topSafeY + 96
        let rowH: CGFloat = 76
        let rowGap: CGFloat = 8
        let listH = CGFloat(chapterRows.count) * rowH + CGFloat(max(0, chapterRows.count - 1)) * rowGap
        railListContainer.frame = CGRect(x: marginX, y: listY, width: railW, height: listH)

        for (idx, row) in chapterRows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(idx) * (rowH + rowGap), width: railW, height: rowH)
        }
        selectionPill.frame = rowFrame(for: selectedIndex)

        // Rail footer (anchored inside rail pane, NOT a window bottom bar)
        let footerTopY = topSafeY + bodyH - 84
        railDivider.frame = CGRect(x: marginX, y: footerTopY, width: railW, height: 1)
        primaryButton.frame = CGRect(x: marginX, y: footerTopY + 18, width: railW, height: 34)
        footerHintLabel.frame = CGRect(x: marginX, y: footerTopY + 62, width: railW, height: 16)

        // Right master stage
        stageView.frame = CGRect(x: stageX, y: topSafeY, width: stageW, height: bodyH)
    }

    private func rowFrame(for index: Int) -> CGRect {
        let rowH: CGFloat = 76
        let rowGap: CGFloat = 8
        return CGRect(x: 0, y: CGFloat(index) * (rowH + rowGap), width: 284, height: rowH)
    }

    // MARK: - Public Presentation API

    func show(
        anchorWindow: NSWindow? = nil,
        replay: Bool = false,
        onOpenShortcutSettings: (() -> Void)? = nil
    ) {
        if let onOpenShortcutSettings {
            self.onOpenShortcutSettings = onOpenShortcutSettings
        }
        guard let window else { return }

        let wasVisible = window.isVisible
        if !hasPositioned || !wasVisible {
            positionWindow(window, relativeTo: anchorWindow ?? NSApp.mainWindow ?? NSApp.keyWindow)
            hasPositioned = true
        }

        if replay || !wasVisible {
            selectChapter(0, animated: false, startOverlay: false)
            window.alphaValue = effectiveReduceMotion ? 1.0 : 0.0
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            playEntranceAnimation()
        } else {
            // Refresh CTA visibility in case handler changed while visible
            stageView.display(
                chapter: currentChapter,
                direction: 0,
                animated: false,
                reducedMotion: effectiveReduceMotion,
                hasActionHandler: self.onOpenShortcutSettings != nil
            )
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
    }

    @discardableResult
    func presentIfNeeded(
        defaults: UserDefaults = .standard,
        anchorWindow: NSWindow? = nil,
        onOpenShortcutSettings: (() -> Void)? = nil
    ) -> Bool {
        guard WhatsNewState.shouldPresent(defaults: defaults) else {
            return false
        }
        // Mark seen immediately on presentation so crashes/force-quits never cause repeat nags.
        WhatsNewState.markSeen(defaults: defaults)
        show(anchorWindow: anchorWindow, replay: true, onOpenShortcutSettings: onOpenShortcutSettings)
        return true
    }

    // MARK: - Navigation & Actions

    func stepChapter(_ delta: Int) {
        let next = clamp(selectedIndex + delta, 0, WhatsNewCatalog.chapters.count - 1)
        guard next != selectedIndex else { return }
        selectChapter(next, animated: true)
    }

    func selectChapter(_ index: Int, animated: Bool = true) {
        selectChapter(index, animated: animated, startOverlay: true)
    }

    private func selectChapter(_ index: Int, animated: Bool, startOverlay: Bool) {
        let clamped = clamp(index, 0, WhatsNewCatalog.chapters.count - 1)
        let previous = selectedIndex
        let direction = clamped >= previous ? 1 : -1
        selectedIndex = clamped

        pendingOverlayStart?.cancel()
        pendingOverlayStart = nil

        for (i, row) in chapterRows.enumerated() {
            row.isSelectedRow = (i == clamped)
        }

        let targetFrame = rowFrame(for: clamped)
        selectionPill.layer?.removeAllAnimations()
        if animated && !effectiveReduceMotion && previous != clamped {
            let oldOriginY = selectionPill.frame.origin.y
            selectionPill.frame = targetFrame
            let glide = CASpringAnimation(keyPath: "transform.translation.y")
            glide.fromValue = oldOriginY - targetFrame.origin.y
            glide.toValue = 0.0
            glide.mass = 0.9
            glide.stiffness = 340
            glide.damping = 30
            glide.duration = glide.settlingDuration
            selectionPill.layer?.add(glide, forKey: "railGlide")
        } else {
            selectionPill.frame = targetFrame
        }

        stageView.display(
            chapter: WhatsNewCatalog.chapters[clamped],
            direction: direction,
            animated: animated && previous != clamped,
            reducedMotion: effectiveReduceMotion,
            hasActionHandler: onOpenShortcutSettings != nil,
            startOverlay: startOverlay
        )
    }

    func triggerPrimaryCTA() {
        primaryButton.performClick(nil)
    }

    func triggerChapterAction() {
        guard currentChapter.actionTitle != nil else { return }
        onOpenShortcutSettings?()
    }

    @objc private func dismissClicked() {
        window?.close()
    }

    // MARK: - Entrance Choreography

    private func playEntranceAnimation() {
        pendingOverlayStart?.cancel()
        pendingOverlayStart = nil
        cancelEntranceAnimations()

        guard let window else { return }
        let reduced = effectiveReduceMotion
        if reduced {
            window.alphaValue = 1.0
            stageView.activateOverlay(reducedMotion: true)
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1.0
        }

        let now = CACurrentMediaTime()
        animateEntrance(heroContainer.layer, dy: 10, delay: 0.03, stiffness: 280, damping: 28, now: now)
        for (idx, row) in chapterRows.enumerated() {
            animateEntrance(row.layer, dy: 8, delay: 0.08 + Double(idx) * 0.045, stiffness: 290, damping: 28, now: now)
        }
        animateEntrance(selectionPill.layer, dy: 8, delay: 0.08, stiffness: 290, damping: 28, now: now)
        animateEntrance(stageView.layer, dy: 12, delay: 0.12, stiffness: 260, damping: 26, now: now)

        let task = DispatchWorkItem { [weak self] in
            guard let self, self.isVisible else { return }
            self.stageView.activateOverlay(reducedMotion: self.effectiveReduceMotion)
        }
        pendingOverlayStart = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: task)
    }

    private func animateEntrance(
        _ layer: CALayer?,
        dy: CGFloat,
        delay: CFTimeInterval,
        stiffness: CGFloat,
        damping: CGFloat,
        now: CFTimeInterval
    ) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.24

        let slide = CASpringAnimation(keyPath: "transform.translation.y")
        slide.fromValue = dy
        slide.toValue = 0.0
        slide.mass = 1.0
        slide.stiffness = stiffness
        slide.damping = damping
        slide.duration = slide.settlingDuration

        let group = CAAnimationGroup()
        group.animations = [fade, slide]
        group.duration = max(fade.duration, slide.duration)
        group.beginTime = now + delay
        group.fillMode = .backwards
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "whatsNewEntrance")
    }

    private func cancelEntranceAnimations() {
        heroContainer.layer?.removeAllAnimations()
        selectionPill.layer?.removeAllAnimations()
        stageView.layer?.removeAllAnimations()
        for row in chapterRows {
            row.layer?.removeAllAnimations()
        }
    }

    private func positionWindow(_ window: NSWindow, relativeTo anchor: NSWindow?) {
        let size = window.frame.size
        if let anchor, anchor !== window, anchor.isVisible {
            let anchorFrame = anchor.frame
            var origin = CGPoint(
                x: round(anchorFrame.midX - size.width * 0.5),
                y: round(anchorFrame.midY - size.height * 0.5)
            )
            if let screen = anchor.screen ?? NSScreen.main {
                let vis = screen.visibleFrame
                origin.x = clamp(origin.x, vis.minX + 12, max(vis.minX + 12, vis.maxX - size.width - 12))
                origin.y = clamp(origin.y, vis.minY + 12, max(vis.minY + 12, vis.maxY - size.height - 12))
            }
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        pendingOverlayStart?.cancel()
        pendingOverlayStart = nil
        cancelEntranceAnimations()
        stageView.cancelTransitionAnimations()
        stageView.stopOverlay()
        window?.alphaValue = 1.0
    }
}
