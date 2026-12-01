import AppKit

private let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

private func makeRGBAImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage? {
    guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
    let data = Data(pixels)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: sRGBColorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

private func drawFlippedImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
}

final class ColorWheelCanvas: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private enum DragMode { case none, hue, sv }

    var hue: Float = 0.55 {
        didSet {
            if abs(oldValue - hue) > 0.0001 {
                svImage = nil
                needsDisplay = true
            }
        }
    }
    var saturation: Float = 0.37 { didSet { needsDisplay = true } }
    var brightness: Float = 0.34 { didSet { needsDisplay = true } }
    var dimmedForTransparent = false {
        didSet { if dimmedForTransparent != oldValue { needsDisplay = true } }
    }

    var onColorChange: ((InkColor, Bool) -> Void)?
    var onColorCommit: (() -> Void)?

    private var dragMode: DragMode = .none
    private var ringImage: CGImage?
    private var cachedRingSize: CGSize = .zero
    private var cachedRingScale: CGFloat = 0

    private var svImage: CGImage?
    private var cachedSVSize: CGSize = .zero
    private var cachedSVScale: CGFloat = 0
    private var cachedSVHue: Float = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.colorWell)
        setAccessibilityLabel("色环取色器")
        toolTip = "拖动外环选择色相，拖动内方格调整饱和度与明度"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        ringImage = nil
        svImage = nil
        needsDisplay = true
    }

    func setHSV(_ hsv: HSVColor) {
        let clampedH = clamp(hsv.h, 0, 1)
        let clampedS = clamp(hsv.s, 0, 1)
        let clampedV = clamp(hsv.v, 0, 1)
        if abs(hue - clampedH) > 0.0001 {
            hue = clampedH
        }
        saturation = clampedS
        brightness = clampedV
        setAccessibilityValue(InkColor(hsv: HSVColor(h: hue, s: saturation, v: brightness)).hex)
        needsDisplay = true
    }

    private var wheelGeometry: (center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat, svRect: CGRect) {
        let side = max(24, min(bounds.width, bounds.height) - 8)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outerR = side * 0.5
        let ringThickness = clamp(side * 0.125, 13, 21)
        let innerR = outerR - ringThickness
        let svHalf = floor((innerR - 6) / sqrt(2.0))
        let svRect = CGRect(x: center.x - svHalf, y: center.y - svHalf, width: svHalf * 2, height: svHalf * 2)
        return (center, outerR, innerR, svRect)
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func ensureRingImage(size: CGSize, outerR: CGFloat, innerR: CGFloat, scale: CGFloat) -> CGImage? {
        if let ringImage, cachedRingSize == size, cachedRingScale == scale {
            return ringImage
        }
        let pw = max(1, Int((size.width * scale).rounded()))
        let ph = max(1, Int((size.height * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: pw * ph * 4)

        let cx = Float(pw) * 0.5
        let cy = Float(ph) * 0.5
        let outerPx = Float(outerR * scale)
        let innerPx = Float(innerR * scale)
        let twoPi = Float.pi * 2.0

        for py in 0..<ph {
            let dy = Float(py) + 0.5 - cy
            for px in 0..<pw {
                let dx = Float(px) + 0.5 - cx
                let dist = hypot(dx, dy)
                if dist < innerPx - 1.5 || dist > outerPx + 1.5 { continue }

                let outerAlpha = clamp(outerPx + 0.5 - dist, 0, 1)
                let innerAlpha = clamp(dist - (innerPx - 0.5), 0, 1)
                let alpha = min(outerAlpha, innerAlpha)
                if alpha <= 0.001 { continue }

                var angle = atan2(dy, dx) / twoPi
                if angle < 0 { angle += 1.0 }
                let rgb = InkColor(hsv: HSVColor(h: angle, s: 1, v: 1))
                let idx = (py * pw + px) * 4
                let a = UInt8(clamp((alpha * 255.0).rounded(), 0, 255))
                bytes[idx] = UInt8(clamp((rgb.r * alpha * 255.0).rounded(), 0, 255))
                bytes[idx + 1] = UInt8(clamp((rgb.g * alpha * 255.0).rounded(), 0, 255))
                bytes[idx + 2] = UInt8(clamp((rgb.b * alpha * 255.0).rounded(), 0, 255))
                bytes[idx + 3] = a
            }
        }

        ringImage = makeRGBAImage(width: pw, height: ph, pixels: bytes)
        cachedRingSize = size
        cachedRingScale = scale
        return ringImage
    }

    private func ensureSVImage(svSize: CGSize, scale: CGFloat) -> CGImage? {
        if let svImage, cachedSVSize == svSize, cachedSVScale == scale, abs(cachedSVHue - hue) <= 0.0001 {
            return svImage
        }
        let pw = max(1, Int((svSize.width * scale).rounded()))
        let ph = max(1, Int((svSize.height * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: pw * ph * 4)

        let pure = InkColor(hsv: HSVColor(h: hue, s: 1, v: 1))
        let denomX = Float(max(1, pw - 1))
        let denomY = Float(max(1, ph - 1))

        for py in 0..<ph {
            let v = 1.0 - Float(py) / denomY
            for px in 0..<pw {
                let s = Float(px) / denomX
                let r = v * (1.0 - s + s * pure.r)
                let g = v * (1.0 - s + s * pure.g)
                let b = v * (1.0 - s + s * pure.b)
                let idx = (py * pw + px) * 4
                bytes[idx] = UInt8(clamp((r * 255.0).rounded(), 0, 255))
                bytes[idx + 1] = UInt8(clamp((g * 255.0).rounded(), 0, 255))
                bytes[idx + 2] = UInt8(clamp((b * 255.0).rounded(), 0, 255))
                bytes[idx + 3] = 255
            }
        }

        svImage = makeRGBAImage(width: pw, height: ph, pixels: bytes)
        cachedSVSize = svSize
        cachedSVScale = scale
        cachedSVHue = hue
        return svImage
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 16, bounds.height > 16 else { return }
        let g = wheelGeometry
        let scale = currentBackingScale
        let ringRect = CGRect(
            x: g.center.x - g.outerRadius,
            y: g.center.y - g.outerRadius,
            width: g.outerRadius * 2,
            height: g.outerRadius * 2
        )

        if let ring = ensureRingImage(size: ringRect.size, outerR: g.outerRadius, innerR: g.innerRadius, scale: scale) {
            drawFlippedImage(ring, in: ringRect, context: ctx)
        }

        let borderColor = NSColor.labelColor.withAlphaComponent(0.16)
        borderColor.setStroke()
        let outerRingBorder = NSBezierPath(ovalIn: ringRect)
        outerRingBorder.lineWidth = 0.75
        outerRingBorder.stroke()
        let innerRingRect = CGRect(
            x: g.center.x - g.innerRadius,
            y: g.center.y - g.innerRadius,
            width: g.innerRadius * 2,
            height: g.innerRadius * 2
        )
        let innerRingBorder = NSBezierPath(ovalIn: innerRingRect)
        innerRingBorder.lineWidth = 0.75
        innerRingBorder.stroke()

        let svCorner: CGFloat = 5
        if let sv = ensureSVImage(svSize: g.svRect.size, scale: scale) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: g.svRect, xRadius: svCorner, yRadius: svCorner).addClip()
            drawFlippedImage(sv, in: g.svRect, context: ctx)
            NSGraphicsContext.restoreGraphicsState()
            let svBorder = NSBezierPath(roundedRect: g.svRect, xRadius: svCorner, yRadius: svCorner)
            borderColor.setStroke()
            svBorder.lineWidth = 0.85
            svBorder.stroke()
        }

        let midR = (g.outerRadius + g.innerRadius) * 0.5
        let theta = CGFloat(hue) * .pi * 2.0
        let hueCenter = CGPoint(x: g.center.x + midR * cos(theta), y: g.center.y + midR * sin(theta))
        let hueDotRadius = clamp((g.outerRadius - g.innerRadius) * 0.34, 4.0, 6.0)
        drawDualRing(at: hueCenter, radius: hueDotRadius)

        let svCenter = CGPoint(
            x: g.svRect.minX + CGFloat(saturation) * g.svRect.width,
            y: g.svRect.minY + CGFloat(1.0 - brightness) * g.svRect.height
        )
        drawDualRing(at: svCenter, radius: 5.5)
    }

    private func drawDualRing(at center: CGPoint, radius: CGFloat) {
        let alpha: CGFloat = dimmedForTransparent ? 0.52 : 1.0
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let ring = NSBezierPath(ovalIn: rect)
        NSColor.black.withAlphaComponent(0.88 * alpha).setStroke()
        ring.lineWidth = 3.0
        ring.stroke()
        NSColor.white.withAlphaComponent(alpha).setStroke()
        ring.lineWidth = 1.5
        ring.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let g = wheelGeometry
        if g.svRect.insetBy(dx: -4, dy: -4).contains(p) {
            dragMode = .sv
            updateColor(at: p)
            return
        }
        let dist = hypot(p.x - g.center.x, p.y - g.center.y)
        if dist >= g.innerRadius - 6 && dist <= g.outerRadius + 6 {
            dragMode = .hue
            updateColor(at: p)
            return
        }
        dragMode = .none
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragMode != .none else { return }
        updateColor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragMode != .none else { return }
        updateColor(at: convert(event.locationInWindow, from: nil))
        dragMode = .none
        onColorCommit?()
    }

    private func updateColor(at point: CGPoint) {
        let g = wheelGeometry
        switch dragMode {
        case .hue:
            var angle = Float(atan2(point.y - g.center.y, point.x - g.center.x) / (.pi * 2.0))
            if angle < 0 { angle += 1.0 }
            hue = clamp(angle, 0, 0.99999)
        case .sv:
            saturation = Float(clamp((point.x - g.svRect.minX) / max(1, g.svRect.width), 0, 1))
            brightness = Float(clamp(1.0 - (point.y - g.svRect.minY) / max(1, g.svRect.height), 0, 1))
        case .none:
            return
        }
        let color = InkColor(hsv: HSVColor(h: hue, s: saturation, v: brightness))
        setAccessibilityValue(color.hex)
        needsDisplay = true
        onColorChange?(color, false)
    }
}

private final class ColorSliderTrack: NSView {
    override var isFlipped: Bool { true }

    var gradientImage: CGImage? { didSet { needsDisplay = true } }
    var normalizedValue: Float = 0 { didSet { needsDisplay = true } }
    var thumbColor: InkColor = InkColor(0, 0, 0) { didSet { needsDisplay = true } }
    var formattedValue: String = "" {
        didSet { setAccessibilityValue(formattedValue) }
    }

    var onSlide: ((Float) -> Void)?
    var onCommit: (() -> Void)?

    private var trackRect: CGRect {
        CGRect(x: 6, y: (bounds.height - 10) * 0.5, width: max(16, bounds.width - 12), height: 10)
    }

    private var thumbTravelRect: CGRect {
        let tr = trackRect
        let inset = min(6, tr.width * 0.25)
        return CGRect(x: tr.minX + inset, y: tr.minY, width: max(1, tr.width - inset * 2), height: tr.height)
    }

    init(title: String) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(title)
        toolTip = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 12 else { return }
        let tr = trackRect
        let radius = tr.height * 0.5
        let capsule = NSBezierPath(roundedRect: tr, xRadius: radius, yRadius: radius)

        if let img = gradientImage {
            NSGraphicsContext.saveGraphicsState()
            capsule.addClip()
            drawFlippedImage(img, in: tr, context: ctx)
            NSGraphicsContext.restoreGraphicsState()
        }

        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        capsule.lineWidth = 0.75
        capsule.stroke()

        let travel = thumbTravelRect
        let cx = travel.minX + CGFloat(clamp(normalizedValue, 0, 1)) * travel.width
        let cy = tr.midY
        let outerRect = CGRect(x: cx - 7, y: cy - 7, width: 14, height: 14)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2.5, color: NSColor.black.withAlphaComponent(0.32).cgColor)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: outerRect).fill()
        ctx.restoreGState()

        NSColor.black.withAlphaComponent(0.22).setStroke()
        let rimOutline = NSBezierPath(ovalIn: outerRect)
        rimOutline.lineWidth = 0.6
        rimOutline.stroke()

        let innerRect = outerRect.insetBy(dx: 2.5, dy: 2.5)
        thumbColor.ns.setFill()
        NSBezierPath(ovalIn: innerRect).fill()
    }

    override func mouseDown(with event: NSEvent) {
        update(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        update(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        update(at: convert(event.locationInWindow, from: nil))
        onCommit?()
    }

    private func update(at point: CGPoint) {
        let travel = thumbTravelRect
        let t = Float(clamp((point.x - travel.minX) / max(1, travel.width), 0, 1))
        normalizedValue = t
        onSlide?(t)
    }
}

final class ColorChannelSlider: Plane, NSTextFieldDelegate {
    private let label: NSTextField
    private let field = NSTextField()
    private let track: ColorSliderTrack

    let channelTitle: String
    let minVal: Float
    let maxVal: Float
    let suffix: String

    var value: Float
    var onValueChanged: ((Float, Bool) -> Void)?
    var onCommit: (() -> Void)?
    var returnFocusHandler: ((NSTextField) -> Void)?

    init(_ title: String, min: Float, max: Float, suffix: String = "") {
        self.channelTitle = title
        self.minVal = min
        self.maxVal = max
        self.suffix = suffix
        self.value = min
        self.label = Theme.label(title, 11, .medium, color: Theme.secondary)
        self.track = ColorSliderTrack(title: title)
        super.init(.clear)

        addSubview(label)
        addSubview(field)
        addSubview(track)

        field.isBordered = false
        field.drawsBackground = false
        field.alignment = .right
        field.textColor = Theme.text
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        field.focusRingType = .default
        field.delegate = self
        field.target = self
        field.action = #selector(entered)
        field.setAccessibilityLabel(title + "数值")
        field.toolTip = "输入" + title

        track.onSlide = { [weak self] t in
            guard let self else { return }
            let next = self.minVal + (self.maxVal - self.minVal) * t
            self.setValue(next)
            self.onValueChanged?(self.value, false)
        }
        track.onCommit = { [weak self] in
            self?.onCommit?()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        label.frame = CGRect(x: 0, y: 1, width: w * 0.45, height: 16)
        field.frame = CGRect(x: w * 0.45, y: 0, width: w * 0.55, height: 18)
        track.frame = CGRect(x: 0, y: 18, width: w, height: 20)
    }

    func setValue(_ newValue: Float) {
        value = clamp(newValue, minVal, maxVal)
        let span = max(1e-5, maxVal - minVal)
        track.normalizedValue = (value - minVal) / span
        let formatted = "\(Int(value.rounded()))" + suffix
        if field.currentEditor() == nil {
            field.stringValue = formatted
        }
        track.formattedValue = formatted
    }

    func updateGradient(thumbColor: InkColor, stops: Int = 128, sampler: (Float) -> InkColor) {
        let count = max(16, stops)
        var bytes = [UInt8](repeating: 255, count: count * 4)
        let denom = Float(count - 1)
        for i in 0..<count {
            let t = Float(i) / denom
            let v = minVal + (maxVal - minVal) * t
            let c = sampler(v)
            let idx = i * 4
            bytes[idx] = UInt8(clamp((c.r * 255.0).rounded(), 0, 255))
            bytes[idx + 1] = UInt8(clamp((c.g * 255.0).rounded(), 0, 255))
            bytes[idx + 2] = UInt8(clamp((c.b * 255.0).rounded(), 0, 255))
            bytes[idx + 3] = 255
        }
        track.thumbColor = thumbColor
        track.gradientImage = makeRGBAImage(width: count, height: 1, pixels: bytes)
    }

    @objc private func entered() {
        commitFieldText()
        returnFocusHandler?(field)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitFieldText()
    }

    private func commitFieldText() {
        let filtered = field.stringValue.filter { "-0123456789.".contains($0) }
        if let parsed = Float(filtered) {
            setValue(parsed)
            onValueChanged?(value, true)
        } else {
            setValue(value)
        }
    }
}

private final class ColorWellPairView: Plane {
    var foreground = InkColor(hex: 0x364d56) { didSet { needsDisplay = true } }
    var background = InkColor(hex: 0xffffff) { didSet { needsDisplay = true } }
    var foregroundTransparent = false { didSet { needsDisplay = true } }
    var backgroundTransparent = false { didSet { needsDisplay = true } }
    var onForegroundClick: (() -> Void)?
    var onBackgroundClick: (() -> Void)?
    var onContextMenu: ((NSEvent, NSView) -> Void)?

    private var fgRect: CGRect { CGRect(x: 2, y: 2, width: 24, height: 24) }
    private var bgRect: CGRect { CGRect(x: 17, y: 17, width: 22, height: 22) }

    init() {
        super.init(.clear)
        toolTip = "点击前景色打开系统调色板 · 点击背景色交换 (X) · 右键设置透明色"
        setAccessibilityRole(.group)
        setAccessibilityLabel("前景色与背景色")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        drawWell(background, transparent: backgroundTransparent, activeTransparent: false, in: bgRect)
        drawWell(foreground, transparent: foregroundTransparent, activeTransparent: foregroundTransparent, in: fgRect)
    }

    private func drawWell(_ color: InkColor, transparent: Bool, activeTransparent: Bool, in rect: CGRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        if transparent {
            Theme.drawTransparencyCheckerboard(in: rect, clipPath: path, cellSize: 4.5, appearance: effectiveAppearance)
        } else {
            color.ns.setFill()
            path.fill()
        }
        NSColor.white.withAlphaComponent(0.65).setStroke()
        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 4.25, yRadius: 4.25)
        inner.lineWidth = 1
        inner.stroke()
        Theme.secondary.withAlphaComponent(0.68).setStroke()
        path.lineWidth = 1
        path.stroke()
        if activeTransparent {
            let accentRing = NSBezierPath(roundedRect: rect.insetBy(dx: -0.75, dy: -0.75), xRadius: 5.75, yRadius: 5.75)
            Theme.accent.setStroke()
            accentRing.lineWidth = 1.6
            accentRing.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if fgRect.contains(p) {
            onForegroundClick?()
        } else if bgRect.contains(p) {
            onBackgroundClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onContextMenu {
            onContextMenu(event, self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

private final class ColorSwatchWellView: Plane {
    var color = InkColor(hex: 0x364d56) { didSet { needsDisplay = true } }
    var isTransparent = false { didSet { needsDisplay = true } }
    var showActiveAccentRing = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent, NSView) -> Void)?

    init(tip: String, accessibilityLabel: String) {
        super.init(.clear)
        toolTip = tip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        guard rect.width > 2, rect.height > 2 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        if isTransparent {
            Theme.drawTransparencyCheckerboard(in: rect, clipPath: path, cellSize: 5, appearance: effectiveAppearance)
        } else {
            color.ns.setFill()
            path.fill()
        }
        let border = isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.20)
        border.setStroke()
        path.lineWidth = 0.85
        path.stroke()
        if showActiveAccentRing && isTransparent {
            let accent = NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: -0.5), xRadius: 5.5, yRadius: 5.5)
            Theme.accent.setStroke()
            accent.lineWidth = 1.6
            accent.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event, self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

private final class TransparentSwatchButton: NSButton {
    override var isFlipped: Bool { true }
    var active = false {
        didSet {
            if active != oldValue {
                setAccessibilityValue(active ? "已开启画笔擦除模式" : "未开启")
                needsDisplay = true
            }
        }
    }
    private var hover = false
    private var tracking: NSTrackingArea?
    var onToggle: (() -> Void)?
    var onOptionToggleBackground: (() -> Void)?
    var onRightClick: ((NSEvent, NSView) -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryPushIn)
        title = ""
        toolTip = "透明色（将当前画笔作为橡皮使用） C · 右键或 ⌥ 点击设为背景色"
        setAccessibilityLabel("透明色")
        setAccessibilityValue("未开启")
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = 6
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    @objc private func pressed() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            onOptionToggleBackground?()
        } else {
            onToggle?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event, self)
        } else {
            super.rightMouseDown(with: event)
        }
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

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if hover {
            NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let box = bounds.insetBy(dx: 4, dy: 3)
        guard box.width > 4, box.height > 4 else { return }
        let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        Theme.drawTransparencyCheckerboard(in: box, clipPath: path, cellSize: 4, appearance: effectiveAppearance)
        let border = isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.32)
        border.setStroke()
        path.lineWidth = 0.85
        path.stroke()
        if active {
            let ring = NSBezierPath(roundedRect: box.insetBy(dx: -1.25, dy: -1.25), xRadius: 5.25, yRadius: 5.25)
            Theme.accent.setStroke()
            ring.lineWidth = 1.8
            ring.stroke()
        }
    }
}

private final class BWResetButton: NSButton {
    override var isFlipped: Bool { true }
    private var hover = false
    private var tracking: NSTrackingArea?
    var onReset: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryPushIn)
        title = ""
        toolTip = "恢复默认黑白色 (D)"
        setAccessibilityLabel("恢复默认黑白色")
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = 6
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    @objc private func pressed() { onReset?() }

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

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if hover {
            NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let cx = bounds.midX
        let cy = bounds.midY
        let whiteBox = CGRect(x: cx - 1, y: cy - 1, width: 8, height: 8)
        let blackBox = CGRect(x: cx - 7, y: cy - 7, width: 8, height: 8)
        let border = isDark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.45)

        let wp = NSBezierPath(roundedRect: whiteBox, xRadius: 2, yRadius: 2)
        NSColor.white.setFill()
        wp.fill()
        border.setStroke()
        wp.lineWidth = 0.85
        wp.stroke()

        let bp = NSBezierPath(roundedRect: blackBox, xRadius: 2, yRadius: 2)
        NSColor.black.setFill()
        bp.fill()
        border.setStroke()
        bp.lineWidth = 0.85
        bp.stroke()
    }
}

private final class ColorChipButton: NSButton {
    var color: InkColor {
        didSet {
            toolTip = labelPrefix + color.hex
            setAccessibilityValue(color.hex)
            needsDisplay = true
        }
    }
    var selectedChip = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    private let labelPrefix: String
    private let chipCornerRadius: CGFloat

    init(color: InkColor, name: String, cornerRadius: CGFloat = 5) {
        self.color = color
        self.labelPrefix = name.isEmpty ? "" : (name + "  ")
        self.chipCornerRadius = cornerRadius
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryPushIn)
        title = ""
        toolTip = labelPrefix + color.hex
        setAccessibilityLabel(name.isEmpty ? "色块 " + color.hex : name)
        setAccessibilityValue(color.hex)
        focusRingType = .default
        target = self
        action = #selector(pressed)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    @objc private func pressed() {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 2, dy: 2)
        guard box.width > 2, box.height > 2 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: box, xRadius: chipCornerRadius, yRadius: chipCornerRadius)
        color.ns.setFill()
        path.fill()

        let innerHighlight = NSBezierPath(roundedRect: box.insetBy(dx: 0.6, dy: 0.6), xRadius: max(1, chipCornerRadius - 0.6), yRadius: max(1, chipCornerRadius - 0.6))
        NSColor.white.withAlphaComponent(isDark ? 0.08 : 0.18).setStroke()
        innerHighlight.lineWidth = 0.5
        innerHighlight.stroke()

        (isDark ? NSColor.white.withAlphaComponent(0.30) : NSColor.black.withAlphaComponent(0.18)).setStroke()
        path.lineWidth = 0.9
        path.stroke()

        if selectedChip {
            let ring = NSBezierPath(
                roundedRect: box.insetBy(dx: -1.5, dy: -1.5),
                xRadius: chipCornerRadius + 1.5,
                yRadius: chipCornerRadius + 1.5
            )
            NSColor.labelColor.setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

private final class HistorySlotTrackView: NSView {
    override var isFlipped: Bool { true }
    var slotFrames: [CGRect] = [] { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fillColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.05 : 0.04)
        let strokeColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.13 : 0.10)
        for frame in slotFrames {
            let box = frame.insetBy(dx: 2, dy: 2)
            let p = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            fillColor.setFill()
            p.fill()
            strokeColor.setStroke()
            p.lineWidth = 0.75
            p.stroke()
        }
    }
}

final class ColorStudioView: Plane, NSTextFieldDelegate {
    private static let customSwatchesDefaultsKey = "Inkstone.CustomColorSwatches"

    unowned let studio: Studio
    let showsTitle: Bool
    var mode: ColorPickerMode = .wheel {
        didSet {
            guard oldValue != mode else { return }
            applyModeSelection()
        }
    }
    var onPreferredHeightChange: (() -> Void)?

    private let titleLabel = Theme.label("颜色", 12, .semibold)
    private let modeControl: NSSegmentedControl
    private let hexCapsule = Plane()
    private let hexField = NSTextField()

    private let wheelCanvas = ColorWheelCanvas()
    private let wellPair = ColorWellPairView()
    private let sliderPreviewWell = ColorSwatchWellView(tip: "当前前景色（点击打开系统调色板 · 右键设置透明色）", accessibilityLabel: "前景色")
    private let sliderPreviewBgWell = ColorSwatchWellView(tip: "背景色（点击交换 X · 右键设为透明色）", accessibilityLabel: "背景色")
    private let transparentButton = TransparentSwatchButton()
    private var swapButton: ActionButton!
    private var resetButton: BWResetButton!

    private let rSlider = ColorChannelSlider("R", min: 0, max: 255)
    private let gSlider = ColorChannelSlider("G", min: 0, max: 255)
    private let bSlider = ColorChannelSlider("B", min: 0, max: 255)

    private let hSlider = ColorChannelSlider("H", min: 0, max: 360, suffix: "°")
    private let sSlider = ColorChannelSlider("S", min: 0, max: 100, suffix: "%")
    private let lSlider = ColorChannelSlider("L", min: 0, max: 100, suffix: "%")

    private let labLSlider = ColorChannelSlider("L*", min: 0, max: 100)
    private let labASlider = ColorChannelSlider("a*", min: -128, max: 127)
    private let labBSlider = ColorChannelSlider("b*", min: -128, max: 127)
    private let gamutBadge = Plane()
    private let gamutIcon = NSImageView()
    private let gamutLabel = Theme.label("超出 sRGB 色域，已映射", 10, .medium)

    private let historyLabel = Theme.label("历史颜色", 11, .medium, color: Theme.secondary)
    private let historySlots = HistorySlotTrackView()
    private var historyChips: [ColorChipButton] = []

    private let paletteDisclosure = NSButton()
    private var paletteExpanded: Bool { studio.workspaceState.paletteExpanded }
    private let palettePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var addSwatchButton: ActionButton!
    private let customEmptyLabel = Theme.label("点击 + 将当前颜色保存至此色板", 10, .regular, color: Theme.muted)
    private var swatchButtons: [ColorChipButton] = []
    private var activePalette: ColorPalettePreset = .inkstone
    private var customSwatches: [InkColor] = []

    private var hsvState: HSVColor
    private var hslState: HSLColor
    private var labState: LABColor
    private var inGamut = true
    private var isUpdatingFromSelf = false
    private var lastSyncedColor: InkColor?
    private var contextDeleteIndex: Int?
    private var accessibilityObserver: NSObjectProtocol?

    init(_ studio: Studio, showsTitle: Bool = false) {
        self.studio = studio
        self.showsTitle = showsTitle
        let initial = studio.settings.color
        self.hsvState = initial.hsv
        self.hslState = initial.hsl
        self.labState = initial.lab

        self.modeControl = NSSegmentedControl(
            labels: ColorPickerMode.allCases.map(\.title),
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        super.init(.clear)

        activePalette = ColorPalettePreset(rawValue: studio.workspaceState.palette) ?? .inkstone
        customSwatches = loadCustomSwatches()

        Theme.configureSegments(modeControl)
        modeControl.selectedSegment = mode.rawValue
        modeControl.target = self
        modeControl.action = #selector(modeSegmentedChanged(_:))
        modeControl.setAccessibilityLabel("调色模式")

        hexCapsule.wantsLayer = true
        hexCapsule.layer?.cornerRadius = 6
        hexCapsule.layer?.borderWidth = 0.75

        hexField.isBordered = false
        hexField.drawsBackground = false
        hexField.alignment = .center
        hexField.textColor = Theme.text
        hexField.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        hexField.focusRingType = .none
        hexField.delegate = self
        hexField.target = self
        hexField.action = #selector(hexEntered)
        hexField.setAccessibilityLabel("前景色十六进制")
        hexField.toolTip = "输入 #RRGGBB 或 RRGGBB 十六进制颜色"
        hexCapsule.addSubview(hexField)

        if showsTitle {
            addSubview(titleLabel)
        }
        addSubview(modeControl)
        addSubview(hexCapsule)

        setupWheelSection()
        setupSliders()
        setupHistoryStrip()
        setupPaletteSection()

        mode = ColorPickerMode(rawValue: studio.workspaceState.colorMode) ?? .wheel
        updateAppearanceStyling()
        applyModeSelection()
        syncShortcutTooltips()
        sync()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAppearanceStyling()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    private func setupWheelSection() {
        wheelCanvas.onColorChange = { [weak self] color, remember in
            guard let self else { return }
            self.hsvState = HSVColor(h: self.wheelCanvas.hue, s: self.wheelCanvas.saturation, v: self.wheelCanvas.brightness)
            self.hslState = self.preservedHSL(from: color)
            self.labState = color.lab
            self.inGamut = true
            self.pushColorToStudio(color, remember: remember)
        }
        wheelCanvas.onColorCommit = { [weak self] in
            guard let self else { return }
            self.studio.rememberColor()
            self.refreshHistoryChips()
        }

        wellPair.onForegroundClick = { [weak self] in self?.studio.colorPanel() }
        wellPair.onBackgroundClick = { [weak self] in
            guard let self else { return }
            self.studio.swapColors()
            self.sync()
        }
        wellPair.onContextMenu = { [weak self] event, view in
            self?.showTransparentMenu(event: event, sourceView: view)
        }

        sliderPreviewWell.showActiveAccentRing = true
        sliderPreviewWell.onClick = { [weak self] in self?.studio.colorPanel() }
        sliderPreviewWell.onRightClick = { [weak self] event, view in
            self?.showTransparentMenu(event: event, sourceView: view)
        }

        sliderPreviewBgWell.onClick = { [weak self] in
            guard let self else { return }
            self.studio.swapColors()
            self.sync()
        }
        sliderPreviewBgWell.onRightClick = { [weak self] event, view in
            self?.showTransparentMenu(event: event, sourceView: view)
        }

        transparentButton.onToggle = { [weak self] in
            guard let self else { return }
            self.studio.toggleTransparentInk()
            self.sync()
        }
        transparentButton.onOptionToggleBackground = { [weak self] in
            guard let self else { return }
            self.studio.toggleBackgroundTransparent()
            self.sync()
        }
        transparentButton.onRightClick = { [weak self] event, view in
            self?.showTransparentMenu(event: event, sourceView: view)
        }

        swapButton = ActionButton("arrow.triangle.2.circlepath", tip: "交换前景与背景色 (X)") { [weak self] in
            guard let self else { return }
            self.studio.swapColors()
            self.sync()
        }

        resetButton = BWResetButton()
        resetButton.onReset = { [weak self] in
            self?.resetDefaultColors()
        }

        addSubview(wheelCanvas)
        addSubview(wellPair)
        addSubview(sliderPreviewBgWell)
        addSubview(sliderPreviewWell)
        addSubview(transparentButton)
        addSubview(swapButton)
        addSubview(resetButton)
    }

    private func setupSliders() {
        let returnFocus: (NSTextField) -> Void = { [weak self] field in
            self?.restoreCanvasFocus(from: field)
        }

        for slider in [rSlider, gSlider, bSlider, hSlider, sSlider, lSlider, labLSlider, labASlider, labBSlider] {
            slider.returnFocusHandler = returnFocus
            slider.onCommit = { [weak self] in
                guard let self else { return }
                self.studio.rememberColor()
                self.refreshHistoryChips()
            }
            addSubview(slider)
        }

        let rgbChanged: (Bool) -> Void = { [weak self] remember in
            guard let self else { return }
            let color = InkColor(
                self.rSlider.value / 255.0,
                self.gSlider.value / 255.0,
                self.bSlider.value / 255.0
            )
            self.hsvState = self.preservedHSV(from: color)
            self.hslState = self.preservedHSL(from: color)
            self.labState = color.lab
            self.inGamut = true
            self.pushColorToStudio(color, remember: remember)
        }
        rSlider.onValueChanged = { _, remember in rgbChanged(remember) }
        gSlider.onValueChanged = { _, remember in rgbChanged(remember) }
        bSlider.onValueChanged = { _, remember in rgbChanged(remember) }

        let hslChanged: (Bool) -> Void = { [weak self] remember in
            guard let self else { return }
            self.hslState = HSLColor(h: self.hSlider.value, s: self.sSlider.value, l: self.lSlider.value)
            let color = InkColor(hsl: self.hslState)
            self.hsvState = self.preservedHSV(from: color)
            self.labState = color.lab
            self.inGamut = true
            self.pushColorToStudio(color, remember: remember)
        }
        hSlider.onValueChanged = { _, remember in hslChanged(remember) }
        sSlider.onValueChanged = { _, remember in hslChanged(remember) }
        lSlider.onValueChanged = { _, remember in hslChanged(remember) }

        let labChanged: (Bool) -> Void = { [weak self] remember in
            guard let self else { return }
            self.labState = LABColor(l: self.labLSlider.value, a: self.labASlider.value, b: self.labBSlider.value)
            var gamut = true
            let color = InkColor.fromLAB(self.labState, inGamut: &gamut)
            self.inGamut = gamut
            self.hsvState = self.preservedHSV(from: color)
            self.hslState = self.preservedHSL(from: color)
            self.pushColorToStudio(color, remember: remember)
        }
        labLSlider.onValueChanged = { _, remember in labChanged(remember) }
        labASlider.onValueChanged = { _, remember in labChanged(remember) }
        labBSlider.onValueChanged = { _, remember in labChanged(remember) }

        gamutBadge.wantsLayer = true
        gamutBadge.layer?.cornerRadius = 5
        gamutBadge.layer?.borderWidth = 0.75
        gamutIcon.image = symbol("exclamationmark.triangle.fill", 10, weight: .semibold)
        gamutIcon.contentTintColor = .systemOrange
        gamutLabel.textColor = Theme.secondary
        gamutBadge.addSubview(gamutIcon)
        gamutBadge.addSubview(gamutLabel)
        gamutBadge.setAccessibilityLabel("超出 sRGB 色域，已映射")
        addSubview(gamutBadge)
    }

    private func setupHistoryStrip() {
        addSubview(historyLabel)
        addSubview(historySlots)
        for _ in 0..<10 {
            let chip = ColorChipButton(color: InkColor(0, 0, 0), name: "历史颜色", cornerRadius: 4)
            chip.isHidden = true
            addSubview(chip)
            historyChips.append(chip)
        }
    }

    private func setupPaletteSection() {
        paletteDisclosure.title = "色板"
        paletteDisclosure.isBordered = false
        paletteDisclosure.imagePosition = .imageLeading
        paletteDisclosure.alignment = .left
        paletteDisclosure.font = .systemFont(ofSize: 12, weight: .semibold)
        paletteDisclosure.target = self
        paletteDisclosure.action = #selector(togglePalette)
        addSubview(paletteDisclosure)
        palettePopup.addItems(withTitles: ColorPalettePreset.allCases.map(\.title))
        palettePopup.selectItem(at: activePalette.rawValue)
        palettePopup.font = .systemFont(ofSize: 11)
        palettePopup.controlSize = .small
        palettePopup.target = self
        palettePopup.action = #selector(paletteChanged)
        palettePopup.setAccessibilityLabel("选择色板")
        addSubview(palettePopup)

        addSwatchButton = ActionButton("plus", tip: "保存当前前景色到自定色板") { [weak self] in
            self?.saveCurrentColorToCustomPalette()
        }
        addSubview(addSwatchButton)

        customEmptyLabel.alignment = .center
        customEmptyLabel.isHidden = true
        addSubview(customEmptyLabel)

        rebuildSwatchButtons()
    }

    var preferredHeight: CGFloat {
        let modeHeight: CGFloat
        switch mode {
        case .wheel: modeHeight = 188
        case .rgb, .hsl: modeHeight = 163
        case .lab: modeHeight = inGamut ? 163 : 187
        }
        let swatchRows = max(1, (currentPaletteItems().count + 7) / 8)
        let swatchGridHeight = CGFloat(swatchRows) * 26 + CGFloat(max(0, swatchRows - 1)) * 4
        return 42 + modeHeight + 49 + 24 + (paletteExpanded ? 6 + swatchGridHeight : 0) + 6
    }

    func setMode(_ mode: ColorPickerMode) {
        if self.mode == mode { return }
        if self.mode == .lab && !inGamut {
            inGamut = true
            labState = studio.settings.color.lab
        }
        studio.workspaceState.colorMode = mode.rawValue
        self.mode = mode
    }

    @objc private func modeSegmentedChanged(_ sender: NSSegmentedControl) {
        if let next = ColorPickerMode(rawValue: sender.selectedSegment) {
            setMode(next)
        }
    }

    private func applyModeSelection() {
        modeControl.selectedSegment = mode.rawValue
        let isWheel = mode == .wheel
        let isRGB = mode == .rgb
        let isHSL = mode == .hsl
        let isLAB = mode == .lab

        wheelCanvas.isHidden = !isWheel
        wellPair.isHidden = !isWheel
        sliderPreviewWell.isHidden = isWheel
        sliderPreviewBgWell.isHidden = isWheel
        transparentButton.isHidden = false
        swapButton.isHidden = false
        resetButton.isHidden = false

        for v in [rSlider, gSlider, bSlider] { v.isHidden = !isRGB }
        for v in [hSlider, sSlider, lSlider] { v.isHidden = !isHSL }
        for v in [labLSlider, labASlider, labBSlider] { v.isHidden = !isLAB }
        gamutBadge.isHidden = !(isLAB && !inGamut)

        refreshControls()
        needsLayout = true
        onPreferredHeightChange?()
    }

    func sync() {
        let preferredMode = ColorPickerMode(rawValue: studio.workspaceState.colorMode) ?? .wheel
        if mode != preferredMode { mode = preferredMode }
        let palette = ColorPalettePreset(rawValue: studio.workspaceState.palette) ?? .inkstone
        let swatches = loadCustomSwatches()
        if activePalette != palette || swatches != customSwatches {
            activePalette = palette
            customSwatches = swatches
            palettePopup.selectItem(at: palette.rawValue)
            rebuildSwatchButtons()
        }
        if palettePopup.isHidden == paletteExpanded { updateDisclosure() }
        let color = studio.settings.color
        if !isUpdatingFromSelf {
            if lastSyncedColor != color {
                hsvState = preservedHSV(from: color)
                hslState = preservedHSL(from: color)
                labState = preservedLAB(from: color)
                inGamut = true
                lastSyncedColor = color
            }
        } else {
            lastSyncedColor = color
        }

        let fgTransparent = studio.isTransparentForeground
        let bgTransparent = studio.isTransparentBackground
        wellPair.foreground = color
        wellPair.background = studio.background
        wellPair.foregroundTransparent = fgTransparent
        wellPair.backgroundTransparent = bgTransparent
        sliderPreviewWell.color = color
        sliderPreviewWell.isTransparent = fgTransparent
        sliderPreviewBgWell.color = studio.background
        sliderPreviewBgWell.isTransparent = bgTransparent
        transparentButton.active = fgTransparent
        wheelCanvas.dimmedForTransparent = fgTransparent
        addSwatchButton.isEnabled = !fgTransparent
        addSwatchButton.toolTip = fgTransparent ? "透明色无需保存到色板" : "保存当前前景色到自定色板"
        if hexField.currentEditor() == nil {
            hexField.stringValue = fgTransparent ? "透明" : color.hex
            hexField.textColor = fgTransparent ? Theme.secondary : Theme.text
        }

        refreshControls()
        refreshHistoryChips()
        refreshSwatchSelection()
    }

    private func preservedHSV(from color: InkColor) -> HSVColor {
        var next = color.hsv
        if next.s <= 0.0005 || next.v <= 0.0005 {
            next.h = hsvState.h
        }
        if next.v <= 0.0005 {
            next.s = hsvState.s
        }
        return next
    }

    private func preservedHSL(from color: InkColor) -> HSLColor {
        var next = color.hsl
        if next.s <= 0.05 || next.l <= 0.05 || next.l >= 99.95 {
            next.h = hslState.h
        }
        if next.l <= 0.05 || next.l >= 99.95 {
            next.s = hslState.s
        }
        return next
    }

    private func preservedLAB(from color: InkColor) -> LABColor {
        let next = color.lab
        if next.l <= 0.05 || next.l >= 99.95 {
            return LABColor(l: next.l, a: labState.a, b: labState.b)
        }
        return next
    }

    private func pushColorToStudio(_ color: InkColor, remember: Bool) {
        isUpdatingFromSelf = true
        lastSyncedColor = color
        studio.setColor(color, remember: remember)
        isUpdatingFromSelf = false
        if studio.settings.color != color {
            lastSyncedColor = nil
            sync()
            return
        }

        let fgTransparent = studio.isTransparentForeground
        let bgTransparent = studio.isTransparentBackground
        wellPair.foreground = color
        wellPair.foregroundTransparent = fgTransparent
        wellPair.backgroundTransparent = bgTransparent
        sliderPreviewWell.color = color
        sliderPreviewWell.isTransparent = fgTransparent
        sliderPreviewBgWell.isTransparent = bgTransparent
        transparentButton.active = fgTransparent
        wheelCanvas.dimmedForTransparent = fgTransparent
        addSwatchButton.isEnabled = !fgTransparent
        addSwatchButton.toolTip = fgTransparent ? "透明色无需保存到色板" : "保存当前前景色到自定色板"
        if hexField.currentEditor() == nil {
            hexField.stringValue = fgTransparent ? "透明" : color.hex
            hexField.textColor = fgTransparent ? Theme.secondary : Theme.text
        }
        refreshControls()
        refreshSwatchSelection()
        if remember {
            refreshHistoryChips()
        }
    }

    private func refreshControls() {
        let color = studio.settings.color
        switch mode {
        case .wheel:
            wheelCanvas.setHSV(hsvState)
        case .rgb:
            let r = color.r
            let g = color.g
            let b = color.b
            rSlider.setValue(r * 255.0)
            gSlider.setValue(g * 255.0)
            bSlider.setValue(b * 255.0)
            rSlider.updateGradient(thumbColor: color) { InkColor($0 / 255.0, g, b) }
            gSlider.updateGradient(thumbColor: color) { InkColor(r, $0 / 255.0, b) }
            bSlider.updateGradient(thumbColor: color) { InkColor(r, g, $0 / 255.0) }
        case .hsl:
            let h = hslState.h
            let s = hslState.s
            let l = hslState.l
            hSlider.setValue(h)
            sSlider.setValue(s)
            lSlider.setValue(l)
            hSlider.updateGradient(thumbColor: color) { InkColor(hsl: HSLColor(h: $0, s: s, l: l)) }
            sSlider.updateGradient(thumbColor: color) { InkColor(hsl: HSLColor(h: h, s: $0, l: l)) }
            lSlider.updateGradient(thumbColor: color) { InkColor(hsl: HSLColor(h: h, s: s, l: $0)) }
        case .lab:
            let l = labState.l
            let a = labState.a
            let b = labState.b
            labLSlider.setValue(l)
            labASlider.setValue(a)
            labBSlider.setValue(b)
            labLSlider.updateGradient(thumbColor: color) { InkColor(lab: LABColor(l: $0, a: a, b: b)) }
            labASlider.updateGradient(thumbColor: color) { InkColor(lab: LABColor(l: l, a: $0, b: b)) }
            labBSlider.updateGradient(thumbColor: color) { InkColor(lab: LABColor(l: l, a: a, b: $0)) }
            let showBadge = !inGamut
            if gamutBadge.isHidden == showBadge {
                gamutBadge.isHidden = !showBadge
                needsLayout = true
                onPreferredHeightChange?()
            }
        }
    }

    private func refreshHistoryChips() {
        let recent = Array(studio.recent.prefix(10))
        for (i, chip) in historyChips.enumerated() {
            if i < recent.count {
                let c = recent[i]
                chip.isHidden = false
                chip.color = c
                chip.selectedChip = c == studio.settings.color
                chip.onClick = { [weak self] in
                    self?.selectColorAndSync(c)
                }
            } else {
                chip.isHidden = true
                chip.onClick = nil
            }
        }
    }

    private func currentPaletteItems() -> [(String, InkColor)] {
        if activePalette == .custom {
            return customSwatches.map { ("自定色", $0) }
        }
        return activePalette.swatches.map { ($0.0, InkColor(hex: $0.1)) }
    }

    private func rebuildSwatchButtons() {
        swatchButtons.forEach { $0.removeFromSuperview() }
        swatchButtons.removeAll()

        let items = currentPaletteItems()
        let isCustom = activePalette == .custom
        customEmptyLabel.isHidden = !(isCustom && items.isEmpty)

        for (index, item) in items.enumerated() {
            let chip = ColorChipButton(color: item.1, name: item.0, cornerRadius: 5)
            chip.tag = index
            if isCustom {
                chip.toolTip = item.1.hex + " · 右键删除"
                chip.onRightClick = { [weak self] event in
                    self?.showDeleteMenu(for: index, event: event, sourceView: chip)
                }
            }
            chip.onClick = { [weak self] in
                self?.selectColorAndSync(item.1)
            }
            addSubview(chip)
            swatchButtons.append(chip)
        }
        refreshSwatchSelection()
        updateDisclosure()
    }

    @objc private func togglePalette() {
        studio.workspaceState.paletteExpanded.toggle()
        updateDisclosure()
    }

    private func updateDisclosure() {
        paletteDisclosure.image = symbol(paletteExpanded ? "chevron.down" : "chevron.right", 9, weight: .semibold)
        paletteDisclosure.setAccessibilityLabel(paletteExpanded ? "折叠色板" : "展开色板")
        paletteDisclosure.setAccessibilityExpanded(paletteExpanded)
        palettePopup.isHidden = !paletteExpanded
        addSwatchButton.isHidden = !paletteExpanded
        for swatch in swatchButtons { swatch.isHidden = !paletteExpanded }
        customEmptyLabel.isHidden = !paletteExpanded || activePalette != .custom || !customSwatches.isEmpty
        needsLayout = true
        onPreferredHeightChange?()
    }

    private func refreshSwatchSelection() {
        let current = studio.settings.color
        let fgTransparent = studio.isTransparentForeground
        for chip in swatchButtons {
            chip.selectedChip = !fgTransparent && chip.color == current
        }
        for chip in historyChips where !chip.isHidden {
            chip.selectedChip = !fgTransparent && chip.color == current
        }
    }

    private func selectColorAndSync(_ color: InkColor) {
        inGamut = true
        studio.setColor(color, remember: true)
        sync()
    }

    @objc private func paletteChanged() {
        activePalette = ColorPalettePreset(rawValue: palettePopup.indexOfSelectedItem) ?? .inkstone
        studio.workspaceState.palette = activePalette.rawValue
        rebuildSwatchButtons()
    }

    private func saveCurrentColorToCustomPalette() {
        let color = studio.settings.color
        if let existingIndex = customSwatches.firstIndex(of: color) {
            customSwatches.remove(at: existingIndex)
        }
        customSwatches.insert(color, at: 0)
        if customSwatches.count > 24 {
            customSwatches = Array(customSwatches.prefix(24))
        }
        saveCustomSwatches(customSwatches)
        if activePalette != .custom {
            activePalette = .custom
            studio.workspaceState.palette = activePalette.rawValue
            palettePopup.selectItem(at: ColorPalettePreset.custom.rawValue)
        }
        rebuildSwatchButtons()
    }

    private func showDeleteMenu(for index: Int, event: NSEvent, sourceView: NSView) {
        guard activePalette == .custom, customSwatches.indices.contains(index) else { return }
        contextDeleteIndex = index
        let menu = NSMenu()
        let item = NSMenuItem(title: "删除色块", action: #selector(deleteSelectedCustomSwatch), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        NSMenu.popUpContextMenu(menu, with: event, for: sourceView)
    }

    @objc private func deleteSelectedCustomSwatch() {
        guard let index = contextDeleteIndex, customSwatches.indices.contains(index) else { return }
        contextDeleteIndex = nil
        customSwatches.remove(at: index)
        saveCustomSwatches(customSwatches)
        rebuildSwatchButtons()
    }

    private func loadCustomSwatches() -> [InkColor] {
        guard let hexes = studio.workspaceDefaults.array(forKey: Self.customSwatchesDefaultsKey) as? [Int] else {
            return []
        }
        return hexes.map { InkColor(hex: $0) }
    }

    private func saveCustomSwatches(_ colors: [InkColor]) {
        let hexes = colors.map { c -> Int in
            let r = clamp(Int((c.r * 255).rounded()), 0, 255)
            let g = clamp(Int((c.g * 255).rounded()), 0, 255)
            let b = clamp(Int((c.b * 255).rounded()), 0, 255)
            return (r << 16) | (g << 8) | b
        }
        studio.workspaceDefaults.set(hexes, forKey: Self.customSwatchesDefaultsKey)
    }

    @objc private func resetDefaultColors() {
        studio.resetDefaultColors()
        sync()
    }

    func syncShortcutTooltips() {
        let fgKey = studio.shortcuts.displayString(for: .colorToggleTransparent)
        let swapKey = studio.shortcuts.displayString(for: .colorSwap)
        let resetKey = studio.shortcuts.displayString(for: .colorResetDefault)
        if let swapKey, !swapKey.isEmpty {
            wellPair.toolTip = "点击前景色打开系统调色板 · 点击背景色交换 (\(swapKey)) · 右键设置透明色"
            sliderPreviewBgWell.toolTip = "背景色（点击交换 \(swapKey) · 右键设为透明色）"
            swapButton.toolTip = "交换前景与背景色 (\(swapKey))"
        } else {
            wellPair.toolTip = "点击前景色打开系统调色板 · 点击背景色交换 · 右键设置透明色"
            sliderPreviewBgWell.toolTip = "背景色（点击交换 · 右键设为透明色）"
            swapButton.toolTip = "交换前景与背景色"
        }
        if let fgKey, !fgKey.isEmpty {
            transparentButton.toolTip = "透明色（将当前画笔作为橡皮使用） \(fgKey) · 右键或 ⌥ 点击设为背景色"
        } else {
            transparentButton.toolTip = "透明色（将当前画笔作为橡皮使用） · 右键或 ⌥ 点击设为背景色"
        }
        if let resetKey, !resetKey.isEmpty {
            resetButton.toolTip = "恢复默认黑白色 (\(resetKey))"
        } else {
            resetButton.toolTip = "恢复默认黑白色"
        }
    }

    private func showTransparentMenu(event: NSEvent, sourceView: NSView) {
        let menu = NSMenu()
        let toggleFG = studio.contextItem(menu, "透明色（画笔橡皮模式）", action: .colorToggleTransparent) { [weak self] in
            self?.studio.toggleTransparentInk()
            self?.sync()
        }
        toggleFG.state = studio.isTransparentForeground ? .on : .off
        let toggleBG = studio.contextItem(menu, "将背景色设为透明", action: .colorToggleBackgroundTransparent) { [weak self] in
            self?.studio.toggleBackgroundTransparent()
            self?.sync()
        }
        toggleBG.state = studio.isTransparentBackground ? .on : .off
        menu.addItem(.separator())
        studio.contextItem(menu, "交换前景与背景色", action: .colorSwap) { [weak self] in
            self?.studio.swapColors()
            self?.sync()
        }
        studio.contextItem(menu, "恢复默认黑白色", action: .colorResetDefault) { [weak self] in
            self?.resetDefaultColors()
        }
        NSMenu.popUpContextMenu(menu, with: event, for: sourceView)
    }

    @objc private func hexEntered() {
        commitHexField()
        restoreCanvasFocus(from: hexField)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === hexField {
            commitHexField()
        }
    }

    private func commitHexField() {
        if let parsed = InkColor(hexString: hexField.stringValue) {
            selectColorAndSync(parsed)
        } else {
            let fgTransparent = studio.isTransparentForeground
            hexField.stringValue = fgTransparent ? "透明" : studio.settings.color.hex
            hexField.textColor = fgTransparent ? Theme.secondary : Theme.text
        }
    }

    private func restoreCanvasFocus(from field: NSTextField) {
        if field.window === studio.window {
            studio.window?.makeFirstResponder(studio.stage.input)
        } else {
            field.window?.makeFirstResponder(nil)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceStyling()
    }

    private func updateAppearanceStyling() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            if highContrast {
                modeControl.selectedSegmentBezelColor = .controlAccentColor
            } else {
                modeControl.selectedSegmentBezelColor = isDark
                    ? NSColor(calibratedWhite: 0.30, alpha: 0.92)
                    : NSColor.white
            }
            hexCapsule.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            hexCapsule.layer?.borderColor = Theme.line.cgColor
            sliderPreviewWell.needsDisplay = true
            sliderPreviewBgWell.needsDisplay = true
            transparentButton.needsDisplay = true
            gamutBadge.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
            gamutBadge.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.32).cgColor
        }
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 12
        let w = bounds.width
        let innerW = max(80, w - pad * 2)
        var y: CGFloat = 10

        let hexWidth: CGFloat = 66
        let segX: CGFloat
        if showsTitle {
            titleLabel.frame = CGRect(x: pad, y: y + 3, width: 30, height: 18)
            segX = pad + 34
        } else {
            segX = pad
        }
        let segWidth = max(108, w - segX - pad - (mode == .wheel ? 0 : hexWidth + 8))
        modeControl.frame = CGRect(x: segX, y: y, width: segWidth, height: 24)
        hexCapsule.frame = CGRect(x: w - pad - hexWidth, y: y, width: hexWidth, height: 24)
        hexField.frame = CGRect(x: 4, y: 4, width: hexWidth - 8, height: 16)
        y += 32

        switch mode {
        case .wheel:
            let wheelSide = min(174, max(132, innerW - 85))
            let bandHeight: CGFloat = 180
            wheelCanvas.frame = CGRect(x: (w - wheelSide) / 2, y: y + (bandHeight - wheelSide) / 2,
                                       width: wheelSide, height: wheelSide)
            hexCapsule.frame = CGRect(x: pad, y: y, width: hexWidth, height: 22)
            wellPair.frame = CGRect(x: w - pad - 42, y: y, width: 42, height: 42)
            transparentButton.frame = CGRect(x: w - pad - 28, y: y + 46, width: 28, height: 24)
            swapButton.frame = CGRect(x: pad, y: y + bandHeight - 27, width: 28, height: 26)
            resetButton.frame = CGRect(x: w - pad - 28, y: y + bandHeight - 27, width: 28, height: 26)
            y += bandHeight + 8

        case .rgb, .hsl, .lab:
            let bgW: CGFloat = 26
            let transW: CGFloat = 26
            let fgW = max(44, innerW - bgW - transW - 72)
            sliderPreviewWell.frame = CGRect(x: pad, y: y + 2, width: fgW, height: 24)
            sliderPreviewBgWell.frame = CGRect(x: pad + fgW + 4, y: y + 2, width: bgW, height: 24)
            transparentButton.frame = CGRect(x: pad + fgW + 4 + bgW + 4, y: y + 2, width: transW, height: 24)
            swapButton.frame = CGRect(x: w - pad - 56, y: y, width: 26, height: 28)
            resetButton.frame = CGRect(x: w - pad - 28, y: y + 2, width: 26, height: 24)
            y += 34

            let sliders: [ColorChannelSlider]
            switch mode {
            case .rgb: sliders = [rSlider, gSlider, bSlider]
            case .hsl: sliders = [hSlider, sSlider, lSlider]
            case .lab: sliders = [labLSlider, labASlider, labBSlider]
            case .wheel: sliders = []
            }
            for slider in sliders {
                slider.frame = CGRect(x: pad, y: y, width: innerW, height: 38)
                y += 43
            }
            if mode == .lab && !gamutBadge.isHidden {
                gamutBadge.frame = CGRect(x: pad, y: y, width: innerW, height: 20)
                gamutIcon.frame = CGRect(x: 8, y: 4, width: 12, height: 12)
                gamutLabel.frame = CGRect(x: 24, y: 3, width: max(20, innerW - 32), height: 14)
                y += 24
            }
        }

        historyLabel.frame = CGRect(x: pad, y: y, width: 80, height: 16)
        y += 19
        let chipCount = 10
        let chipGap: CGFloat = 3
        let chipW = max(18, floor((innerW - CGFloat(chipCount - 1) * chipGap) / CGFloat(chipCount)))
        let chipH: CGFloat = 22
        let totalChipsW = CGFloat(chipCount) * chipW + CGFloat(chipCount - 1) * chipGap
        let chipsStartX = pad + max(0, (innerW - totalChipsW) * 0.5)
        historySlots.frame = CGRect(x: 0, y: y, width: w, height: chipH)
        var slots: [CGRect] = []
        for (i, chip) in historyChips.enumerated() {
            let f = CGRect(x: chipsStartX + CGFloat(i) * (chipW + chipGap), y: y, width: chipW, height: chipH)
            chip.frame = f
            slots.append(CGRect(x: f.minX, y: 0, width: f.width, height: f.height))
        }
        historySlots.slotFrames = slots
        y += chipH + 8

        paletteDisclosure.frame = CGRect(x: pad, y: y, width: paletteExpanded ? 56 : innerW, height: 24)
        addSwatchButton.frame = CGRect(x: w - pad - 24, y: y, width: 24, height: 24)
        palettePopup.frame = CGRect(x: pad + 58, y: y + 1, width: max(66, innerW - 88), height: 22)
        y += 30

        let cols = 8
        let gap: CGFloat = 4
        let swatchW = max(22, floor((innerW - CGFloat(cols - 1) * gap) / CGFloat(cols)))
        let swatchH: CGFloat = 26
        let gridTotalW = CGFloat(cols) * swatchW + CGFloat(cols - 1) * gap
        let gridStartX = pad + max(0, (innerW - gridTotalW) * 0.5)
        for (i, swatch) in swatchButtons.enumerated() {
            let row = i / cols
            let col = i % cols
            swatch.frame = CGRect(
                x: gridStartX + CGFloat(col) * (swatchW + gap),
                y: y + CGFloat(row) * (swatchH + gap),
                width: swatchW,
                height: swatchH
            )
        }
        customEmptyLabel.frame = CGRect(x: pad, y: y + 4, width: innerW, height: 18)
    }
}

final class ColorStudioPopover: NSObject, NSPopoverDelegate {
    let popover = NSPopover()
    let colorView: ColorStudioView

    private let contentController = NSViewController()
    private let popoverWidth: CGFloat = 290

    init(_ studio: Studio) {
        self.colorView = ColorStudioView(studio, showsTitle: true)
        super.init()
        contentController.view = colorView
        popover.contentViewController = contentController
        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = CGSize(width: popoverWidth, height: colorView.preferredHeight)
        colorView.onPreferredHeightChange = { [weak self] in
            guard let self else { return }
            self.popover.contentSize = CGSize(width: self.popoverWidth, height: self.colorView.preferredHeight)
        }
    }

    var isShown: Bool { popover.isShown }

    func show(relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge = .maxX) {
        colorView.syncShortcutTooltips()
        colorView.sync()
        popover.contentSize = CGSize(width: popoverWidth, height: colorView.preferredHeight)
        popover.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    }

    func close() {
        popover.performClose(nil)
    }

    func sync() {
        colorView.sync()
    }

    func popoverShouldDetach(_ popover: NSPopover) -> Bool {
        true
    }
}
