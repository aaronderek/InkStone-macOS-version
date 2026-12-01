import AppKit
import Metal

final class TipShapeDial: NSControl {
    var tipShape: BrushTipShape = .round { didSet { needsDisplay = true } }
    var roundness: Float = 1.0 { didSet { needsDisplay = true } }
    var angle: Float = 0.0 {
        didSet {
            setAccessibilityValue("\(Int(angle.rounded()))°")
            needsDisplay = true
        }
    }
    var liveDirection: Float? {
        didSet { if liveDirection != oldValue { needsDisplay = true } }
    }
    var displayedAngle: Float { angle * (.pi / 180) + (liveDirection ?? 0) }
    var hardness: Float = 1.0 { didSet { needsDisplay = true } }
    var onAngleChanged: ((Float) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 3, dy: 3) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = "拖动调节笔尖角度 · 按住 Shift 吸附 15°"
        setAccessibilityRole(.slider)
        setAccessibilityLabel("笔尖角度罗盘")
        setAccessibilityValue("0°")
        focusRingType = .default
    }
    required init?(coder: NSCoder) { fatalError() }

    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: focusRingMaskBounds).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height) - 8
        guard side > 8 else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let ringRect = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)

        Theme.matte.withAlphaComponent(0.42).setFill()
        let ring = NSBezierPath(ovalIn: ringRect)
        ring.fill()
        Theme.line.setStroke()
        ring.lineWidth = 1
        ring.stroke()

        // Cardinal tick marks
        let outerR = side / 2
        let innerR = outerR - 4
        Theme.secondary.withAlphaComponent(0.55).setStroke()
        for deg in [0, 90, 180, 270] {
            let rad = CGFloat(deg) * .pi / 180
            let tick = NSBezierPath()
            tick.move(to: CGPoint(x: center.x + cos(rad) * innerR, y: center.y + sin(rad) * innerR))
            tick.line(to: CGPoint(x: center.x + cos(rad) * outerR, y: center.y + sin(rad) * outerR))
            tick.lineWidth = 1
            tick.stroke()
        }

        // Rotated & squished live tip silhouette
        let rad = CGFloat(displayedAngle)
        let sy = CGFloat(clamp(roundness, 0.10, 1.0))
        let tipR = outerR * 0.62

        NSGraphicsContext.saveGraphicsState()
        let xf = NSAffineTransform()
        xf.translateX(by: center.x, yBy: center.y)
        xf.rotate(byRadians: rad)
        xf.scaleX(by: 1.0, yBy: sy)
        xf.concat()

        let shapeBox = CGRect(x: -tipR, y: -tipR, width: tipR * 2, height: tipR * 2)
        let fillAlpha = CGFloat(0.28 + 0.56 * clamp(hardness, 0, 1))
        let silhouetteColor = Theme.text.withAlphaComponent(fillAlpha)

        switch tipShape {
        case .round:
            let path = NSBezierPath(ovalIn: shapeBox)
            silhouetteColor.setFill()
            path.fill()
            if hardness < 0.95 {
                Theme.text.withAlphaComponent(0.22).setStroke()
                path.setLineDash([2.5, 2.0], count: 2, phase: 0)
                path.lineWidth = 1
                path.stroke()
            }
        case .flat:
            let cr = tipR * 0.24
            let path = NSBezierPath(roundedRect: shapeBox, xRadius: cr, yRadius: cr)
            silhouetteColor.setFill()
            path.fill()
            Theme.text.withAlphaComponent(0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
        case .bristle:
            let clip = NSBezierPath(roundedRect: shapeBox, xRadius: tipR * 0.53, yRadius: tipR * 0.53)
            clip.addClip()
            silhouetteColor.withAlphaComponent(fillAlpha * 0.35).setFill()
            clip.fill()
            let bundles: [(y: CGFloat, start: CGFloat, end: CGFloat, width: CGFloat, bend: CGFloat)] = [
                (-0.71, -0.61, 0.62, 0.11, 0.10), (-0.45, -0.86, 0.89, 0.17, -0.08),
                (-0.30, -0.42, 0.73, 0.08, 0.04), (-0.02, -0.92, 0.96, 0.21, 0.11),
                (0.30, -0.80, 0.24, 0.10, -0.12), (0.45, -0.58, 0.87, 0.17, 0.07),
                (0.72, -0.70, 0.64, 0.08, 0.13),
            ]
            silhouetteColor.setStroke()
            for bundle in bundles {
                let strand = NSBezierPath()
                strand.move(to: CGPoint(x: bundle.start * tipR, y: bundle.y * tipR))
                strand.curve(to: CGPoint(x: bundle.end * tipR, y: (bundle.y + bundle.bend) * tipR),
                             controlPoint1: CGPoint(x: -0.30 * tipR, y: (bundle.y - bundle.bend) * tipR),
                             controlPoint2: CGPoint(x: 0.30 * tipR, y: bundle.y * tipR))
                strand.lineWidth = bundle.width * tipR
                strand.lineCapStyle = .round
                strand.stroke()
            }
        case .grain:
            let clip = NSBezierPath(ovalIn: shapeBox)
            clip.addClip()
            silhouetteColor.withAlphaComponent(fillAlpha * 0.28).setFill()
            clip.fill()
            Theme.text.withAlphaComponent(0.84).setFill()
            for i in 0..<28 {
                let a = Float(i) * 2.3999632
                let d = sqrt((Float(i) + 0.5) / 28.0) * Float(tipR) * 0.88
                let gx = CGFloat(cos(a) * d)
                let gy = CGFloat(sin(a) * d)
                let dotR: CGFloat = (i % 3 == 0) ? 2.1 : 1.4
                NSBezierPath(ovalIn: CGRect(x: gx - dotR, y: gy - dotR, width: dotR * 2, height: dotR * 2)).fill()
            }
        case .obtuseTriangle:
            let path = BrushTipShape.obtuseTriangleOutline(radius: tipR, aspect: 1)
            silhouetteColor.setFill()
            path.fill()
            Theme.text.withAlphaComponent(0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Angle vector axis + draggable handle knob
        let knobPos = CGPoint(x: center.x + cos(rad) * (outerR - 3), y: center.y + sin(rad) * (outerR - 3))
        let axis = NSBezierPath()
        axis.move(to: center)
        axis.line(to: knobPos)
        Theme.accent.withAlphaComponent(0.85).setStroke()
        axis.lineWidth = 1.4
        axis.stroke()

        let knob = NSBezierPath(ovalIn: CGRect(x: knobPos.x - 4, y: knobPos.y - 4, width: 8, height: 8))
        Theme.accent.setFill()
        knob.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        knob.lineWidth = 1
        knob.stroke()
    }

    private func updateAngle(for event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - bounds.midX
        let dy = p.y - bounds.midY
        var deg = Float(atan2(dy, dx) * 180 / .pi)
        if deg < 0 { deg += 360 }
        if event.modifierFlags.contains(.shift) {
            deg = (deg / 15).rounded() * 15
            if deg >= 360 { deg -= 360 }
        }
        angle = clamp(deg, 0, 360)
        onAngleChanged?(angle)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        updateAngle(for: event)
    }

    override func mouseDragged(with event: NSEvent) {
        updateAngle(for: event)
    }

    override func keyDown(with event: NSEvent) {
        let step: Float = event.modifierFlags.contains(.shift) ? 15 : 5
        switch event.keyCode {
        case 123, 125:
            adjustAngle(by: -step)
        case 124, 126:
            adjustAngle(by: step)
        default:
            super.keyDown(with: event)
        }
    }

    private func adjustAngle(by delta: Float) {
        var next = (angle + delta).truncatingRemainder(dividingBy: 360)
        if next < 0 { next += 360 }
        angle = next
        onAngleChanged?(angle)
    }

    override func accessibilityPerformIncrement() -> Bool {
        adjustAngle(by: 5)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        adjustAngle(by: -5)
        return true
    }
}

private final class ParamSlider: Plane, NSTextFieldDelegate {
    let label: NSTextField
    let field: NSTextField
    let slider: NSSlider
    let minVal: Float
    let maxVal: Float
    let decimals: Int
    let suffix: String
    let action: (Float) -> Void
    private var current: Float = 0
    var value: Float { current }
    var disabledText: String? { didSet { refreshFieldText() } }

    var isEnabled: Bool = true {
        didSet {
            slider.isEnabled = isEnabled
            field.isEnabled = isEnabled
            let alpha: CGFloat = isEnabled ? 1.0 : 0.42
            label.alphaValue = alpha
            field.alphaValue = alpha
            slider.alphaValue = alpha
            refreshFieldText()
        }
    }

    init(
        _ name: String, min: Float, max: Float, decimals: Int = 0, suffix: String = "", help: String? = nil,
        action: @escaping (Float) -> Void
    ) {
        self.minVal = min
        self.maxVal = max
        self.decimals = decimals
        self.suffix = suffix
        self.action = action
        label = Theme.label(name, 11, .medium, color: Theme.secondary)
        field = NSTextField()
        slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
        super.init(.clear)
        addSubview(label)
        addSubview(field)
        addSubview(slider)
        field.isBordered = false
        field.backgroundColor = .clear
        field.alignment = .right
        field.textColor = Theme.text
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(entered)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slid)
        slider.setAccessibilityLabel(name)
        field.setAccessibilityLabel(name + "数值")
        slider.toolTip = help ?? name
        field.toolTip = help ?? ("输入" + name)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 0, y: 2, width: bounds.width * 0.56, height: 15)
        field.frame = CGRect(x: bounds.width * 0.50, y: 1, width: bounds.width * 0.50, height: 17)
        slider.frame = CGRect(x: 2, y: 16, width: max(16, bounds.width - 4), height: 19)
    }

    func show(_ v: Float) {
        let clamped = clamp(v, minVal, maxVal)
        current = clamped
        let span = max(0.0001, maxVal - minVal)
        slider.doubleValue = Double((clamped - minVal) / span)
        refreshFieldText()
    }

    private func refreshFieldText() {
        if !isEnabled, let disabledText {
            field.stringValue = disabledText
        } else if decimals == 0 {
            field.stringValue = "\(Int(current.rounded()))" + suffix
        } else {
            field.stringValue = String(format: "%.\(decimals)f", current) + suffix
        }
    }

    @objc private func slid() {
        let f = Float(slider.doubleValue)
        var v = minVal + (maxVal - minVal) * f
        if decimals == 0 { v = v.rounded() }
        show(v)
        action(current)
    }

    @objc private func entered() { finish() }
    func controlTextDidEndEditing(_ obj: Notification) { finish() }

    private func finish() {
        let parsed = Float(field.stringValue.filter { "0123456789.-".contains($0) }) ?? current
        let previous = current
        show(parsed)
        if current != previous { action(current) }
    }
}

final class BrushParametersView: Plane {
    unowned let studio: Studio
    var onChange: (() -> Void)?

    private let resetButton: ActionButton
    private let tipSegment: NSSegmentedControl
    private let dial = TipShapeDial(frame: .zero)

    private let shapeSectionLabel = Theme.label("笔尖与笔触", 10.5, .semibold, color: Theme.secondary)
    private let shapeSectionLine = Plane(Theme.line)

    private var roundnessSlider: ParamSlider!
    private var angleSlider: ParamSlider!
    private let followCheck = NSButton(checkboxWithTitle: "跟随笔向", target: nil, action: nil)
    private var hardnessSlider: ParamSlider!
    private var spacingSlider: ParamSlider!
    private var flowSlider: ParamSlider!
    private var grainIntensitySlider: ParamSlider!
    private var grainSizeSlider: ParamSlider!

    private let pressureSectionLabel = Theme.label("压感与倾角", 10.5, .semibold, color: Theme.secondary)
    private let pressureSectionLine = Plane(Theme.line)
    private let pressureSizeCheck = NSButton(checkboxWithTitle: "压感控制大小", target: nil, action: nil)
    private var minSizeSlider: ParamSlider!
    private var sizeCurveSlider: ParamSlider!
    private let pressureOpacityCheck = NSButton(checkboxWithTitle: "压感控制不透明度", target: nil, action: nil)
    private let pressureFlowCheck = NSButton(checkboxWithTitle: "压感控制流量", target: nil, action: nil)
    private var minFlowSlider: ParamSlider!
    private var flowCurveSlider: ParamSlider!
    private let tiltCheck = NSButton(checkboxWithTitle: "倾角感应", target: nil, action: nil)

    private var syncing = false
    private var showsGrainControls = false
    private var accessibilityObserver: NSObjectProtocol?

    override var intrinsicContentSize: NSSize {
        NSSize(width: 324, height: showsGrainControls ? 526 : 480)
    }

    init(_ studio: Studio) {
        self.studio = studio
        var resetRef: ActionButton!
        weak var weakSelf: BrushParametersView?
        resetRef = ActionButton("arrow.counterclockwise", "重置", tip: "恢复当前笔刷预设的参数") {
            weakSelf?.resetDefaults()
        }
        self.resetButton = resetRef
        self.tipSegment = NSSegmentedControl(
            labels: BrushTipShape.allCases.map(\.title),
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        super.init(.clear)
        weakSelf = self

        addSubview(shapeSectionLabel)
        addSubview(shapeSectionLine)
        addSubview(resetButton)

        Theme.configureSegments(tipSegment, tabs: false, distribution: .fillProportionally)
        tipSegment.selectedSegment = 0
        tipSegment.target = self
        tipSegment.action = #selector(tipChanged)
        tipSegment.setAccessibilityLabel("笔尖形状")
        addSubview(tipSegment)

        dial.onAngleChanged = { [weak self] deg in
            self?.mutate { $0.angle = deg }
        }
        addSubview(dial)

        roundnessSlider = ParamSlider("圆度", min: 10, max: 100, decimals: 0, suffix: "%") { [weak self] v in
            self?.mutate { $0.roundness = clamp(v / 100, 0.10, 1.0) }
        }
        angleSlider = ParamSlider("角度", min: 0, max: 360, decimals: 0, suffix: "°") { [weak self] v in
            self?.mutate { $0.angle = clamp(v, 0, 360) }
        }
        followCheck.controlSize = .small
        followCheck.font = .systemFont(ofSize: 11.5, weight: .medium)
        followCheck.toolTip = "笔尖随手写笔倾斜方向转动，直立或使用鼠标时跟随笔迹"
        followCheck.target = self
        followCheck.action = #selector(followToggled)

        hardnessSlider = ParamSlider("硬度", min: 0, max: 100, decimals: 0, suffix: "%") { [weak self] v in
            self?.mutate { $0.hardness = clamp(v / 100, 0, 1) }
        }
        spacingSlider = ParamSlider("间距", min: 2, max: 150, suffix: "%", help: "相邻笔尖印记之间的距离，按笔尖直径的百分比计算") { [weak self] v in
            self?.mutate { $0.spacing = clamp(v / 100, 0.02, 1.50) }
        }
        flowSlider = ParamSlider("流量", min: 1, max: 100, suffix: "%", help: "行笔时落下多少颜料。不透明度限制整笔的最大覆盖。") { [weak self] v in
            self?.mutate { $0.flow = clamp(v / 100, 0.01, 1.0) }
        }
        grainIntensitySlider = ParamSlider("颗粒强度", min: 0, max: 100, suffix: "%", help: "数值越高，单次落笔留下的颗粒越明显。叠画会逐渐填满间隙。") { [weak self] v in
            self?.mutate { $0.grain.intensity = v / 100 }
        }
        grainSizeSlider = ParamSlider("颗粒大小", min: 1, max: 4, decimals: 1, suffix: " px", help: "颗粒大小以画布像素计算，缩放时保持原来的比例。") { [weak self] v in
            self?.mutate { $0.grain.size = v }
        }
        grainIntensitySlider.isHidden = true
        grainSizeSlider.isHidden = true

        pressureSizeCheck.controlSize = .small
        pressureSizeCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pressureSizeCheck.target = self
        pressureSizeCheck.action = #selector(pressureSizeToggled)

        minSizeSlider = ParamSlider("最小大小", min: 0, max: 100, decimals: 0, suffix: "%") { [weak self] v in
            self?.mutate { $0.sizePressureMin = clamp(v / 100, 0, 1) }
        }
        sizeCurveSlider = ParamSlider("大小曲线", min: 0.4, max: 2.2, decimals: 2) { [weak self] v in
            self?.mutate { $0.sizePressureCurve = clamp(v, 0.4, 2.2) }
        }

        pressureOpacityCheck.controlSize = .small
        pressureOpacityCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pressureOpacityCheck.toolTip = "轻压时颜色更透明，重压时可达到设定的不透明度"
        pressureOpacityCheck.target = self
        pressureOpacityCheck.action = #selector(pressureOpacityToggled)

        pressureFlowCheck.controlSize = .small
        pressureFlowCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        pressureFlowCheck.target = self
        pressureFlowCheck.action = #selector(pressureFlowToggled)

        minFlowSlider = ParamSlider("最小流量", min: 0, max: 100, decimals: 0, suffix: "%") { [weak self] v in
            self?.mutate { $0.flowPressureMin = clamp(v / 100, 0, 1) }
        }
        flowCurveSlider = ParamSlider("流量曲线", min: 0.4, max: 2.2, decimals: 2) { [weak self] v in
            self?.mutate { $0.flowPressureCurve = clamp(v, 0.4, 2.2) }
        }

        tiltCheck.controlSize = .small
        tiltCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        tiltCheck.target = self
        tiltCheck.action = #selector(tiltToggled)

        for v: NSView in [
            roundnessSlider, angleSlider, followCheck,
            hardnessSlider, spacingSlider, flowSlider,
            grainIntensitySlider, grainSizeSlider,
            pressureSectionLabel, pressureSectionLine,
            pressureSizeCheck, minSizeSlider, sizeCurveSlider,
            pressureOpacityCheck,
            pressureFlowCheck, minFlowSlider, flowCurveSlider,
            tiltCheck,
        ] {
            addSubview(v)
        }

        updateAppearance()
        sync()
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

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            if highContrast {
                tipSegment.selectedSegmentBezelColor = .controlAccentColor
            } else {
                tipSegment.selectedSegmentBezelColor = isDark
                    ? NSColor(calibratedWhite: 0.30, alpha: 0.92)
                    : NSColor.white
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
        dial.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let w = bounds.width - pad * 2
        let colW = (w - 14) / 2
        let rightColX = pad + colW + 14
        var y: CGFloat = 6

        shapeSectionLabel.frame = CGRect(x: pad, y: y + 3, width: 70, height: 14)
        resetButton.frame = CGRect(x: bounds.width - pad - 56, y: y - 1, width: 56, height: 22)
        shapeSectionLine.frame = CGRect(x: pad + 72, y: y + 10, width: max(10, w - 134), height: 1)
        y += 24

        tipSegment.frame = CGRect(x: pad, y: y, width: w, height: 24)
        y += 32

        dial.frame = CGRect(x: pad, y: y + 2, width: 92, height: 92)
        let dialRightX = pad + 104
        let dialRightW = max(60, w - 104)
        roundnessSlider.frame = CGRect(x: dialRightX, y: y - 2, width: dialRightW, height: 36)
        angleSlider.frame = CGRect(x: dialRightX, y: y + 36, width: dialRightW, height: 36)
        followCheck.frame = CGRect(x: dialRightX, y: y + 76, width: dialRightW, height: 20)
        y += 104

        hardnessSlider.frame = CGRect(x: pad, y: y, width: colW, height: 37)
        spacingSlider.frame = CGRect(x: rightColX, y: y, width: colW, height: 37)
        y += 46

        flowSlider.frame = CGRect(x: pad, y: y, width: w, height: 37)
        y += 48

        if showsGrainControls {
            grainIntensitySlider.frame = CGRect(x: pad, y: y, width: colW, height: 37)
            grainSizeSlider.frame = CGRect(x: rightColX, y: y, width: colW, height: 37)
            y += 46
        }

        pressureSectionLabel.frame = CGRect(x: pad, y: y, width: 70, height: 14)
        pressureSectionLine.frame = CGRect(x: pad + 72, y: y + 7, width: max(10, w - 72), height: 1)
        y += 20

        pressureSizeCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
        y += 24
        minSizeSlider.frame = CGRect(x: pad, y: y, width: colW, height: 37)
        sizeCurveSlider.frame = CGRect(x: rightColX, y: y, width: colW, height: 37)
        y += 46

        pressureOpacityCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
        y += 24
        pressureFlowCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
        y += 24
        minFlowSlider.frame = CGRect(x: pad, y: y, width: colW, height: 37)
        flowCurveSlider.frame = CGRect(x: rightColX, y: y, width: colW, height: 37)
        y += 46

        tiltCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
    }

    private func mutate(_ edit: (inout BrushProfile) -> Void) {
        guard !syncing else { return }
        if !studio.tool.isBrushStroke { studio.use(.brush) }
        let original = studio.settings.profile
        var p = original
        edit(&p)
        guard p != original else { return }
        studio.settings.profile = p
        onChange?()
    }

    func sync() {
        syncing = true
        defer { syncing = false }
        let p = studio.activeBrushRecipe.profile
        tipSegment.selectedSegment = p.tipShape.rawValue
        dial.tipShape = p.tipShape
        dial.roundness = p.roundness
        dial.angle = p.angle
        dial.hardness = p.hardness

        roundnessSlider.show(p.roundness * 100)
        angleSlider.show(p.angle)
        followCheck.state = p.followDirection ? .on : .off
        if !p.followDirection || !studio.tool.isBrushStroke { dial.liveDirection = nil }

        hardnessSlider.show(p.hardness * 100)
        spacingSlider.show(p.spacing * 100)
        flowSlider.show(p.flow * 100)
        let hasGrain = p.tipShape == .grain
        if hasGrain != showsGrainControls {
            showsGrainControls = hasGrain
            grainIntensitySlider.isHidden = !hasGrain
            grainSizeSlider.isHidden = !hasGrain
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        grainIntensitySlider.show(p.grain.intensity * 100)
        grainSizeSlider.show(p.grain.size)

        pressureSizeCheck.state = p.pressureSizeEnabled ? .on : .off
        minSizeSlider.show(p.sizePressureMin * 100)
        sizeCurveSlider.show(p.sizePressureCurve)
        minSizeSlider.isEnabled = p.pressureSizeEnabled
        sizeCurveSlider.isEnabled = p.pressureSizeEnabled

        pressureOpacityCheck.state = p.pressureOpacityEnabled ? .on : .off
        pressureFlowCheck.state = p.pressureFlowEnabled ? .on : .off
        minFlowSlider.show(p.flowPressureMin * 100)
        flowCurveSlider.show(p.flowPressureCurve)
        minFlowSlider.isEnabled = p.pressureFlowEnabled
        flowCurveSlider.isEnabled = p.pressureFlowEnabled

        tiltCheck.state = p.tiltEnabled ? .on : .off
    }

    func focusTipControl() { window?.makeFirstResponder(tipSegment) }

    func showLiveTipDirection(_ direction: Float?) { dial.liveDirection = direction }

    @objc private func tipChanged() {
        guard let shape = BrushTipShape(rawValue: tipSegment.selectedSegment) else { return }
        mutate { $0.tipShape = shape }
    }

    @objc private func followToggled() {
        mutate { $0.followDirection = followCheck.state == .on }
    }

    @objc private func pressureSizeToggled() {
        mutate { $0.pressureSizeEnabled = pressureSizeCheck.state == .on }
    }

    @objc private func pressureOpacityToggled() {
        mutate { $0.pressureOpacityEnabled = pressureOpacityCheck.state == .on }
    }

    @objc private func pressureFlowToggled() {
        mutate { $0.pressureFlowEnabled = pressureFlowCheck.state == .on }
    }

    @objc private func tiltToggled() {
        mutate { $0.tiltEnabled = tiltCheck.state == .on }
    }

    @objc private func resetDefaults() {
        guard !syncing else { return }
        studio.resetPreset()
    }
}

final class StrokeOptimizationView: Plane {
    unowned let studio: Studio
    var onChange: (() -> Void)?

    private let presetName = Theme.label("", 12, .semibold)
    private let headerLine = Plane(Theme.line)
    let smoothingCheck = NSButton(checkboxWithTitle: "自适应平滑", target: nil, action: nil)
    private var smoothingSlider: ParamSlider!
    private let sectionLine = Plane(Theme.line)
    let predictionCheck = NSButton(checkboxWithTitle: "笔迹预测", target: nil, action: nil)
    private var predictionSlider: ParamSlider!
    private var syncing = false

    override var intrinsicContentSize: NSSize { NSSize(width: 282, height: 204) }

    init(_ studio: Studio) {
        self.studio = studio
        super.init(.clear)

        presetName.usesSingleLineMode = true
        presetName.lineBreakMode = .byTruncatingTail

        smoothingCheck.controlSize = .small
        smoothingCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        smoothingCheck.toolTip = "慢画时抑制抖动，快画时更紧密地跟随笔尖"
        smoothingCheck.target = self
        smoothingCheck.action = #selector(smoothingToggled)

        smoothingSlider = ParamSlider(
            "平滑强度", min: 1, max: 100, decimals: 0, suffix: "%",
            help: "慢画时抑制抖动，快画时更紧密地跟随笔尖"
        ) { [weak self] v in
            self?.mutate { $0.smoothing = clamp(v / 100, 0.01, 1.0) }
        }
        smoothingSlider.disabledText = "关"
        smoothingSlider.show(BrushProfile.defaultSmoothingStrength * 100)

        predictionCheck.controlSize = .small
        predictionCheck.font = .systemFont(ofSize: 11.5, weight: .semibold)
        predictionCheck.toolTip = "临时预览笔尖接下来的轨迹，收到实测位置后更新"
        predictionCheck.target = self
        predictionCheck.action = #selector(predictionToggled)

        predictionSlider = ParamSlider(
            "预测时长", min: 1, max: Float(BrushProfile.maxPredictionMs), decimals: 0, suffix: " ms",
            help: "临时预览笔尖接下来的轨迹，不会写入保存、撤销或导出"
        ) { [weak self] v in
            self?.mutate { $0.predictionMs = clamp(Int(v.rounded()), 1, BrushProfile.maxPredictionMs) }
        }
        predictionSlider.disabledText = "关"
        predictionSlider.show(Float(BrushProfile.defaultPredictionMs))

        for view: NSView in [
            presetName, headerLine,
            smoothingCheck, smoothingSlider,
            sectionLine,
            predictionCheck, predictionSlider,
        ] {
            addSubview(view)
        }

        sync()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let pad: CGFloat = 14
        let w = max(60, bounds.width - pad * 2)
        var y: CGFloat = 8

        presetName.frame = CGRect(x: pad, y: y, width: w, height: 18)
        y += 24
        headerLine.frame = CGRect(x: pad, y: y, width: w, height: 1)
        y += 10

        smoothingCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
        y += 24
        smoothingSlider.frame = CGRect(x: pad, y: y, width: w, height: 37)
        y += 45

        sectionLine.frame = CGRect(x: pad, y: y, width: w, height: 1)
        y += 10

        predictionCheck.frame = CGRect(x: pad, y: y, width: w, height: 20)
        y += 24
        predictionSlider.frame = CGRect(x: pad, y: y, width: w, height: 37)
    }

    private func mutate(_ edit: (inout BrushProfile) -> Void) {
        guard !syncing else { return }
        if !studio.tool.isBrushStroke { studio.use(.brush) }
        let original = studio.settings.profile
        var p = original
        edit(&p)
        guard p != original else { return }
        studio.settings.profile = p
        onChange?()
    }

    func sync() {
        syncing = true
        defer { syncing = false }
        presetName.stringValue = (studio.tool == .eraser ? "橡皮 · " : "") + studio.activeBrushPreset.title
        let p = studio.activeBrushRecipe.profile

        let smoothingOn = p.smoothingEnabled
        smoothingCheck.state = smoothingOn ? .on : .off
        if smoothingOn {
            smoothingSlider.show(clamp(p.smoothing * 100, 1, 100))
        }
        smoothingSlider.isEnabled = smoothingOn

        let predictionOn = p.predictionEnabled
        predictionCheck.state = predictionOn ? .on : .off
        if predictionOn {
            predictionSlider.show(Float(clamp(p.predictionMs, 1, BrushProfile.maxPredictionMs)))
        }
        predictionSlider.isEnabled = predictionOn
    }

    @objc private func smoothingToggled() {
        mutate {
            $0.smoothing = smoothingCheck.state == .on
                ? clamp(smoothingSlider.value / 100, 0.01, 1.0)
                : 0
        }
    }

    @objc private func predictionToggled() {
        mutate {
            $0.predictionMs = predictionCheck.state == .on
                ? clamp(Int(predictionSlider.value.rounded()), 1, BrushProfile.maxPredictionMs)
                : 0
        }
    }
}
