import AppKit
import UniformTypeIdentifiers

final class ColorPair: Plane {
    private var bgRect: CGRect { CGRect(x: bounds.midX - 2, y: bounds.midY - 2, width: 13, height: 13) }
    private var fgRect: CGRect { CGRect(x: bounds.midX - 11, y: bounds.midY - 11, width: 15, height: 15) }

    unowned let studio: Studio
    init(_ studio: Studio) {
        self.studio = studio
        super.init()
        syncShortcutTooltips()
        setAccessibilityRole(.group)
        setAccessibilityLabel("前景色与背景色")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "打开前景色调色板") { [weak self] in
                guard let self else { return false }
                studio.openColorStudio(relativeTo: self)
                return true
            },
            NSAccessibilityCustomAction(name: "交换前景和背景色") { [weak self] in
                guard let self else { return false }
                self.studio.swapColors()
                return true
            },
            NSAccessibilityCustomAction(name: "切换透明色（画笔橡皮模式）") { [weak self] in
                guard let self else { return false }
                self.studio.toggleTransparentInk()
                return true
            },
            NSAccessibilityCustomAction(name: "将背景色设为透明") { [weak self] in
                guard let self else { return false }
                self.studio.toggleBackgroundTransparent()
                return true
            },
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func syncShortcutTooltips() {
        if let swapKey = studio.shortcuts.displayString(for: .colorSwap), !swapKey.isEmpty {
            toolTip = "点击前景色打开调色板 · 点击背景色交换 (\(swapKey)) · 右键设置透明色"
        } else {
            toolTip = "点击前景色打开调色板 · 点击背景色交换 · 右键设置透明色"
        }
    }

    func syncAccessibilityValue() {
        let fg = studio.isTransparentForeground ? "透明色（擦除模式）" : studio.settings.color.hex
        let bg = studio.isTransparentBackground ? "透明色" : studio.background.hex
        setAccessibilityValue("前景色：\(fg)，背景色：\(bg)")
    }

    override func draw(_ r: NSRect) {
        let specs: [(CGRect, CGFloat, InkColor, Bool, Bool)] = [
            (bgRect, 3, studio.background, studio.isTransparentBackground, false),
            (fgRect, 3.5, studio.settings.color, studio.isTransparentForeground, studio.isTransparentForeground),
        ]
        for (b, radius, c, transparent, accentRing) in specs {
            let rounded = NSBezierPath(roundedRect: b, xRadius: radius, yRadius: radius)
            if transparent {
                Theme.drawTransparencyCheckerboard(in: b, clipPath: rounded, cellSize: 3.5, appearance: effectiveAppearance)
            } else {
                c.ns.setFill()
                rounded.fill()
            }
            NSColor.white.withAlphaComponent(0.58).setStroke()
            let inner = NSBezierPath(
                roundedRect: b.insetBy(dx: 0.75, dy: 0.75),
                xRadius: max(1, radius - 0.75),
                yRadius: max(1, radius - 0.75)
            )
            inner.lineWidth = 0.85
            inner.stroke()
            Theme.secondary.withAlphaComponent(0.75).setStroke()
            rounded.lineWidth = 1
            rounded.stroke()
            if accentRing {
                let ring = NSBezierPath(roundedRect: b.insetBy(dx: -0.75, dy: -0.75), xRadius: radius + 0.75, yRadius: radius + 0.75)
                Theme.accent.setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
            }
        }
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if fgRect.insetBy(dx: -2, dy: -2).contains(p) && (!bgRect.contains(p) || fgRect.contains(p)) {
            studio.openColorStudio(relativeTo: self)
        } else {
            studio.swapColors()
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        let menu = NSMenu()
        let toggleFG = studio.contextItem(menu, "透明色（画笔橡皮模式）", action: .colorToggleTransparent) { [weak self] in
            self?.studio.toggleTransparentInk()
        }
        toggleFG.state = studio.isTransparentForeground ? .on : .off
        let toggleBG = studio.contextItem(menu, "将背景色设为透明", action: .colorToggleBackgroundTransparent) { [weak self] in
            self?.studio.toggleBackgroundTransparent()
        }
        toggleBG.state = studio.isTransparentBackground ? .on : .off
        menu.addItem(.separator())
        studio.contextItem(menu, "交换前景与背景色", action: .colorSwap) { [weak self] in
            self?.studio.swapColors()
        }
        studio.contextItem(menu, "恢复默认黑白色", action: .colorResetDefault) { [weak self] in
            self?.studio.resetDefaultColors()
        }
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }
}

final class ToolBadgeView: Plane {
    private let iconView = NSImageView()
    let titleLabel: NSTextField
    private let textWidth: CGFloat

    init(tool: Tool) {
        titleLabel = Theme.label(tool.title, 12.5, .semibold, color: Theme.chromeText)
        titleLabel.usesSingleLineMode = true
        titleLabel.lineBreakMode = .byTruncatingTail
        textWidth = ceil(titleLabel.fittingSize.width)
        super.init(.clear)
        iconView.image = symbol(tool.icon, 13, weight: .semibold)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = Theme.chromeText
        addSubview(iconView)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    var idealWidth: CGFloat { 22 + textWidth + 6 }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = CGRect(x: 0, y: round((h - 16) * 0.5), width: 16, height: 16)
        let lh = max(16, ceil(titleLabel.fittingSize.height))
        titleLabel.frame = CGRect(x: 20, y: round((h - lh) * 0.5), width: max(12, bounds.width - 20), height: lh)
    }
}

final class Workspace: Plane {
    private struct OptionsLayout: Equatable {
        let tool: Tool
        let compact: Bool
        let showsSmudgeDrag: Bool
        let showsSelectionCommands: Bool
    }

    private struct OptionItem {
        let view: NSView
        let width: CGFloat
        let tightAfter: Bool
        let divider: Plane?

        func gap(base: CGFloat, tight: CGFloat, extra: CGFloat) -> CGFloat {
            (tightAfter ? tight : base) + (divider == nil ? 0 : extra)
        }
    }

    unowned let s: Studio
    let titlebarBackdrop = TitlebarBackdrop(frame: .zero)
    let options = FloatingGlassPill()
    let rail = FloatingGlassPill()
    let colorPill = FloatingGlassPill()

    private let optionsScroll = NSScrollView()
    private let optionsContent = Plane()
    private var optionsLayout: OptionsLayout?
    private var optionUpdates: [() -> Void] = []
    private var optionTooltipUpdates: [() -> Void] = []
    private var items: [OptionItem] = []
    var optionItems: [NSView] { items.map(\.view) }
    var toolButtons = [Tool: ActionButton]()
    let referenceButton: ActionButton
    let pair: ColorPair
    var dividers = [Plane]()
    weak var brushPresetButton: NSButton?
    weak var eraserPresetButton: NSButton?
    weak var wandToleranceMetric: Metric?

    private var unobscuredWidth: CGFloat { max(0, bounds.width - safeAreaInsets.right) }

    var availableOptionsWidth: CGFloat {
        let w = unobscuredWidth > 0 ? unobscuredWidth : 1100
        return max(180, w - 28)
    }

    init(_ s: Studio) {
        self.s = s
        pair = ColorPair(s)
        referenceButton = ActionButton("photo", tip: "参考图", style: .tool, activeGlyph: "photo.fill") { [weak s] in
            s?.showReferenceWindow()
        }
        super.init(Theme.matte)

        options.cornerRadiusOverride = 20
        // AppKit can transition the glass content when the capsule resizes.
        // Keep the controls out of that transition so tool changes are immediate.
        options.drawsContentAboveGlass = true
        options.isInteractiveGlass = false
        rail.cornerRadiusOverride = 22
        colorPill.cornerRadiusOverride = 22

        addSubview(s.stage)
        addSubview(titlebarBackdrop)
        addSubview(options)
        addSubview(rail)
        addSubview(colorPill)

        optionsScroll.drawsBackground = false
        optionsScroll.contentView.drawsBackground = false
        optionsScroll.scrollerStyle = .overlay
        optionsScroll.autohidesScrollers = true
        optionsScroll.horizontalScrollElasticity = .none
        optionsScroll.verticalScrollElasticity = .none
        optionsScroll.documentView = optionsContent
        options.addSubview(optionsScroll)

        for t in Tool.allCases {
            let suffix = t.isFillTool ? " · 右键切换" : (t == .eraser ? " · 右键选择笔刷" : "")
            let hint = t.title + "  " + t.key + suffix
            let b = ActionButton(t.icon, tip: hint, style: .tool, activeGlyph: t.activeIcon) { s.use(t) }
            if t.isFillTool {
                let menu = NSMenu(title: "填充工具")
                for mode in [Tool.bucket, .gradient] {
                    let item = s.item(menu, mode.title) { [weak s] in s?.use(mode) }
                    item.image = symbol(mode.icon)
                }
                b.menu = menu
                b.isHidden = t != s.fillTool
            } else if t == .eraser {
                let menu = NSMenu(title: "橡皮擦")
                s.item(menu, "打开笔刷库选择橡皮…") { [weak s] in
                    guard let s else { return }
                    s.use(.eraser)
                    s.showBrushLibrary()
                }
                s.item(menu, "同步当前画笔作为橡皮") { [weak s] in s?.syncEraserToCurrentBrush() }
                menu.addItem(.separator())
                s.item(menu, "重置当前橡皮参数") { [weak s] in
                    guard let s else { return }
                    if s.tool != .eraser { s.use(.eraser) }
                    s.resetPreset()
                }
                b.menu = menu
            }
            toolButtons[t] = b
            rail.addSubview(b)
        }
        rail.addSubview(referenceButton)
        for _ in 0..<3 {
            let v = Plane(Theme.line)
            rail.addSubview(v)
            dividers.append(v)
        }
        colorPill.addSubview(pair)
        syncShortcutTooltips()
    }

    required init?(coder: NSCoder) { fatalError() }

    func syncShortcutTooltips() {
        for t in Tool.allCases {
            guard let button = toolButtons[t] else { continue }
            let action = ShortcutAction.forTool(t)
            let key: String?
            if t == .gradient && s.shortcuts.binding(for: .toolGradient) == nil {
                key = s.shortcuts.displayString(for: .toolBucket)
            } else {
                key = s.shortcuts.displayString(for: action)
            }
            let suffix = t.isFillTool ? " · 右键切换" : (t == .eraser ? " · 右键选择笔刷" : "")
            if let key, !key.isEmpty {
                button.toolTip = "\(t.title)  \(key)\(suffix)"
            } else {
                button.toolTip = "\(t.title)\(suffix)"
            }
        }
        referenceButton.toolTip = s.shortcuts.tooltip("参考图", for: .panelReference)
        pair.syncShortcutTooltips()
        optionTooltipUpdates.forEach { $0() }
    }

    private func optionsHorizontalPadding(availOptW: CGFloat) -> CGFloat {
        availOptW < 840 ? 10 : 14
    }

    private func optionsGapMetrics(availOptW: CGFloat) -> (baseGap: CGFloat, tightGap: CGFloat, dividerExtraGap: CGFloat) {
        let compact = availOptW < 840
        if compact { return (4, 3, 4) }
        // Tighten the gaps before sacrificing the layer and zoom readouts to a wider sidebar.
        return availOptW < 1100 ? (8, 4, 6) : (12, 4, 8)
    }

    private func optionsNaturalWidth(availOptW: CGFloat) -> CGFloat {
        guard !items.isEmpty else { return 120 }
        let (baseGap, tightGap, dividerExtraGap) = optionsGapMetrics(availOptW: availOptW)
        let gaps = items.dropLast().reduce(CGFloat(0)) {
            $0 + $1.gap(base: baseGap, tight: tightGap, extra: dividerExtraGap)
        }
        return items.reduce(0) { $0 + $1.width } + gaps + optionsHorizontalPadding(availOptW: availOptW) * 2
    }

    func layoutBottomRow() {
        let w = unobscuredWidth
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let bottomPad: CGFloat = 14
        let pillH: CGFloat = 40
        let bottomY = max(bottomPad, h - bottomPad - pillH)

        let availOptW = availableOptionsWidth
        configureOptionItems()
        let naturalOptW = ceil(optionsNaturalWidth(availOptW: availOptW))

        let fullRightEdge = s.stage.fullRightBottomMinX()
        let statusDesiredW = s.stage.statusDesiredWidth
        let hasStatus = !s.stage.hasEmptyStatus
        let threePillNeeded = (hasStatus ? statusDesiredW + 12 : 0) + naturalOptW + 12

        let useCompactZoom = threePillNeeded > (fullRightEdge - bottomPad)
        s.stage.compactZoomHUD = useCompactZoom
        s.stage.layoutHUD()

        let rightAnchorX = s.stage.rightBottomMinX
        if !useCompactZoom {
            let statusMaxX = hasStatus ? s.stage.statusHUD.frame.maxX : bottomPad
            let minOptX = hasStatus ? (statusMaxX + 12) : bottomPad
            let maxOptX = rightAnchorX - 12
            let allowedW = max(1, maxOptX - minOptX)
            let optW = min(allowedW, max(120, naturalOptW))
            let idealX = round((w - optW) * 0.5)
            let optX = clamp(idealX, minOptX, max(minOptX, maxOptX - optW))
            let target = CGRect(x: optX, y: bottomY, width: optW, height: pillH)
            if options.frame != target { options.frame = target }
        } else {
            s.stage.statusHUD.isHidden = true
            let minOptX: CGFloat = bottomPad
            let maxOptX = rightAnchorX - 10
            let maxOptW = max(1, maxOptX - minOptX)
            let optW = min(maxOptW, max(120, naturalOptW))
            let optX = round(minOptX + max(0, (maxOptW - optW) * 0.5))
            let target = CGRect(x: optX, y: bottomY, width: optW, height: pillH)
            if options.frame != target { options.frame = target }
        }
        layoutOptionItems(availOptW: availOptW)
    }

    override func layout() {
        super.layout()
        let h = bounds.height

        s.stage.frame = bounds
        s.stage.needsLayout = true
        let titlebarBottom = window.map { convert($0.contentLayoutRect, from: nil).minY } ?? 0
        let controlsHeight = max(safeAreaInsets.top, titlebarBottom)
        titlebarBackdrop.controlsHeight = controlsHeight
        titlebarBackdrop.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(h, controlsHeight + 12))
        titlebarBackdrop.isHidden = controlsHeight <= 0
        layoutBottomRow()

        let bottomY = max(14, h - 14 - 40)
        let railW: CGFloat = 44
        let railTopLimit: CGFloat = 56
        let railBottomLimit = bottomY - 12
        let availH = max(200, railBottomLimit - railTopLimit)
        let railCount = Tool.railTools.count + 1
        // Fit both capsules above the bottom bar as the number of tool slots changes.
        let divGap: CGFloat = availH >= 580 ? 9 : 6
        let btnH = min(34, floor((availH - 62 - 3 * divGap) / CGFloat(railCount)) - 2)
        let btnStep: CGFloat = btnH + 2
        let topPad: CGFloat = 5
        let bottomPad: CGFloat = 5
        let colorGap: CGFloat = 10
        let colorSize: CGFloat = 44
        let railH = topPad + CGFloat(railCount) * btnStep - 2 + 3 * divGap + bottomPad
        let totalLeftH = railH + colorGap + colorSize
        let railY = round(railTopLimit + max(0, (availH - totalLeftH) * 0.5))
        rail.frame = CGRect(x: 12, y: railY, width: railW, height: railH)

        var y = topPad
        var k = 0
        for t in Tool.railTools {
            if [Tool.lasso, .move, .hand].contains(t) {
                dividers[k].frame = CGRect(x: 11, y: y + floor((divGap - 1) * 0.5), width: 22, height: 1)
                k += 1
                y += divGap
            }
            toolButtons[t]?.frame = CGRect(x: 5, y: y, width: 34, height: btnH)
            if t == .bucket { toolButtons[.gradient]?.frame = toolButtons[t]!.frame }
            y += btnStep
        }
        referenceButton.frame = CGRect(x: 5, y: y, width: 34, height: btnH)
        colorPill.frame = CGRect(x: 12, y: rail.frame.maxY + colorGap, width: colorSize, height: colorSize)
        pair.frame = CGRect(x: 0, y: 0, width: colorSize, height: colorSize)
        s.stage.input.updatePointer()
    }

    private func layoutOptionItems(availOptW: CGFloat) {
        guard !items.isEmpty else { return }
        let optW = options.bounds.width
        let optH = options.bounds.height
        let leftPad = optionsHorizontalPadding(availOptW: availOptW)
        let contentWidth = ceil(optionsNaturalWidth(availOptW: availOptW))
        optionsScroll.frame = options.bounds
        optionsScroll.hasHorizontalScroller = contentWidth > optW
        optionsContent.frame = CGRect(x: 0, y: 0, width: max(optW, contentWidth), height: optH)
        let (baseGap, tightGap, dividerExtraGap) = optionsGapMetrics(availOptW: availOptW)

        var x = leftPad
        for (index, item) in items.enumerated() {
            let height: CGFloat
            if item.view is Metric {
                height = 32
            } else if item.view is NSTextField {
                height = max(16, ceil(item.view.fittingSize.height))
            } else {
                height = 26
            }
            item.view.frame = CGRect(x: x, y: round((optH - height) * 0.5), width: item.width, height: height)
            let gap = item.gap(base: baseGap, tight: tightGap, extra: dividerExtraGap)
            if index < items.count - 1 {
                item.divider?.frame = CGRect(
                    x: round(x + item.width + gap * 0.5), y: round((optH - 18) * 0.5), width: 1, height: 18)
            }
            x += item.width + gap
        }
    }

    func updateWandToleranceUI(_ tolerance: Int) {
        wandToleranceMetric?.show(Double(tolerance))
        s.inspector.syncToolOptions()
    }

    private func makeToolBadge(_ tool: Tool) -> (NSView, CGFloat) {
        let badge = ToolBadgeView(tool: tool)
        return (badge, badge.idealWidth)
    }

    func updateOptions() {
        let updatedLayout = configureOptionItems()
        syncOptionValues()
        for (tool, button) in toolButtons { button.chosen = tool == s.tool }
        for tool in [Tool.bucket, .gradient] {
            let button = toolButtons[tool]
            button?.isHidden = tool != s.fillTool
            button?.menu?.item(at: 0)?.state = s.fillTool == .bucket ? .on : .off
            button?.menu?.item(at: 1)?.state = s.fillTool == .gradient ? .on : .off
        }
        if updatedLayout {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    @discardableResult
    private func configureOptionItems() -> Bool {
        let layout = OptionsLayout(
            tool: s.tool,
            compact: availableOptionsWidth < 840,
            showsSmudgeDrag: s.tool == .smudge && !s.settings.axisLock,
            showsSelectionCommands: s.tool.hasSelectionCommands && s.stage.input.hasCommittedSelection
        )
        guard optionsLayout != layout else { return false }
        optionsLayout = layout
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for item in items {
            item.view.removeFromSuperview()
            item.divider?.removeFromSuperview()
        }
        optionsScroll.contentView.scroll(to: .zero)
        optionsScroll.reflectScrolledClipView(optionsScroll.contentView)
        items = []
        optionUpdates = []
        optionTooltipUpdates = []
        brushPresetButton = nil
        eraserPresetButton = nil
        wandToleranceMetric = nil

        makeToolOptions(compact: layout.compact, inInspector: false, add: { view, width, tightAfter, divider in
            optionsContent.addSubview(view)
            let separator = divider ? Plane(Theme.line) : nil
            if let separator { optionsContent.addSubview(separator) }
            items.append(OptionItem(view: view, width: width, tightAfter: tightAfter, divider: separator))
        }, update: { optionUpdates.append($0) }, updateTip: { optionTooltipUpdates.append($0) })
        optionTooltipUpdates.forEach { $0() }
        return true
    }

    func makeInspectorOptions(add: (NSView) -> Void, update: (@escaping () -> Void) -> Void) {
        makeToolOptions(compact: false, inInspector: true, add: { view, _, _, _ in add(view) }, update: update, updateTip: { _ in })
    }

    func syncOptionValues() {
        optionUpdates.forEach { $0() }
        s.inspector.syncToolOptions()
    }

    private func makeToolOptions(
        compact: Bool, inInspector: Bool,
        add item: (NSView, CGFloat, Bool, Bool) -> Void,
        update: (@escaping () -> Void) -> Void,
        updateTip: (@escaping () -> Void) -> Void
    ) {
        func add(_ view: NSView, _ width: CGFloat, tightAfter: Bool = false, divider: Bool = false) {
            if !inInspector, let button = view as? ActionButton { button.titleTextColor = Theme.chromeText }
            item(view, width, tightAfter, divider)
        }

        func metric(
            _ label: String, min: Double, max: Double, suffix: String = "", log: Bool = false,
            decimals: Int = 0, signed: Bool = false, action: @escaping (Double) -> Void
        ) -> Metric {
            Metric(label, min: min, max: max, suffix: suffix, log: log, decimals: decimals, signed: signed,
                   labelColor: inInspector ? Theme.secondary : Theme.chromeText,
                   valueColor: inInspector ? Theme.text : Theme.chromeText) { [weak self] value in
                action(value)
                self?.syncOptionValues()
            }
        }

        func addMetric(
            _ metric: Metric, _ width: CGFloat, tightAfter: Bool = false, divider: Bool = false,
            value: @escaping () -> Double
        ) {
            metric.show(value())
            add(metric, max(width, metric.minimumReadableWidth), tightAfter: tightAfter, divider: divider)
            update {
                let current = value()
                if abs(metric.value - current) > 0.0001 { metric.show(current) }
            }
        }

        func addToggle(
            _ button: ActionButton, _ width: CGFloat, divider: Bool = false,
            selected: @escaping () -> Bool
        ) {
            button.chosen = selected()
            add(button, width, divider: divider)
            update { button.chosen = selected() }
        }

        let s = self.s
        func addPigmentToggle(_ width: CGFloat, divider: Bool = false) {
            let button = ActionButton("drop", compact ? "" : "颜料混色", tip: "开启后模拟真实颜料混色",
                                      style: .prominent, activeGlyph: "drop.fill") {
                s.settings.pigment.toggle()
                s.root.updateOptions()
            }
            add(button, width, divider: divider)
            update {
                let erasing = (s.tool == .willow && (s.engine.willow?.mode ?? s.willowMode) == .erase)
                    || (s.tool == .brush && s.isTransparentForeground)
                button.isEnabled = !erasing
                button.chosen = !erasing && s.settings.pigment
            }
        }

        func addInvertSelection(divider: Bool = false) {
            let btn = ActionButton("arrow.triangle.2.circlepath", compact ? "" : "反选",
                                   tip: s.shortcuts.tooltip("反选当前选区", for: .selectionInvert)) {
                s.invertSelection()
            }
            updateTip { btn.toolTip = s.shortcuts.tooltip("反选当前选区", for: .selectionInvert) }
            add(btn, compact ? 30 : 60, divider: divider)
        }

        if !s.tool.isBrushStroke && !inInspector {
            let (badge, width) = makeToolBadge(s.tool)
            add(badge, width, divider: true)
        }

        if s.tool == .brush {
            let presetBtn = NSButton(title: s.selectedPreset.title, target: self, action: #selector(openLibrary))
            presetBtn.image = symbol("paintbrush.pointed", 13)
            presetBtn.imagePosition = .imageLeading
            presetBtn.isBordered = false
            presetBtn.font = .systemFont(ofSize: 12, weight: .medium)
            presetBtn.lineBreakMode = .byTruncatingTail
            presetBtn.toolTip = "打开笔刷库"
            if !inInspector { brushPresetButton = presetBtn }
            add(presetBtn, compact ? 76 : 108, tightAfter: true)
            update {
                presetBtn.title = s.selectedPreset.title
                presetBtn.setAccessibilityLabel("打开笔刷库，当前" + presetBtn.title)
            }

            let eraseToggle = ActionButton("eraser", compact ? "" : "擦除",
                                           tip: s.shortcuts.tooltip("当前画笔透明擦除模式", for: .colorToggleTransparent),
                                           style: .prominent, activeGlyph: "eraser.fill") {
                s.toggleTransparentInk()
            }
            updateTip { eraseToggle.toolTip = s.shortcuts.tooltip("当前画笔透明擦除模式", for: .colorToggleTransparent) }
            addToggle(eraseToggle, compact ? 28 : 56, divider: true) { s.isTransparentForeground }

            let size = metric("笔尖", min: 1, max: 512, suffix: " px", log: true, decimals: 1) { v in
                s.settings.size = CGFloat(v)
                s.saveSize()
                s.inspector.refreshBrushPreview()
                s.stage.input.needsDisplay = true
            }
            addMetric(size, compact ? 72 : 106, tightAfter: true) { s.settings.size }

            let pressureSize = ActionButton("scribble.variable", tip: "压感控制大小", style: .subtleToggle) {
                s.settings.profile.pressureSizeEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureSize, compact ? 26 : 28, divider: true) { s.settings.profile.pressureSizeEnabled }

            let op = metric("不透明度", min: 1, max: 100, suffix: "%") { v in
                s.settings.opacity = Float(v / 100)
                s.inspector.refreshBrushPreview()
            }
            addMetric(op, compact ? 82 : 100, tightAfter: true) { Double(s.settings.opacity) * 100 }

            let pressureOpacity = ActionButton("circle.lefthalf.filled", tip: "压感控制不透明度", style: .subtleToggle) {
                s.settings.profile.pressureOpacityEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureOpacity, compact ? 26 : 28, divider: true) { s.settings.profile.pressureOpacityEnabled }

            let flowMetric = metric("流量", min: 1, max: 100, suffix: "%") { v in
                s.settings.profile.flow = clamp(Float(v / 100), 0.01, 1.0)
                s.inspector.syncBrushParams()
            }
            addMetric(flowMetric, compact ? 66 : 92, tightAfter: true) { Double(s.settings.profile.flow) * 100 }

            let pressureFlow = ActionButton("drop.halffull", tip: "压感控制流量", style: .subtleToggle) {
                s.settings.profile.pressureFlowEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureFlow, compact ? 26 : 28, divider: true) { s.settings.profile.pressureFlowEnabled }

            addPigmentToggle(compact ? 28 : 92)
        } else if s.tool == .eraser {
            let presetBtn = NSButton(title: s.selectedEraserPreset.title, target: self, action: #selector(openLibrary))
            presetBtn.image = symbol("eraser.fill", 13)
            presetBtn.imagePosition = .imageLeading
            presetBtn.isBordered = false
            presetBtn.font = .systemFont(ofSize: 12, weight: .medium)
            presetBtn.lineBreakMode = .byTruncatingTail
            presetBtn.toolTip = "打开笔刷库选择橡皮擦笔刷"
            if !inInspector { eraserPresetButton = presetBtn }
            add(presetBtn, compact ? 76 : 108, divider: true)
            update {
                presetBtn.title = s.selectedEraserPreset.title
                presetBtn.setAccessibilityLabel("打开笔刷库选择橡皮，当前" + presetBtn.title)
            }

            let size = metric("笔尖", min: 1, max: 512, suffix: " px", log: true, decimals: 1) { v in
                s.settings.size = CGFloat(v)
                s.saveSize()
                s.inspector.refreshBrushPreview()
                s.stage.input.needsDisplay = true
            }
            addMetric(size, compact ? 72 : 106, tightAfter: true) { s.settings.size }

            let pressureSize = ActionButton("scribble.variable", tip: "压感控制大小", style: .subtleToggle) {
                s.settings.profile.pressureSizeEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureSize, compact ? 26 : 28, divider: true) { s.settings.profile.pressureSizeEnabled }

            let op = metric("不透明度", min: 1, max: 100, suffix: "%") { v in
                s.settings.opacity = Float(v / 100)
                s.inspector.refreshBrushPreview()
            }
            addMetric(op, compact ? 82 : 100, tightAfter: true) { Double(s.settings.opacity) * 100 }

            let pressureOpacity = ActionButton("circle.lefthalf.filled", tip: "压感控制不透明度", style: .subtleToggle) {
                s.settings.profile.pressureOpacityEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureOpacity, compact ? 26 : 28, divider: true) { s.settings.profile.pressureOpacityEnabled }

            let flowMetric = metric("流量", min: 1, max: 100, suffix: "%") { v in
                s.settings.profile.flow = clamp(Float(v / 100), 0.01, 1.0)
                s.inspector.syncBrushParams()
            }
            addMetric(flowMetric, compact ? 66 : 92, tightAfter: true) { Double(s.settings.profile.flow) * 100 }

            let pressureFlow = ActionButton("drop.halffull", tip: "压感控制流量", style: .subtleToggle) {
                s.settings.profile.pressureFlowEnabled.toggle()
                s.syncBrushUI()
            }
            addToggle(pressureFlow, compact ? 26 : 28, divider: true) { s.settings.profile.pressureFlowEnabled }

            let hardness = metric("硬度", min: 0, max: 100, suffix: "%") { v in
                s.settings.profile.hardness = clamp(Float(v / 100), 0, 1)
                s.inspector.syncBrushParams()
            }
            hardness.slider.toolTip = "调整橡皮擦边缘的软硬"
            addMetric(hardness, compact ? 66 : 86) { Double(s.settings.profile.hardness) * 100 }
        } else if s.tool == .smudge {
            let size = metric("笔尖", min: 1, max: 512, suffix: " px", log: true, decimals: 1) { v in
                s.settings.size = CGFloat(v)
                s.saveSize()
                s.stage.input.needsDisplay = true
            }
            addMetric(size, compact ? 68 : 108) { s.settings.size }

            let dither = ActionButton("circle.dotted", compact ? "" : "抖动", tip: "涂抹抖动 · 添加细颗粒，减轻 8 位色阶断层") {
                s.settings.smudgeDither.toggle()
                s.root.updateOptions()
            }
            addToggle(dither, compact ? 30 : 60, divider: true) { s.settings.smudgeDither }

            let op = metric("不透明度", min: 1, max: 100, suffix: "%") { v in
                s.settings.opacity = Float(v / 100)
            }
            addMetric(op, compact ? 82 : 100, divider: true) { Double(s.settings.opacity) * 100 }

            addPigmentToggle(compact ? 30 : 92, divider: true)

            let f = metric("融合", min: 1, max: 100, suffix: "%") { s.settings.strength = Float($0 / 100) }
            f.slider.toolTip = "设定融合力度。手写笔轻压时柔和晕开，重压时增强融合。"
            addMetric(f, compact ? 62 : 92) { Double(s.settings.strength) * 100 }

            let lock = ActionButton(
                s.settings.axisLock ? "lock" : "lock.open",
                compact ? "" : "双轴锁定",
                tip: "锁定时水平与垂直对称晕染，解除后可沿笔向拖带",
                style: .subtleToggle
            ) {
                s.settings.axisLock.toggle()
                s.root.updateOptions()
            }
            addToggle(lock, compact ? 30 : 94) { s.settings.axisLock }

            if !s.settings.axisLock {
                let drag = metric("拖带", min: 0, max: 100, suffix: "%") { s.settings.drag = Float($0 / 100) }
                addMetric(drag, compact ? 62 : 92) { Double(s.settings.drag) * 100 }
            }
        } else if s.tool == .willow {
            let mode = NSSegmentedControl(labels: ["铺色", "擦除"], trackingMode: .selectOne,
                                          target: self, action: #selector(willowModeChanged(_:)))
            Theme.configureSegments(mode, tabs: false)
            mode.setAccessibilityLabel("柳叶笔模式")
            mode.toolTip = s.shortcuts.tooltip("切换柳叶铺色和擦除", for: .toolWillowMode)
            updateTip { mode.toolTip = s.shortcuts.tooltip("切换柳叶铺色和擦除", for: .toolWillowMode) }
            add(mode, 104, divider: true)
            update { mode.selectedSegment = (s.engine.willow?.mode ?? s.willowMode).rawValue }
            let opacity = metric("不透明度", min: 0, max: 100, suffix: "%") {
                s.willowOpacity = Float($0 / 100)
            }
            addMetric(opacity, compact ? 88 : 112, divider: true) { Double(s.willowOpacity) * 100 }
            addPigmentToggle(compact ? 30 : 94)
        } else if s.tool == .gradient {
            let shape = NSSegmentedControl(labels: ["线性", "径向"], trackingMode: .selectOne,
                                           target: self, action: #selector(gradientShapeChanged(_:)))
            Theme.configureSegments(shape, tabs: false)
            shape.setAccessibilityLabel("渐变形状")
            add(shape, 102, divider: true)
            update { shape.selectedSegment = s.gradient.shape.rawValue }

            let opacity = metric("不透明度", min: 0, max: 100, suffix: "%") {
                s.gradient.opacity = Float($0 / 100)
            }
            addMetric(opacity, compact ? 88 : 112, divider: true) { Double(s.gradient.opacity * 100) }

            let reverse = ActionButton("arrow.left.arrow.right", compact ? "" : "反向", tip: "反转渐变顺序", style: .subtleToggle) {
                s.gradient.reversed.toggle()
                s.root.updateOptions()
                s.inspector.syncGradient()
            }
            addToggle(reverse, compact ? 30 : 64) { s.gradient.reversed }
            if !inInspector {
                add(ActionButton("rectangle.split.3x1", compact ? "" : "编辑渐变", tip: "编辑渐变预设与色标") { s.showGradientPanel() },
                    compact ? 30 : 84)
            }
        } else if s.tool == .bucket {
            let tolerance = metric("容差", min: 0, max: 255) { s.settings.bucket.tolerance = Int($0) }
            tolerance.slider.toolTip = "允许与点击位置有多少颜色差异"
            addMetric(tolerance, compact ? 68 : 104, divider: true) { Double(s.settings.bucket.tolerance) }

            let contiguous = ActionButton("square.dashed", compact ? "" : "连续", tip: "连续填充 · 仅填与点击处连通的颜色区域", style: .subtleToggle) {
                s.settings.bucket.contiguous.toggle()
                s.root.updateOptions()
            }
            addToggle(contiguous, compact ? 30 : 68) { s.settings.bucket.contiguous }

            let reference = ActionButton("square.stack.3d.up", compact ? "" : "参考所有图层", tip: "用可见图层的合成结果识别边界，颜色填到当前图层", style: .subtleToggle) {
                s.settings.bucket.sampleAllLayers.toggle()
                s.root.updateOptions()
            }
            addToggle(reference, compact ? 30 : 112, divider: true) { s.settings.bucket.sampleAllLayers }

            let expand = metric("扩展", min: 0, max: 8, suffix: " px") { s.settings.bucket.expand = Int($0) }
            expand.slider.toolTip = "向边缘外扩，可补齐线稿边缘的白缝"
            addMetric(expand, compact ? 66 : 90) { Double(s.settings.bucket.expand) }
        } else if s.tool == .wand {
            if !inInspector && s.stage.input.hasCommittedSelection { addInvertSelection(divider: true) }
            let t = metric("容差", min: 0, max: 255) { s.settings.tolerance = Int($0) }
            if !inInspector { wandToleranceMetric = t }
            addMetric(t, compact ? 68 : 110, divider: true) { Double(s.settings.tolerance) }

            let contiguous = ActionButton("square.dashed", compact ? "" : "连续", tip: "连续选取 · 仅选取与点击处相邻的颜色区域", style: .subtleToggle) {
                s.settings.wandContiguous.toggle()
                s.root.updateOptions()
            }
            addToggle(contiguous, compact ? 30 : 68) { s.settings.wandContiguous }

            let allLayers = ActionButton("square.stack.3d.up", compact ? "" : "所有图层", tip: "取样所有可见图层合成结果", style: .subtleToggle) {
                s.settings.wandSampleAllLayers.toggle()
                s.root.updateOptions()
            }
            addToggle(allLayers, compact ? 30 : 88) { s.settings.wandSampleAllLayers }

            let antiAlias = ActionButton("sparkles", compact ? "" : "平滑边缘", tip: "抗锯齿平滑选区边缘", style: .subtleToggle) {
                s.settings.wandAntiAlias.toggle()
                s.root.updateOptions()
            }
            addToggle(antiAlias, compact ? 30 : 88, divider: true) { s.settings.wandAntiAlias }

            let feather = metric("羽化", min: 0, max: 32, suffix: " px") {
                s.settings.wandFeather = Float($0)
            }
            addMetric(feather, compact ? 66 : 96) { Double(s.settings.wandFeather) }

            let expand = metric("扩展", min: -16, max: 16, suffix: " px", signed: true) {
                s.settings.wandExpand = Int($0.rounded())
            }
            addMetric(expand, compact ? 66 : 96) { Double(s.settings.wandExpand) }
        } else if s.tool == .lasso {
            let hintLabel = Theme.label("Shift 添加 · ⌥ 减去 · Shift+⌥ 相交", 11, color: inInspector ? Theme.secondary : Theme.chromeText)
            if inInspector {
                hintLabel.maximumNumberOfLines = 0
                hintLabel.lineBreakMode = .byWordWrapping
                hintLabel.cell?.wraps = true
            }
            let hintW = ceil(hintLabel.fittingSize.width) + 4
            let hasSelection = s.stage.input.hasCommittedSelection
            add(hintLabel, hintW, divider: hasSelection)
            if hasSelection {
                addInvertSelection()
                let deselectBtn = ActionButton("xmark.circle", compact ? "" : "取消选择",
                                               tip: s.shortcuts.tooltip("取消选择", for: .selectionDeselect)) {
                    s.clearSelection()
                }
                updateTip { deselectBtn.toolTip = s.shortcuts.tooltip("取消选择", for: .selectionDeselect) }
                add(deselectBtn, compact ? 30 : 82)
            }
        } else if s.tool == .liquify {
            let mode = NSPopUpButton(frame: .zero, pullsDown: false)
            mode.controlSize = .small
            mode.addItems(withTitles: LiquifyMode.allCases.map(\.title))
            mode.setAccessibilityLabel("液化模式")
            mode.target = self
            mode.action = #selector(liquifyModeChanged(_:))
            add(mode, 108, divider: true)
            update {
                mode.selectItem(at: s.liquifyMode.rawValue)
                mode.toolTip = s.liquifyMode.hint
            }
            let size = metric("大小", min: Double(LiquifyStroke.sizes.lowerBound),
                              max: Double(LiquifyStroke.sizes.upperBound), suffix: " px", log: true) {
                s.liquifySize = $0
                s.stage.input.needsDisplay = true
            }
            size.slider.setAccessibilityLabel("液化大小")
            size.field.setAccessibilityLabel("液化大小数值")
            let syncLiquifyTip = {
                let dec = s.shortcuts.displayString(for: .brushSizeDecrease)
                let inc = s.shortcuts.displayString(for: .brushSizeIncrease)
                if let dec, let inc {
                    size.slider.toolTip = "调整液化笔刷直径  \(dec) / \(inc)"
                } else {
                    size.slider.toolTip = "调整液化笔刷直径"
                }
            }
            syncLiquifyTip()
            updateTip(syncLiquifyTip)
            addMetric(size, compact ? 104 : 140) { s.liquifySize }
        } else if [.move, .transform].contains(s.tool) {
            let actions: [(String, String, () -> Void)] = [
                (
                    "arrow.left.and.right.righttriangle.left.righttriangle.right", "水平翻转",
                    { s.engine.relativeTransform(scaleX: -1) }
                ),
                (
                    "arrow.up.and.down.righttriangle.up.righttriangle.down", "垂直翻转",
                    { s.engine.relativeTransform(scaleY: -1) }
                ),
                ("rotate.right", "旋转 90°", { s.engine.relativeTransform(angle: .pi / 2) }),
                ("checkmark", "应用", { s.engine.applyTransform() }),
                ("xmark", "取消", { s.engine.cancelTransform() }),
            ]
            for a in actions { add(ActionButton(a.0, a.1, tip: a.1, action: a.2), a.1.count > 2 ? 84 : 64) }
        } else if s.tool == .picker {
            let sourceControl = NSSegmentedControl(
                labels: EyedropperSampleSource.allCases.map(\.title),
                trackingMode: .selectOne,
                target: self,
                action: #selector(eyedropperSourceChanged(_:))
            )
            Theme.configureSegments(sourceControl, tabs: false)
            sourceControl.setAccessibilityLabel("吸管取样范围")
            let syncPickerTip = {
                let toggleKey = s.shortcuts.displayString(for: .eyedropperToggleSampleSource)
                let holdKey = s.shortcuts.gestureTrigger(for: .gestureEyedropper)?.compactTriggerString ?? "⌥"
                if let toggleKey, !toggleKey.isEmpty {
                    sourceControl.toolTip = "切换吸管取样范围（所有可见图层 / 仅当前图层） \(toggleKey) · 按住 \(holdKey) 临时取色同样生效"
                } else {
                    sourceControl.toolTip = "切换吸管取样范围（所有可见图层 / 仅当前图层） · 按住 \(holdKey) 临时取色同样生效"
                }
            }
            syncPickerTip()
            updateTip(syncPickerTip)
            add(sourceControl, 148)
            update {
                sourceControl.selectedSegment = EyedropperSampleSource.allCases.firstIndex(of: s.eyedropperSampleSource) ?? 0
            }
        } else {
            let fitBtn = ActionButton("arrow.down.right.and.arrow.up.left", "适合窗口",
                                      tip: s.shortcuts.tooltip("适合窗口", for: .viewFit)) { s.stage.fit() }
            let actualBtn = ActionButton("viewfinder", "100%",
                                         tip: s.shortcuts.tooltip("原始尺寸", for: .viewActualPixels)) { s.stage.setPixelZoom(1) }
            updateTip {
                fitBtn.toolTip = s.shortcuts.tooltip("适合窗口", for: .viewFit)
                actualBtn.toolTip = s.shortcuts.tooltip("原始尺寸", for: .viewActualPixels)
            }
            add(fitBtn, 92)
            add(actualBtn, 70)
        }
    }

    @objc private func liquifyModeChanged(_ sender: NSPopUpButton) {
        guard let mode = LiquifyMode(rawValue: sender.indexOfSelectedItem) else { return }
        s.liquifyMode = mode
        syncOptionValues()
        s.window?.makeFirstResponder(s.stage.input)
    }

    @objc private func willowModeChanged(_ sender: NSSegmentedControl) {
        if let mode = WillowMode(rawValue: sender.selectedSegment) { s.setWillowMode(mode) }
    }

    @objc private func gradientShapeChanged(_ sender: NSSegmentedControl) {
        s.gradient.shape = GradientShape(rawValue: sender.selectedSegment) ?? .linear
        syncOptionValues()
    }

    @objc private func eyedropperSourceChanged(_ sender: NSSegmentedControl) {
        let all = EyedropperSampleSource.allCases
        guard all.indices.contains(sender.selectedSegment) else { return }
        s.setEyedropperSampleSource(all[sender.selectedSegment])
        s.window?.makeFirstResponder(s.stage.input)
    }

    @objc private func openLibrary() { s.showBrushLibrary() }

}

private final class StudioSplitView: NSSplitView {
    weak var dividerHandle: NSView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let dividerHandle, !dividerHandle.isHidden,
            dividerHandle.frame.contains(convert(point, from: superview))
        {
            return dividerHandle
        }
        return super.hitTest(point)
    }
}

private final class InspectorTitlebarHeader: NSView {
    let header: NSView
    var contentWidth: CGFloat {
        didSet { if contentWidth != oldValue { needsLayout = true } }
    }

    init(header: NSView, width: CGFloat, visibleWidth: CGFloat) {
        self.header = header
        contentWidth = width
        super.init(frame: CGRect(x: 0, y: 0, width: visibleWidth, height: 24))
        clipsToBounds = true
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        header.frame = CGRect(x: 14, y: round(bounds.midY - 12), width: max(0, contentWidth - 28), height: 24)
    }
}

private final class FullscreenInspectorSlide: NSAnimation {
    var update: ((CGFloat, Bool) -> Void)?

    override var currentProgress: NSAnimation.Progress {
        didSet { update?(CGFloat(currentValue), currentProgress >= 1) }
    }
}

final class StudioSplitViewController: NSSplitViewController {
    static let inspectorAnimationDuration = 0.22

    private struct FullscreenInspector {
        let material: VisualSurface
        let titlebarAccessory: NSTitlebarAccessoryViewController
        var width: CGFloat
        var reveal: CGFloat
        var shown: Bool
    }

    private lazy var dividerHandle = InspectorDividerHandle(self)
    private var fullscreenInspector: FullscreenInspector?
    private var fullscreenSlide: FullscreenInspectorSlide?
    var onDividerMove: ((CGFloat) -> Void)?

    var inspectorShown: Bool {
        if let fullscreenInspector { return fullscreenInspector.shown }
        return splitViewItems.count == 2 && !splitViewItems[1].isCollapsed
    }

    var dividerPosition: CGFloat {
        let content = splitViewItems[0].viewController.view
        return splitView.convert(content.bounds, from: content).maxX - content.safeAreaInsets.right
    }

    var availableSplitWidth: CGFloat {
        if #available(macOS 26.0, *), splitViewItems.first?.automaticallyAdjustsSafeAreaInsets == true {
            return splitView.bounds.width
        }
        return splitView.bounds.width - splitView.dividerThickness
    }

    func installDividerHandle() {
        splitView.addSubview(dividerHandle, positioned: .above, relativeTo: nil)
        (splitView as? StudioSplitView)?.dividerHandle = dividerHandle
        layoutDividerHandle()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutDividerHandle()
    }

    func layoutDividerHandle() {
        guard let inspector = splitViewItems.last, splitViewItems.count == 2 else { return }
        layoutFullscreenInspector()
        dividerHandle.isHidden = !inspectorShown || fullscreenSlide != nil
        guard !dividerHandle.isHidden else { return }
        let topInset: CGFloat = 52
        let frame = CGRect(x: dividerPosition - 4, y: splitView.isFlipped ? topInset : 0,
                           width: 9, height: max(0, splitView.bounds.height - topInset))
        if dividerHandle.frame != frame {
            dividerHandle.frame = frame
            splitView.window?.invalidateCursorRects(for: dividerHandle)
        }
        dividerHandle.setAccessibilityValue((fullscreenInspector?.width ?? inspector.viewController.view.frame.width).rounded())
    }

    func moveDivider(to position: CGFloat) {
        guard inspectorShown, fullscreenSlide == nil else { return }
        let inspector = splitViewItems[1]
        let available = availableSplitWidth
        let minPosition = max(splitViewItems[0].minimumThickness, available - inspector.maximumThickness)
        let maxPosition = max(minPosition, available - inspector.minimumThickness)
        let target = clamp(position, minPosition, maxPosition)
        if fullscreenInspector != nil {
            fullscreenInspector?.width = available - target
            layoutDividerHandle()
        } else {
            splitView.setPosition(target, ofDividerAt: 0)
        }
        onDividerMove?(available - target)
    }

    func beginFullscreenInspector(_ pane: Inspector, shown: Bool, width: CGFloat) {
        guard fullscreenInspector == nil, splitViewItems.count == 2, let window = splitView.window else { return }
        let item = splitViewItems[1]
        let width = clamp(width, item.minimumThickness, item.maximumThickness)
        let material = VisualSurface(material: .sidebar)
        material.isHidden = !shown
        let titlebarAccessory = NSTitlebarAccessoryViewController()
        titlebarAccessory.view = InspectorTitlebarHeader(
            header: pane.sectionHeaderView, width: width, visibleWidth: shown ? width : 0)
        titlebarAccessory.layoutAttribute = .right
        // In native fullscreen, AppKit paints this inspector's titlebar background on the leading edge.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            item.animator().isCollapsed = true
        }
        fullscreenInspector = FullscreenInspector(
            material: material, titlebarAccessory: titlebarAccessory, width: width, reveal: shown ? 1 : 0, shown: shown)
        window.addTitlebarAccessoryViewController(titlebarAccessory)
        splitView.addSubview(material, positioned: .below, relativeTo: dividerHandle)
        material.addSubview(pane)
        pane.frame = material.bounds
        layoutDividerHandle()
    }

    @discardableResult
    func endFullscreenInspector(_ pane: Inspector) -> Bool {
        guard let fullscreenInspector else { return false }
        stopFullscreenSlide()
        let item = splitViewItems[1]
        let host = item.viewController.view
        self.fullscreenInspector = nil
        setFullscreenInspectorInset(0)
        pane.restoreSectionHeader()
        if let window = splitView.window,
           let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0 === fullscreenInspector.titlebarAccessory }) {
            window.removeTitlebarAccessoryViewController(at: index)
        }
        fullscreenInspector.material.removeFromSuperview()
        host.addSubview(pane)
        pane.frame = host.bounds
        item.isCollapsed = false
        splitView.layoutSubtreeIfNeeded()
        moveDivider(to: availableSplitWidth - fullscreenInspector.width)
        item.isCollapsed = !fullscreenInspector.shown
        layoutDividerHandle()
        return true
    }

    func setFullscreenInspectorShown(_ shown: Bool, animated: Bool, completion: @escaping () -> Void) -> Bool {
        guard let fullscreenInspector else { return false }
        stopFullscreenSlide()
        let start = fullscreenInspector.reveal
        let end: CGFloat = shown ? 1 : 0
        self.fullscreenInspector?.shown = shown
        guard animated, start != end else {
            self.fullscreenInspector?.reveal = end
            layoutDividerHandle()
            completion()
            return true
        }

        let duration = max(0.08, Self.inspectorAnimationDuration * Double(abs(end - start)))
        let slide = FullscreenInspectorSlide(duration: duration, animationCurve: .easeInOut)
        slide.animationBlockingMode = .nonblocking
        slide.frameRate = 60
        slide.update = { [weak self] progress, finished in
            guard let self else { return }
            self.fullscreenInspector?.reveal = finished ? end : start + (end - start) * progress
            if finished { self.fullscreenSlide = nil }
            self.layoutDividerHandle()
            if finished { completion() }
        }
        fullscreenSlide = slide
        layoutDividerHandle()
        slide.start()
        return true
    }

    private func stopFullscreenSlide() {
        fullscreenSlide?.update = nil
        fullscreenSlide?.stop()
        fullscreenSlide = nil
    }

    private func layoutFullscreenInspector() {
        guard let fullscreenInspector else { return }
        let material = fullscreenInspector.material
        let bounds = splitView.bounds
        let paneWidth = fullscreenInspector.width
        let width = paneWidth * clamp(fullscreenInspector.reveal, 0, 1)
        let hidden = width == 0
        let frame = CGRect(x: bounds.maxX - width, y: bounds.minY, width: paneWidth, height: bounds.height)
        if material.frame != frame { material.frame = frame }
        if material.isHidden != hidden { material.isHidden = hidden }
        setFullscreenInspectorInset(width)
        if let inset = fullscreenInspector.titlebarAccessory.view as? InspectorTitlebarHeader {
            inset.contentWidth = paneWidth
            inset.isHidden = hidden
            if inset.frame.width != width {
                inset.setFrameSize(CGSize(width: width, height: inset.frame.height))
            }
        }
    }

    private func setFullscreenInspectorInset(_ width: CGFloat) {
        let content = splitViewItems[0].viewController.view
        var insets = content.additionalSafeAreaInsets
        guard insets.right != width else { return }
        insets.right = width
        content.additionalSafeAreaInsets = insets
        content.needsLayout = true
    }
}

private final class InspectorDividerHandle: NSView {
    private unowned let controller: StudioSplitViewController
    private var dragOrigin: (mouseX: CGFloat, dividerX: CGFloat)?

    init(_ controller: StudioSplitViewController) {
        self.controller = controller
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("检查器宽度")
        toolTip = "拖动调整检查器宽度"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if #available(macOS 15.0, *) {
            addCursorRect(bounds, cursor: .columnResize)
        } else {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = (event.locationInWindow.x, controller.dividerPosition)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragOrigin else { return }
        controller.moveDivider(to: dragOrigin.dividerX + event.locationInWindow.x - dragOrigin.mouseX)
    }

    override func mouseUp(with event: NSEvent) { dragOrigin = nil }

    override func accessibilityPerformIncrement() -> Bool {
        controller.moveDivider(to: controller.dividerPosition - 16)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        controller.moveDivider(to: controller.dividerPosition + 16)
        return true
    }
}

private final class ManagedPaintingSave {
    let painting: Painting
    let project: UUID
    let group = DispatchGroup()
    private(set) var result: Result<Void, Error>?

    init(_ painting: Painting, id: UUID, library: ProjectLibrary, gpu: GPU, queue: DispatchQueue) {
        self.painting = painting
        project = id
        let url = library.projectURL(for: id)
        let thumb = library.thumbURL(for: id)
        queue.async(group: group) {
            self.result = Result {
                try ProjectLibrary.writePainting(painting, gpu: gpu, to: url, thumbnail: thumb)
            }
        }
    }
}

final class Studio: NSObject, NSWindowDelegate {
    private struct InspectorVisibilityChange {
        let id = UUID()
        let shown: Bool
        var completions: [() -> Void]
        var layoutFinished = false
    }

    let engine: Engine
    let workspaceDefaults: UserDefaults
    let presetStore: BrushPresetStore
    let shortcuts: ShortcutStore
    private var shortcutsObserver: UUID?
    private lazy var shortcutSettings = ShortcutSettingsWindowController(store: shortcuts)
    var shortcutMenuEntries: [(action: ShortcutAction, item: NSMenuItem, baseTitle: String, titleOnly: Bool)] = []
    var workspaceState: WorkspaceState { didSet { scheduleWorkspaceSave() } }
    var pendingWorkspaceSave: DispatchWorkItem?
    var suppressWorkspaceSave = false
    var settings = BrushSettings() { didSet { scheduleWorkspaceSave() } }
    var tool = Tool.brush
    var background = InkColor(hex: 0xffffff) { didSet { scheduleWorkspaceSave() } }
    var transparentSlot: TransparentSlot = .none { didSet { scheduleWorkspaceSave() } }
    var swappedFromTransparentBG = false { didSet { scheduleWorkspaceSave() } }
    var isTransparentForeground: Bool { transparentSlot == .foreground }
    var isTransparentBackground: Bool { transparentSlot == .background }
    var eyedropperSampleSource: EyedropperSampleSource {
        get { workspaceState.eyedropperSampleSource ?? .allLayers }
        set { workspaceState.eyedropperSampleSource = newValue }
    }
    lazy var panels = StudioPanels(self)
    var paintingColors: (foreground: InkColor, background: InkColor, transparentSlot: TransparentSlot, swappedFromTransparentBG: Bool)?
    private var maskColors = (
        foreground: InkColor(hex: 0), background: InkColor(hex: 0xffffff),
        transparentSlot: TransparentSlot.none, swappedFromTransparentBG: false
    )
    var gradient = GradientSettings()
    var liquifyMode: LiquifyMode {
        get { workspaceState.liquifyMode ?? .push }
        set { workspaceState.liquifyMode = newValue }
    }
    var liquifySize: CGFloat {
        get { clamp(workspaceState.liquifySize ?? 180, LiquifyStroke.sizes.lowerBound, LiquifyStroke.sizes.upperBound) }
        set { workspaceState.liquifySize = newValue }
    }
    private(set) var willowMode = WillowMode.fill
    var willowOpacity: Float = 1
    private(set) var fillTool = Tool.bucket
    var gradientStops: [GradientStop] {
        gradient.customStops ?? gradient.preset.stops(
            foreground: settings.color,
            background: background,
            foregroundTransparent: isTransparentForeground,
            backgroundTransparent: isTransparentBackground
        )
    }
    var colorGradient: ColorGradient {
        let stops = gradientStops.map { stop -> GradientStop in
            guard engine.doc.editingMask else { return stop }
            return GradientStop(position: stop.position, color: stop.color.grayscale, opacity: stop.opacity)
        }
        return ColorGradient(stops: stops, reversed: gradient.reversed)
    }
    var sizes = Dictionary(uniqueKeysWithValues: Brush.allCases.map { ($0, $0.defaultSize) })
    var smudgeSize: CGFloat = 94
    var recent: [InkColor] = []
    let selectionQueue = DispatchQueue(label: "studio.inkstone.selection", qos: .userInitiated)
    var projectURL: URL?, sourceName: String?, selectionID = UUID()
    private var messageID = UUID()
    weak var gallery: GalleryController?
    var library: ProjectLibrary?
    var libraryProjectID: UUID?
    private let saveQueue = DispatchQueue(label: "studio.inkstone.painting-save", qos: .userInitiated)
    private var activeSave: ManagedPaintingSave?
    private var queuedSave: Painting?
    var hasActiveManagedSave: Bool { activeSave != nil }
    let recoveryStore: RecoveryStore
    var untitledDocumentID = UUID()
    var recoveryTimer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var isReturningToGallery = false
    private var lastHasSelection = false
    private var bucketFillPending = false

    lazy var stage = CanvasStage(self)
    lazy var inspector = Inspector(self)
    lazy var root = Workspace(self)
    let splitController = StudioSplitViewController()
    let contentItem: NSSplitViewItem
    let inspectorItem: NSSplitViewItem
    private var inspectorVisibilityChange: InspectorVisibilityChange?
    private var windowedInspectorAnimation: UUID?
    private var isChangingFullscreen = false
    private var splitResizeObserver: NSObjectProtocol?
    lazy var documentToolbar = DocumentToolbar(self)
    lazy var colorPopover = ColorStudioPopover(self)
    private var _referenceWindow: ReferenceImageWindowController?
    var referenceWindow: ReferenceImageWindowController {
        if let existing = _referenceWindow { return existing }
        let controller = ReferenceImageWindowController()
        controller.onVisibilityChange = { [weak self] visible in
            self?.root.referenceButton.chosen = visible
        }
        _referenceWindow = controller
        return controller
    }
    var isReferenceWindowVisible: Bool { _referenceWindow?.isVisible == true }
    var window: NSWindow!
    var inspectorShown: Bool { inspectorVisibilityChange?.shown ?? splitController.inspectorShown }

    init(_ gpu: GPU, defaults: UserDefaults = .standard, recoveryStore: RecoveryStore? = nil) {
        workspaceDefaults = defaults
        presetStore = BrushPresetStore(defaults: defaults)
        shortcuts = ShortcutStore(defaults: defaults)
        workspaceState = WorkspaceState.load(from: defaults)
        self.recoveryStore = recoveryStore ?? RecoveryStore()
        engine = Engine(gpu)
        let contentVC = NSViewController()
        let inspectorVC = NSViewController()
        contentItem = NSSplitViewItem(viewController: contentVC)
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorVC)
        super.init()
        self.recoveryStore.onFailure = { [weak self] text in self?.note(text) }
        engine.onGPUError = { [weak self] failure in self?.handleGPUFailure(failure) }
        self.recoveryStore.activateDocument(currentRecoveryDescriptor)
        migrateLegacyEraserIfNeeded()
        let preset = selectedPreset
        workspaceState.currentBrush = preset.id
        (workspaceState.edits[preset.id] ?? preset.recipe).apply(to: &settings)
        sizes[settings.brush] = settings.size
        settings.color = workspaceState.foreground
        background = workspaceState.background
        transparentSlot = workspaceState.transparentSlot ?? .none
        swappedFromTransparentBG = transparentSlot == .foreground && (workspaceState.swappedFromTransparentBG ?? false)
        recent = Array(workspaceState.history.prefix(10))
        let splitView = StudioSplitView()
        splitView.isVertical = true
        splitController.splitView = splitView
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            self?.engine.releaseRenderCaches()
            self?.engine.trimUndoMemory(underPressure: true)
            self?.library?.discardThumbnailCaches()
        }
        pressureSource = pressure
        pressure.resume()
        shortcutsObserver = shortcuts.addObserver { [weak self] in
            self?.syncShortcutsUI()
        }
    }

    deinit {
        if let shortcutsObserver {
            shortcuts.removeObserver(shortcutsObserver)
        }
        recoveryTimer?.invalidate()
        pressureSource?.cancel()
        if let splitResizeObserver {
            NotificationCenter.default.removeObserver(splitResizeObserver)
        }
    }

    func openShortcutSettings() {
        shortcutSettings.show(anchorWindow: NSApp.mainWindow ?? window ?? gallery?.window)
    }

    func syncShortcutsUI() {
        syncShortcutMenus()
        if window != nil {
            root.syncShortcutTooltips()
            documentToolbar.syncShortcutTooltips()
            stage.syncShortcutTooltips()
            inspector.picker.syncShortcutTooltips()
            if colorPopover.isShown {
                colorPopover.colorView.syncShortcutTooltips()
            }
        }
    }

    func show() {
        if window == nil {
            let maxFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1380, height: 900)
            let sz = CGSize(width: min(1376, maxFrame.width - 28), height: min(910, maxFrame.height - 36))
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: sz),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.minSize = CGSize(width: 850, height: 650)
            window.toolbarStyle = .unified
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            documentToolbar.attach(to: window)
            window.tabbingMode = .disallowed
            window.backgroundColor = Theme.ink
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true

            contentItem.viewController.view = root
            contentItem.minimumThickness = 402
            contentItem.allowsFullHeightLayout = true
            if #available(macOS 26.0, *) {
                contentItem.automaticallyAdjustsSafeAreaInsets = true
            }
            contentItem.titlebarSeparatorStyle = .none
            contentItem.holdingPriority = .defaultLow

            let inspectorHost = NSView()
            inspector.autoresizingMask = [.width, .height]
            inspector.frame = inspectorHost.bounds
            inspectorHost.addSubview(inspector)
            inspectorItem.viewController.view = inspectorHost
            inspectorItem.minimumThickness = 252
            inspectorItem.maximumThickness = 410
            inspectorItem.canCollapse = true
            inspectorItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            inspectorItem.allowsFullHeightLayout = true
            inspectorItem.titlebarSeparatorStyle = .none
            // Yield to AppKit's divider drag, while holding width when the window itself resizes.
            inspectorItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: contentItem.holdingPriority.rawValue + 1)

            splitController.splitView.dividerStyle = .thin
            splitController.splitView.arrangesAllSubviews = false
            splitController.addSplitViewItem(contentItem)
            splitController.addSplitViewItem(inspectorItem)

            window.contentViewController = splitController
            window.delegate = self
            window.setFrame(CGRect(origin: window.frame.origin, size: sz), display: false)
            window.layoutIfNeeded()
            splitController.moveDivider(to: splitController.availableSplitWidth - clamp(workspaceState.sidebarWidth, 252, 410))
            window.layoutIfNeeded()
            inspectorItem.isCollapsed = !workspaceState.sidebarVisible
            splitController.onDividerMove = { [weak self] width in
                self?.workspaceState.sidebarWidth = width
            }
            splitController.installDividerHandle()
            window.center()

            splitResizeObserver = NotificationCenter.default.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification,
                object: splitController.splitView,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.root.needsLayout = true
                self.inspector.needsLayout = true
                self.splitController.layoutDividerHandle()
                self.scheduleWorkspaceSave()
            }

            engine.onCanvas = { [weak self] in self?.stage.redraw() }
            engine.onState = { [weak self] in self?.stateChanged() }
            engine.onMessage = { [weak self] text in self?.note(text) }
        }

        inspector.toolDidChange()
        root.updateOptions()
        stateChanged()
        startRecoveryTimer()
        window.makeKeyAndOrderFront(nil)
        panels.restore()
        window.makeFirstResponder(stage.input)
        stage.fit()
    }

    var name: String {
        if let pid = libraryProjectID, let title = library?.project(pid)?.title {
            return title
        }
        return sourceName ?? projectURL?.deletingPathExtension().lastPathComponent ?? "未命名画布"
    }

    func stateChanged() {
        syncRecoveryCleanState()
        guard window != nil else { return }
        selectionID = UUID()
        var maskColorStateChanged = false
        if engine.doc.editingMask && paintingColors == nil {
            paintingColors = (settings.color, background, transparentSlot, swappedFromTransparentBG)
            (settings.color, background, transparentSlot, swappedFromTransparentBG) = maskColors
            inspector.syncGradient()
            maskColorStateChanged = true
        } else if !engine.doc.editingMask, let saved = paintingColors {
            maskColors = (settings.color, background, transparentSlot, swappedFromTransparentBG)
            paintingColors = nil
            (settings.color, background, transparentSlot, swappedFromTransparentBG) = saved
            inspector.syncGradient()
            maskColorStateChanged = true
        }
        root.pair.syncAccessibilityValue()
        root.pair.needsDisplay = true
        if colorPopover.isShown { colorPopover.sync() }
        if maskColorStateChanged {
            root.updateOptions()
            stage.input.needsDisplay = true
        }
        window.title = name
        window.subtitle = "\(engine.doc.width) × \(engine.doc.height) px · \(engine.doc.dpi) DPI · \(engine.doc.colorSpace.title)"
        window.representedURL = libraryProjectID == nil ? projectURL : nil
        window.isDocumentEdited = engine.edited
        documentToolbar.refreshState()
        stage.syncMetalColorSpace()
        inspector.refresh()
        let hasSelection = stage.input.hasCommittedSelection
        if !maskColorStateChanged && tool.hasSelectionCommands && hasSelection != lastHasSelection {
            root.updateOptions()
        }
        lastHasSelection = hasSelection
        updateStatus()
        stage.updateAntsAnimation()
    }

    func updateStatus() {
        guard window?.contentView != nil else { return }
        let name = engine.doc.layers[engine.doc.active]?.info.name ?? ""
        stage.updateHUD(layerName: engine.doc.editingMask ? name + " · 蒙版" : name)
    }

    func invertSelection() {
        stage.input.cancelGesture()
        let inverted = engine.mask?.inverted(engine.gpu)
            ?? PixelMask([], engine.doc.width, engine.doc.height, engine.gpu, in: .zero, outside: 255)
        engine.applySelection(inverted)
    }

    func clearSelection() {
        stage.input.cancelGesture()
        engine.setSelection(nil)
    }

    func note(_ text: String) {
        guard window != nil else { return }
        let id = UUID()
        messageID = id
        stage.showMessage(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            guard self?.messageID == id else { return }
            self?.stage.showMessage(nil)
        }
    }

    func saveSize() {
        if tool == .brush {
            sizes[settings.brush] = settings.size
        } else if tool == .smudge {
            smudgeSize = settings.size
        }
    }

    var activeTipSize: CGFloat {
        get {
            switch tool {
            case .liquify: return liquifySize
            default: return settings.size
            }
        }
        set {
            switch tool {
            case .liquify:
                let limits = LiquifyStroke.sizes
                liquifySize = clamp(newValue, limits.lowerBound, limits.upperBound)
            default:
                settings.size = clamp(newValue, 1, 512)
            }
        }
    }

    var activeTipHardness: CGFloat? {
        get { tool.isBrushStroke ? CGFloat(settings.profile.hardness) : nil }
        set {
            guard tool.isBrushStroke, let newValue else { return }
            settings.profile.hardness = Float(clamp(newValue, 0, 1))
        }
    }

    func applyInteractiveTipResize(size: CGFloat, hardness: CGFloat?) {
        suppressWorkspaceSave = true
        defer { suppressWorkspaceSave = false }
        activeTipSize = size
        if let hardness { activeTipHardness = hardness }
        root.syncOptionValues()
        if tool.isBrushStroke { inspector.brushParamsView.sync() }
        stage.input.needsDisplay = true
    }

    func commitInteractiveTipResize() {
        saveSize()
        stashActiveBrush()
        scheduleWorkspaceSave()
        if tool.isBrushStroke { inspector.refreshBrushPreview() }
        root.updateOptions()
        stage.input.needsDisplay = true
    }

    func strokeSettings(for targetTool: Tool) -> BrushSettings {
        if targetTool == .eraser && tool != .eraser {
            var copy = settings
            storedEraserRecipe.apply(to: &copy)
            return copy
        }
        return settings
    }

    func setWillowMode(_ mode: WillowMode) {
        if tool != .willow { use(.willow) }
        if mode != willowMode { stage.input.cancelWillowContact() }
        willowMode = mode
        if mode == .fill && isTransparentForeground {
            transparentSlot = swappedFromTransparentBG ? .background : .none
            swappedFromTransparentBG = false
            syncColorUI()
        } else {
            root.updateOptions()
        }
        window?.makeFirstResponder(stage.input)
    }

    func use(_ t: Tool) {
        stage.input.endContact()
        if t != tool { _ = stage.input.cancelGradient() }
        if engine.floating != nil && t != .transform && t != .move { engine.applyTransform() }
        saveSize()
        if tool == .bucket && t != .bucket { selectionID = UUID() }
        let previousTool = tool
        if previousTool.isBrushStroke && t != previousTool { stashActiveBrush() }
        tool = t
        if t.isFillTool { fillTool = t }
        if t == .brush {
            if previousTool != .brush {
                storedBrushRecipe.apply(to: &settings)
            }
        } else if t == .eraser {
            if previousTool != .eraser {
                storedEraserRecipe.apply(to: &settings)
            }
        } else if t == .smudge {
            settings.size = smudgeSize
        }
        if previousTool != t { inspector.toolDidChange() }
        if t == .transform { _ = engine.startTransform() }
        root.updateOptions()
        if previousTool != t && (previousTool.isBrushStroke || t.isBrushStroke) { inspector.syncBrushParams() }
        stage.input.updatePointer()
        stage.input.needsDisplay = true
        updateStatus()
        window?.makeFirstResponder(stage.input)
    }

    func choose(_ b: Brush) {
        selectPreset(BrushCatalog.factoryPreset(for: b))
    }

    func toggleInspector() {
        guard let window, window.isVisible else { return }
        window.makeFirstResponder(stage.input)
        setInspectorShown(!inspectorShown)
    }

    func setInspectorShown(_ shown: Bool, completion: (() -> Void)? = nil) {
        guard inspectorShown != shown else {
            guard let completion else { return }
            if inspectorVisibilityChange != nil {
                inspectorVisibilityChange?.completions.append(completion)
            } else if isChangingFullscreen {
                inspectorVisibilityChange = InspectorVisibilityChange(
                    shown: shown, completions: [completion], layoutFinished: true)
            } else {
                completion()
            }
            return
        }
        if !shown, inspectorVisibilityChange == nil {
            workspaceState.sidebarWidth = clamp(
                splitController.availableSplitWidth - splitController.dividerPosition, 252, 410)
        }
        let change = InspectorVisibilityChange(shown: shown, completions: completion.map { [$0] } ?? [])
        inspectorVisibilityChange = change
        workspaceState.sidebarVisible = shown
        if shown && colorPopover.isShown { colorPopover.close() }
        let id = change.id
        let finish: () -> Void = { [weak self] in self?.finishInspectorLayout(id) }
        if splitController.setFullscreenInspectorShown(shown, animated: shouldAnimateInspector, completion: finish) {
            return
        }
        if shouldAnimateInspector {
            DispatchQueue.main.async { [weak self] in self?.applyWindowedInspectorChange(id) }
        } else {
            applyWindowedInspectorChange(id)
        }
    }

    private var shouldAnimateInspector: Bool {
        window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func applyWindowedInspectorChange(_ id: UUID) {
        guard windowedInspectorAnimation == nil, let change = inspectorVisibilityChange, change.id == id,
              !change.layoutFinished else { return }
        let collapsed = !change.shown
        if inspectorItem.isCollapsed == collapsed {
            finishInspectorLayout(id)
            return
        }
        if !shouldAnimateInspector {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                inspectorItem.animator().isCollapsed = collapsed
            }
            window?.layoutIfNeeded()
            finishInspectorLayout(id)
            return
        }
        // AppKit can apply the previous collapse after a competing animator request returns.
        windowedInspectorAnimation = id
        NSAnimationContext.runAnimationGroup { context in
            context.duration = StudioSplitViewController.inspectorAnimationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            inspectorItem.animator().isCollapsed = collapsed
        } completionHandler: { [weak self] in
            guard let self, windowedInspectorAnimation == id else { return }
            windowedInspectorAnimation = nil
            if let next = inspectorVisibilityChange?.id, next != id {
                applyWindowedInspectorChange(next)
            } else {
                finishInspectorLayout(id)
            }
        }
    }

    private func finishInspectorLayout(_ id: UUID) {
        guard inspectorVisibilityChange?.id == id else { return }
        inspectorVisibilityChange?.layoutFinished = true
        deliverInspectorCompletions()
    }

    private func deliverInspectorCompletions() {
        guard !isChangingFullscreen, let change = inspectorVisibilityChange, change.layoutFinished else { return }
        inspectorVisibilityChange = nil
        for completion in change.completions { completion() }
    }

    func showBrushParameters() {
        guard window?.isVisible == true else { return }
        if !tool.isBrushStroke { use(.brush) }
        if panels.reveal(.parameters) {
            panels.windows[.parameters]?.makeKey()
            inspector.brushParamsView.focusTipControl()
            return
        }
        inspector.showBrushParameters()
        setInspectorShown(true) { [weak self] in
            guard let self, tool.isBrushStroke else { return }
            let parameters = inspector.brushParamsView
            guard parameters.window === window, !parameters.isHiddenOrHasHiddenAncestor else { return }
            parameters.focusTipControl()
        }
    }

    func showBrushLibrary() {
        guard window?.isVisible == true else { return }
        if panels.windows[.library] != nil {
            panels.windows[.library]?.makeKeyAndOrderFront(nil)
        } else if inspectorShown {
            inspector.selectLower(library: true)
        } else {
            panels.detach(.library)
            panels.windows[.library]?.makeKey()
        }
        inspector.library.window?.makeFirstResponder(inspector.library.table)
    }

    func showGradientPanel() {
        if tool != .gradient { use(.gradient) }
        inspector.selectTab(1)
        setInspectorShown(true)
    }

    func showReferenceWindow() {
        referenceWindow.show(relativeTo: window)
        root.referenceButton.chosen = referenceWindow.isVisible
    }

    func applyGradientMap() {
        _ = stage.input.cancelGradient()
        if !engine.applyGradient(colorGradient, operation: .map, opacity: gradient.opacity) {
            note("请选择包含像素的绘画图层，并确认渐变和不透明度")
        }
    }

    func openColorStudio(relativeTo view: NSView? = nil) {
        if panels.reveal(.color) { return }
        if inspectorShown {
            inspector.selectTab(0)
            window?.makeFirstResponder(inspector.picker)
        } else {
            if colorPopover.isShown {
                colorPopover.close()
            } else {
                let anchor = view ?? root.pair
                colorPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
            }
        }
    }

    func syncBrushUI() {
        root.updateOptions()
        inspector.syncBrushParams()
        stage.input.needsDisplay = true
    }

    private func syncColorUI() {
        inspector.picker.sync()
        inspector.syncGradient()
        if colorPopover.isShown { colorPopover.sync() }
        root.pair.syncAccessibilityValue()
        root.pair.needsDisplay = true
        root.updateOptions()
        stage.input.needsDisplay = true
    }

    func setColor(_ c: InkColor, remember: Bool = true) {
        settings.color = engine.doc.editingMask ? c.grayscale : c
        if transparentSlot == .foreground {
            transparentSlot = swappedFromTransparentBG ? .background : .none
            swappedFromTransparentBG = false
        }
        syncColorUI()
        if remember { rememberColor() }
    }

    func rememberColor() {
        guard !isTransparentForeground else { return }
        recent.removeAll { $0 == settings.color }
        recent.insert(settings.color, at: 0)
        recent = Array(recent.prefix(10))
        inspector.picker.sync()
        if colorPopover.isShown { colorPopover.sync() }
    }

    func swapColors() {
        let oldFG = settings.color
        let oldBG = background
        settings.color = engine.doc.editingMask ? oldBG.grayscale : oldBG
        background = engine.doc.editingMask ? oldFG.grayscale : oldFG
        switch transparentSlot {
        case .none:
            swappedFromTransparentBG = false
        case .background:
            transparentSlot = .foreground
            swappedFromTransparentBG = true
        case .foreground:
            transparentSlot = .background
            swappedFromTransparentBG = false
        }
        syncColorUI()
    }

    func toggleTransparentInk() {
        switch transparentSlot {
        case .none:
            transparentSlot = .foreground
            swappedFromTransparentBG = false
            note("透明色 · 画笔擦除模式")
        case .foreground:
            if swappedFromTransparentBG {
                let oldFG = settings.color
                settings.color = engine.doc.editingMask ? background.grayscale : background
                background = engine.doc.editingMask ? oldFG.grayscale : oldFG
                transparentSlot = .background
                swappedFromTransparentBG = false
            } else {
                transparentSlot = .none
            }
            note("恢复绘制颜色")
        case .background:
            let oldFG = settings.color
            settings.color = engine.doc.editingMask ? background.grayscale : background
            background = engine.doc.editingMask ? oldFG.grayscale : oldFG
            transparentSlot = .foreground
            swappedFromTransparentBG = true
            note("透明色 · 画笔擦除模式")
        }
        syncColorUI()
    }

    func setBackgroundTransparent(_ enabled: Bool) {
        if enabled {
            switch transparentSlot {
            case .none:
                transparentSlot = .background
                swappedFromTransparentBG = false
            case .foreground:
                if swappedFromTransparentBG {
                    let oldFG = settings.color
                    settings.color = engine.doc.editingMask ? background.grayscale : background
                    background = engine.doc.editingMask ? oldFG.grayscale : oldFG
                }
                transparentSlot = .background
                swappedFromTransparentBG = false
            case .background:
                return
            }
            if let swapKey = shortcuts.displayString(for: .colorSwap), !swapKey.isEmpty {
                note("背景色已设为透明（按 \(swapKey) 切换擦除）")
            } else {
                note("背景色已设为透明")
            }
        } else {
            if transparentSlot == .background {
                transparentSlot = .none
                swappedFromTransparentBG = false
                note("背景色已恢复不透明")
            } else if transparentSlot == .foreground && swappedFromTransparentBG {
                swappedFromTransparentBG = false
            } else {
                return
            }
        }
        syncColorUI()
    }

    func toggleBackgroundTransparent() {
        setBackgroundTransparent(!isTransparentBackground)
    }

    func resetDefaultColors() {
        background = InkColor(hex: 0xffffff)
        transparentSlot = .none
        swappedFromTransparentBG = false
        setColor(InkColor(hex: 0), remember: true)
    }

    func setEyedropperSampleSource(_ source: EyedropperSampleSource, notify: Bool = false) {
        guard eyedropperSampleSource != source else { return }
        eyedropperSampleSource = source
        root.updateOptions()
        if notify {
            note(source == .currentLayer ? "吸管取样：仅当前图层" : "吸管取样：所有可见图层")
        }
    }

    func toggleEyedropperSampleSource() {
        setEyedropperSampleSource(eyedropperSampleSource == .allLayers ? .currentLayer : .allLayers, notify: true)
    }

    func colorPanel() {
        let p = NSColorPanel.shared
        p.setTarget(self)
        p.setAction(#selector(systemColor))
        p.color = settings.color.ns
        p.showsAlpha = false
        p.isContinuous = true
        p.orderFront(nil)
    }

    @objc func systemColor(_ sender: NSColorPanel) { setColor(InkColor(sender.color)) }

    func key(_ event: NSEvent) -> Bool {
        let noCmdCtrl = event.modifierFlags.intersection([.command, .control]).isEmpty
        if noCmdCtrl {
            if event.keyCode == KeyCodeMap.escape {
                if stage.input.cancelBrushResize() { return true }
                if stage.input.cancelLiquifyContact() { return true }
                if stage.input.cancelWillowContact() { return true }
                if stage.input.cancelRotation() { return true }
                if stage.input.cancelGradient() { return true }
                stage.input.cancelGesture()
                if tool == .bucket && bucketFillPending {
                    selectionID = UUID()
                    return true
                }
                if engine.floating != nil {
                    engine.cancelTransform()
                } else if engine.mask != nil {
                    engine.setSelection(nil)
                }
                return true
            }
            if [KeyCodeMap.returnKey, KeyCodeMap.keypadEnter].contains(event.keyCode), engine.floating != nil {
                engine.applyTransform()
                return true
            }
        }

        if let action = shortcuts.action(forKeyDown: event, canvasOnly: true) {
            return performShortcutAction(action, isRepeat: event.isARepeat)
        }

        if noCmdCtrl && event.modifierFlags.intersection([.option, .shift]).isEmpty {
            if shortcuts.digitKeysSetOpacity,
               let code = KeyCodeMap.resolvedKeyCode(from: event),
               let n = KeyCodeMap.digitValue(for: code)
            {
                let opacity: Float = n == 0 ? 1 : Float(n) / 10
                switch tool {
                case .willow: willowOpacity = opacity
                default: settings.opacity = opacity
                }
                root.updateOptions()
                if tool.isBrushStroke { inspector.refreshBrushPreview() }
                return true
            }
        }

        if noCmdCtrl && !event.modifierFlags.contains(.option),
           [KeyCodeMap.leftArrow, KeyCodeMap.rightArrow, KeyCodeMap.downArrow, KeyCodeMap.upArrow].contains(event.keyCode),
           [Tool.move, .transform].contains(tool),
           engine.startTransform(), let f = engine.floating
        {
            let n: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGPoint
            switch event.keyCode {
            case KeyCodeMap.leftArrow: delta = CGPoint(x: -n, y: 0)
            case KeyCodeMap.rightArrow: delta = CGPoint(x: n, y: 0)
            case KeyCodeMap.downArrow: delta = CGPoint(x: 0, y: n)
            default: delta = CGPoint(x: 0, y: -n)
            }
            engine.setTransform(f.transform.concatenating(CGAffineTransform(translationX: delta.x, y: delta.y)))
            if tool == .move { engine.applyTransform() }
            return true
        }
        return false
    }

    @discardableResult
    func performShortcutAction(_ action: ShortcutAction, isRepeat: Bool = false) -> Bool {
        let repeatable: Bool
        switch action {
        case .brushSizeDecrease, .brushSizeIncrease,
             .brushHardnessDecrease, .brushHardnessIncrease,
             .viewRotateLeft, .viewRotateRight, .viewZoomIn, .viewZoomOut,
             .layerMoveUp, .layerMoveDown, .editUndo, .editRedo:
            repeatable = true
        default:
            repeatable = false
        }
        if isRepeat && !repeatable { return true }

        switch action {
        case .toolBucket:
            if shortcuts.binding(for: .toolGradient) == nil {
                use(fillTool)
            } else if tool != .bucket {
                use(.bucket)
            }
        case .toolGradient:
            if tool != .gradient { use(.gradient) }
        case .toolCycleFill:
            use(fillTool == .bucket ? .gradient : .bucket)
        case .toolWillowMode:
            setWillowMode(willowMode == .fill ? .erase : .fill)
        case .eyedropperToggleSampleSource:
            toggleEyedropperSampleSource()
        case .toolBrush, .toolSmudge, .toolEraser, .toolWillow, .toolPicker,
             .toolLasso, .toolWand, .toolMove, .toolLiquify, .toolTransform, .toolHand, .toolZoom:
            if let t = action.tool, t != tool { use(t) }

        case .brushSizeDecrease, .brushSizeIncrease:
            if tool == .willow { return true }
            let increase = action == .brushSizeIncrease
            let sizeFactor: CGFloat = pow(2, 1.0 / 8)
            if tool == .liquify {
                let sizes = LiquifyStroke.sizes
                liquifySize = clamp((increase ? liquifySize * sizeFactor : liquifySize / sizeFactor).rounded(),
                                    sizes.lowerBound, sizes.upperBound)
                root.updateOptions()
                stage.input.needsDisplay = true
                return true
            }
            let size = clamp(increase ? settings.size * sizeFactor : settings.size / sizeFactor, 1, 512)
            settings.size = size
            saveSize()
            root.updateOptions()
            if tool.isBrushStroke { inspector.refreshBrushPreview() }
            stage.input.needsDisplay = true

        case .brushHardnessDecrease, .brushHardnessIncrease:
            guard tool.isBrushStroke else { return true }
            let step: Float = action == .brushHardnessIncrease ? 0.05 : -0.05
            let hardness = clamp(settings.profile.hardness + step, 0, 1)
            if hardness != settings.profile.hardness {
                settings.profile.hardness = hardness
                syncBrushUI()
            }
            note((tool == .eraser ? "橡皮擦硬度 " : "笔刷硬度 ") + "\(Int((hardness * 100).rounded()))%")

        case .colorToggleTransparent:
            toggleTransparentInk()
        case .colorToggleBackgroundTransparent:
            toggleBackgroundTransparent()
        case .colorSwap:
            swapColors()
        case .colorResetDefault:
            resetDefaultColors()
        case .eraserSyncToCurrentBrush:
            syncEraserToCurrentBrush()
        case .brushTogglePigment:
            settings.pigment.toggle()
            root.updateOptions()
        case .brushTogglePressureSize:
            if !tool.isBrushStroke { use(.brush) }
            settings.profile.pressureSizeEnabled.toggle()
            syncBrushUI()
        case .brushTogglePressureOpacity:
            if !tool.isBrushStroke { use(.brush) }
            settings.profile.pressureOpacityEnabled.toggle()
            syncBrushUI()
        case .brushTogglePressureFlow:
            if !tool.isBrushStroke { use(.brush) }
            settings.profile.pressureFlowEnabled.toggle()
            syncBrushUI()
        case .smudgeToggleAxisLock:
            settings.axisLock.toggle()
            root.updateOptions()

        case .viewFit:
            stage.fit()
        case .viewActualPixels:
            stage.setPixelZoom(1)
        case .viewZoomIn:
            stage.setZoom(stage.zoom * 1.25)
        case .viewZoomOut:
            stage.setZoom(stage.zoom / 1.25)
        case .viewFlipHorizontal:
            stage.flipHorizontal()
        case .viewFlipVertical:
            stage.flipVertical()
        case .viewRotateLeft:
            stage.rotateBy(-.pi / 12)
        case .viewRotateRight:
            stage.rotateBy(.pi / 12)
        case .viewResetOrientation:
            stage.resetViewOrientation()
        case .viewToggleFullScreen:
            window?.toggleFullScreen(nil)

        case .layerNew:
            engine.add(.paint)
        case .layerNewGroup:
            engine.add(.group)
        case .layerGroupActive:
            engine.groupActive()
        case .layerToggleVisible:
            engine.attribute(engine.doc.active, "图层可见性") { $0.visible.toggle() }
        case .layerDuplicate:
            engine.duplicate()
        case .layerRename:
            rename(engine.doc.active)
        case .layerMoveUp:
            engine.shiftLayer(1)
        case .layerMoveDown:
            engine.shiftLayer(-1)
        case .layerToggleClipping:
            engine.toggleClip()
        case .layerToggleAlphaLock:
            engine.toggleLock()
        case .layerLoadAlpha:
            engine.selectAlpha(engine.doc.active)
        case .layerMergeDown:
            guard let owner = window, owner.isKeyWindow || NSApp.keyWindow?.parent === owner else { return true }
            stage.input.endContact()
            engine.mergeDown()
        case .layerMergeGroup:
            engine.mergeGroup()
        case .layerMergeVisible:
            engine.mergeVisible()
        case .layerDelete:
            engine.removeLayer()
        case .layerMaskToggleSolo:
            engine.toggleMaskPreview()
        case .layerMaskToggleEnabled:
            engine.toggleLayerMask()

        case .selectionDeselect:
            clearSelection()
        case .selectionInvert:
            invertSelection()
        case .selectionRefine:
            refineSelectionDialog()
        case .editFillForeground:
            if isTransparentForeground { engine.clearPixels() } else { engine.editPixels(fill: settings.color) }
        case .editFillBackground:
            if isTransparentBackground { engine.clearPixels() } else { engine.editPixels(fill: background) }
        case .editClearPixels:
            engine.clearPixels()
        case .transformFlipH:
            use(.transform)
            engine.relativeTransform(scaleX: -1)
        case .transformFlipV:
            use(.transform)
            engine.relativeTransform(scaleY: -1)
        case .transformRotate90:
            use(.transform)
            engine.relativeTransform(angle: .pi / 2)

        case .editUndo:
            engine.undo()
        case .editRedo:
            engine.redo()
        case .editSearch:
            if gallery?.window?.isKeyWindow == true {
                gallery?.focusSearch(nil)
            } else if window?.isVisible == true {
                showBrushLibrary()
                inspector.library.focusSearch()
            }
        case .fileNew:
            if gallery?.window?.isKeyWindow == true { gallery?.createNewCanvas() } else { showNewCanvasSheet() }
        case .fileOpen:
            if gallery?.window?.isKeyWindow == true { gallery?.importFilesPanel() } else { openPanel() }
        case .filePlaceImage:
            placeImagePanel()
        case .fileCanvasProperties:
            showCanvasPropertiesSheet()
        case .fileReturnGallery:
            returnToGallery()
        case .fileSave:
            save()
        case .fileSaveAs:
            writeProject(forcePanel: true)
        case .fileExport:
            if gallery?.window?.isKeyWindow == true, let g = gallery { g.exportSelectedProject() } else { exportDialog() }

        case .panelToggleInspector:
            toggleInspector()
        case .panelBrushLibrary:
            showBrushLibrary()
        case .panelBrushParams:
            showBrushParameters()
        case .panelReference:
            showReferenceWindow()
        case .panelGradientMap:
            showGradientPanel()

        case .gesturePan, .gestureRotate, .gestureRotateAlt, .gestureResizeBrush, .gestureEyedropper:
            return false
        }
        return true
    }

    func bucketFill(at point: CGPoint) {
        guard engine.doc.bounds.contains(point), engine.stroke == nil, engine.floating == nil else { return }
        let layer = engine.doc.active
        guard let target = engine.doc.layers[layer], (target.info.kind == .paint || engine.doc.editingMask), engine.doc.isVisible(layer) else {
            note("请选择可见的绘画图层")
            return
        }
        let clearWithTransparent = isTransparentForeground
        if clearWithTransparent && !engine.doc.editingMask && target.info.alphaLock {
            note("图层已锁定透明像素")
            return
        }
        if !engine.doc.editingMask && target.info.alphaLock && target.tiles.isEmpty { return }
        guard !bucketFillPending else {
            note("正在填充")
            return
        }

        let options = settings.bucket
        let readPixels = engine.wandSourceReader(sampleAllLayers: options.sampleAllLayers)
        let width = engine.doc.width, height = engine.doc.height
        let x = Int(point.x), y = Int(point.y)
        let revision = engine.doc.revision
        let selection = engine.mask
        let color = settings.color
        let request = UUID()
        selectionID = request
        bucketFillPending = true
        selectionQueue.async { [weak self] in
            let result = Result { () throws -> [UInt8]? in
                let region = PixelMask.wand(try readPixels(), width, height, x, y, options: options)
                let coverage = PixelMask.combine(selection, region, .intersect)
                return coverage.contains(where: { $0 != 0 }) ? coverage : nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.bucketFillPending = false
                guard self.selectionID == request, self.engine.doc.revision == revision,
                      self.engine.doc.active == layer, self.engine.mask === selection,
                      self.engine.stroke == nil, self.engine.floating == nil
                else { return }
                do {
                    if let coverage = try result.get() {
                        if clearWithTransparent {
                            self.engine.clearBucket(coverage)
                        } else {
                            self.engine.fillBucket(coverage, color: color)
                        }
                    }
                } catch {
                    self.note(error.localizedDescription)
                }
            }
        }
    }

    func wand(at p: CGPoint, op: MaskOp) {
        let opts = WandOptions(
            tolerance: settings.tolerance,
            contiguous: settings.wandContiguous,
            sampleAllLayers: settings.wandSampleAllLayers,
            antiAlias: settings.wandAntiAlias,
            feather: settings.wandFeather,
            expand: settings.wandExpand
        )
        let readPixels = engine.wandSourceReader(sampleAllLayers: opts.sampleAllLayers)
        let w = engine.doc.width
        let h = engine.doc.height
        let x = clamp(Int(p.x), 0, max(0, w - 1))
        let y = clamp(Int(p.y), 0, max(0, h - 1))
        selectAsync(op) { PixelMask.wand(try readPixels(), w, h, x, y, options: opts) }
    }

    func lasso(_ points: [CGPoint], op: MaskOp) {
        guard points.count >= 3 else { return }
        let extents = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let intersection = extents.integral.intersection(engine.doc.bounds)
        let region = intersection.isNull ? .zero : intersection
        let local = points.map { CGPoint(x: $0.x - region.minX, y: $0.y - region.minY) }
        selectAsync(op, in: region) { PixelMask.lasso(local, Int(region.width), Int(region.height)) }
    }

    private func selectAsync(_ op: MaskOp, in region: CGRect? = nil, _ compute: @escaping () throws -> [UInt8]) {
        let token = UUID()
        let rev = engine.doc.revision
        let old = engine.mask
        selectionID = token
        selectionQueue.async { [weak self] in
            let result = Result { try compute() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectionID == token, self.engine.doc.revision == rev, self.engine.mask === old,
                    self.engine.stroke == nil
                else { return }
                do { self.engine.setSelection(try result.get(), op, in: region) }
                catch { self.note(error.localizedDescription) }
            }
        }
    }

    func rename(_ id: UUID) {
        guard let l = engine.doc.layers[id] else { return }
        let alert = NSAlert()
        alert.messageText = "重命名图层"
        let f = NSTextField(string: l.info.name)
        f.frame.size = CGSize(width: 260, height: 25)
        alert.accessoryView = f
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = f
        if alert.runModal() == .alertFirstButtonReturn, !f.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            engine.attribute(id, "重命名图层") { $0.name = f.stringValue }
        }
    }

    func updateDocumentName(_ value: String) throws {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw InkError("请输入作品名称。") }
        guard title != name else { return }

        if let id = libraryProjectID, let library {
            try library.renameProject(id: id, title: title)
            sourceName = title
            gallery?.reload()
        } else if let oldURL = projectURL {
            guard title != ".", title != "..", !title.contains("/"), !title.contains(":") else {
                throw InkError("名称不能包含斜杠或冒号，也不能是点或两个点。")
            }
            let newURL = oldURL.deletingLastPathComponent()
                .appendingPathComponent(title)
                .appendingPathExtension(oldURL.pathExtension)
            if newURL != oldURL {
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                recoveryStore.clearActiveDocument()
                projectURL = newURL
                recoveryStore.activateDocument(currentRecoveryDescriptor)
                NSDocumentController.shared.noteNewRecentDocumentURL(newURL)
            }
            sourceName = nil
        } else {
            sourceName = title
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        stage.input.cancelGesture()
        engine.previewBlend(nil)
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        isChangingFullscreen = true
        if #available(macOS 26.0, *) {
            windowedInspectorAnimation = nil
            splitController.beginFullscreenInspector(inspector, shown: inspectorShown, width: workspaceState.sidebarWidth)
            if let id = inspectorVisibilityChange?.id { finishInspectorLayout(id) }
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        finishFullscreenTransition()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        restoreWindowedInspector()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        isChangingFullscreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        restoreWindowedInspector()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        finishFullscreenTransition()
    }

    private func restoreWindowedInspector() {
        if splitController.endFullscreenInspector(inspector), let id = inspectorVisibilityChange?.id {
            finishInspectorLayout(id)
        }
        finishFullscreenTransition()
    }

    private func finishFullscreenTransition() {
        isChangingFullscreen = false
        deliverInspectorCompletions()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if libraryProjectID != nil {
            return saveManagedProjectIfNeeded()
        }
        return canLeave()
    }

    func windowWillClose(_ notification: Notification) {
        flushWorkspace()
        panels.hideForGallery()
        releaseClosedPainting()
        let terminating = (NSApp.delegate as? Application)?.isTerminating ?? false
        if !terminating && !isReturningToGallery, let gallery {
            gallery.show()
        }
    }

    func canLeave() -> Bool {
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }
        guard engine.edited else { return true }
        let a = NSAlert()
        a.messageText = "保存“" + name + "”的更改？"
        a.addButton(withTitle: "保存")
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "放弃更改")
        let r = a.runModal()
        if r == .alertThirdButtonReturn {
            recoveryStore.clearActiveDocument()
            return true
        }
        if r == .alertFirstButtonReturn { return writeProject(forcePanel: projectURL == nil && libraryProjectID == nil) }
        return false
    }

    @discardableResult
    func saveManagedProjectIfNeeded() -> Bool {
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }
        guard let pid = libraryProjectID, let lib = library else { return true }
        queuedSave = nil
        if let job = activeSave {
            do { try finishSave(job, library: lib) } catch {
                alert(error)
                return false
            }
        }
        if !engine.edited {
            let url = lib.thumbURL(for: pid)
            if !FileManager.default.fileExists(atPath: url.path) {
                ProjectLibrary.writePreview(engine.doc, gpu: engine.gpu, to: url)
            }
            return true
        }
        do {
            try lib.saveProject(id: pid, painting: engine.doc, gpu: engine.gpu)
            engine.savedRevision = engine.doc.revision
            recoveryStore.clearActiveDocument()
            stateChanged()
            return true
        } catch {
            alert(error)
            return false
        }
    }

    func openLibraryProject(_ project: LibraryProject) {
        guard let lib = library else { return }
        if libraryProjectID != nil {
            guard saveManagedProjectIfNeeded() else { return }
        } else if window?.isVisible == true {
            guard canLeave() else { return }
        }

        do {
            let painting = try lib.loadPainting(id: project.id, gpu: engine.gpu)
            libraryProjectID = project.id
            projectURL = lib.projectURL(for: project.id)
            sourceName = project.title
            engine.replace(painting, saved: true)
            recoveryStore.activateDocument(currentRecoveryDescriptor)
            show()
            stage.resetViewOrientation()
            stage.fit()
            use(.brush)
            stateChanged()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(stage.input)
        } catch {
            alert(error)
        }
    }

    func returnToGallery() {
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }
        if libraryProjectID != nil {
            guard saveManagedProjectIfNeeded() else { return }
        } else if window?.isVisible == true {
            guard canLeave() else { return }
        }

        if gallery == nil {
            let lib = library ?? ProjectLibrary()
            library = lib
            let g = GalleryController(library: lib, studio: self, gpu: engine.gpu)
            gallery = g
            if let appDelegate = NSApp.delegate as? Application {
                appDelegate.library = lib
                appDelegate.gallery = g
            }
        }

        flushWorkspace()
        panels.hideForGallery()
        isReturningToGallery = true
        window?.orderOut(nil)
        isReturningToGallery = false
        releaseClosedPainting()
        gallery?.show()
    }

    private func releaseClosedPainting() {
        guard libraryProjectID != nil, !engine.edited, activeSave == nil else {
            if !engine.edited { recoveryStore.clearActiveDocument() }
            engine.releaseRenderCaches()
            return
        }
        recoveryStore.clearActiveDocument()
        libraryProjectID = nil
        projectURL = nil
        sourceName = nil
        untitledDocumentID = UUID()
        engine.replace(.blank(1, 1))
        recoveryStore.activateDocument(currentRecoveryDescriptor)
    }

    func openVaultSettings() {
        let lib = library ?? ProjectLibrary()
        library = lib
        let host = NSApp.keyWindow ?? (window?.isVisible == true ? window : gallery?.window)
        lib.vault.promptManageSettings(over: host)
    }

    func fresh() {
        showNewCanvasSheet()
    }

    func showNewCanvasSheet(inStackID: UUID? = nil) {
        let hostWindow: NSWindow? =
            (gallery?.window?.isKeyWindow == true)
            ? gallery?.window
            : (window?.isVisible == true ? window : gallery?.window)

        let sheet = NewCanvasSheetController(mode: .create, initial: CanvasSpec()) { [weak self] spec in
            guard let self else { return }
            if let lib = self.library {
                if self.libraryProjectID != nil {
                    guard self.saveManagedProjectIfNeeded() else { return }
                } else if self.window?.isVisible == true {
                    guard self.canLeave() else { return }
                }
                do {
                    let painting = Painting.blank(
                        spec.width, spec.height,
                        paper: spec.paper,
                        colorSpace: spec.colorSpace,
                        dpi: spec.dpi
                    )
                    let project = try lib.createProject(
                        title: spec.title,
                        painting: painting,
                        gpu: self.engine.gpu,
                        stackID: inStackID
                    )
                    self.gallery?.reload()
                    self.gallery?.window?.orderOut(nil)
                    self.openLibraryProject(project)
                } catch {
                    self.alert(error)
                }
            } else {
                guard self.canLeave() else { return }
                self.libraryProjectID = nil
                self.projectURL = nil
                self.sourceName = spec.title
                self.untitledDocumentID = UUID()
                self.engine.replace(
                    .blank(spec.width, spec.height, paper: spec.paper, colorSpace: spec.colorSpace, dpi: spec.dpi),
                    saved: false
                )
                self.recoveryStore.activateDocument(self.currentRecoveryDescriptor)
                self.show()
                self.stage.resetViewOrientation()
                self.stage.fit()
                self.use(.brush)
            }
        }
        sheet.present(over: hostWindow)
    }

    func showCanvasPropertiesSheet() {
        guard window != nil else { return }
        let hasPaper = engine.doc.layers.values.contains { $0.info.kind == .paper }
        let currentSpec = CanvasSpec(
            title: name,
            width: engine.doc.width,
            height: engine.doc.height,
            dpi: engine.doc.dpi,
            colorSpace: engine.doc.colorSpace,
            paper: hasPaper
        )

        let sheet = NewCanvasSheetController(mode: .editProperties, initial: currentSpec) { [weak self] spec in
            guard let self else { return }
            let oldW = self.engine.doc.width
            let oldH = self.engine.doc.height
            let dimensionsChanged = (oldW != spec.width || oldH != spec.height)

            if spec.title != currentSpec.title {
                do { try self.updateDocumentName(spec.title) }
                catch {
                    self.alert(error)
                    return
                }
            }

            if dimensionsChanged && self.engine.mask != nil {
                self.engine.setSelection(nil)
            }

            self.engine.change("画布属性") { doc in
                doc.width = spec.width
                doc.height = spec.height
                doc.dpi = spec.dpi
                doc.colorSpace = spec.colorSpace

                if dimensionsChanged {
                    let newBounds = doc.bounds
                    let cb = self.engine.gpu.command()
                    var didBlit = false
                    for id in Array(doc.layers.keys) {
                        guard var layer = doc.layers[id] else { continue }
                        func crop(_ tiles: [TileKey: MTLTexture], base: MTLTexture) -> [TileKey: MTLTexture] {
                            var updatedTiles: [TileKey: MTLTexture] = [:]
                            for (key, tex) in tiles {
                                let keep = key.rect.intersection(newBounds)
                                guard !keep.isNull, keep.width > 0, keep.height > 0 else { continue }
                                if keep.width < CGFloat(tileSide) || keep.height < CGFloat(tileSide),
                                   spec.width < oldW || spec.height < oldH
                                {
                                    let fresh = self.engine.gpu.texture()
                                    self.engine.gpu.copy(base, fresh, cb)
                                    self.engine.gpu.copy(tex, fresh, cb, from: .zero, to: .zero, size: keep.size)
                                    updatedTiles[key] = fresh
                                    didBlit = true
                                } else {
                                    updatedTiles[key] = tex
                                }
                            }
                            return updatedTiles
                        }
                        layer.tiles = crop(layer.tiles, base: self.engine.gpu.empty)
                        if var plane = layer.layerMask {
                            plane.tiles = crop(plane.tiles, base: plane.base)
                            layer.layerMask = plane
                        }
                        layer.contentID = UUID()
                        doc.layers[id] = layer
                    }
                    if didBlit {
                        try? self.engine.gpu.commitAndWait(cb, label: "调整画布尺寸")
                    }
                }

                let existingPapers = doc.layers.values.filter { $0.info.kind == .paper }.map(\.info.id)
                if spec.paper && existingPapers.isEmpty {
                    let paperLayer = Layer(info: LayerInfo(name: "纸张", kind: .paper))
                    doc.layers[paperLayer.info.id] = paperLayer
                    doc.roots.insert(paperLayer.info.id, at: 0)
                } else if !spec.paper && !existingPapers.isEmpty {
                    let removeSet = Set(existingPapers)
                    doc.roots.removeAll { removeSet.contains($0) }
                    for id in Array(doc.layers.keys) {
                        doc.layers[id]?.info.children.removeAll { removeSet.contains($0) }
                    }
                    for pid in removeSet {
                        doc.layers.removeValue(forKey: pid)
                    }
                    if removeSet.contains(doc.active) {
                        if let firstPaint = doc.layers.values.first(where: { $0.info.kind == .paint })?.info.id {
                            doc.active = firstPaint
                        } else {
                            let blank = Layer(info: LayerInfo(name: "图层 1", kind: .paint))
                            doc.layers[blank.info.id] = blank
                            doc.roots.append(blank.info.id)
                            doc.active = blank.info.id
                        }
                    }
                }
            }

            if dimensionsChanged {
                self.stage.fit()
            }
            self.stage.syncMetalColorSpace()
            self.stateChanged()
            self.note("画布属性已更新")
        }
        sheet.present(over: window)
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [
            UTType(filenameExtension: "inkstone") ?? .data,
            UTType("com.adobe.photoshop-image") ?? UTType(filenameExtension: "psd") ?? .data,
            .png,
            .jpeg,
            .tiff,
            .bmp,
            .webP,
            .heic,
        ]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    func open(_ u: URL) {
        if let lib = library {
            if libraryProjectID != nil {
                guard saveManagedProjectIfNeeded() else { return }
            } else if window?.isVisible == true {
                guard canLeave() else { return }
            }
            do {
                let project = try lib.importFile(u, gpu: engine.gpu)
                gallery?.reload()
                gallery?.window?.orderOut(nil)
                openLibraryProject(project)
                NSDocumentController.shared.noteNewRecentDocumentURL(u)
            } catch {
                alert(error)
            }
            return
        }

        do {
            let project = u.pathExtension.lowercased() == "inkstone"
            let d = try project ? PaintingFile.load(u, engine.gpu) : PaintingFile.importImage(u, engine.gpu)
            guard canLeave() else { return }
            libraryProjectID = nil
            projectURL = project ? u : nil
            sourceName = project ? nil : u.deletingPathExtension().lastPathComponent
            if !project { untitledDocumentID = UUID() }
            engine.replace(d, saved: project)
            recoveryStore.activateDocument(currentRecoveryDescriptor)
            show()
            stage.resetViewOrientation()
            stage.fit()
            use(.brush)
            NSDocumentController.shared.noteNewRecentDocumentURL(u)
        } catch { alert(error) }
    }

    func save() {
        guard let id = libraryProjectID, let library else {
            _ = writeProject(forcePanel: false)
            return
        }
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }
        if let activeSave {
            let alreadySaving = activeSave.painting.revision == engine.doc.revision && activeSave.painting.active == engine.doc.active
            queuedSave = alreadySaving ? nil : engine.doc
        } else {
            startSave(engine.doc, id: id, library: library)
        }
    }

    private func startSave(_ painting: Painting, id: UUID, library: ProjectLibrary) {
        let job = ManagedPaintingSave(painting, id: id, library: library, gpu: engine.gpu, queue: saveQueue)
        activeSave = job
        job.group.notify(queue: .main) { [weak self] in
            guard let self, self.activeSave === job else { return }
            let next = self.queuedSave
            self.queuedSave = nil
            do {
                try self.finishSave(job, library: library)
                if next == nil { self.note("画稿已保存") }
            } catch { self.alert(error) }
            if let next, self.libraryProjectID == id, self.activeSave == nil {
                self.startSave(next, id: id, library: library)
            }
        }
    }

    private func finishSave(_ job: ManagedPaintingSave, library: ProjectLibrary) throws {
        job.group.wait()
        activeSave = nil
        do {
            try job.result!.get()
            try library.finishSave(id: job.project, painting: job.painting)
            if libraryProjectID == job.project {
                engine.savedRevision = job.painting.revision
                if !engine.edited { recoveryStore.clearActiveDocument() }
            }
        } catch {
            // The document may have reached disk before the preview or library index failed.
            if libraryProjectID == job.project { engine.savedRevision = UUID() }
            throw error
        }
        if window != nil {
            window.isDocumentEdited = engine.edited
            documentToolbar.refreshState()
        }
        if gallery?.window?.isVisible == true { gallery?.reload() }
    }

    @discardableResult func writeProject(forcePanel: Bool) -> Bool {
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }

        if let pid = libraryProjectID, let lib = library, !forcePanel {
            do {
                queuedSave = nil
                if let job = activeSave { try finishSave(job, library: lib) }
                try lib.saveProject(id: pid, painting: engine.doc, gpu: engine.gpu)
                engine.savedRevision = engine.doc.revision
                recoveryStore.clearActiveDocument()
                stateChanged()
                gallery?.reload()
                note("画稿已保存")
                return true
            } catch {
                alert(error)
                return false
            }
        }

        var url = forcePanel ? nil : projectURL
        if url == nil || forcePanel {
            let p = NSSavePanel()
            p.allowedContentTypes = [UTType(filenameExtension: "inkstone") ?? .data]
            p.nameFieldStringValue = name + ".inkstone"
            guard p.runModal() == .OK else { return false }
            url = p.url
        }
        guard let u = url else { return false }
        do {
            try PaintingFile.save(engine.doc, engine.gpu, to: u)
            if libraryProjectID == nil {
                recoveryStore.clearActiveDocument()
                projectURL = u
                engine.savedRevision = engine.doc.revision
                recoveryStore.activateDocument(currentRecoveryDescriptor)
                stateChanged()
                NSDocumentController.shared.noteNewRecentDocumentURL(u)
            }
            note("画稿已保存")
            return true
        } catch {
            alert(error)
            return false
        }
    }

    func exportPNG() {
        exportDialog()
    }

    func exportDialog() {
        stage.input.endContact()
        if engine.floating != nil { engine.applyTransform() }
        let host = window?.isVisible == true ? window : gallery?.window
        InkstoneExportDialog.present(defaultName: name, over: host) { [weak self] url, format, quality in
            guard let self else { return }
            self.stage.input.endContact()
            if self.engine.floating != nil { self.engine.applyTransform() }
            let snapshot = self.engine.doc
            PaintingFile.enqueueExport(gpu: self.engine.gpu, format: format, quality: quality, to: url,
                                       document: { snapshot }) { [weak self] error in
                if let error { self?.alert(error) }
                else { self?.note("\(format.title) 已导出") }
            }
        }
    }

    func alert(_ e: Error) { NSAlert(error: e).runModal() }
}
