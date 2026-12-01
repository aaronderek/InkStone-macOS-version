import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

private struct Check {
    var count = 0
    mutating func test(_ value: Bool, _ label: String) throws {
        if !value { throw InkError(label) }
        count += 1
    }
}
private func rgba(_ e: Engine, _ x: Int, _ y: Int, layer: UUID? = nil) -> [Int] {
    e.gpu.sync()
    guard let t = e.doc.layers[layer ?? e.doc.active]?.tiles[TileKey(x: x / tileSide, y: y / tileSide)] else {
        return [0, 0, 0, 0]
    }
    var v = [UInt8](repeating: 0, count: 4)
    t.getBytes(&v, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
    return v.map(Int.init)
}
private func spot(
    _ e: Engine, _ x: Float, _ y: Float, _ color: Int, _ opacity: Float = 1, _ radius: Float = 12, tool: Tool = .brush,
    pigment: Bool = true
) {
    var s = BrushSettings()
    s.color = InkColor(hex: color)
    s.brush = .hard
    s.opacity = opacity
    s.pigment = pigment
    _ = e.beginStroke(s, tool)
    e.paint([Dab(shape: V4(x, y, radius, 1), dynamics: V4(0, 1, 1, 0))])
    e.endStroke()
}
private func blank(_ g: GPU, _ w: Int = 128, _ h: Int = 96) -> Engine {
    let e = Engine(g, width: w, height: h)
    e.replace(.blank(w, h, paper: false))
    return e
}
private func testEraser(_ gpu: GPU, _ check: inout Check) throws {
    let engine = blank(gpu, 64, 64)
    func erase(_ options: EraserSettings, pressure: Float, count: Int = 1) -> (center: Int, edge: Int) {
        engine.editPixels(fill: InkColor(hex: 0x364d56))
        let settings = options.applying(to: BrushSettings())
        var sampler = StrokeSampler(settings, .eraser)
        let sample = Sample(point: CGPoint(x: 32.5, y: 32.5), pressure: pressure, tilt: .zero, time: 0)
        let dabs = sampler.input(sample)
        engine.beginStroke(settings, .eraser)
        engine.paint(Array(repeating: dabs[0], count: count))
        engine.endStroke()
        return (rgba(engine, 32, 32)[3], rgba(engine, 44, 32)[3])
    }

    var eraser = EraserSettings(size: 48)
    let narrow = erase(eraser, pressure: 0.2)
    eraser.pressureSizeEnabled = false
    let wide = erase(eraser, pressure: 0.2)
    try check.test(narrow.edge == 255 && wide.edge < 20 && narrow.center == wide.center,
                   "大小压感应独立控制擦除宽度")

    eraser.hardness = 0
    let soft = erase(eraser, pressure: 0.2)
    try check.test(soft.edge > wide.edge + 80 && soft.edge < 240 && abs(soft.center - wide.center) <= 1,
                   "0% 硬度应保留柔和边缘和同样的中心擦除量")

    eraser.hardness = 1
    eraser.opacity = 0.73
    let constant = erase(eraser, pressure: 0.25, count: 8)
    eraser.pressureOpacityEnabled = true
    let light = erase(eraser, pressure: 0.25, count: 8)
    let firm = erase(eraser, pressure: 1, count: 8)
    try check.test(abs(constant.center - 69) <= 1 && abs(light.center - 208) <= 1 && firm.center == constant.center,
                   "不透明度压感应以压力限制擦除量，重压应达到设定不透明度")
}
private func fillTestLayer(_ e: Engine, _ id: UUID, _ split: Int) {
    let cb = e.gpu.command()
    for key in keys(in: e.doc.bounds, canvas: e.doc.bounds) {
        let tex = e.gpu.texture()
        e.gpu.fill(tex, key.x < split ? V4(0.82, 0.24, 0.16, 1) : V4(0.12, 0.35, 0.77, 1), cb)
        e.doc.layers[id]!.tiles[key] = tex
    }
    cb.commit()
    e.invalidate()
}
func verifyWillowPigment(_ gpu: GPU) throws {
    let blue = 0x0000ff
    let cases: [(base: Int, baseAlpha: Float, locked: Bool, selection: UInt8, pigment: Bool)] = [
        (0xffff00, 1, false, 255, true), (0xff0000, 1, false, 255, true),
        (0xffff00, 1, false, 255, false), (0xffff00, 0.4, false, 128, true),
        (0xff0000, 0.4, true, 128, true), (0xffff00, 0, false, 255, true),
    ]
    for sample in cases {
        let willow = blank(gpu, 32, 32)
        let brush = blank(gpu, 32, 32)
        for engine in [willow, brush] {
            if sample.baseAlpha > 0 { spot(engine, 16, 16, sample.base, sample.baseAlpha) }
            if sample.locked { engine.toggleLock() }
            if sample.selection < 255 {
                engine.setSelection([UInt8](repeating: sample.selection, count: 32 * 32))
            }
        }
        spot(brush, 16, 16, blue, 0.5, pigment: sample.pigment)
        guard willow.beginWillow(at: CGPoint(x: 4, y: 4), zoom: 1, color: InkColor(hex: blue),
                                 opacity: 0.5, mode: .fill, pigment: sample.pigment) else { throw InkError("柳叶试色未开始") }
        for p in [CGPoint(x: 28, y: 4), CGPoint(x: 28, y: 28), CGPoint(x: 4, y: 28)] {
            willow.willow!.append(p)
        }
        let cb = gpu.command()
        let preview = willow.displayTiles(cb, in: willow.doc.bounds)[TileKey(x: 0, y: 0)]!
        cb.commit()
        cb.waitUntilCompleted()
        let at = (16 * tileSide + 16) * 4
        let visible = gpu.tileData(preview)[at..<at + 4].map(Int.init)
        willow.finishWillow()
        let result = rgba(willow, 16, 16), reference = rgba(brush, 16, 16)
        guard result == reference, visible == result else {
            throw InkError("等覆盖度混色不一致，柳叶 \(result)，画笔 \(reference)，预览 \(visible)")
        }
    }
    print("PASS: willow matches brush RGBA and live preview on yellow, red, translucent and bare layers, RGB, selection and alpha lock")
}

private func testPaint(_ g: GPU, _ c: inout Check) throws {
    let e = blank(g, 520, 240)
    spot(e, 110, 40, 0xffff00)
    spot(e, 110, 40, 0x0000ff, 0.5)
    let green = rgba(e, 110, 40)
    try c.test(green[1] > green[0] + 30 && green[1] > green[2] + 30 && green[3] == 255, "黄蓝中点未呈绿色 \(green)")
    spot(e, 210, 40, 0xff0000)
    spot(e, 210, 40, 0x0000ff, 0.5)
    let violet = rgba(e, 210, 40)
    try c.test(violet[0] > violet[1] + 30 && violet[2] >= violet[0], "红蓝中点未呈紫色 \(violet)")
    print("50% pigment  yellow/blue", green, " red/blue", violet)
    let original = e.doc.active
    e.toggleLock()
    spot(e, 350, 45, 0xffffff)
    try c.test(rgba(e, 350, 45)[3] == 0, "锁定透明像素")
    spot(e, 110, 40, 0xffffff, 1, 4)
    try c.test(rgba(e, 110, 40) == [255, 255, 255, 255], "锁定状态绘制已有颜料")
    e.toggleLock()
    let points = [CGPoint(x: 246, y: 90), CGPoint(x: 270, y: 90), CGPoint(x: 270, y: 120), CGPoint(x: 246, y: 120)]
    e.setSelection(PixelMask.lasso(points, 520, 240))
    spot(e, 256, 106, 0xe04321, 1, 35)
    try c.test(rgba(e, 255, 105) == rgba(e, 256, 105) && rgba(e, 245, 105)[3] == 0, "跨块笔画及套索裁切")
    e.setSelection(nil)
    e.add(.paint)
    let upper = e.doc.active
    spot(e, 255, 106, 0x1122ff, 1, 35)
    e.toggleClip()
    let outside = e.sample(CGPoint(x: 235, y: 106))
    let inside = e.sample(CGPoint(x: 256, y: 106))
    try c.test(outside == nil && inside?.b ?? 0 > 0.95, "剪切蒙版边界")
    e.groupActive()
    let group = e.doc.parent(of: upper)!
    e.moveLayer(original, into: group, at: 0)
    e.attribute(group, "opacity") { $0.opacity = 0.5 }
    let pixels = e.mergedPixels()
    let i = (106 * 520 + 256) * 4
    try c.test((127...128).contains(Int(pixels[i + 3])), "组内剪切和组不透明度")
    e.attribute(group, "hide") { $0.visible = false }
    try c.test(e.sample(CGPoint(x: 256, y: 106)) == nil, "隐藏图层组")
    e.undo()
    try c.test(e.sample(CGPoint(x: 256, y: 106)) != nil, "图层撤销")
    e.selectAlpha(original)
    try c.test(e.mask?.bytes[106 * 520 + 256] == 255 && e.mask?.bytes[106 * 520 + 240] == 0, "载入图层透明度")
    e.setSelection(nil)
    e.active(original)
    let old = e.doc.layers[original]!.tiles
    let oldCount = old.count
    e.duplicate()
    let duplicate = e.doc.active
    spot(e, 80, 170, 0x222222)
    try c.test(rgba(e, 80, 170, layer: original)[3] == 0 && rgba(e, 80, 170, layer: duplicate)[3] > 250, "复制图层后写入隔离")
    e.undo()
    try c.test(e.doc.layers[duplicate]!.tiles.count == oldCount && rgba(e, 80, 170, layer: duplicate)[3] == 0, "像素撤销")
    e.redo()
    try c.test(rgba(e, 80, 170, layer: duplicate)[3] == 255, "像素重做")
    e.removeLayer()
    try c.test(e.doc.layers[duplicate] == nil, "删除图层")
    let groupWithPaper = Engine(g, width: 112, height: 80)
    let paper = groupWithPaper.doc.roots.first!
    groupWithPaper.active(paper)
    groupWithPaper.groupActive()
    groupWithPaper.selectAlpha(groupWithPaper.doc.parent(of: paper)!)
    try c.test(groupWithPaper.mask?.bytes.allSatisfy { $0 == 255 } == true, "纸张在组内时载入整张透明度")
    let fill = blank(g, 96, 75)
    fill.setSelection(
        PixelMask.lasso([CGPoint(x: 3, y: 3), CGPoint(x: 31, y: 3), CGPoint(x: 31, y: 40), CGPoint(x: 3, y: 40)], 96, 75))
    fill.editPixels(fill: InkColor(hex: 0x441199))
    try c.test(rgba(fill, 8, 9) == [68, 17, 153, 255] && rgba(fill, 61, 9)[3] == 0, "选区内前景色填充")
    let merged = Engine(g, width: 431, height: 72)
    let base = merged.doc.active
    spot(merged, 31, 38, 0x449955)
    merged.groupActive()
    let folder = merged.doc.parent(of: base)!
    merged.active(folder)
    merged.add(.paint)
    let hidden = merged.doc.active
    spot(merged, 88, 40, 0x9900ff)
    merged.attribute(hidden, "隐藏") { $0.visible = false }
    let rendered = merged.mergedPixels()
    merged.mergeVisible()
    try c.test(
        merged.mergedPixels() == rendered && merged.doc.layers[hidden] != nil
            && merged.doc.layers[merged.doc.active]?.info.kind == .paint, "合并可见图层并保留隐藏分支")
    merged.undo()
    merged.active(folder)
    merged.mergeGroup()
    try c.test(merged.mergedPixels() == rendered && merged.doc.layers[folder]?.info.kind == .paint, "合并图层组")
    let linear = blank(g)
    spot(linear, 20, 20, 0xff0000)
    spot(linear, 20, 20, 0x0000ff, 0.5, 12, pigment: false)
    let rgb = rgba(linear, 20, 20)
    try c.test(abs(rgb[0] - 128) <= 1 && abs(rgb[2] - 128) <= 1, "普通 RGB 对照")
    linear.add(.paint)
    spot(linear, 20, 20, 0x80ff80)
    linear.attribute(linear.doc.active, "multiply") { $0.blend = .multiply }
    let m = linear.sample(CGPoint(x: 20, y: 20))!
    try c.test(m.r < 0.27 && m.b < 0.27 && m.g == 0, "正片叠底")
}
private func testBrushes(_ g: GPU, _ c: inout Check) throws {
    func trace(_ rate: Int, _ brush: Brush) -> [UInt8] {
        let e = blank(g, 384, 112)
        var s = BrushSettings()
        s.brush = brush
        s.size = brush == .pencil ? 18 : 36
        s.color = InkColor(hex: 0xffffff)
        _ = e.beginStroke(s, .brush, grainSeed: 9129)
        var path = StrokeSampler(s, .brush)
        var all = [Dab]()
        for i in 0...rate {
            let t = Double(i) / Double(rate)
            let p = Sample(
                point: CGPoint(x: 20 + 338 * t, y: 55 + 20 * sin(t * 2 * Double.pi)),
                pressure: Float(.pi * 0.02) + Float(sin(t * Double.pi)) * 0.9, tilt: V2(0.25, 0.18), time: t)
            all.append(contentsOf: path.input(p))
            if all.count >= 23 {
                e.paint(all)
                all = []
            }
        }
        e.paint(all)
        e.endStroke()
        return e.mergedPixels()
    }
    var totals = [Int]()
    for brush in Brush.allCases {
        let slow = trace(30, brush)
        let fast = trace(120, brush)
        func mass(_ pixels: [UInt8]) -> Int { stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) } }
        let a = mass(slow)
        let b = mass(fast)
        print("brush", brush.title, "30/120 Hz deposited alpha", a, b)
        try c.test(a > 5000 && b > 5000, "笔刷未出墨 " + brush.title)
        try c.test(abs(Double(a - b)) / Double(max(a, b)) < 0.12, "输入频率改变笔刷浓度 " + brush.title)
        totals.append(b)
    }
    try c.test(Set(totals).count == 5, "五款笔刷应有不同笔触")
    let e = blank(g)
    var s = BrushSettings()
    s.brush = .air
    s.size = 50
    let q = Sample(point: CGPoint(x: 50, y: 45), pressure: 0.7, tilt: .zero, time: 0)
    var p = StrokeSampler(s, .brush)
    _ = e.beginStroke(s, .brush)
    e.paint(p.input(q))
    let first = rgba(e, 50, 45)[3]
    e.paint((0..<40).flatMap { _ in p.airHold(q, elapsed: 0.02) })
    e.endStroke()
    try c.test(rgba(e, 50, 45)[3] > first + 80, "喷枪静止积色")
}
private func testAirbrushModernization(_ g: GPU, _ c: inout Check) throws {
    // 1. Default airbrush disables pressureSizeEnabled and preserves constant radius across pressures.
    let airDefault = BrushProfile.defaultProfile(for: .air)
    try c.test(!airDefault.pressureSizeEnabled, "现代喷枪默认应关闭压感控制大小")
    var sRadius = BrushSettings()
    sRadius.brush = .air
    sRadius.size = 128
    var loSampler = StrokeSampler(sRadius, .brush)
    var hiSampler = StrokeSampler(sRadius, .brush)
    let loDab = loSampler.input(Sample(point: CGPoint(x: 64, y: 64), pressure: 0.15, tilt: .zero, time: 0)).first!
    let hiDab = hiSampler.input(Sample(point: CGPoint(x: 64, y: 64), pressure: 1.0, tilt: .zero, time: 0)).first!
    try c.test(abs(loDab.shape.z - hiDab.shape.z) < 0.01 && abs(loDab.shape.z - 64) < 0.01,
               "喷枪默认压感下应保持恒定笔尖半径")

    // 2. Speed invariance: fast (0.15s) vs slow (2.0s) straight stroke at flow 0.35 and 1.0.
    func straightMass(flow: Float, duration: Double) -> Int {
        let e = blank(g, 512, 160)
        var s = BrushSettings()
        s.brush = .air
        s.size = 80
        s.color = InkColor(hex: 0xffffff)
        s.pigment = false
        s.profile.flow = flow
        _ = e.beginStroke(s, .brush)
        var sampler = StrokeSampler(s, .brush)
        var all = [Dab]()
        for i in 0...60 {
            let t = Double(i) / 60.0
            all.append(contentsOf: sampler.input(Sample(
                point: CGPoint(x: 60 + 392 * t, y: 80),
                pressure: 0.85,
                tilt: .zero,
                time: t * duration
            )))
        }
        all.append(contentsOf: sampler.finish())
        e.paint(all)
        e.endStroke()
        let pixels = e.mergedPixels()
        return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
    }
    for flow: Float in [0.35, 1.0] {
        let fast = straightMass(flow: flow, duration: 0.15)
        let slow = straightMass(flow: flow, duration: 2.0)
        let diff = abs(Double(fast - slow)) / Double(max(1, max(fast, slow)))
        try c.test(fast > 10_000 && diff < 0.02,
                   "喷枪行笔速度应保持浓度一致 (flow=\(flow), fast=\(fast), slow=\(slow))")
    }

    // 3. Zig-zag uniformity: straight midpoint saturates at flow=100% and corner does not form a dark blob.
    do {
        let e = blank(g, 900, 600)
        var s = BrushSettings()
        s.brush = .air
        s.size = 160
        s.opacity = 1.0
        s.pigment = false
        s.color = InkColor(hex: 0x000000)
        s.profile.flow = 1.0
        let vertices = [
            CGPoint(x: 150, y: 450),
            CGPoint(x: 320, y: 150),
            CGPoint(x: 490, y: 450),
            CGPoint(x: 660, y: 150),
        ]
        _ = e.beginStroke(s, .brush)
        var sampler = StrokeSampler(s, .brush)
        var dabs = [Dab]()
        var time = 0.0
        for leg in 0..<(vertices.count - 1) {
            let a = vertices[leg], b = vertices[leg + 1]
            let steps = 24
            for i in (leg == 0 ? 0 : 1)...steps {
                let t = Double(i) / Double(steps)
                let pt = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                time += 0.012
                dabs.append(contentsOf: sampler.input(Sample(point: pt, pressure: 1.0, tilt: .zero, time: time)))
            }
        }
        dabs.append(contentsOf: sampler.finish())
        e.paint(dabs)
        e.endStroke()
        let straightMid = rgba(e, 235, 300)[3]
        let cornerMid = rgba(e, 320, 150)[3]
        try c.test(straightMid >= 245 && abs(cornerMid - straightMid) <= 10,
                   "喷枪折返直段应饱满且拐角不结黑坨 straight=\(straightMid) corner=\(cornerMid)")
    }

    // 4. Spacing invariance at flow=0.35 across spacing 0.05, 0.10, 0.20.
    func spacingCenterAlpha(_ spacing: Float) -> Int {
        let e = blank(g, 420, 160)
        var s = BrushSettings()
        s.brush = .air
        s.size = 100
        s.color = InkColor(hex: 0x111111)
        s.pigment = false
        s.profile.flow = 0.35
        s.profile.spacing = spacing
        _ = e.beginStroke(s, .brush)
        var sampler = StrokeSampler(s, .brush)
        var dabs = [Dab]()
        for i in 0...50 {
            let t = Double(i) / 50.0
            dabs.append(contentsOf: sampler.input(Sample(
                point: CGPoint(x: 40 + 340 * t, y: 80),
                pressure: 1.0,
                tilt: .zero,
                time: t * 0.5
            )))
        }
        dabs.append(contentsOf: sampler.finish())
        e.paint(dabs)
        e.endStroke()
        return rgba(e, 210, 80)[3]
    }
    let a05 = spacingCenterAlpha(0.05)
    let a10 = spacingCenterAlpha(0.10)
    let a20 = spacingCenterAlpha(0.20)
    try c.test(abs(a05 - a10) <= 4 && abs(a10 - a20) <= 4 && abs(a05 - a20) <= 4,
               "喷枪改变间距应保持中心浓度一致 (0.05=\(a05), 0.10=\(a10), 0.20=\(a20))")

    // 5. flowPressureMin & flowPressureCurve honored by airbrush.
    do {
        var sLowMin = BrushSettings()
        sLowMin.brush = .air
        sLowMin.profile.flow = 0.5
        sLowMin.profile.flowPressureMin = 0.12
        sLowMin.profile.flowPressureCurve = 1.15
        var sHighMin = sLowMin
        sHighMin.profile.flowPressureMin = 0.60
        var lowMinSampler = StrokeSampler(sLowMin, .brush)
        var highMinSampler = StrokeSampler(sHighMin, .brush)
        let dLow = lowMinSampler.input(Sample(point: CGPoint(x: 50, y: 50), pressure: 0.15, tilt: .zero, time: 0)).first!
        let dHigh = highMinSampler.input(Sample(point: CGPoint(x: 50, y: 50), pressure: 0.15, tilt: .zero, time: 0)).first!
        try c.test(dHigh.dynamics.z > dLow.dynamics.z * 2.5,
                   "喷枪应响应最小流量与流量曲线设置 low=\(dLow.dynamics.z) high=\(dHigh.dynamics.z)")
    }

    // 6. airHold time-step invariance: 40 x 0.02s vs 16 x 0.05s.
    func holdCenter(count: Int, dt: Double) -> Int {
        let e = blank(g, 128, 128)
        var s = BrushSettings()
        s.brush = .air
        s.size = 64
        s.color = InkColor(hex: 0x000000)
        s.pigment = false
        let q = Sample(point: CGPoint(x: 64, y: 64), pressure: 0.7, tilt: .zero, time: 0)
        var sampler = StrokeSampler(s, .brush)
        _ = e.beginStroke(s, .brush)
        e.paint(sampler.input(q))
        e.paint((0..<count).flatMap { _ in sampler.airHold(q, elapsed: dt) })
        e.endStroke()
        return rgba(e, 64, 64)[3]
    }
    let hold20ms = holdCenter(count: 40, dt: 0.02)
    let hold50ms = holdCenter(count: 16, dt: 0.05)
    try c.test(abs(hold20ms - hold50ms) <= 2,
               "喷枪静止积色应时间步长无关 (40x20ms=\(hold20ms), 16x50ms=\(hold50ms))")

    // 7. Bell falloff & 8-bit anti-banding dithering on single soft dab.
    do {
        let e = blank(g, 400, 400)
        var s = BrushSettings()
        s.brush = .air
        s.size = 256
        s.color = InkColor(hex: 0x000000)
        s.pigment = false
        s.profile.hardness = 0.0
        s.profile.flow = 1.0
        _ = e.beginStroke(s, .brush)
        e.paint([Dab(shape: V4(200.5, 200.5, 128, 1), dynamics: V4(0, 1, 1, 0))])
        e.endStroke()
        let halfRadiusAlpha = rgba(e, 264, 200)[3]
        try c.test((126...140).contains(halfRadiusAlpha),
                   "软笔尖 n=0.5 处应更饱满 alpha=\(halfRadiusAlpha)")

        let pixels = e.mergedPixels()
        let ringOffsets: [(Int, Int)] = [(65, 0), (63, 16), (60, 25), (56, 33), (52, 39)]
        var ringAlphas: [Int] = []
        for (ox, oy) in ringOffsets {
            for (sx, sy) in [(1, 1), (1, -1), (-1, 1), (-1, -1)] {
                let coords = oy == 0 ? [(200 + sx * ox, 200)] : [(200 + sx * ox, 200 + sy * oy), (200 + sx * oy, 200 + sy * ox)]
                for (px, py) in coords {
                    ringAlphas.append(Int(pixels[(py * 400 + px) * 4 + 3]))
                }
            }
        }
        let unique = Set(ringAlphas)
        let span = (ringAlphas.max() ?? 0) - (ringAlphas.min() ?? 0)
        try c.test(unique.count > 1 && span == 1,
                   "软笔尖边缘应启用 ±0.5 LSB 抗断层抖动 ring=\(unique.sorted())")
    }
}
private func testBrushParameters(_ g: GPU, _ c: inout Check) throws {
    // 1. Dual pressure toggles (size & flow)
    var sNoSize = BrushSettings()
    sNoSize.brush = .hard
    sNoSize.size = 40
    sNoSize.profile.pressureSizeEnabled = false
    sNoSize.profile.sizePressureMin = 0.2
    sNoSize.profile.pressureFlowEnabled = false
    sNoSize.profile.flowPressureMin = 0.1
    var samplerNoSize = StrokeSampler(sNoSize, .brush)
    let lowNoSize = samplerNoSize.input(Sample(point: CGPoint(x: 40, y: 40), pressure: 0.1, tilt: .zero, time: 0)).first!
    var samplerNoSizeHi = StrokeSampler(sNoSize, .brush)
    let hiNoSize = samplerNoSizeHi.input(Sample(point: CGPoint(x: 40, y: 40), pressure: 1.0, tilt: .zero, time: 0)).first!
    try c.test(
        abs(lowNoSize.shape.z - hiNoSize.shape.z) < 0.01 && abs(lowNoSize.dynamics.z - hiNoSize.dynamics.z) < 0.01,
        "关闭压感大小与流量时大小与流量应恒定")

    var sWithPressure = sNoSize
    sWithPressure.profile.pressureSizeEnabled = true
    sWithPressure.profile.sizePressureMin = 0.25
    sWithPressure.profile.sizePressureCurve = 1.0
    sWithPressure.profile.pressureFlowEnabled = true
    sWithPressure.profile.flowPressureMin = 0.15
    sWithPressure.profile.flowPressureCurve = 1.0
    var samplerLo = StrokeSampler(sWithPressure, .brush)
    let dabLo = samplerLo.input(Sample(point: CGPoint(x: 40, y: 40), pressure: 0.1, tilt: .zero, time: 0)).first!
    var samplerHi = StrokeSampler(sWithPressure, .brush)
    let dabHi = samplerHi.input(Sample(point: CGPoint(x: 40, y: 40), pressure: 1.0, tilt: .zero, time: 0)).first!
    try c.test(
        dabLo.shape.z < dabHi.shape.z * 0.4 && abs(dabLo.shape.z - 20 * 0.325) < 0.2,
        "开启压感控制大小应按最小大小与曲线缩放 \(dabLo.shape.z) vs \(dabHi.shape.z)")
    try c.test(
        dabLo.dynamics.z < dabHi.dynamics.z * 0.35,
        "开启压感控制流量应按最小流量与曲线缩放 \(dabLo.dynamics.z) vs \(dabHi.dynamics.z)")

    // Verify rendered pixel extent reflects pressureSizeEnabled toggle
    let eToggle = blank(g, 160, 96)
    var sRender = BrushSettings()
    sRender.brush = .hard
    sRender.size = 40
    sRender.color = InkColor(hex: 0xff2200)
    sRender.pigment = false
    sRender.profile.pressureSizeEnabled = false
    sRender.profile.sizePressureMin = 0.2
    _ = eToggle.beginStroke(sRender, .brush)
    var sr = StrokeSampler(sRender, .brush)
    eToggle.paint(sr.input(Sample(point: CGPoint(x: 40, y: 48), pressure: 0.08, tilt: .zero, time: 0)))
    eToggle.endStroke()
    try c.test(rgba(eToggle, 56, 48)[3] > 200, "关闭压感大小时低压仍保持完整笔尖直径")

    // 2. Brush tip hardness (0.0 soft vs 1.0 hard falloff)
    let eHard = blank(g, 160, 120)
    var sHard = BrushSettings()
    sHard.brush = .hard
    sHard.color = InkColor(hex: 0xffffff)
    sHard.pigment = false
    sHard.profile.tipShape = .round
    sHard.profile.hardness = 1.0
    sHard.profile.flow = 1.0
    _ = eHard.beginStroke(sHard, .brush)
    eHard.paint([Dab(shape: V4(45, 60, 30, 1), dynamics: V4(0, 1, 1, 1))])
    eHard.endStroke()

    sHard.profile.hardness = 0.0
    _ = eHard.beginStroke(sHard, .brush)
    eHard.paint([Dab(shape: V4(115, 60, 30, 1), dynamics: V4(0, 1, 1, 0))])
    eHard.endStroke()

    let hardCenter = rgba(eHard, 45, 60)[3]
    let hardEdge = rgba(eHard, 66, 60)[3]  // r*0.7 = 21px from center
    let softCenter = rgba(eHard, 115, 60)[3]
    let softEdge = rgba(eHard, 136, 60)[3]  // r*0.7 = 21px from center
    try c.test(
        hardCenter == 255 && hardEdge > 240 && softCenter > 220 && softEdge < 70,
        "硬度 1.0 vs 0.0 边缘衰减不一致 hard=(\(hardCenter),\(hardEdge)) soft=(\(softCenter),\(softEdge))")

    // 3. Roundness + angle anisotropy
    let eAniso = blank(g, 220, 120)
    var sAniso = BrushSettings()
    sAniso.brush = .hard
    sAniso.color = InkColor(hex: 0x3366ff)
    sAniso.pigment = false
    sAniso.profile.tipShape = .round
    sAniso.profile.hardness = 1.0
    sAniso.profile.roundness = 0.30
    sAniso.profile.angle = 0
    _ = eAniso.beginStroke(sAniso, .brush)
    eAniso.paint([Dab(shape: V4(55, 60, 36, 1), dynamics: V4(0, 0.30, 1, 1))])
    eAniso.endStroke()

    sAniso.profile.angle = 90
    _ = eAniso.beginStroke(sAniso, .brush)
    eAniso.paint([Dab(shape: V4(165, 60, 36, 1), dynamics: V4(.pi / 2, 0.30, 1, 1))])
    eAniso.endStroke()

    try c.test(
        rgba(eAniso, 80, 60)[3] > 200 && rgba(eAniso, 55, 85)[3] == 0,
        "圆度 0.3 / 0° 应呈水平扁平")
    try c.test(
        rgba(eAniso, 165, 85)[3] > 200 && rgba(eAniso, 190, 60)[3] == 0,
        "圆度 0.3 / 90° 应呈垂直扁平")

    // 4. Flat vs Round tip shape at diagonal corner (0.76r, 0.76r)
    let eShape = blank(g, 220, 120)
    var sShape = BrushSettings()
    sShape.brush = .hard
    sShape.color = InkColor(hex: 0x22cc88)
    sShape.pigment = false
    sShape.profile.tipShape = .round
    sShape.profile.hardness = 1.0
    _ = eShape.beginStroke(sShape, .brush)
    eShape.paint([Dab(shape: V4(55, 60, 36, 1), dynamics: V4(0, 1, 1, 1))])
    eShape.endStroke()

    sShape.profile.tipShape = .flat
    _ = eShape.beginStroke(sShape, .brush)
    eShape.paint([Dab(shape: V4(165, 60, 36, 1), dynamics: V4(0, 1, 1, 1))])
    eShape.endStroke()

    let roundCorner = rgba(eShape, 55 + 27, 60 + 27)[3]  // ~0.75r diagonal -> outside circle
    let flatCorner = rgba(eShape, 165 + 27, 60 + 27)[3]  // inside rounded-square flat tip
    try c.test(
        roundCorner == 0 && flatCorner > 200,
        "扁平笔尖与圆形笔尖对角覆盖应区分 round=\(roundCorner) flat=\(flatCorner)")
}
private func testPaintTips(_ g: GPU, _ c: inout Check) throws {
    let width = 544, height = 150
    func bristle(_ pressure: Float, seed: UInt32, batch: Int, tilt: V2 = .zero) -> [UInt8] {
        let e = blank(g, width, height)
        var s = BrushSettings()
        s.brush = .bristle
        s.size = 116
        s.pigment = false
        _ = e.beginStroke(s, .brush, grainSeed: seed)
        var sampler = StrokeSampler(s, .brush)
        let dabs = (0...96).flatMap { i in
            sampler.input(Sample(point: CGPoint(x: 52 + i * 4, y: 74), pressure: pressure, tilt: tilt,
                                 time: Double(i) / 120))
        } + sampler.finish()
        for first in stride(from: 0, to: dabs.count, by: batch) {
            e.paint(Array(dabs[first..<min(dabs.count, first + batch)]))
        }
        e.endStroke()
        let pixels = e.mergedPixels()
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }
    let seed: UInt32 = 0xb4394d17
    let light = bristle(0.25, seed: seed, batch: 17)
    let firm = bristle(0.94, seed: seed, batch: 17)
    let rebatch = bristle(0.94, seed: seed, batch: 64)
    let other = bristle(0.94, seed: 0x982a2810, batch: 64)
    let totals = [light, firm].map { $0.reduce(0) { $0 + Int($1) } }
    try c.test(totals[0] > 0 && totals[1] > 2 * totals[0], "鬃毛轻压露底，重压时毛束展开并填充更多")
    try c.test(zip(firm, rebatch).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 }, "鬃毛纹理相位应连续跨越批次与瓦片")
    try c.test(zip(firm, other).filter { abs(Int($0.0) - Int($0.1)) > 12 }.count > 1000, "不同笔划不应复用同一组鬃毛纹理")
    let longitudinalVariation = (56..<92).map { y -> Int in
        let row = firm[y * width + 100..<y * width + 410]
        return Int(row.max() ?? 0) - Int(row.min() ?? 0)
    }
    try c.test(longitudinalVariation.filter { $0 > 22 }.count >= 6, "直线中的毛束也应有弯曲和局部断续")
    let side = bristle(0.64, seed: seed, batch: 17, tilt: V2(0, 0.65))
    var alongContrast = 0, acrossContrast = 0
    for y in 38..<110 {
        for x in 100..<410 {
            let i = y * width + x
            let alpha = Int(side[i])
            alongContrast += abs(alpha - Int(side[i + 1]))
            acrossContrast += abs(alpha - Int(side[i + width]))
        }
    }
    try c.test(alongContrast * 2 < acrossContrast, "侧锋发散的毛束纹理应保持行笔方向")

    let triangle = blank(g, 220, 160)
    var s = BrushSettings()
    s.brush = .nineteen
    s.pigment = false
    let radius: Float = 90
    let aspect = s.profile.roundness
    try c.test(s.profile.tipShape == .obtuseTriangle && aspect < 0.6, "19 号应默认使用扁钝三角笔尖")
    _ = triangle.beginStroke(s, .brush)
    triangle.paint([Dab(shape: V4(112, 76, radius, 1), dynamics: V4(0, aspect, 1, 1))])
    triangle.endStroke()
    let pixels = triangle.mergedPixels()
    let outline = BrushTipShape.obtuseTriangleOutline(radius: CGFloat(radius), aspect: CGFloat(aspect))
    var mismatch = 0
    for y in 40..<111 {
        for x in 25..<199 {
            let p = CGPoint(x: Double(x) + 0.5 - 112, y: Double(y) + 0.5 - 76)
            if (pixels[(y * 220 + x) * 4 + 3] >= 128) != outline.contains(p) { mismatch += 1 }
        }
    }
    try c.test(mismatch < 40, "19 号 Metal 轮廓应与光标和角度罗盘吻合，差异像素 \(mismatch)")
    try c.test(pixels[(50 * 220 + 132) * 4 + 3] > 200 && pixels[(50 * 220 + 92) * 4 + 3] == 0,
               "19 号低钝三角的顶端应偏在一侧")

    let fine = blank(g, 128, 24)
    s.size = 1
    var sampler = StrokeSampler(s, .brush)
    _ = fine.beginStroke(s, .brush)
    let dabs = (8...120).flatMap { x in
        sampler.input(Sample(point: CGPoint(x: x, y: 12), pressure: 0.45, tilt: .zero, time: Double(x) / 120))
    } + sampler.finish()
    fine.paint(dabs)
    fine.endStroke()
    let finePixels = fine.mergedPixels()
    try c.test((20..<108).allSatisfy { x in
        max(finePixels[(11 * 128 + x) * 4 + 3], finePixels[(12 * 128 + x) * 4 + 3]) > 8
    }, "1 px 钝三角划在两行像素之间时应连续出墨")
}

private func testBrushDirection(_ g: GPU, _ c: inout Check) throws {
    var settings = BrushSettings()
    settings.size = 96
    settings.pigment = false
    settings.profile.tipShape = .flat
    settings.profile.roundness = 0.18
    settings.profile.angle = 0
    settings.profile.followDirection = true

    func sample(_ x: Int, _ y: Int, _ frame: Int, tilt: V2) -> Sample {
        Sample(point: CGPoint(x: x, y: y), pressure: 1, tilt: tilt, time: Double(frame) / 120)
    }
    for tiltEnabled in [false, true] {
        settings.profile.tiltEnabled = tiltEnabled
        var sampler = StrokeSampler(settings, .brush)
        let tilt: V2 = V2(0.04, 0)
        let vertical = (0...12).flatMap { i in sampler.input(sample(80, 80 + i * 2, i, tilt: tilt)) }
        let horizontal = (1...12).flatMap { i in sampler.input(sample(80 + i * 2, 104, 12 + i, tilt: tilt)) }
        try c.test(
            vertical.first?.shape.y == 80 && vertical.count > 1 && vertical.allSatisfy { abs($0.dynamics.x - .pi / 2) < 0.001 },
            "18% 扁平笔尖应从起笔跟随竖向，倾角感应为 \(tiltEnabled)")
        try c.test(!horizontal.isEmpty && horizontal.allSatisfy { abs($0.dynamics.x) < 0.001 }, "扁平笔尖应跟随转角后的横向")

        let e = blank(g, 160, 160)
        _ = e.beginStroke(settings, .brush)
        e.paint(vertical)
        e.endStroke()
        try c.test(rgba(e, 80, 60)[3] > 30 && rgba(e, 100, 80)[3] == 0, "Metal 应将扁平起笔的长轴旋转到笔向")
    }

    settings.profile.tiltEnabled = false
    let horizontalTilt = V2(0.5, 0)
    let verticalTilt = V2(0, 0.5)
    var tiltSampler = StrokeSampler(settings, .brush)
    let horizontalTip = tiltSampler.input(sample(80, 64, 0, tilt: horizontalTilt))
    let rotatedTip = tiltSampler.input(sample(80, 64, 1, tilt: verticalTilt))
    let verticalTip = tiltSampler.input(sample(144, 64, 2, tilt: verticalTilt))
    try c.test(
        horizontalTip.count == 1 && abs(horizontalTip[0].dynamics.x) < 0.001 && rotatedTip.isEmpty
            && abs((verticalTip.last?.dynamics.x ?? 0) - .pi / 2) < 0.001,
        "跟随笔向应独立读取倾斜朝向，并把转笔后的朝向用于笔印")
    let eTilt = blank(g, 180, 160)
    _ = eTilt.beginStroke(settings, .brush)
    eTilt.paint(horizontalTip + verticalTip)
    eTilt.endStroke()
    try c.test(
        rgba(eTilt, 104, 64)[3] > 30 && rgba(eTilt, 155, 64)[3] == 0 && rgba(eTilt, 138, 90)[3] > 30,
        "Metal 应在同一笔内分别画出横向和竖向的扁平笔印")

    settings.profile.angle = 30
    let start = sample(80, 80, 0, tilt: .zero)
    var sampler = StrokeSampler(settings, .brush)
    let down = sampler.input(start)
    let diagonal = sampler.input(sample(78, 78, 1, tilt: start.tilt))
    try c.test(
        down.isEmpty && diagonal.count == 1 && abs(diagonal[0].dynamics.x - (-105 * .pi / 180)) < 0.001,
        "短笔画起笔应采用实际笔向并叠加 30° 偏移")

    var tap = StrokeSampler(settings, .brush)
    _ = tap.input(start)
    _ = tap.input(sample(80, 80, 1, tilt: start.tilt))
    let dot = tap.finish()
    try c.test(dot.count == 1 && abs(dot[0].dynamics.x - .pi / 6) < 0.001 && tap.finish().isEmpty, "静止点按应只留下一个设定角度的笔印")

    settings.profile.followDirection = false
    settings.profile.tiltEnabled = true
    var tilted = StrokeSampler(settings, .brush)
    let tiltDab = tilted.input(sample(80, 80, 0, tilt: verticalTilt))
    try c.test(tiltDab.count == 1 && abs(tiltDab[0].dynamics.x - 2 * .pi / 3) < 0.001, "关闭跟随笔向后倾角可决定笔尖朝向")
    settings.profile.tiltEnabled = false
    var fixed = StrokeSampler(settings, .brush)
    let fixedDabs = fixed.input(start) + fixed.input(sample(80, 120, 1, tilt: start.tilt))
    try c.test(fixedDabs.count > 1 && fixedDabs.allSatisfy { abs($0.dynamics.x - .pi / 6) < 0.001 }, "关闭跟随和倾角后应保持设定角度")

    settings.brush = .air
    settings.profile.followDirection = true
    var air = StrokeSampler(settings, .brush)
    _ = air.input(start)
    let held = air.airHold(start, elapsed: 0.02)
    try c.test(held.count == 2 && held.allSatisfy { $0.dynamics.z > 0 } && air.finish().isEmpty, "跟随笔向的喷枪静止时应保留起笔并积色")
}
private func testCharcoal(_ g: GPU, _ c: inout Check) throws {
    let e = blank(g, 520, 128)
    var s = BrushSettings()
    s.brush = .nineteen
    s.size = 88
    s.profile.tipShape = .grain
    s.profile.grain.intensity = 1
    s.color = InkColor(hex: 0x111111)
    let dab = Dab(shape: V4(256, 64, 44, 0.55), dynamics: V4(0, 1, 0.48, 1))

    func stamp(_ seed: UInt32, _ dabs: [Dab], split: Int? = nil) -> [UInt8] {
        e.replace(.blank(520, 128, paper: false))
        _ = e.beginStroke(s, .brush, grainSeed: seed)
        if let split {
            e.paint(Array(dabs.prefix(split)))
            e.paint(Array(dabs.dropFirst(split)))
        } else {
            e.paint(dabs)
        }
        e.endStroke()
        return e.mergedPixels()
    }

    let region = (50..<78).flatMap { y in (242..<270).map { x in (y * 520 + x) * 4 + 3 } }
    let one = stamp(543923, [dab])
    let otherStroke = stamp(782321, [dab])
    let two = stamp(543923, [dab, dab])
    let split = stamp(543923, [dab, dab], split: 1)
    let changedBetweenStrokes = region.filter { abs(Int(one[$0]) - Int(otherStroke[$0])) > 8 }.count
    let changedBetweenDabs = region.filter { i in
        let a = Double(one[i]) / 255
        let fixedGrainAlpha = Int(((1 - (1 - a) * (1 - a)) * 255).rounded())
        return abs(Int(two[i]) - fixedGrainAlpha) > 8
    }.count
    try c.test(changedBetweenStrokes > region.count / 3, "炭笔同位落笔应产生不同颗粒")
    try c.test(changedBetweenDabs > region.count / 3, "同一笔内相邻笔尖印记应产生不同颗粒")
    try c.test(zip(two, split).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "炭笔跨画面分块不应随提交批次改变")
    try c.test(one == stamp(543923, [dab]), "固定种子的炭笔预览应可重现")

    e.replace(.blank(520, 128, paper: false))
    s.opacity = 0.6
    func pass(_ seed: UInt32) {
        var sampler = StrokeSampler(s, .brush)
        _ = e.beginStroke(s, .brush, grainSeed: seed)
        for i in 0...40 {
            e.paint(sampler.input(Sample(point: CGPoint(x: 168 + i * 5, y: 64), pressure: 1, tilt: .zero, time: Double(i) / 100)))
        }
        e.endStroke()
    }
    pass(231143)
    let first = e.mergedPixels()
    try c.test(region.allSatisfy { first[$0] <= 153 }, "炭笔仍应遵循整笔不透明度上限")
    s.opacity = 1
    for seed in [278195, 312565, 913465, 461682, 752916, 666391] as [UInt32] { pass(seed) }
    let layered = e.mergedPixels()
    let fullyCovered = region.filter { layered[$0] >= 254 }.count
    print("Charcoal 7 passes across tile boundary: \(fullyCovered)/\(region.count) pixels at 254–255 alpha")
    try c.test(fullyCovered > region.count * 98 / 100, "炭笔叠画应填满颗粒间隙")
    e.undo()
    e.redo()
    try c.test(e.mergedPixels() == layered, "炭笔撤销重做不应重新随机化")

    // In a light overlapping stroke, the paper controls where pigment gathers across stroke seeds.
    s.profile.grain.size = 4
    let broadDab = Dab(shape: V4(256, 64, 88, 0.32), dynamics: V4(0, 1, 0.32, 1))
    let overlapping = Array(repeating: broadDab, count: 12)
    let coarse = stamp(34241, overlapping), reseeded = stamp(67901, overlapping)
    let ordered = region.sorted { coarse[$0] < coarse[$1] }
    let quartile = ordered.count / 4
    let light = ordered.prefix(quartile).reduce(0) { $0 + Int(reseeded[$1]) }
    let dark = ordered.suffix(quartile).reduce(0) { $0 + Int(reseeded[$1]) }
    try c.test(dark - light > quartile * 48, "轻压笔尖印记叠加后，改变粉粒种子仍应保留画布纸纹")
}
private func testMagicWand(_ g: GPU, _ c: inout Check) throws {
    // 1. Contiguous vs non-contiguous & activeLayerPixels vs mergedPixels
    let e = blank(g, 160, 120)
    let baseLayer = e.doc.active
    let redRectA = PixelMask.lasso(
        [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 50), CGPoint(x: 10, y: 50)], 160, 120)
    e.setSelection(redRectA)
    e.editPixels(fill: InkColor(hex: 0xe03020))
    let redRectB = PixelMask.lasso(
        [CGPoint(x: 90, y: 10), CGPoint(x: 130, y: 10), CGPoint(x: 130, y: 50), CGPoint(x: 90, y: 50)], 160, 120)
    e.setSelection(redRectB)
    e.editPixels(fill: InkColor(hex: 0xe03020))
    e.setSelection(nil)

    e.add(.paint)
    let blueOverlay = PixelMask.lasso(
        [CGPoint(x: 30, y: 20), CGPoint(x: 60, y: 20), CGPoint(x: 60, y: 60), CGPoint(x: 30, y: 60)], 160, 120)
    e.setSelection(blueOverlay)
    e.editPixels(fill: InkColor(hex: 0x2060e0))
    e.setSelection(nil)

    let mergedPx = e.wandSourcePixels(sampleAllLayers: true)
    e.active(baseLayer)
    let activePx = e.wandSourcePixels(sampleAllLayers: false)

    let contigMask = PixelMask.wand(
        activePx, 160, 120, 20, 30,
        options: WandOptions(tolerance: 12, contiguous: true, sampleAllLayers: false, antiAlias: false))
    try c.test(contigMask[30 * 160 + 20] == 255 && contigMask[30 * 160 + 110] == 0, "魔棒连续模式仅选连通区域")

    let globalMask = PixelMask.wand(
        activePx, 160, 120, 20, 30,
        options: WandOptions(tolerance: 12, contiguous: false, sampleAllLayers: false, antiAlias: false))
    try c.test(globalMask[30 * 160 + 20] == 255 && globalMask[30 * 160 + 110] == 255, "魔棒非连续模式应选全部同色区域")

    let sampleAllMask = PixelMask.wand(
        mergedPx, 160, 120, 20, 30,
        options: WandOptions(tolerance: 12, contiguous: true, sampleAllLayers: true, antiAlias: false))
    let activeOnlyMask = PixelMask.wand(
        activePx, 160, 120, 20, 30,
        options: WandOptions(tolerance: 12, contiguous: true, sampleAllLayers: false, antiAlias: false))
    try c.test(
        sampleAllMask[30 * 160 + 40] == 0 && activeOnlyMask[30 * 160 + 40] == 255,
        "魔棒所有图层采样 vs 仅当前图层采样")

    // 2. Anti-aliased edge coverage (0 < v < 255)
    let eAA = blank(g, 128, 128)
    var sSoft = BrushSettings()
    sSoft.brush = .hard
    sSoft.color = InkColor(hex: 0x33aa66)
    sSoft.pigment = false
    sSoft.profile.hardness = 0.5
    _ = eAA.beginStroke(sSoft, .brush)
    eAA.paint([Dab(shape: V4(64, 64, 28, 1), dynamics: V4(0, 1, 1, 0.5))])
    eAA.endStroke()
    let aaSrc = eAA.mergedPixels()
    let binaryMask = PixelMask.wand(
        aaSrc, 128, 128, 64, 64,
        options: WandOptions(tolerance: 24, contiguous: true, sampleAllLayers: true, antiAlias: false))
    let aaMask = PixelMask.wand(
        aaSrc, 128, 128, 64, 64,
        options: WandOptions(tolerance: 24, contiguous: true, sampleAllLayers: true, antiAlias: true))
    try c.test(binaryMask.allSatisfy { $0 == 0 || $0 == 255 }, "关闭抗锯齿时魔棒选区应为二值掩膜")
    try c.test(aaMask.contains { $0 > 0 && $0 < 255 }, "开启抗锯齿时魔棒边缘应包含半透明覆盖")

    // 3. PixelMask.expand (dilate & erode) and PixelMask.feather
    var rectMask = [UInt8](repeating: 0, count: 100 * 100)
    for y in 40..<60 {
        for x in 40..<60 { rectMask[y * 100 + x] = 255 }
    }
    let dilated = PixelMask.expand(rectMask, 100, 100, radius: 3)
    try c.test(
        dilated[37 * 100 + 37] == 255 && dilated[36 * 100 + 37] == 0
            && dilated[62 * 100 + 62] == 255 && dilated[63 * 100 + 62] == 0,
        "选区扩展 +3px 边界应精确扩张")
    let eroded = PixelMask.expand(rectMask, 100, 100, radius: -2)
    try c.test(
        eroded[42 * 100 + 42] == 255 && eroded[41 * 100 + 42] == 0
            && eroded[57 * 100 + 57] == 255 && eroded[58 * 100 + 57] == 0,
        "选区收缩 -2px 边界应精确收缩")
    var featherMask = [UInt8](repeating: 0, count: 100 * 100)
    for y in 25..<75 {
        for x in 25..<75 { featherMask[y * 100 + x] = 255 }
    }
    let feathered = PixelMask.feather(featherMask, 100, 100, radius: 4)
    try c.test(
        feathered[50 * 100 + 50] == 255
            && (60..<200).contains(Int(feathered[25 * 100 + 50]))
            && (1..<128).contains(Int(feathered[21 * 100 + 50]))
            && (180..<255).contains(Int(feathered[29 * 100 + 50])),
        "选区羽化应在边缘生成平滑渐变 center=\(feathered[50 * 100 + 50]) edge=\(feathered[25 * 100 + 50]) out=\(feathered[21 * 100 + 50]) in=\(feathered[29 * 100 + 50])")

    // 4. 3000x4000 Magic Wand wall-clock benchmark (< 80 ms)
    let bw = 3000, bh = 4000
    var bigPixels = [UInt8](repeating: 255, count: bw * bh * 4)
    for y in 400..<3400 {
        let row = y * bw
        for x in 300..<2500 {
            let k = (row + x) * 4
            bigPixels[k] = 52
            bigPixels[k + 1] = 128
            bigPixels[k + 2] = 204
            bigPixels[k + 3] = 255
        }
    }
    let wandOpts = WandOptions(tolerance: 32, contiguous: true, sampleAllLayers: true, antiAlias: true)
    _ = PixelMask.wand(bigPixels, bw, bh, 1200, 1800, options: wandOpts)  // warm-up
    let t0 = ProcessInfo.processInfo.systemUptime
    let bigContig = PixelMask.wand(bigPixels, bw, bh, 1200, 1800, options: wandOpts)
    let contigMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
    let t1 = ProcessInfo.processInfo.systemUptime
    let bigGlobal = PixelMask.wand(
        bigPixels, bw, bh, 1200, 1800,
        options: WandOptions(tolerance: 32, contiguous: false, sampleAllLayers: true, antiAlias: true))
    let globalMs = (ProcessInfo.processInfo.systemUptime - t1) * 1000
    print(String(format: "3000x4000 Magic Wand (AA on): contiguous %.2f ms, non-contiguous %.2f ms", contigMs, globalMs))
    try c.test(bigContig[1800 * bw + 1200] == 255 && bigContig[100 * bw + 100] == 0, "3000x4000 魔棒选区正确性")
    try c.test(bigGlobal[1800 * bw + 1200] == 255 && bigGlobal[100 * bw + 100] == 0, "3000x4000 全局魔棒选区正确性")
    try c.test(contigMs < 80.0 && globalMs < 80.0, String(format: "3000x4000 魔棒耗时超标 contig=%.2fms global=%.2fms", contigMs, globalMs))
}
private func testColorMath(_ c: inout Check) throws {
    let samples: [Int] = [
        0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF,
        0xFFFF00, 0x00FFFF, 0xFF00FF, 0x364D56, 0xD64E51,
        0xF2BE43, 0x395BB2, 0x299387, 0x808080, 0xC8A28A,
    ]
    var maxHSLErr: Float = 0
    var maxLABErr: Float = 0
    for hex in samples {
        let orig = InkColor(hex: hex)
        let backHSL = InkColor(hsl: orig.hsl)
        maxHSLErr = max(maxHSLErr, max(abs(orig.r - backHSL.r), max(abs(orig.g - backHSL.g), abs(orig.b - backHSL.b))))

        var inGamut = false
        let backLAB = InkColor.fromLAB(orig.lab, inGamut: &inGamut)
        try c.test(inGamut, "sRGB 颜色 \(orig.hex) 转换到 LAB 后应仍在色域内")
        maxLABErr = max(maxLABErr, max(abs(orig.r - backLAB.r), max(abs(orig.g - backLAB.g), abs(orig.b - backLAB.b))))
    }
    print(String(format: "ColorMath max round-trip RGB error: HSL=%.6f, LAB=%.6f", maxHSLErr, maxLABErr))
    try c.test(maxHSLErr < 0.003, "sRGB <-> HSL 往返误差超标: \(maxHSLErr)")
    try c.test(maxLABErr < 0.003, "sRGB <-> CIE L*a*b* 往返误差超标: \(maxLABErr)")

    var outGamut = true
    let clamped = InkColor.fromLAB(LABColor(l: 70, a: 100, b: 100), inGamut: &outGamut)
    try c.test(!outGamut, "超色域 LAB(70,100,100) 应标记 inGamut == false")
    try c.test(
        (0...1).contains(clamped.r) && (0...1).contains(clamped.g) && (0...1).contains(clamped.b),
        "超色域 LAB 夹紧后应在 [0, 1] sRGB 范围内")
}
private func testSmudgeThinLine(_ g: GPU, _ c: inout Check) throws {
    let width = 384, height = 128
    let line: [UInt8] = (0..<(width * height)).map { (63..<65).contains($0 / width) ? 255 : 0 }
    for axisLock in [true, false] {
        for pigment in [true, false] {
            let e = Engine(g, width: width, height: height)
            e.replace(.blank(width, height, paper: false, colorSpace: .displayP3))
            e.setSelection(line)
            e.editPixels(fill: InkColor(hex: 0))
            e.setSelection(nil)

            var s = BrushSettings()
            s.size = 94
            s.strength = 0.62
            s.opacity = 1
            s.drag = 0.7
            s.axisLock = axisLock
            s.pigment = pigment
            s.smudgeDither = false
            guard e.beginStroke(s, .smudge, grainSeed: 7) else { throw InkError("无法开始细线涂抹测试") }
            var sampler = StrokeSampler(s, .smudge)
            let start = Sample(point: CGPoint(x: 96, y: 64), pressure: 1, tilt: .zero, time: 0)
            let end = Sample(point: CGPoint(x: 320, y: 64), pressure: 1, tilt: .zero, time: 0.2)
            var dabs = sampler.input(start)
            dabs.append(contentsOf: sampler.input(end))
            dabs.append(contentsOf: sampler.finish())
            e.paint(dabs)
            e.endStroke()

            // Average across several dabs and the tile boundary before measuring
            // the largest rise in alpha away from the edge of the source line.
            let pixels = try e.readActiveLayerPixels()
            var profile = [Float]()
            for y in 65..<94 {
                var total = 0
                for x in 224..<288 { total += Int(pixels[(y * width + x) * 4 + 3]) }
                profile.append(Float(total) / 64)
            }
            var lowest = profile[0]
            var rebound: Float = 0
            for alpha in profile {
                lowest = min(lowest, alpha)
                rebound = max(rebound, alpha - lowest)
            }
            let mode = "axisLock=\(axisLock) pigment=\(pigment)"
            print("94 px thin line \(mode), alpha at row 69=\(profile[4]), rebound=\(rebound)")
            try c.test(profile[4] > 2, "应有颜料离开原线。\(mode)")
            try c.test(rebound <= 3, "细线外侧出现平行重影，透明度回升 \(rebound)/255。\(mode)")
        }
    }
}

private func testSmudge(_ g: GPU, _ c: inout Check) throws {
    let e = blank(g, 512, 256)
    fillTestLayer(e, e.doc.active, 1)
    var s = BrushSettings()
    s.strength = 0.6
    s.pigment = false
    s.axisLock = true
    _ = e.beginStroke(s, .smudge)
    let d = Dab(shape: V4(256, 128, 44, 1), dynamics: V4(0, 1, 0.64, 0))
    for _ in 0..<4 { e.paint([d]) }
    e.endStroke()
    let left = rgba(e, 255, 128)
    let right = rgba(e, 256, 128)
    try c.test(left[0] < 200 && right[0] > 37 && left[3] == 255 && right[3] == 255, "跨块对称晕染")
    try c.test(abs(left[0] + right[0] - (209 + 31)) < 4, "双轴锁定使边界中心保持对称")
    try c.test(rgba(e, 120, 128)[0] == 209, "涂抹范围")
    let before = e.mergedPixels()
    e.undo()
    try c.test(rgba(e, 255, 128)[0] == 209, "涂抹撤销")
    e.redo()
    try c.test(e.mergedPixels() == before, "涂抹重做")
    let transparent = blank(g)
    spot(transparent, 45, 48, 0x8435a2, 0.62, 20)
    let a = rgba(transparent, 45, 48)[3]
    _ = transparent.beginStroke(s, .smudge)
    transparent.paint([Dab(shape: V4(60, 48, 38, 1), dynamics: V4(0, 1, 0.82, 0))])
    transparent.endStroke()
    let spread = rgba(transparent, 70, 48)
    try c.test(spread[3] > 0 && spread[3] < a, "非锁定透明层晕染应扩散颜料与平滑透明度 \(spread)")
    let unpreR = Double(spread[0]) * 255.0 / Double(spread[3])
    let unpreG = Double(spread[1]) * 255.0 / Double(spread[3])
    let unpreB = Double(spread[2]) * 255.0 / Double(spread[3])
    try c.test(
        abs(unpreR - 132) <= 20 && abs(unpreG - 53) <= 20 && abs(unpreB - 162) <= 20
            && unpreB > unpreG + 65 && unpreR > unpreG + 45,
        String(format: "非锁定晕染透明边缘色相不应出现黑边/白边伪影 rgba=%@ unpre=(%.1f,%.1f,%.1f)", "\(spread)", unpreR, unpreG, unpreB)
    )

    // Drag across a 256-px tile boundary into an empty tile with axisLock == false
    let cross = blank(g, 512, 128)
    spot(cross, 220, 64, 0xd44030, 1.0, 24)
    try c.test(
        cross.doc.layers[cross.doc.active]?.tiles[TileKey(x: 1, y: 0)] == nil && rgba(cross, 262, 64)[3] == 0,
        "跨瓦片涂抹前右侧空白瓦片应未分配"
    )
    var dragS = BrushSettings()
    dragS.size = 48
    dragS.strength = 0.85
    dragS.drag = 0.9
    dragS.pigment = false
    dragS.axisLock = false
    _ = cross.beginStroke(dragS, .smudge)
    for step in 0...18 {
        let x = Float(226 + step * 4)
        cross.paint([Dab(shape: V4(x, 64, 24, 1), dynamics: V4(0, 1, 0.85, 0))])
    }
    cross.endStroke()
    let nearTail = rgba(cross, 262, 64)
    let farTail = rgba(cross, 294, 64)
    try c.test(
        cross.doc.layers[cross.doc.active]?.tiles[TileKey(x: 1, y: 0)] != nil
            && nearTail[3] > 60 && farTail[3] > 0 && nearTail[3] > farTail[3],
        "关闭双轴锁定跨 256px 瓦片边界拖入空白瓦片应绘制渐隐拖尾 near=\(nearTail) far=\(farTail)"
    )
    let tailR = Double(nearTail[0]) * 255.0 / Double(nearTail[3])
    let tailG = Double(nearTail[1]) * 255.0 / Double(nearTail[3])
    let tailB = Double(nearTail[2]) * 255.0 / Double(nearTail[3])
    try c.test(
        abs(tailR - 212) <= 18 && abs(tailG - 64) <= 18 && abs(tailB - 48) <= 18,
        String(format: "跨瓦片拖尾未预乘色相应保持纯净 unpre=(%.1f,%.1f,%.1f)", tailR, tailG, tailB)
    )

    // Alpha lock ON: exact alpha preservation
    let locked = blank(g)
    spot(locked, 45, 48, 0x8435a2, 0.62, 20)
    let lockedA = rgba(locked, 45, 48)[3]
    locked.toggleLock()
    _ = locked.beginStroke(s, .smudge)
    locked.paint([Dab(shape: V4(60, 48, 38, 1), dynamics: V4(0, 1, 0.82, 0))])
    locked.endStroke()
    try c.test(
        rgba(locked, 70, 48)[3] == 0 && rgba(locked, 45, 48)[3] == lockedA,
        "开启透明像素锁定时晕染应精确保留透明度"
    )
}
private func testSmudgePressureAndPigment(_ g: GPU, _ c: inout Check) throws {
    var settings = BrushSettings()
    settings.size = 24
    settings.strength = 0.6
    let e = blank(g, 128, 96)
    func fillColors(_ left: Int, _ right: Int) {
        e.editPixels(fill: InkColor(hex: left))
        e.setSelection((0..<(128 * 96)).map { $0 % 128 >= 64 ? 255 : 0 })
        e.editPixels(fill: InkColor(hex: right))
        e.setSelection(nil)
    }

    func sample(_ x: Int, pressure: Float) -> Sample {
        Sample(point: CGPoint(x: x, y: 48), pressure: pressure, tilt: .zero, time: Double(x - 48) / 120)
    }
    func pass(pressure: Float, pigment: Bool, strength: Float = 0.6) -> [[Int]] {
        settings.strength = strength
        settings.pigment = pigment
        var sampler = StrokeSampler(settings, .smudge)
        _ = e.beginStroke(settings, .smudge)
        for x in 48...80 { e.paint(sampler.input(sample(x, pressure: pressure))) }
        e.endStroke()
        let pixels = [60, 62, 63, 64, 65, 67].map { rgba(e, $0, 48) }
        e.undo()
        return pixels
    }
    fillColors(0xffff00, 0x0000ff)
    let light = pass(pressure: 0.15, pigment: false)
    let firm = pass(pressure: 0.9, pigment: false)
    let lowStrength = pass(pressure: 0.9, pigment: false, strength: 0.2)
    let spectral = pass(pressure: 0.9, pigment: true)
    func redTransfer(_ pixels: [[Int]]) -> Int {
        pixels.prefix(3).reduce(0) { $0 + 255 - $1[0] } + pixels.suffix(3).reduce(0) { $0 + $1[0] }
    }
    func greenest(_ pixels: [[Int]]) -> Int {
        pixels.map { $0[1] - max($0[0], $0[2]) }.max() ?? 0
    }
    print("24 px RGB smudge, red-channel transfer at 15% and 90% pressure:", redTransfer(light), redTransfer(firm))
    try c.test(redTransfer(firm) > 2 * redTransfer(light), "同一笔尖轻压应柔和，重压应明显提高融合")
    try c.test(redTransfer(firm) > redTransfer(lowStrength) + 35, "融合滑块应在小笔尖下有明显效果")
    try c.test(spectral.contains { $0[1] > max($0[0], $0[2]) + 24 }, "颜料涂抹应将黄蓝混出绿色")
    try c.test(firm.allSatisfy { $0[0] == $0[1] && $0[3] == 255 } && spectral.allSatisfy { $0[3] == 255 },
        "RGB 涂抹应继续按 RGB 混色，两个模式都应保持不透明色块的透明度")

    fillColors(0xffda25, 0x1d2cc2)
    let screenshotRGB = pass(pressure: 0.9, pigment: false)
    let screenshotPigment = pass(pressure: 0.9, pigment: true)
    let screenshotLight = pass(pressure: 0.15, pigment: true)
    print("Gold/deep blue smudge, green dominance (RGB, pigment light, pigment firm):", greenest(screenshotRGB),
          greenest(screenshotLight), greenest(screenshotPigment), "firm pixels", screenshotPigment)
    try c.test(greenest(screenshotPigment) >= 30 && greenest(screenshotRGB) < 12, "截图色值的颜料涂抹应产生可区分的绿色")
    try c.test(greenest(screenshotPigment) > greenest(screenshotLight) + 15, "颜料混色本身也应响应压力")

    var lightSampler = StrokeSampler(settings, .smudge)
    var firmSampler = StrokeSampler(settings, .smudge)
    let lightFlow = lightSampler.input(sample(48, pressure: 0.15))[0].dynamics.z
    let firmFlow = firmSampler.input(sample(48, pressure: 0.9))[0].dynamics.z
    try c.test(lightFlow < firmFlow * 0.3, "压力应直接控制每个涂抹笔印的融合强度")
}
private func testSmudgeGradient(_ g: GPU, _ c: inout Check) throws {
    let width = 640
    let e = blank(g, width, 512)
    var settings = BrushSettings()
    settings.brush = .hard
    settings.pigment = false
    func blob(_ color: Int, _ hardness: Float, _ radius: Float, _ points: [V2]) {
        settings.color = InkColor(hex: color)
        settings.profile.hardness = hardness
        _ = e.beginStroke(settings, .brush)
        e.paint(points.map { Dab(shape: V4($0.x, $0.y, radius, 1), dynamics: V4(0, 1, 1, hardness)) })
        e.endStroke()
    }
    blob(0x1d2cc2, 0.16, 176, [V2(226, 222), V2(220, 256), V2(226, 288)])
    blob(0xffda25, 1, 155, [V2(402, 247), V2(446, 263)])
    let original = e.mergedPixels()

    settings.size = 276
    settings.strength = 0.89
    settings.pigment = true
    _ = e.beginStroke(settings, .smudge)
    for pass in 0..<2 {
        var sampler = StrokeSampler(settings, .smudge)
        for i in 0...90 {
            let t = Double(i) / 90
            let y = pass == 0 ? 145 + 250 * t : 395 - 250 * t
            let x = 310 - Double(pass) * 24 + 28 * sin(t * Double.pi * 2)
            let pressure = Float(0.55 + 0.4 * sin(t * Double.pi))
            e.paint(sampler.input(Sample(point: CGPoint(x: x, y: y), pressure: pressure, tilt: .zero, time: t)))
        }
    }
    e.endStroke()
    let result = e.mergedPixels()

    func visible(_ bytes: [UInt8], _ i: Int) -> SIMD3<Int> {
        let paper = 255 - Int(bytes[i + 3])
        return SIMD3(Int(bytes[i]) + paper, Int(bytes[i + 1]) + paper, Int(bytes[i + 2]) + paper)
    }
    func difference(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
    }
    var changed = 0, muted = 0, gray = 0, green = 0, jumps = 0
    for y in 185..<330 {
        for x in 239..<325 {
            let i = (y * width + x) * 4
            let color = visible(result, i)
            guard result[i + 3] >= 145, difference(color, visible(original, i)) >= 12 else { continue }
            changed += 1
            let brightest = max(Int(result[i]), Int(result[i + 1]), Int(result[i + 2]))
            let chroma = max(color.x, color.y, color.z) - min(color.x, color.y, color.z)
            if chroma < 48 { muted += 1 }
            if result[i + 3] >= 230 && brightest > 32 && chroma * 100 < brightest * 30 { gray += 1 }
            if color.y > max(color.x, color.z) + 18 { green += 1 }
            for next in [i + 4, i + width * 4] where result[next + 3] >= 145 {
                let neighbor = visible(result, next)
                if difference(neighbor, visible(original, next)) >= 12 && difference(color, neighbor) > 14 { jumps += 1 }
            }
        }
    }
    print("276 px pigment gradient, changed/muted/opaque gray/green/abrupt:", changed, muted, gray, green, jumps)
    try c.test(changed > 3000 && green * 100 > changed * 95, "软蓝与硬黄两笔涂抹应形成连续的绿色过渡")
    try c.test(muted * 10 < changed * 3 && gray * 40 < changed && jumps < 30, "软硬边缘混合区不应形成明显灰斑或断层")

    e.undo()
    e.toggleLock()
    _ = e.beginStroke(settings, .smudge)
    e.paint([Dab(shape: V4(250, 255, 138, 1), dynamics: V4(0, 1, 0.89, 0))])
    e.endStroke()
    let locked = e.mergedPixels()
    try c.test(locked != original && stride(from: 3, to: locked.count, by: 4).allSatisfy { locked[$0] == original[$0] },
               "光谱涂抹应在混色时保留锁定的透明度")
}
private func testSmudgeWideColorEdge(_ g: GPU, _ c: inout Check) throws {
    let width = 1024, height = 640, row = 320
    let e = blank(g, width, height)
    var settings = BrushSettings()
    settings.size = 512
    settings.strength = 1
    settings.pigment = true
    settings.axisLock = true
    for edge in [479, 512] {
        e.replace(.blank(width, height, paper: false))
        e.editPixels(fill: InkColor(hex: 0xf3ee04))
        e.setSelection((0..<(width * height)).map { $0 % width < edge ? 255 : 0 })
        e.editPixels(fill: InkColor(hex: 0x0855ee))
        e.setSelection(nil)
        e.beginStroke(settings, .smudge)
        e.paint([Dab(shape: V4(Float(edge), Float(row), 256, 1), dynamics: V4(0, 1, 1, 0))])
        e.endStroke()
        let bytes = e.activeLayerPixels()
        let jumps = ((edge - 220)..<(edge + 220)).map { x in
            let i = (row * width + x) * 4
            return (0..<3).map { abs(Int(bytes[i + $0]) - Int(bytes[i + 4 + $0])) }.max() ?? 0
        }
        let worst = jumps.max() ?? 0
        let center = (row * width + edge) * 4
        let centerColor = Array(bytes[center..<(center + 4)])
        let outlines = jumps.enumerated().filter { $0.element > 12 }.map { ($0.offset - 220, $0.element) }
        print("512 px hard pigment edge x=\(edge), RGB jump \(worst), center \(centerColor), step offsets \(outlines)")
        try c.test(worst <= 12 && Int(centerColor[1]) > max(Int(centerColor[0]), Int(centerColor[2])) + 25,
                   "大笔尖应平滑融合硬蓝黄边界，并保留绿色与实色覆盖")
        try c.test(((edge - 220)..<(edge + 220)).allSatisfy { bytes[(row * width + $0) * 4 + 3] == 255 },
                   "完全不透明的两色交界不应透底")
    }
}

private func testSmudgePigmentPairs(_ g: GPU, _ c: inout Check) throws {
    let width = 1024, height = 640, edge = 512, row = 320
    let e = blank(g, width, height)
    let left = (0..<(width * height)).map { $0 % width < edge ? UInt8(255) : 0 }
    let pairs = [
        ("黄蓝", 0xfffb08, 0x0908ff), ("品红黄", 0xff09da, 0xfffb08),
        ("红蓝", 0xfa1609, 0x0908ff), ("绿红", 0x08fe0f, 0xff4a08),
    ]
    var settings = BrushSettings()
    settings.size = 512
    settings.strength = 1
    settings.smudgeDither = true
    let dab = Dab(shape: V4(Float(edge), Float(row), 256, 1), dynamics: V4(0, 1, 1, 0))
    var centers: [[Int]] = []
    var largestJumps: [Int] = []
    for (name, a, b) in pairs {
        e.replace(.blank(width, height, paper: false, colorSpace: .displayP3))
        e.editPixels(fill: InkColor(hex: b))
        e.setSelection(left)
        e.editPixels(fill: InkColor(hex: a))
        e.setSelection(nil)
        e.beginStroke(settings, .smudge, grainSeed: 17)
        e.paint([dab])
        e.endStroke()
        let bytes = e.activeLayerPixels()
        let start = (row * width + edge - 220) * 4, stop = start + 440 * 4
        let jump = (0..<3).map { channel in
            stride(from: start + channel, to: stop, by: 4).map { abs(Int(bytes[$0]) - Int(bytes[$0 + 4])) }.max() ?? 0
        }.max() ?? 0
        let center = (row * width + edge) * 4
        let color = bytes[center..<(center + 4)].map(Int.init)
        print("512 px \(name) pigment center \(color), adjacent RGB jump \(jump)")
        centers.append(color)
        largestJumps.append(jump)
    }
    let green = centers[0], orange = centers[1], violet = centers[2], earth = centers[3]
    try c.test(green[1] > max(green[0], green[2]) + 20, "黄蓝涂抹应保持绿色")
    try c.test(orange[0] >= 190 && orange[0] > orange[1] + 45 && orange[1] > orange[2] + 28, "品红黄涂抹应保持暖橙色")
    try c.test(min(violet[0], violet[2]) >= 99 && min(violet[0], violet[2]) > violet[1] + 60,
               "红蓝涂抹应形成清楚可辨的紫色，避免陷入黑色 \(violet)")
    try c.test(earth[0] >= earth[1] + 12 && earth[1] >= earth[2] + 25 && (31...75).contains(earth[2]),
               "绿红涂抹应形成柔和的暖棕过渡 \(earth)")
    try c.test(centers.allSatisfy { $0[3] == 255 } && largestJumps.allSatisfy { $0 <= 8 },
               "调整混色时应保持实色和连续过渡 \(largestJumps)")
}

private func profileSmudge(_ g: GPU) {
    let e = blank(g, 1024, 768)
    e.editPixels(fill: InkColor(hex: 0x1d2cc2))
    e.setSelection((0..<(1024 * 768)).map { ($0 % 1024 / 48).isMultiple(of: 2) ? 255 : 0 })
    e.editPixels(fill: InkColor(hex: 0xffda25))
    e.setSelection(nil)
    let original = e.doc
    g.sync()
    for size in [94, 276, 512] {
        var settings = BrushSettings()
        settings.size = CGFloat(size)
        settings.strength = 0.89
        let radius = Float(size) / 2
        var times = [Double]()
        for run in 0..<7 {
            e.replace(original)
            _ = e.beginStroke(settings, .smudge)
            for step in 0..<18 {
                let x = 365 + Float(step) * 15
                let y = 330 + 49 * sin(Float(step) * 0.17)
                let d = Dab(shape: V4(x, y, radius, 1), dynamics: V4(0, 1, 0.89, 0))
                let start = ProcessInfo.processInfo.systemUptime
                e.paint([d])
                g.sync()
                if run > 0 { times.append((ProcessInfo.processInfo.systemUptime - start) * 1000) }
            }
            e.endStroke()
        }
        times.sort()
        print(String(format: "Smudge %d px, Metal + submit/wait per dab: p50 %.3f ms, p95 %.3f ms", size,
                     times[times.count / 2], times[(times.count * 95) / 100]))
    }
}
private func testSmudgeCoverageOnGray(_ g: GPU, _ c: inout Check) throws {
    let width = 128, height = 96
    let e = blank(g, width, height)
    e.editPixels(fill: InkColor(hex: 0x464646))
    e.add(.paint)
    let upper = e.doc.active
    for (range, color) in [(24..<64, 0xffda25), (64..<104, 0x1d2cc2)] {
        e.setSelection((0..<(width * height)).map { (24..<72).contains($0 / width) && range.contains($0 % width) ? 255 : 0 })
        e.editPixels(fill: InkColor(hex: color))
    }
    e.setSelection(nil)
    let checkPoints = [CGPoint(x: 60, y: 26), CGPoint(x: 63, y: 28), CGPoint(x: 67, y: 28)]
    for pigment in [true, false] {
        var settings = BrushSettings()
        settings.pigment = pigment
        _ = e.beginStroke(settings, .smudge)
        for x in [56, 62, 68, 74] { e.paint([Dab(shape: V4(Float(x), 29, 36, 1), dynamics: V4(0, 1, 0.89, 0))]) }
        e.endStroke()
        let pixels = checkPoints.map { rgba(e, Int($0.x), Int($0.y), layer: upper) }
        let feather = rgba(e, 64, 21, layer: upper)[3]
        try c.test(pixels.allSatisfy { $0[3] == 255 }, "对称涂抹应维持原有覆盖度，不能让灰底透出。\(pixels)")
        try c.test(pixels[1] != [255, 218, 37, 255] && pixels[2] != [29, 44, 194, 255] && feather > 0 && feather < 255,
                   "保护覆盖度时仍应混合颜色并向空白轻微晕开。\(pixels)，边缘 α=\(feather)")
        e.undo()
    }
}
private func testSmudgeDither(_ g: GPU, _ c: inout Check) throws {
    let width = 520, height = 128
    let e = blank(g, width, height)
    for (range, color) in [(180..<256, 0x2a40bd), (256..<332, 0xf2d334)] {
        let coverage: [UInt8] = (0..<(width * height)).map { pixel in
            let y = pixel / width
            guard range.contains(pixel % width), (22..<106).contains(y) else { return 0 }
            return y < 70 ? 255 : 160
        }
        e.setSelection(coverage)
        e.editPixels(fill: InkColor(hex: color))
    }
    let original = e.doc
    let originalPixels = e.activeLayerPixels()
    let selection: [UInt8] = (0..<(width * height)).map { $0 / width >= 32 ? 255 : 0 }

    func render(pigment: Bool, alphaLock: Bool, dither: Bool, seed: UInt32) throws -> [UInt8] {
        e.replace(original)
        e.setSelection(selection)
        if alphaLock { e.toggleLock() }
        var settings = BrushSettings()
        settings.pigment = pigment
        settings.smudgeDither = dither
        guard e.beginStroke(settings, .smudge, grainSeed: seed) else { throw InkError("无法开始涂抹抖动测试") }
        e.paint([Dab(shape: V4(256, 62, 68, 1), dynamics: V4(0, 1, 0.87, 0))])
        e.endStroke()
        return e.activeLayerPixels()
    }

    for (pigment, alphaLock) in [(false, false), (false, true), (true, false)] {
        let smooth = try render(pigment: pigment, alphaLock: alphaLock, dither: false, seed: 13)
        let textured = try render(pigment: pigment, alphaLock: alphaLock, dither: true, seed: 13)
        var changes = [0, 0]
        var alphaChanges = 0
        var bounded = true
        for pixel in selection.indices {
            let i = pixel * 4
            let delta = (0..<3).map { abs(Int(smooth[i + $0]) - Int(textured[i + $0])) }.max() ?? 0
            let alpha = textured[i + 3], originalAlpha = originalPixels[i + 3]
            let alphaDelta = abs(Int(smooth[i + 3]) - Int(alpha))
            if delta > 0 { changes[pixel % width < 256 ? 0 : 1] += 1 }
            if alphaDelta > 0 { alphaChanges += 1 }
            if delta > (selection[pixel] == 0 ? 0 : 1 + alphaDelta) || alphaDelta > 1 || alpha < originalAlpha
                || (alphaLock && alpha != originalAlpha) || (selection[pixel] == 0 && alphaDelta != 0)
                || (0..<3).contains(where: { textured[i + $0] > alpha }) {
                bounded = false
                break
            }
        }
        try c.test(changes.allSatisfy { $0 > 50 }, "涂抹抖动在瓦片两边均应打散颜色量化阶梯")
        try c.test(bounded, "涂抹抖动应仅在选区内微调颜色和透明度，并保留覆盖度、透明锁定与预乘约束")
        try c.test(alphaLock ? alphaChanges == 0 : alphaChanges > 50, "仅在未锁定的透明过渡处应有 Alpha 抖动")
        let repeated = try render(pigment: pigment, alphaLock: alphaLock, dither: true, seed: 13)
        try c.test(repeated == textured, "相同笔画种子应获得相同的抖动")
    }
}

private func testSmudgePrecision(_ g: GPU, _ c: inout Check) throws {
    let width = 520, height = 128
    let e = blank(g, width, height)
    e.setSelection((0..<(width * height)).map { $0 % width < 256 ? 255 : 0 })
    e.editPixels(fill: InkColor(hex: 0x2a40bd))
    let original = e.doc
    var settings = BrushSettings()
    settings.pigment = false
    settings.opacity = 0.0045
    let dab = Dab(shape: V4(256, 62, 68, 1), dynamics: V4(0, 1, 0.87, 0))
    let pixel = (62 * width + 256) * 4

    func render(dabs: Int, batchSize: Int) -> [UInt8] {
        e.replace(original)
        e.beginStroke(settings, .smudge)
        for start in stride(from: 0, to: dabs, by: batchSize) {
            e.paint(Array(repeating: dab, count: min(batchSize, dabs - start)))
        }
        e.endStroke()
        return e.activeLayerPixels()
    }

    let singleDab = render(dabs: 1, batchSize: 1)
    let oneBatch = render(dabs: 10, batchSize: 10)
    let separateBatches = render(dabs: 10, batchSize: 1)
    try c.test(singleDab[pixel + 3] == 0 && oneBatch[pixel + 3] >= 2 && oneBatch[pixel + 2] > 0,
               "小于 8 位量化步长的颜料和透明度应能跨笔印累积。\(singleDab[pixel + 3]) → \(oneBatch[pixel + 3])")
    try c.test(separateBatches == oneBatch, "笔画内的预览更新频率不应影响涂抹输出")
}

private func testSmudgeTransparentEdge(_ g: GPU, _ c: inout Check) throws {
    let width = 520, height = 128, edge = 256, row = 62
    let e = blank(g, width, height)
    e.setSelection((0..<(width * height)).map { $0 % width < edge ? 255 : 0 })
    e.editPixels(fill: InkColor(hex: 0x2a40bd))
    let original = e.doc
    let dab = Dab(shape: V4(Float(edge), Float(row), 68, 1), dynamics: V4(0, 1, 0.87, 0))
    for pigment in [true, false] {
        e.replace(original)
        var settings = BrushSettings()
        settings.pigment = pigment
        for pass in 0..<10 {
            e.beginStroke(settings, .smudge)
            e.paint([dab])
            e.endStroke()
            if pass == 0 {
                try c.test(rgba(e, edge, row)[3] < 145, "单次涂抹应只逐步晕开透明边缘")
            }
        }
        let pixels = e.activeLayerPixels()
        func alpha(_ x: Int) -> Int { Int(pixels[(row * width + x) * 4 + 3]) }
        let jump = alpha(edge - 1) - alpha(edge)
        try c.test(jump <= 29 && alpha(edge - 1) == 255 && (1..<alpha(edge)).contains(alpha(edge + 30))
                   && alpha(edge + 68) == 0,
                   "重复涂抹应逐渐融掉透明硬边，并保持实色覆盖。硬边差值 \(jump)，30 px 处 \(alpha(edge + 30))")
    }
}

private func testMergeDown(_ g: GPU, _ c: inout Check) throws {
    let e = blank(g, 512, 128)
    e.editPixels(fill: InkColor(hex: 0xa0b4c8))
    e.add(.paint)
    let base = e.doc.active
    spot(e, 256, 61, 0xe78945, 0.66, 38, pigment: false)
    e.attribute(base, "基底设置") { $0.blend = .multiply; $0.opacity = 0.74 }
    var clips: [UUID] = []
    for (color, mode) in [(0x326ecd, Blend.screen), (0xffd04c, .overlay), (0xc140ab, .softLight)] {
        e.add(.paint)
        let id = e.doc.active
        clips.append(id)
        spot(e, 260, 62, color, 0.58, 58, pigment: false)
        e.attribute(id, "剪切效果") { $0.clipped = true; $0.blend = mode }
    }
    e.active(clips[1])
    let appearance = e.mergedPixels()
    let history = e.past.count
    e.mergeDown()
    try c.test(e.doc.active == base && e.doc.layers[clips[0]] == nil && e.doc.layers[clips[1]] == nil
               && e.doc.layers[clips[2]]?.info.clipped == true, "合并选择的剪切范围时应保留基底和其上方的剪切层")
    try c.test(e.mergedPixels() == appearance && e.past.count == history + 1 && rgba(e, 301, 61, layer: base)[3] == 0,
               "剪切合并应逐像素保留外观，超出基底的部分不应写入")
    try c.test(e.doc.layers[base]?.info.blend == .multiply && e.doc.layers[base]?.info.opacity == 0.74,
               "剪切合并应保留基底的混合模式和不透明度")
    e.undo()
    try c.test(e.doc.active == clips[1] && clips.allSatisfy { e.doc.layers[$0] != nil } && e.mergedPixels() == appearance,
               "剪切合并应可一步撤销")
    e.redo()
    try c.test(e.doc.active == base && e.mergedPixels() == appearance, "剪切合并应可重做")

    let normal = blank(g)
    let lower = normal.doc.active
    spot(normal, 50, 45, 0xf21150, 0.54, pigment: false)
    normal.add(.paint)
    spot(normal, 60, 45, 0x119dee, 0.72, pigment: false)
    let before = normal.mergedPixels()
    normal.mergeDown()
    try c.test(normal.doc.roots == [lower] && zip(before, normal.mergedPixels()).allSatisfy { abs(Int($0) - Int($1)) <= 1 },
               "普通向下合并应保留两层的颜色和透明度")

    let blended = blank(g)
    blended.editPixels(fill: InkColor(hex: 0x9a7741))
    let backdrop = blended.doc.active
    blended.add(.paint)
    let beneath = blended.doc.active
    spot(blended, 45, 46, 0xe94674, 0.54, 20, pigment: false)
    blended.attribute(beneath, "正片叠底") { $0.blend = .multiply }
    blended.add(.paint)
    spot(blended, 65, 46, 0x194dee, 0.3, 27, pigment: false)
    blended.attribute(blended.doc.active, "滤色") { $0.blend = .screen }
    let blendedBefore = blended.mergedPixels()
    blended.mergeDown()
    try c.test(blended.doc.roots == [backdrop, beneath]
               && zip(blendedBefore, blended.mergedPixels()).allSatisfy { abs(Int($0) - Int($1)) <= 2 },
               "普通合并特殊混合模式时应保留与原底层的显示结果")
}
private func testSpectralNoWhiteHalo(_ g: GPU, _ c: inout Check) throws {
    let opacities: [Float] = [0.05, 0.15, 0.35, 0.5, 0.8]
    let pairs: [(base: Int, top: Int, label: String)] = [
        (0xffff00, 0xff00ff, "黄+品红"),
        (0x00ff00, 0xff0000, "绿+红"),
    ]
    for pair in pairs {
        var worstMinChannel: Double = 0
        for op in opacities {
            let e = blank(g, 160, 96)
            spot(e, 60, 48, pair.base, op, 24, pigment: true)
            spot(e, 76, 48, pair.top, op, 24, pigment: true)
            for x in stride(from: 42, through: 94, by: 2) {
                let px = rgba(e, x, 48)
                guard px[3] >= 8 else { continue }
                let ur = Double(px[0]) * 255.0 / Double(px[3])
                let ug = Double(px[1]) * 255.0 / Double(px[3])
                let ub = Double(px[2]) * 255.0 / Double(px[3])
                let minCh = min(ur, min(ug, ub))
                worstMinChannel = max(worstMinChannel, minCh)
                try c.test(
                    minCh <= 6.0,
                    String(
                        format: "颜料混色 %@ @ opacity=%.2f x=%d 出现白边/灰雾伪影 rgba=%@ unpre=(%.1f,%.1f,%.1f) min=%.1f",
                        pair.label, op, x, "\(px)", ur, ug, ub, minCh
                    )
                )
            }
        }
        print(String(format: "Spectral no-halo %@ max unpremultiplied min(r,g,b) = %.2f", pair.label, worstMinChannel))
    }

    // Confirm vivid subtractive Green (Yellow + Blue) and Violet (Red + Blue) remain intact
    let checkMix = blank(g, 160, 96)
    spot(checkMix, 45, 48, 0xffff00, 1.0, 20, pigment: true)
    spot(checkMix, 45, 48, 0x0000ff, 0.5, 20, pigment: true)
    let green = rgba(checkMix, 45, 48)
    try c.test(
        green[1] > green[0] + 30 && green[1] > green[2] + 30 && green[3] == 255,
        "去白边后黄+蓝混色仍应保持鲜明绿色 \(green)"
    )

    spot(checkMix, 115, 48, 0xff0000, 1.0, 20, pigment: true)
    spot(checkMix, 115, 48, 0x0000ff, 0.5, 20, pigment: true)
    let violet = rgba(checkMix, 115, 48)
    try c.test(
        violet[0] > violet[1] + 30 && violet[2] >= violet[0] && violet[3] == 255,
        "去白边后红+蓝混色仍应保持鲜明紫色 \(violet)"
    )
}
private func testTransformsAndFiles(_ g: GPU, _ c: inout Check) throws {
    let e = blank(g, 320, 200)
    spot(e, 40, 50, 0xf27151, 1, 9)
    spot(e, 180, 70, 0x2239cf, 1, 12)
    e.setSelection(
        PixelMask.lasso(
            [CGPoint(x: 25, y: 35), CGPoint(x: 56, y: 35), CGPoint(x: 56, y: 65), CGPoint(x: 25, y: 65)], 320, 200))
    try c.test(e.startTransform(), "建立浮动选区")
    let b = e.floating!.bounds
    try c.test(b.contains(CGPoint(x: 40, y: 50)) && b.width < 25, "精确像素变换包围盒")
    e.setTransform(CGAffineTransform(translationX: 225, y: 26))
    e.applyTransform()
    try c.test(rgba(e, 40, 50)[3] == 0 && rgba(e, 265, 76)[0] > 230 && rgba(e, 180, 70)[2] > 190, "移动选区，保留未选像素")
    try c.test(e.mask?.bytes[76 * 320 + 265] == 255 && e.mask?.bytes[50 * 320 + 40] == 0, "选区随变换更新")
    e.undo()
    try c.test(rgba(e, 40, 50)[0] > 230 && e.mask?.bytes[50 * 320 + 40] == 255, "变换撤销")
    e.redo()
    e.setSelection(nil)
    let old = e.mergedPixels()
    _ = e.startTransform()
    e.relativeTransform(scaleX: -1)
    e.cancelTransform()
    try c.test(e.mergedPixels() == old, "取消变换")
    _ = e.startTransform()
    e.relativeTransform(angle: .pi / 2)
    e.applyTransform()
    try c.test(e.mergedPixels() != old, "应用旋转")
    e.undo()
    let mask = PixelMask.wand(e.mergedPixels(), 320, 200, 265, 76, 12)
    try c.test(mask[76 * 320 + 265] == 255 && mask[70 * 320 + 180] == 0 && mask[0] == 0, "魔棒连续选色")
    e.setSelection(mask)
    e.clearPixels()
    try c.test(rgba(e, 265, 76)[3] == 0 && rgba(e, 180, 70)[3] == 255, "清除选区像素")
    e.undo()
    e.setSelection(nil)
    e.groupActive()
    e.toggleLock()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-test-" + UUID().uuidString)
        .appendingPathExtension("inkstone")
    let png = url.deletingPathExtension().appendingPathExtension("png")
    defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: png)
    }
    e.gpu.sync()
    try PaintingFile.save(e.doc, g, to: url)
    try PaintingFile.save(e.doc, g, to: url)
    let reloaded = try PaintingFile.load(url, g)
    let rest = Engine(g)
    rest.replace(reloaded)
    try c.test(
        rest.mergedPixels() == e.mergedPixels() && rest.doc.active == e.doc.active
            && rest.doc.layers[rest.doc.active]!.info.alphaLock && rest.doc.parent(of: rest.doc.active) != nil,
        "原生格式压缩存取、层组及锁定")
    let img = PaintingFile.image(e.mergedPixels(), 320, 200)!
    try PaintingFile.png(img, to: png)
    let imported = try PaintingFile.importImage(png, g)
    rest.replace(imported)
    try c.test(rest.mergedPixels() == e.mergedPixels(), "PNG 往返、颜色、方向和透明度")
}

private func packBitsEncodeRow(_ row: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    var i = 0
    while i < row.count {
        var runLen = 1
        while i + runLen < row.count && runLen < 128 && row[i + runLen] == row[i] {
            runLen += 1
        }
        if runLen >= 3 {
            out.append(UInt8(bitPattern: Int8(1 - runLen)))
            out.append(row[i])
            i += runLen
        } else {
            var litLen = 0
            while i + litLen < row.count && litLen < 128 {
                var ahead = 1
                while i + litLen + ahead < row.count && ahead < 3 && row[i + litLen + ahead] == row[i + litLen] {
                    ahead += 1
                }
                if ahead >= 3 && litLen > 0 { break }
                litLen += 1
            }
            out.append(UInt8(litLen - 1))
            out.append(contentsOf: row[i..<(i + litLen)])
            i += litLen
        }
    }
    return out
}

private func makePSDLayersAndChannels() -> Data {
    func appendU16(_ d: inout Data, _ v: UInt16) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }
    func appendI16(_ d: inout Data, _ v: Int16) {
        appendU16(&d, UInt16(bitPattern: v))
    }
    func appendU32(_ d: inout Data, _ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }
    func appendI32(_ d: inout Data, _ v: Int32) {
        appendU32(&d, UInt32(bitPattern: v))
    }
    func appendASCII(_ d: inout Data, _ s: String) {
        d.append(contentsOf: s.utf8)
    }

    struct SpecLayer {
        let top: Int32
        let left: Int32
        let bottom: Int32
        let right: Int32
        let blend: String
        let opacity: UInt8
        let clipped: UInt8
        let flags: UInt8
        let pascalName: String
        let unicodeName: String?
        let sectionDivider: UInt32?
        let channels: [(id: Int16, bytes: Data)]
        var mask: Data? = nil
    }

    func rawChannel(_ pixels: [UInt8]) -> Data {
        var d = Data()
        appendU16(&d, 0)  // Raw
        d.append(contentsOf: pixels)
        return d
    }

    func packBitsChannel(_ pixels: [UInt8], width: Int, height: Int) -> Data {
        var compressedRows: [[UInt8]] = []
        compressedRows.reserveCapacity(height)
        for y in 0..<height {
            let start = y * width
            let row = Array(pixels[start..<(start + width)])
            compressedRows.append(packBitsEncodeRow(row))
        }
        var d = Data()
        appendU16(&d, 1)  // PackBits RLE
        for r in compressedRows {
            appendU16(&d, UInt16(r.count))
        }
        for r in compressedRows {
            d.append(contentsOf: r)
        }
        return d
    }

    func emptyChannel() -> Data {
        var d = Data()
        appendU16(&d, 0)
        return d
    }

    // Layer 2: Base paint layer [10..<110, 10..<80] (100x70) with Raw channels
    let baseW = 100, baseH = 70, baseCount = baseW * baseH
    let baseChannels: [(Int16, Data)] = [
        (0, rawChannel([UInt8](repeating: 200, count: baseCount))),
        (1, rawChannel([UInt8](repeating: 160, count: baseCount))),
        (2, rawChannel([UInt8](repeating: 120, count: baseCount))),
        (-1, rawChannel([UInt8](repeating: 255, count: baseCount))),
    ]

    // Layer 3: Clipped multiply paint layer [0..<128, 0..<96] with PackBits RLE channels & UTF-16BE "线稿图层"
    let fullW = 128, fullH = 96
    var rBytes = [UInt8](repeating: 100, count: fullW * fullH)
    var gBytes = [UInt8](repeating: 200, count: fullW * fullH)
    var bBytes = [UInt8](repeating: 50, count: fullW * fullH)
    let aBytes = [UInt8](repeating: 255, count: fullW * fullH)
    // Add variation on row 0..5 right half (x >= 90) so PackBits exercises both literal and RLE runs
    for y in 0..<5 {
        for x in 90..<fullW {
            let idx = y * fullW + x
            rBytes[idx] = UInt8((x * 7 + y * 13) & 0xFF)
            gBytes[idx] = UInt8((x * 11 + y * 3) & 0xFF)
            bBytes[idx] = UInt8((x * 5 + y * 19) & 0xFF)
        }
    }
    let lineArtChannels: [(Int16, Data)] = [
        (0, packBitsChannel(rBytes, width: fullW, height: fullH)),
        (1, packBitsChannel(gBytes, width: fullW, height: fullH)),
        (2, packBitsChannel(bBytes, width: fullW, height: fullH)),
        (-1, packBitsChannel(aBytes, width: fullW, height: fullH)),
    ]

    // The hidden layer and its offset mask cross a 256-row band and start outside the canvas.
    let hiddenW = 137, hiddenH = 262
    let hiddenRed = (0..<(hiddenW * hiddenH)).map { UInt8(truncatingIfNeeded: ($0 % hiddenW) * 13 + ($0 / hiddenW) * 7) }
    var paddedGreen: [UInt8] = []
    for y in 0..<hiddenH {
        paddedGreen.append(contentsOf: repeatElement(UInt8(truncatingIfNeeded: y), count: hiddenW))
        paddedGreen.append(0xfa)
    }
    let maskW = 37, maskH = 274
    let maskPixels = (0..<(maskW * maskH)).map { UInt8(truncatingIfNeeded: ($0 % maskW) + ($0 / maskW) * 5) }
    var mask = Data()
    for value: Int32 in [-4, -3, 270, 34] { appendI32(&mask, value) }
    mask.append(contentsOf: [0, 4, 0, 0]) // inverted, with zero coverage outside its rectangle before inversion
    let hiddenChannels: [(Int16, Data)] = [
        (0, packBitsChannel(hiddenRed, width: hiddenW, height: hiddenH)),
        (1, rawChannel(paddedGreen)),
        (2, rawChannel([UInt8](repeating: 255, count: hiddenW * hiddenH))),
        (-1, rawChannel([UInt8](repeating: 240, count: hiddenW * hiddenH))),
        (-2, packBitsChannel(maskPixels, width: maskW, height: maskH)),
    ]

    let dividerChannels: [(Int16, Data)] = [
        (0, emptyChannel()), (1, emptyChannel()), (2, emptyChannel()), (-1, emptyChannel()),
    ]

    let specs: [SpecLayer] = [
        // Outer group bounding divider
        SpecLayer(
            top: 0, left: 0, bottom: 0, right: 0, blend: "norm", opacity: 255, clipped: 0, flags: 0,
            pascalName: "</Layer group>", unicodeName: nil, sectionDivider: 3, channels: dividerChannels),
        // Inner nested group bounding divider
        SpecLayer(
            top: 0, left: 0, bottom: 0, right: 0, blend: "norm", opacity: 255, clipped: 0, flags: 0,
            pascalName: "</Layer group>", unicodeName: nil, sectionDivider: 3, channels: dividerChannels),
        // Base paint layer inside inner group
        SpecLayer(
            top: 10, left: 10, bottom: 80, right: 110, blend: "norm", opacity: 255, clipped: 0, flags: 0,
            pascalName: "Base", unicodeName: "底色图层", sectionDivider: nil, channels: baseChannels),
        // Clipped multiply paint layer inside inner group
        SpecLayer(
            top: 0, left: 0, bottom: 96, right: 128, blend: "mul ", opacity: 128, clipped: 1, flags: 0,
            pascalName: "LineArt", unicodeName: "线稿图层", sectionDivider: nil, channels: lineArtChannels),
        // Inner group header
        SpecLayer(
            top: 0, left: 0, bottom: 0, right: 0, blend: "norm", opacity: 255, clipped: 0, flags: 0,
            pascalName: "InnerGroup", unicodeName: "线稿组", sectionDivider: 1, channels: dividerChannels),
        // Hidden paint layer inside outer group
        SpecLayer(
            top: -2, left: -9, bottom: 260, right: 128, blend: "norm", opacity: 255, clipped: 0, flags: 2,
            pascalName: "Hidden", unicodeName: "隐藏参考", sectionDivider: nil, channels: hiddenChannels, mask: mask),
        // Outer group header
        SpecLayer(
            top: 0, left: 0, bottom: 0, right: 0, blend: "norm", opacity: 255, clipped: 0, flags: 0,
            pascalName: "OuterGroup", unicodeName: "主图层组", sectionDivider: 1, channels: dividerChannels),
    ]

    var layerInfo = Data()
    appendI16(&layerInfo, Int16(specs.count))

    for spec in specs {
        appendI32(&layerInfo, spec.top)
        appendI32(&layerInfo, spec.left)
        appendI32(&layerInfo, spec.bottom)
        appendI32(&layerInfo, spec.right)
        appendU16(&layerInfo, UInt16(spec.channels.count))
        for ch in spec.channels {
            appendI16(&layerInfo, ch.id)
            appendU32(&layerInfo, UInt32(ch.bytes.count))
        }
        appendASCII(&layerInfo, "8BIM")
        appendASCII(&layerInfo, spec.blend)
        layerInfo.append(spec.opacity)
        layerInfo.append(spec.clipped)
        layerInfo.append(spec.flags)
        layerInfo.append(0)  // filler

        var extra = Data()
        appendU32(&extra, UInt32(spec.mask?.count ?? 0))
        if let mask = spec.mask { extra.append(mask) }
        appendU32(&extra, 0)  // layer blending ranges length

        let nameData = Data(spec.pascalName.utf8)
        let pLen = min(255, nameData.count)
        extra.append(UInt8(pLen))
        extra.append(nameData.prefix(pLen))
        let pad = (4 - ((1 + pLen) % 4)) % 4
        if pad > 0 { extra.append(Data(repeating: 0, count: pad)) }

        if let uName = spec.unicodeName {
            let units = Array(uName.utf16)
            var luni = Data()
            appendU32(&luni, UInt32(units.count))
            for u in units { appendU16(&luni, u) }
            appendASCII(&extra, "8BIM")
            appendASCII(&extra, "luni")
            appendU32(&extra, UInt32(luni.count))
            extra.append(luni)
        }

        if let div = spec.sectionDivider {
            appendASCII(&extra, "8BIM")
            appendASCII(&extra, "lsct")
            appendU32(&extra, 4)
            appendU32(&extra, div)
        }

        appendU32(&layerInfo, UInt32(extra.count))
        layerInfo.append(extra)
    }

    for spec in specs {
        for ch in spec.channels {
            layerInfo.append(ch.bytes)
        }
    }

    if layerInfo.count % 2 != 0 { layerInfo.append(0) }

    var layerMaskSection = Data()
    appendU32(&layerMaskSection, UInt32(layerInfo.count))
    layerMaskSection.append(layerInfo)
    return layerMaskSection
}

private func testPSDImport(_ g: GPU, _ c: inout Check) throws {
    func appendU16(_ d: inout Data, _ v: UInt16) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }
    func appendI16(_ d: inout Data, _ v: Int16) {
        appendU16(&d, UInt16(bitPattern: v))
    }
    func appendU32(_ d: inout Data, _ v: UInt32) {
        var be = v.bigEndian
        withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
    }
    func appendASCII(_ d: inout Data, _ s: String) {
        d.append(contentsOf: s.utf8)
    }

    var psd = Data()
    // 1. File Header (26 bytes): 8BPS v1, 4 channels, 300x128, 8-bit RGB
    appendASCII(&psd, "8BPS")
    appendU16(&psd, 1)
    psd.append(Data(repeating: 0, count: 6))
    appendU16(&psd, 4)
    appendU32(&psd, 300)  // height
    appendU32(&psd, 128)  // width
    appendU16(&psd, 8)    // depth
    appendU16(&psd, 3)    // RGB

    // 2. Color Mode Data (empty)
    appendU32(&psd, 0)

    // 3. Image Resources: 1005 (600 DPI) + 1039 (Display P3 ICC)
    var resources = Data()
    // 1005 ResolutionInfo (16 bytes)
    var res1005 = Data()
    appendU32(&res1005, UInt32(600) << 16)
    appendI16(&res1005, 1)  // pixels per inch
    appendU16(&res1005, 1)
    appendU32(&res1005, UInt32(600) << 16)
    appendI16(&res1005, 1)
    appendU16(&res1005, 1)
    appendASCII(&resources, "8BIM")
    appendU16(&resources, 1005)
    appendU16(&resources, 0)  // empty pascal name + pad
    appendU32(&resources, UInt32(res1005.count))
    resources.append(res1005)

    // 1039 Display P3 ICC profile
    let iccData = (CGColorSpace(name: CGColorSpace.displayP3)?.copyICCData() as Data?) ?? Data("Display P3".utf8)
    appendASCII(&resources, "8BIM")
    appendU16(&resources, 1039)
    appendU16(&resources, 0)
    appendU32(&resources, UInt32(iccData.count))
    resources.append(iccData)
    if iccData.count % 2 != 0 { resources.append(0) }

    appendU32(&psd, UInt32(resources.count))
    psd.append(resources)

    // 4. Layer and Mask Information
    let layerMaskSection = makePSDLayersAndChannels()
    appendU32(&psd, UInt32(layerMaskSection.count))
    psd.append(layerMaskSection)

    // 5. Merged Image Data (compression=0, 4 planes of 128*300 zeros as valid PSD tail)
    appendU16(&psd, 0)
    psd.append(Data(repeating: 0, count: 4 * 128 * 300))

    let tmpDir = FileManager.default.temporaryDirectory
    let psdURL = tmpDir.appendingPathComponent("inkstone-psd-\(UUID().uuidString).psd")
    let inkURL = tmpDir.appendingPathComponent("inkstone-psd-rt-\(UUID().uuidString).inkstone")
    defer {
        try? FileManager.default.removeItem(at: psdURL)
        try? FileManager.default.removeItem(at: inkURL)
    }
    try psd.write(to: psdURL)

    let painting = try PSDImporter.importPSD(psdURL, g)
    try c.test(painting.width == 128 && painting.height == 300, "PSD 画布尺寸应为 128×300")
    try c.test(painting.dpi == 600, "PSD 1005 DPI 资源应解析为 600 (实际 \(painting.dpi))")
    try c.test(painting.colorSpace == .displayP3, "PSD 1039 ICC 资源应解析为 Display P3 (实际 \(painting.colorSpace))")
    try c.test(painting.roots.count == 1, "PSD 顶层应为 1 个主图层组 (实际 \(painting.roots.count))")

    let outerGroup = painting.layers[painting.roots[0]]!
    try c.test(outerGroup.info.kind == .group && outerGroup.info.name == "主图层组", "外层图层组名称与类型")
    try c.test(outerGroup.info.children.count == 2, "外层图层组应含 1 个子组和 1 个隐藏图层")

    let innerGroup = painting.layers[outerGroup.info.children[0]]!
    let hiddenLayer = painting.layers[outerGroup.info.children[1]]!
    try c.test(innerGroup.info.kind == .group && innerGroup.info.name == "线稿组", "嵌套子组名称与类型")
    try c.test(innerGroup.info.children.count == 2, "嵌套子组应含 2 个绘制图层")
    try c.test(hiddenLayer.info.name == "隐藏参考" && !hiddenLayer.info.visible, "隐藏图层名称与可见性")

    let baseLayer = painting.layers[innerGroup.info.children[0]]!
    let lineArtLayer = painting.layers[innerGroup.info.children[1]]!
    try c.test(baseLayer.info.name == "底色图层" && baseLayer.info.visible && !baseLayer.info.clipped, "底色图层属性")
    try c.test(lineArtLayer.info.name == "线稿图层", "UTF-16BE luni 中文图层名解析失败: \(lineArtLayer.info.name)")
    try c.test(lineArtLayer.info.blend == .multiply, "正片叠底混合模式解析失败: \(lineArtLayer.info.blend)")
    try c.test(abs(lineArtLayer.info.opacity - (128.0 / 255.0)) < 0.005, "50% 不透明度解析失败: \(lineArtLayer.info.opacity)")
    try c.test(lineArtLayer.info.clipped && lineArtLayer.info.visible, "剪切蒙版与可见性解析失败")

    let engine = Engine(g, width: 1, height: 1)
    engine.replace(painting)
    for (x, y) in [(10, 1), (10, 255), (11, 256), (90, 259)] {
        let red = ((x + 9) * 13 + (y + 2) * 7) & 255
        let mask = x < 34 ? ((x + 3) + (y + 4) * 5) & 255 : 0
        let alpha = 240
        let green = (y + 2) & 255
        let coverage = hiddenLayer.layerMask?.selection(in: painting, gpu: g).coverage(x: x, y: y)
        try c.test(coverage == UInt8(255 - mask), "PSD 灰度蒙版应独立保存画布内外的反转覆盖值")
        try c.test(rgba(engine, x, y, layer: hiddenLayer.info.id) ==
                   [(red * alpha + 127) / 255, (green * alpha + 127) / 255, alpha, alpha],
                   "PSD 画布外图层的反转蒙版、预乘和跨条带采样")
    }
    let pixels = engine.mergedPixels()

    // Pixel at (5, 5): outside baseLayer [10..<110, 10..<80], clipped lineArt must be clipped out, hidden layer ignored
    let outIdx = (5 * 128 + 5) * 4
    try c.test(
        pixels[outIdx] == 0 && pixels[outIdx + 1] == 0 && pixels[outIdx + 2] == 0 && pixels[outIdx + 3] == 0,
        "PSD 剪切蒙版外与隐藏图层区域应完全透明 \(Array(pixels[outIdx..<(outIdx + 4)]))")

    // Pixel at (30, 30): base (200,160,120,255) + clipped multiply (100,200,50,255) @ opacity 128/255
    let inIdx = (30 * 128 + 30) * 4
    let r = Int(pixels[inIdx]), gr = Int(pixels[inIdx + 1]), b = Int(pixels[inIdx + 2]), a = Int(pixels[inIdx + 3])
    try c.test(
        abs(r - 139) <= 2 && abs(gr - 143) <= 2 && abs(b - 72) <= 2 && a == 255,
        "PSD 正片叠底+50%不透明度合成像素异常 rgba=\([r, gr, b, a])")

    // .inkstone save & reload round-trip
    try PaintingFile.save(painting, g, to: inkURL)
    let reloaded = try PaintingFile.load(inkURL, g)
    let rest = Engine(g, width: 1, height: 1)
    rest.replace(reloaded)
    try c.test(
        reloaded.width == 128 && reloaded.height == 300 && reloaded.dpi == 600 && reloaded.colorSpace == .displayP3,
        "PSD -> .inkstone 元数据往返不一致")
    try c.test(
        reloaded.layers[lineArtLayer.info.id]?.info.name == "线稿图层"
            && reloaded.layers[lineArtLayer.info.id]?.info.blend == .multiply
            && reloaded.layers[lineArtLayer.info.id]?.info.clipped == true
            && reloaded.layers[hiddenLayer.info.id]?.info.visible == false,
        "PSD -> .inkstone 图层树与属性往返不一致")
    try c.test(rest.mergedPixels() == pixels, "PSD -> .inkstone 合成像素往返不一致")
}

private func testColorSpaceAndExport(_ g: GPU, _ c: inout Check) throws {
    let w = 1133, h = 537
    let e = Engine(g, width: w, height: h)
    e.replace(.blank(w, h, paper: false, colorSpace: .displayP3, dpi: 300))
    let centerMask = PixelMask.lasso(
        [CGPoint(x: 32, y: 24), CGPoint(x: 96, y: 24), CGPoint(x: 96, y: 72), CGPoint(x: 32, y: 72)], w, h)
    e.setSelection(centerMask)
    e.editPixels(fill: InkColor(hex: 0xE04020))
    e.setSelection(nil)

    spot(e, 256, 256, 0x5090d0, 0.5, 50, pigment: false)
    spot(e, 512, 510, 0x226688, 0.75, 50, pigment: false)
    let merged = e.mergedPixels()
    let tmpDir = FileManager.default.temporaryDirectory
    let pngURL = tmpDir.appendingPathComponent("inkstone-p3-\(UUID().uuidString).png")
    let jpgURL = tmpDir.appendingPathComponent("inkstone-p3-\(UUID().uuidString).jpg")
    defer {
        try? FileManager.default.removeItem(at: pngURL)
        try? FileManager.default.removeItem(at: jpgURL)
    }

    try PaintingFile.exportPainting(e.doc, gpu: g, format: .png, to: pngURL)
    try PaintingFile.exportPainting(e.doc, gpu: g, format: .jpeg, quality: 0.98, to: jpgURL)

    func decodeAndInspect(_ url: URL) throws -> (img: CGImage, dpiW: Double, dpiH: Double, pixels: [UInt8]) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            throw InkError("无法解码导出图像: \(url.lastPathComponent)")
        }
        let dpiW = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
        let dpiH = (props[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue ?? 0
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let targetSpace = img.colorSpace ?? CanvasColorSpace.displayP3.cgColorSpace
        guard let ctx = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: targetSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            throw InkError("无法读取导出像素")
        }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (img, dpiW, dpiH, buf)
    }

    let png = try decodeAndInspect(pngURL)
    try c.test(png.pixels == merged, "分条带 PNG 导出必须逐像素保留合成结果与透明度")
    try c.test(png.img.width == w && png.img.height == h, "PNG 导出尺寸错误")
    try c.test(abs(png.dpiW - 300) < 0.5 && abs(png.dpiH - 300) < 0.5, "PNG DPI 元数据应为 300 (\(png.dpiW)×\(png.dpiH))")
    let pngCSName = (png.img.colorSpace?.name as String?) ?? ""
    try c.test(
        pngCSName == (CGColorSpace.displayP3 as String) || PaintingFile.detectColorSpace(png.img.colorSpace) == .displayP3,
        "PNG 色彩空间应为 Display P3 (实际 \(pngCSName))")
    let pngCorner = (4 * w + 4) * 4
    let pngCenter = (48 * w + 64) * 4
    try c.test(png.pixels[pngCorner + 3] == 0, "PNG 透明边距应保留 alpha=0")
    try c.test(
        png.pixels[pngCenter] == 0xE0 && png.pixels[pngCenter + 1] == 0x40 && png.pixels[pngCenter + 2] == 0x20
            && png.pixels[pngCenter + 3] == 255,
        "PNG 中心像素应匹配绘制颜色 \(Array(png.pixels[pngCenter..<(pngCenter + 4)]))")

    let jpg = try decodeAndInspect(jpgURL)
    try c.test(jpg.img.width == w && jpg.img.height == h, "JPEG 导出尺寸错误")
    try c.test(abs(jpg.dpiW - 300) < 0.5 && abs(jpg.dpiH - 300) < 0.5, "JPEG DPI 元数据应为 300 (\(jpg.dpiW)×\(jpg.dpiH))")
    let jpgCSName = (jpg.img.colorSpace?.name as String?) ?? ""
    try c.test(
        jpgCSName == (CGColorSpace.displayP3 as String) || PaintingFile.detectColorSpace(jpg.img.colorSpace) == .displayP3,
        "JPEG 色彩空间应为 Display P3 (实际 \(jpgCSName))")
    let jpgCorner = (4 * w + 4) * 4
    let jpgCenter = (48 * w + 64) * 4
    try c.test(
        jpg.pixels[jpgCorner] >= 253 && jpg.pixels[jpgCorner + 1] >= 253 && jpg.pixels[jpgCorner + 2] >= 253
            && jpg.pixels[jpgCorner + 3] == 255,
        "JPEG 透明边角应白底展平 \(Array(jpg.pixels[jpgCorner..<(jpgCorner + 4)]))")
    try c.test(
        abs(Int(jpg.pixels[jpgCenter]) - 0xE0) <= 6 && abs(Int(jpg.pixels[jpgCenter + 1]) - 0x40) <= 6
            && abs(Int(jpg.pixels[jpgCenter + 2]) - 0x20) <= 6,
        "JPEG 中心像素应匹配绘制颜色 \(Array(jpg.pixels[jpgCenter..<(jpgCenter + 4)]))")
    let half = (256 * w + 256) * 4
    let white = 255 - Int(merged[half + 3])
    try c.test((0..<3).allSatisfy { abs(Int(jpg.pixels[half + $0]) - (Int(merged[half + $0]) + white)) <= 4 },
               "JPEG 半透明颜料应在画稿色彩空间内按预乘值正确叠在白底上")

    let saved = try Data(contentsOf: pngURL)
    let progress = Progress(totalUnitCount: Int64(h + 1))
    let observer = progress.observe(\.completedUnitCount, options: .new) { p, _ in
        if p.completedUnitCount >= Int64(tileSide) { p.cancel() }
    }
    defer { observer.invalidate() }
    do {
        try PaintingFile.exportPainting(e.doc, gpu: g, format: .png, to: pngURL, progress: progress)
        throw InkError("应允许在图像导出条带之间取消")
    } catch let error as CocoaError where error.code == .userCancelled {}
    try c.test(try Data(contentsOf: pngURL) == saved, "取消导出应完整保留先前的目标文件")
}

private func testLibraryAndVault(_ g: GPU, _ c: inout Check) throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-vault-lib-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let lib = ProjectLibrary(directory: tempDir)

    // 1. Vault PBKDF2 password & persistence
    try c.test(!lib.vault.hasPassword, "新建作品库保险箱初始应无密码")
    try lib.vault.setPassword("inkstone-2026", enableTouchID: true)
    try c.test(lib.vault.hasPassword, "设置密码后 hasPassword 应为 true")
    try c.test(lib.vault.verifyPassword("inkstone-2026"), "正确密码校验应通过")
    try c.test(!lib.vault.verifyPassword("wrong"), "错误密码校验应拒绝")
    try c.test(lib.vault.touchIDEnabled == lib.vault.isBiometricsAvailable, "Touch ID 开关应与硬件可用性一致")

    let reloadedVault = VaultManager(directory: tempDir)
    try c.test(reloadedVault.hasPassword && reloadedVault.verifyPassword("inkstone-2026"), "新 VaultManager 实例应持久化密码")
    try c.test(!reloadedVault.verifyPassword("wrong"), "持久化 VaultManager 应拒绝错误密码")

    try lib.vault.removePassword()
    try c.test(!lib.vault.hasPassword && !lib.vault.verifyPassword("inkstone-2026"), "removePassword 后应清除密码")
    let afterRemoveVault = VaultManager(directory: tempDir)
    try c.test(!afterRemoveVault.hasPassword, "removePassword 应从磁盘移除 vault.json")

    // 2. Create 3 distinct projects with distinct sizes/names/timestamps
    func makePainted(_ w: Int, _ h: Int, _ hex: Int) -> Painting {
        let e = Engine(g, width: w, height: h)
        e.replace(.blank(w, h, paper: true, colorSpace: .displayP3, dpi: 300))
        spot(e, Float(w) * 0.5, Float(h) * 0.5, hex, 1.0, Float(min(w, h)) * 0.28)
        return e.doc
    }

    let projA = try lib.createProject(title: "Beta 画稿", painting: makePainted(128, 96, 0xD83A2E), gpu: g)
    Thread.sleep(forTimeInterval: 0.025)
    let projB = try lib.createProject(title: "Alpha 作品", painting: makePainted(256, 256, 0x247BA0), gpu: g)
    Thread.sleep(forTimeInterval: 0.025)
    let projC = try lib.createProject(title: "Gamma 草图", painting: makePainted(160, 120, 0x2E8B57), gpu: g)
    Thread.sleep(forTimeInterval: 0.025)
    // Touch projA so modifiedAt(A) > modifiedAt(C) > modifiedAt(B), while createdAt(C) > createdAt(B) > createdAt(A)
    try lib.renameProject(id: projA.id, title: "Beta 画稿")

    // Verify Retina thumbnail & blurred lockedThumbnail
    guard let thumbA = lib.thumbnail(for: projA.id),
        let lockedThumbA = lib.lockedThumbnail(for: projA.id),
        let thumbCG = thumbA.cgImage(forProposedRect: nil, context: nil, hints: nil),
        let lockedCG = lockedThumbA.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else {
        throw InkError("未能生成普通缩略图或锁定模糊缩略图")
    }
    try c.test(
        thumbCG.width == lockedCG.width && thumbCG.height == lockedCG.height && thumbCG.width > 0,
        "锁定模糊缩略图尺寸应与原缩略图一致")
    func sampleBytes(_ img: CGImage) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(
            data: &buf, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
            space: CanvasColorSpace.sRGB.cgColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return buf
    }
    try c.test(sampleBytes(thumbCG) != sampleBytes(lockedCG), "lockedThumbnail 应对缩略图施加高斯模糊")

    // 3. Test all 4 LibrarySort modes
    func topIDs() -> [UUID] {
        lib.sortedTopLevelItems().compactMap {
            if case .project(let p) = $0 { return p.id }
            return nil
        }
    }
    lib.setSort(.modifiedDesc)
    try c.test(topIDs() == [projA.id, projC.id, projB.id], "modifiedDesc 排序异常")
    lib.setSort(.createdDesc)
    try c.test(topIDs() == [projC.id, projB.id, projA.id], "createdDesc 排序异常")
    lib.setSort(.nameAsc)
    try c.test(topIDs() == [projB.id, projA.id, projC.id], "nameAsc 排序异常")
    lib.setSort(.sizeDesc)
    try c.test(topIDs() == [projB.id, projC.id, projA.id], "sizeDesc 排序异常")

    // 4. Search filter
    let searchHit = lib.sortedTopLevelItems(search: "Alpha")
    try c.test(searchHit.count == 1, "搜索过滤结果数量异常")
    if case .project(let found) = searchHit[0] {
        try c.test(found.id == projB.id, "搜索过滤匹配项目异常")
    } else {
        throw InkError("搜索过滤类型异常")
    }
    try c.test(lib.sortedTopLevelItems(search: "不存在关键词").isEmpty, "空搜索结果应为空")

    // 5. duplicateProject
    let dup = try lib.duplicateProject(id: projA.id)
    try c.test(dup.id != projA.id && dup.title == "\(projA.title) 副本", "复制画稿标题或 ID 异常: \(dup.title)")
    let origURL = lib.projectURL(for: projA.id)
    let dupURL = lib.projectURL(for: dup.id)
    try c.test(origURL != dupURL && FileManager.default.fileExists(atPath: dupURL.path), "复制画稿应生成独立 .inkstone 文件")

    // 6. Stack lifecycle: createStack + addToStack + removeFromStack + ungroupStack
    let stack = lib.createStack(title: "角色合集", projectIDs: [projA.id, projB.id])
    try c.test(lib.sortedProjects(inStack: stack.id).count == 2, "创建堆叠后应包含 2 个项目")
    lib.addToStack(projectID: projC.id, stackID: stack.id)
    try c.test(lib.sortedProjects(inStack: stack.id).count == 3, "addToStack 后应包含 3 个项目")
    lib.removeFromStack(projectID: projC.id)
    try c.test(
        lib.sortedProjects(inStack: stack.id).count == 2 && lib.project(projC.id)?.stackID == nil,
        "removeFromStack 应移出堆叠")
    lib.ungroupStack(id: stack.id)
    try c.test(
        lib.stack(stack.id) == nil && lib.project(projA.id)?.stackID == nil && lib.project(projB.id)?.stackID == nil,
        "ungroupStack 应解散堆叠并保留全部画稿")

    // 7. setLocked & lockedOnly filter
    lib.setLocked(id: projA.id, locked: true)
    let lockedItems = lib.sortedTopLevelItems(lockedOnly: true)
    try c.test(lockedItems.count == 1, "lockedOnly 过滤应只返回 1 项")
    if case .project(let lp) = lockedItems[0] {
        try c.test(lp.id == projA.id && lp.isLocked, "lockedOnly 应匹配已锁定画稿")
    } else {
        throw InkError("lockedOnly 返回项类型异常")
    }
    lib.setLocked(id: projA.id, locked: false)
    try c.test(lib.sortedTopLevelItems(lockedOnly: true).isEmpty, "取消锁定后 lockedOnly 应为空")

    // 8. deleteProject & library persistence reload
    lib.deleteProject(id: dup.id)
    try c.test(lib.project(dup.id) == nil && !FileManager.default.fileExists(atPath: dupURL.path), "deleteProject 应移除记录与文件")
    let reloadedLib = ProjectLibrary(directory: tempDir)
    try c.test(reloadedLib.projects.count == 3 && reloadedLib.sort == .sizeDesc, "作品库索引应在重启后持久化")
}
private func testRenderingWorkingSet(_ g: GPU, _ c: inout Check) throws {
    let e = Engine(g, width: 1025, height: 300)
    e.replace(.blank(1025, 300, paper: false, colorSpace: .displayP3))
    fillTestLayer(e, e.doc.active, 1)
    let cb = g.command()
    e.updateCache(cb, in: CGRect(x: 0, y: 0, width: 90, height: 90))
    cb.commit()
    let full = e.mergedPixels()
    try c.test(e.cache.count == 1 && full.count == 1025 * 300 * 4, "全图读取应保留小视口缓存的边界")
    let preview = try e.documentPreview(maxSide: 100)
    guard let data = preview.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else { throw InkError("缺少封面像素") }
    try c.test(preview.width == 100 && preview.height == 29 && e.cache.count == 1, "生成作品封面不应增加常驻图块")
    try c.test(preview.colorSpace?.name == CGColorSpace.displayP3, "作品封面应保留 Display P3")
    let srcX = 24 * 10.25
    let weight = (256 - srcX) / 10.25
    let red = Double(full[0]) * weight + Double(full[256 * 4]) * (1 - weight)
    try c.test(abs(Double(pixels[24 * 4]) - red) <= 1 && pixels[99 * 4 + 3] == 255,
               "封面边缘块和跨块像素应按有效面积累加")
    e.add(.paint)
    spot(e, 997, 120, 0xabcdef)
    let update = g.command()
    e.updateCache(update)
    update.commit()
    e.invalidateAppearance(of: e.doc.active)
    try c.test(e.dirty.count == 1 && e.dirty.contains(TileKey(x: 3, y: 0)), "调局部图层只应重算其覆盖范围")
    for _ in 0..<3 {
        e.add(.paint)
        spot(e, 998, 120, 0x456789)
    }
    e.beginOpacityAdjustment(e.doc.active)
    for alpha: Float in [0.28, 0.51, 0.79] {
        e.doc.layers[e.doc.active]!.info.opacity = alpha
        e.invalidateAppearance(of: e.doc.active)
        let cached = e.mergedPixels()
        let reference = Engine(g)
        reference.replace(e.doc)
        try c.test(cached == reference.mergedPixels(), "拖动不透明度时的背景缓存须逐像素等于完整合成")
    }
    e.endOpacityAdjustment()
    e.smudgeScratch = g.texture(512, 512, .rgba16Float)
    e.replace(.blank(100, 100))
    try c.test(e.smudgeScratch == nil && e.cache.isEmpty && e.scratchTiles.isEmpty, "换稿应释放涂抹及合成临时纹理")
    let solid = Engine(g, width: 3000, height: 4000)
    solid.editPixels(fill: InkColor(hex: 0x782e16))
    let redraw = g.command()
    solid.updateCache(redraw)
    redraw.commit()
    g.sync()
    let sourceTiles = solid.doc.layers[solid.doc.active]!.tiles
    let sources = Set(sourceTiles.values.map(ObjectIdentifier.init))
    let composites = Set(solid.cache.values.map(ObjectIdentifier.init))
    try c.test(sourceTiles.count == 192 && sources.count == 4 && composites.count == 4,
               "纯色底层和合成应仅占用四种实际纹理，包括三个画布边界形状")
    let bytes = sourceTiles.values.reduce(into: [ObjectIdentifier: Int]()) { $0[ObjectIdentifier($1)] = $1.allocatedSize }
    print("3000 × 4000 solid fill, 192 positions, layer allocation", bytes.values.reduce(0, +), "bytes")
    spot(solid, 25, 25, 0x235ac1, 1, 10, pigment: false)
    let neighbor = solid.sample(CGPoint(x: 281, y: 25))
    let painted = solid.sample(CGPoint(x: 25, y: 25))
    try c.test(neighbor?.hex == InkColor(hex: 0x782e16).hex && painted?.hex != neighbor?.hex,
               "共享纯色块上的一次落笔必须只影响笔尖所在块")

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let lib = ProjectLibrary(directory: directory)
    let index = directory.appendingPathComponent("library.json")
    try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
    var failed = false
    do { _ = try lib.createProject(title: "索引恢复", painting: e.doc, gpu: g) } catch { failed = true }
    try c.test(failed && lib.projects.isEmpty, "图库索引写入失败必须报告")
    try FileManager.default.removeItem(at: index)
    let reopened = ProjectLibrary(directory: directory)
    try c.test(reopened.projects.count == 1 && reopened.projects[0].title == "索引恢复", "重启应恢复已写入的作品及标题")
}

private func profileLayerOpacity(_ g: GPU) {
    let e = Engine(g, width: 3000, height: 4000)
    for i in 0..<8 {
        if i > 0 { e.add(.paint) }
        fillTestLayer(e, e.doc.active, i)
        e.doc.layers[e.doc.active]!.info.opacity = 0.55
    }
    func measure(_ description: String, viewport: CGRect?, drag: Bool) {
        e.invalidate()
        if drag { e.beginOpacityAdjustment(e.doc.active) }
        var times: [Double] = []
        for i in 0..<37 {
            autoreleasepool {
                let start = ProcessInfo.processInfo.systemUptime
                e.doc.layers[e.doc.active]!.info.opacity = i.isMultiple(of: 2) ? 0.6 : 0.72
                if drag { e.invalidateAppearance(of: e.doc.active) } else { e.invalidate() }
                let cb = g.command()
                e.updateCache(cb, in: viewport)
                cb.commit()
                cb.waitUntilCompleted()
                if i >= 5 { times.append((ProcessInfo.processInfo.systemUptime - start) * 1000) }
            }
        }
        e.endOpacityAdjustment()
        times.sort()
        print(String(format: "%@ P50 %.2f ms, P95 %.2f ms", description, times[16], times[30]))
    }
    measure("8 full layers, full recomposition", viewport: nil, drag: false)
    measure("8 full layers, opacity drag", viewport: e.doc.bounds, drag: true)
    measure("8 full layers, 1024 × 768 viewport drag", viewport: CGRect(x: 256, y: 256, width: 1024, height: 768), drag: true)
}

private func benchmark(_ g: GPU) throws {
    let e = Engine(g, width: 3000, height: 4000)
    fillTestLayer(e, e.doc.active, 6)
    e.add(.paint)
    let active = e.doc.active
    fillTestLayer(e, active, 6)
    let target = g.texture(2048, 1800, .bgra8Unorm, render: true)
    let desc = MTLRenderPassDescriptor()
    desc.colorAttachments[0].texture = target
    desc.colorAttachments[0].loadAction = .clear
    desc.colorAttachments[0].storeAction = .store
    func frame() throws {
        let cb = g.command()
        e.updateCache(cb)
        let encoder = cb.makeRenderCommandEncoder(descriptor: desc)!
        encoder.setRenderPipelineState(g.tilesPipeline)
        let size = CGSize(width: 1024, height: 900)
        let z = 0.212
        let offset = CGPoint(x: 194, y: 26)
        g.drawQuad(
            encoder, e.ground!, CGRect(origin: offset, size: CGSize(width: 3000 * z, height: 4000 * z)), size,
            options: V4(1, 8, 0, 0))
        for (key, t) in e.cache {
            let r = key.rect.intersection(e.doc.bounds)
            g.drawQuad(
                encoder, t,
                CGRect(x: offset.x + r.minX * z, y: offset.y + r.minY * z, width: r.width * z, height: r.height * z), size,
                uv: V4(0, 0, Float(r.width) / 256, Float(r.height) / 256), options: V4(1, 8, 0, 0))
        }
        encoder.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
    }
    try frame()
    print(
        "3000×4000 / 2 full raster layers + paper / spectral on / 2048×1800 Retina offscreen composite / 120 frames per tool / CPU submit-to-GPU-complete"
    )
    for (index, name) in (Brush.allCases.map(\.title) + ["双轴涂抹", "大笔尖鬃毛", "大笔尖涂抹"]).enumerated() {
        let tool: Tool = [5, 7].contains(index) ? .smudge : .brush
        var s = BrushSettings()
        s.brush = index == 6 ? .bristle : (Brush(rawValue: index) ?? .hard)
        s.size = [64, 128, 19, 70, 10, 96, 512, 512][index]
        s.color = InkColor(hex: 0xe9b843)
        s.pigment = true
        var sampler = StrokeSampler(s, tool)
        _ = e.beginStroke(s, tool)
        var samples = [Double]()
        for f in 0..<128 {
            try autoreleasepool {
                let start = ProcessInfo.processInfo.systemUptime
                var ds = [Dab]()
                for j in 0..<2 {
                    let t = Double(f * 2 + j) / 255.0
                    let p = CGPoint(x: 640 + 1690 * t, y: 1580 + 120 * sin(t * 11) + Double(index) * 10)
                    ds.append(
                        contentsOf: sampler.input(
                            Sample(point: p, pressure: Float(0.55 + 0.38 * sin(t * 4.1)), tilt: V2(0.2, 0.3), time: t)))
                }
                e.paint(ds)
                try frame()
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                if f >= 8 { samples.append(ms) }
            }
        }
        e.endStroke()
        let sorted = samples.sorted()
        print(
            String(
                format: "%@ %.0f px    p50 %.2f ms    p95 %.2f ms    p99 %.2f ms", name, s.size, sorted[60], sorted[113],
                sorted[118]))
    }
    print("Working raster tiles:", e.doc.layers.values.reduce(0) { $0 + $1.tiles.count }, "composited:", e.cache.count)
}
private func testBrushCatalog(_ c: inout Check) throws {
    let suite = "inkstone.brush-tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = BrushPresetStore(defaults: defaults)
    let factory = BrushCatalog.factory
    let factoryGroups = BrushPresetGroup.allCases.filter { $0 != .custom }

    try c.test(Set(factory.map(\.group)) == Set(factoryGroups), "出厂笔刷覆盖厚涂、素描与质感")
    try c.test(Set(factory.map(\.id)).count == factory.count, "出厂笔刷标识互不冲突")
    try c.test(Brush.allCases.allSatisfy { brush in
        let preset = BrushCatalog.factoryPreset(for: brush)
        return preset.recipe.brush == brush && store.preset(id: preset.id) == preset
    }, "每种已有笔刷仍能定位到对应的出厂预设")
    let sketches = factory.filter { $0.group == .sketching }
    try c.test(sketches.allSatisfy { $0.recipe.brush == .pencil } &&
        sketches.first?.recipe.profile != sketches.last?.recipe.profile, "同一画笔引擎可提供不同素描笔尖")
    try c.test(store.presets.isEmpty, "新自定义笔刷库为空")

    var original = BrushSettings()
    BrushCatalog.factoryPreset(for: .pencil).recipe.apply(to: &original)
    original.size = 27
    original.opacity = 0.61
    original.profile.grain = CharcoalGrain(intensity: 0.73, size: 2.4)
    original.profile.smoothing = 0.28
    let savedRecipe = BrushRecipe(original)
    let first = try store.add(title: "  临摹铅笔  ", recipe: savedRecipe)
    original.profile.flow = 0.23
    original.pigment = true
    let second = try store.add(title: "临摹铅笔", recipe: BrushRecipe(original))
    let reloaded = BrushPresetStore(defaults: UserDefaults(suiteName: suite)!)
    try c.test(first.title == "临摹铅笔" && first.id != second.id && reloaded.presets == [first, second],
               "同名同引擎的自定义笔刷独立持久化")

    var target = BrushSettings()
    target.color = InkColor(hex: 0x5d3471)
    target.smudgeDither = true
    target.wandContiguous = false
    let savedColor = target.color
    let otherProfile = target.profiles[.hard]
    first.recipe.apply(to: &target)
    try c.test(BrushRecipe(target) == savedRecipe && target.profiles[.hard] == otherProfile,
               "载入笔刷时完整恢复笔尖参数、尺寸、不透明度和颜料混色")
    try c.test(target.color == savedColor && target.smudgeDither && !target.wandContiguous,
               "载入笔刷时保留当前颜色和其他工具参数")

    let renamed = try reloaded.rename(id: first.id, title: "素描稿")
    try c.test(renamed.id == first.id && renamed.title == "素描稿" && renamed.recipe == savedRecipe &&
        store.preset(id: first.id) == renamed, "改名保留标识且其他工作区读到新名称")
    try store.remove(id: first.id)
    try c.test(reloaded.presets == [second] && reloaded.preset(id: first.id) == nil,
               "删除一个自定义笔刷不会改变同引擎的其他笔刷")
    try c.test((try? store.rename(id: second.id, title: " \n ")) == nil && store.preset(id: second.id) == second,
               "拒绝空白名称并保留原有笔刷")
    try c.test((try? store.remove(id: BrushCatalog.defaultPreset.id)) == nil &&
        store.preset(id: BrushCatalog.defaultPreset.id) == BrushCatalog.defaultPreset,
        "自定义笔刷操作不影响出厂笔刷")
    target.opacity = .nan
    try c.test((try? store.add(title: "异常数据", recipe: BrushRecipe(target))) == nil && store.presets == [second],
               "笔刷写入失败时保留已保存的记录")
}
private func testSketchBrushPresets(_ g: GPU, _ c: inout Check) throws {
    let sketches = BrushCatalog.factory.filter { $0.group == .sketching }
    guard let hard = sketches.first(where: { $0.id == "graphite-2h" }),
          let soft = sketches.first(where: { $0.id == "graphite-6b" })
    else { throw InkError("缺少素描用的硬石墨或软石墨预设") }
    let everyday = BrushCatalog.factoryPreset(for: .pencil)

    func mark(_ preset: BrushPreset, pressure: Float, tilt: V2 = .zero) -> (width: Double, alpha: Double) {
        let e = blank(g, 186, 142)
        var settings = BrushSettings()
        preset.recipe.apply(to: &settings)
        _ = e.beginStroke(settings, .brush, grainSeed: 0xc2345209)
        var sampler = StrokeSampler(settings, .brush)
        var dabs: [Dab] = []
        for index in 0...120 {
            dabs.append(contentsOf: sampler.input(Sample(
                point: CGPoint(x: 31 + index, y: 73), pressure: pressure, tilt: tilt, time: Double(index) / 50)))
        }
        dabs.append(contentsOf: sampler.finish())
        e.paint(dabs)
        e.endStroke()

        let pixels = e.mergedPixels()
        let columns = 62...122
        var count = 0
        var centerTotal = 0
        for x in columns {
            for y in 0..<e.doc.height {
                let alpha = Int(pixels[(y * e.doc.width + x) * 4 + 3])
                if alpha > 15 { count += 1 }
                if (72...74).contains(y) { centerTotal += alpha }
            }
        }
        return (Double(count) / Double(columns.count), Double(centerTotal) / Double(columns.count * 3))
    }

    let lightHard = mark(hard, pressure: 0.23)
    let lightEveryday = mark(everyday, pressure: 0.23)
    let lightSoft = mark(soft, pressure: 0.23)
    try c.test(0 < lightHard.width && lightHard.width < lightEveryday.width &&
        lightEveryday.width < lightSoft.width &&
        lightHard.alpha + 25 < lightEveryday.alpha && lightEveryday.alpha + 25 < lightSoft.alpha,
        "三款石墨在相同轻压下依次留下更宽、更深的笔迹")
    let firmHard = mark(hard, pressure: 0.78)
    let firmEveryday = mark(everyday, pressure: 0.78)
    let firmSoft = mark(soft, pressure: 0.78)
    try c.test(firmHard.alpha > lightHard.alpha + 45 && firmEveryday.alpha > lightEveryday.alpha + 60 &&
        firmSoft.alpha > lightSoft.alpha + 35, "三款石墨的重压笔迹均加深")
    let sideHard = mark(hard, pressure: 0.78, tilt: V2(0, 0.65))
    let sideEveryday = mark(everyday, pressure: 0.78, tilt: V2(0, 0.65))
    let sideSoft = mark(soft, pressure: 0.78, tilt: V2(0, 0.65))
    try c.test(sideHard.width == firmHard.width && sideEveryday.width > firmEveryday.width * 1.4 &&
        sideSoft.width > firmSoft.width * 1.7, "结构铅笔倾斜时保持细线，另外两款可用侧锋铺灰")
}
private func testAboutCredits(_ c: inout Check) throws {
    try c.test(AppCredits.version() == "1.2.0", "AppCredits 版本号应为 1.2.0")
    try c.test(
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == "1.2.0",
        "Info.plist CFBundleShortVersionString 应为 1.2.0"
    )
    try c.test(AppCredits.copyright() == "© TigerMaxxin 2026", "AppCredits 版权信息应为 © TigerMaxxin 2026")
    try c.test(
        (Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String) == "© TigerMaxxin 2026",
        "Info.plist NSHumanReadableCopyright 应为 © TigerMaxxin 2026"
    )
    let libs = AppCredits.openSourceLibraries()
    try c.test(libs.count == 1, "应列出 1 个第三方开源库")
    let spectral = libs[0]
    try c.test(spectral.name == "Spectral.js" && spectral.version == "3.0.0" && spectral.licenseName == "MIT License",
               "应包含 Spectral.js 3.0.0 与 MIT License")
    try c.test(spectral.licenseText.contains("Copyright (c) 2025 Ronald van Wijnen"),
               "Spectral.js 许可文本应包含原作者版权声明")

    _ = NSApplication.shared
    let about = AboutWindowController()
    try c.test(about.window != nil, "关于窗口应成功创建")
    try c.test(about.versionText == "版本 1.2.0", "关于窗口应显示版本 1.2.0")
    try c.test(about.copyrightText == "© TigerMaxxin 2026", "关于窗口应显示 © TigerMaxxin 2026")
    let labels = about.window?.contentView?.subviews.compactMap { view -> [String] in
        if let tf = view as? NSTextField { return [tf.stringValue] }
        return view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
    }.flatMap { $0 } ?? []
    try c.test(labels.contains("Spectral.js 3.0.0"), "关于窗口应显示 Spectral.js 3.0.0")
    try c.test(about.licenseText.contains("Copyright (c) 2025 Ronald van Wijnen"),
               "关于窗口许可文本应包含 Spectral.js MIT 许可")
}
private func benchmarkAirbrush(_ g: GPU) {
    let width = 3840, height = 2160
    let samples: [Sample] = (0..<180).map { i in
        let t = Double(i) / 179.0
        let x = 520.0 + 2800.0 * t
        let y = 1080.0 + 360.0 * sin(t * 5.0 * Double.pi)
        let p = Float(0.25 + 0.70 * sin(t * Double.pi))
        return Sample(point: CGPoint(x: x, y: y), pressure: p, tilt: .zero, time: t * 1.5)
    }

    func runGPUCase(_ label: String, size: CGFloat, flow: Float, pigment: Bool, prefill: Bool) {
        var settings = BrushSettings()
        settings.brush = .air
        settings.size = size
        settings.opacity = 1.0
        settings.pigment = pigment
        settings.color = InkColor(hex: 0x1a1a1a)
        settings.profile.flow = flow

        func executeOne() -> (ms: Double, dabs: Int) {
            let e = Engine(g, width: width, height: height)
            e.replace(.blank(width, height, paper: false))
            if prefill {
                e.editPixels(fill: InkColor(hex: 0xE8D8C8))
            }
            g.sync()
            var sampler = StrokeSampler(settings, .brush)
            var dabCount = 0
            let t0 = CFAbsoluteTimeGetCurrent()
            _ = e.beginStroke(settings, .brush)
            for s in samples {
                let dabs = sampler.input(s)
                if !dabs.isEmpty {
                    dabCount += dabs.count
                    e.paint(dabs)
                }
            }
            let tail = sampler.finish()
            if !tail.isEmpty {
                dabCount += tail.count
                e.paint(tail)
            }
            e.endStroke()
            g.sync()
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            return (dt, dabCount)
        }

        _ = executeOne() // warm-up
        var totalMs = 0.0
        var dabs = 0
        let runs = 5
        for _ in 0..<runs {
            let r = executeOne()
            totalMs += r.ms
            dabs = r.dabs
        }
        let avgMs = totalMs / Double(runs)
        let msPerDab = avgMs / Double(max(1, dabs))
        let msPer120HzFrame = avgMs / (1.5 * 120.0)
        print(String(format: "BENCH %-40s | dabs=%4d | total=%7.2f ms | ms/dab=%.4f | 120Hz=%.3f ms/frame",
                     (label as NSString).utf8String!, dabs, avgMs, msPerDab, msPer120HzFrame))
    }

    print("=== Airbrush Benchmark (3840x2160, ~4560px zig-zag, 180 samples / 1.5s) ===")
    runGPUCase("512px blank (flow=100%, pigment=off)", size: 512, flow: 1.0, pigment: false, prefill: false)
    runGPUCase("512px blank (flow=100%, pigment=on)", size: 512, flow: 1.0, pigment: true, prefill: false)
    runGPUCase("512px opaque-layer (flow=35%, pigment=off)", size: 512, flow: 0.35, pigment: false, prefill: true)
    runGPUCase("512px opaque-layer (flow=35%, pigment=on)", size: 512, flow: 0.35, pigment: true, prefill: true)
    runGPUCase("128px default (flow=35%, pigment=on)", size: 128, flow: 0.35, pigment: true, prefill: false)

    var cpuSettings = BrushSettings()
    cpuSettings.brush = .air
    cpuSettings.size = 512
    var cpuSamples: [Sample] = []
    cpuSamples.reserveCapacity(10_000)
    for i in 0..<10_000 {
        let t = Double(i) / 9999.0
        cpuSamples.append(Sample(
            point: CGPoint(x: 200.0 + 3400.0 * t, y: 1080.0 + 400.0 * sin(t * 20.0)),
            pressure: Float(0.2 + 0.8 * abs(sin(t * 10.0))),
            tilt: .zero,
            time: t * 2.0
        ))
    }
    do {
        var warm = StrokeSampler(cpuSettings, .brush)
        for s in cpuSamples { _ = warm.input(s) }
        _ = warm.finish()
    }
    var cpuTotalMs = 0.0
    var cpuDabs = 0
    for _ in 0..<5 {
        var sampler = StrokeSampler(cpuSettings, .brush)
        var count = 0
        let t0 = CFAbsoluteTimeGetCurrent()
        for s in cpuSamples { count += sampler.input(s).count }
        count += sampler.finish().count
        cpuTotalMs += (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        cpuDabs = count
    }
    print(String(format: "BENCH %-40s | dabs=%4d | total=%7.3f ms | 10k samples",
                 ("CPU StrokeSampler (10k samples)" as NSString).utf8String!, cpuDabs, cpuTotalMs / 5.0))
}
func runVerification() throws {
    var c = Check()
    if CommandLine.arguments.contains("--about") {
        try testAboutCredits(&c)
        print("PASS:", c.count, "about & credits checks")
        return
    }
    if CommandLine.arguments.contains("--whats-new") {
        try verifyWhatsNew()
        return
    }
    let gpu = try GPU()
    print("Metal:", gpu.device.name)
    if CommandLine.arguments.contains("--shortcuts") {
        try verifyShortcutCore()
        try verifyShortcutsAndBrushResize(gpu)
        return
    }
    if CommandLine.arguments.contains("--liquify") {
        try verifyLiquify(gpu)
        try verifyLiquifyControls(gpu)
        try profileLiquify(gpu)
        return
    }
    if CommandLine.arguments.contains("--layer-masks") {
        try verifyLayerMasks(gpu)
        try verifyLayerMaskControls(gpu)
        return
    }
    if CommandLine.arguments.contains("--layer-composite-profile") {
        profileLayerOpacity(gpu)
        return
    }
    if CommandLine.arguments.contains("--airbrush-benchmark") {
        benchmarkAirbrush(gpu)
        return
    }
    if CommandLine.arguments.contains("--gallery-save") {
        try verifyQueuedPaintingSave(gpu)
        return
    }
    func checkOptimizations() throws {
        try verifyPressureOpacity(gpu)
        try testEraser(gpu, &c)
        try verifySelectionStorage(gpu)
        try verifyColdUndoHistory(gpu)
        c.count += try runNativeStorageVerification(gpu)
        c.count += try runSparseTransformVerification(gpu)
        try testRenderingWorkingSet(gpu, &c)
    }
    if CommandLine.arguments.contains("--memory-optimizations") {
        try checkOptimizations()
        print("PASS: painting storage, compositing, selection and pressure opacity")
        return
    }
    if CommandLine.arguments.contains("--panel-cursor") {
        try verifyPanelCursor(gpu)
        return
    }
    if CommandLine.arguments.contains("--recovery") {
        _ = try runRecoveryVerification(gpu)
        return
    }
    if CommandLine.arguments.contains("--eraser") {
        try verifyEraserAndEyedropper(gpu)
        return
    }
    if CommandLine.arguments.contains("--workspace") {
        try verifyPanelWorkspace(gpu)
        return
    }
    if CommandLine.arguments.contains("--brush-catalog") {
        try testBrushCatalog(&c)
        try testSketchBrushPresets(gpu, &c)
        c.count += try verifyBrushImportAndLibrary(gpu)
        print("PASS:", c.count, "brush catalog checks")
        return
    }
    if CommandLine.arguments.contains("--smudge-thin-line") {
        try testSmudgeThinLine(gpu, &c)
        print("PASS:", c.count, "thin-line smudge checks")
        return
    }
    if CommandLine.arguments.contains("--smudge-profile") {
        profileSmudge(gpu)
        return
    }
    if CommandLine.arguments.contains("--brush-direction") {
        try testBrushDirection(gpu, &c)
        try verifyBrushDirectionDial(gpu)
        print("PASS:", c.count, "brush direction checks and native tip dial")
        return
    }
    if CommandLine.arguments.contains("--paint-tips") {
        try testPaintTips(gpu, &c)
        print("PASS:", c.count, "brush tip rendering checks")
        return
    }
    if CommandLine.arguments.contains("--bottom-options") {
        try verifyBottomOptions(gpu)
        return
    }
    if CommandLine.arguments.contains("--inspector-material") {
        try verifyInspectorMaterial(gpu)
        return
    }
    if CommandLine.arguments.contains("--bucket") {
        try verifyBucketFill(gpu)
        return
    }
    if CommandLine.arguments.contains("--smudge-wand-controls") {
        try testSmudgeDither(gpu, &c)
        try testSmudgePrecision(gpu, &c)
        try verifySmudgeAndWandControls(gpu)
        print("PASS:", c.count, "smudge dither and precision checks")
        return
    }
    if CommandLine.arguments.contains("--willow") {
        try verifyWillow(gpu)
        try verifyWillowControls(gpu)
        return
    }
    if CommandLine.arguments.contains("--stroke-optimization") {
        try verifyStrokeOptimization(gpu)
        try verifyStrokeOptimizationUI(gpu)
        return
    }
    let onlyGradient = CommandLine.arguments.contains("--gradient")
    let onlyFullscreen = CommandLine.arguments.contains("--fullscreen-chrome")
    let onlyTitlebar = CommandLine.arguments.contains("--titlebar")
    let onlyToolInspector = CommandLine.arguments.contains("--tool-inspector")
    if onlyGradient || onlyFullscreen || onlyTitlebar || onlyToolInspector {
        if onlyGradient { try verifyGradientTools(gpu) }
        if onlyToolInspector { try verifyToolInspector(gpu) }
        if onlyTitlebar { try verifyCanvasChrome(gpu, titlebarOnly: true) }
        if onlyFullscreen { try verifyFullscreenChrome(gpu) }
        return
    }
    let onlySmudge = CommandLine.arguments.contains("--smudge")
    let onlyCanvasChrome = CommandLine.arguments.contains("--canvas-chrome")
    if onlySmudge || onlyCanvasChrome {
        if onlySmudge {
            try testSmudge(gpu, &c)
            try testSmudgeThinLine(gpu, &c)
            try testSmudgePressureAndPigment(gpu, &c)
            try testSmudgeGradient(gpu, &c)
            try testSmudgeCoverageOnGray(gpu, &c)
            try testSmudgeTransparentEdge(gpu, &c)
            try testSmudgeWideColorEdge(gpu, &c)
            try testSmudgePigmentPairs(gpu, &c)
            print("PASS:", c.count, "smudge checks")
        }
        if onlyCanvasChrome {
            let before = c.count
            try testMergeDown(gpu, &c)
            print("PASS:", c.count - before, "merge down checks")
            try verifyCanvasChrome(gpu)
        }
        return
    }
    if CommandLine.arguments.contains("--layer-ref") {
        try verifyPlaceImageAsLayer(gpu)
        try verifyReferenceSnapshot()
        try verifyLayerAndReferenceControls(gpu)
        return
    }
    try checkOptimizations()
    try verifyLiquify(gpu)
    try verifyLayerMasks(gpu)
    try verifyWillow(gpu)
    try verifyPlaceImageAsLayer(gpu)
    try verifyReferenceSnapshot()
    try verifyStrokeOptimization(gpu)
    try verifyEraserAndEyedropperCore(gpu)
    try testPaint(gpu, &c)
    try testBrushCatalog(&c)
    try testSketchBrushPresets(gpu, &c)
    c.count += try verifyBrushImportAndLibrary(gpu)
    try testBrushes(gpu, &c)
    try testAirbrushModernization(gpu, &c)
    try testBrushParameters(gpu, &c)
    try testPaintTips(gpu, &c)
    try testBrushDirection(gpu, &c)
    try testCharcoal(gpu, &c)
    try testMagicWand(gpu, &c)
    try testColorMath(&c)
    try testSmudge(gpu, &c)
    try testSmudgeThinLine(gpu, &c)
    try testSmudgePressureAndPigment(gpu, &c)
    try testSmudgeGradient(gpu, &c)
    try testSmudgeCoverageOnGray(gpu, &c)
    try testSmudgePigmentPairs(gpu, &c)
    try testMergeDown(gpu, &c)
    try testSpectralNoWhiteHalo(gpu, &c)
    try testTransformsAndFiles(gpu, &c)
    try testPSDImport(gpu, &c)
    try testColorSpaceAndExport(gpu, &c)
    try testLibraryAndVault(gpu, &c)
    c.count += try runRecoveryVerification(gpu)
    try testAboutCredits(&c)
    try verifyShortcutCore()
    try benchmark(gpu)
    print("PASS:", c.count, "checks")
    if CommandLine.arguments.contains("--interface") {
        try verifyLiquifyControls(gpu)
        try verifyLayerMaskControls(gpu)
        try verifyWillowControls(gpu)
        try verifyLayerAndReferenceControls(gpu)
        try verifyStrokeOptimizationUI(gpu)
        try verifyEraserAndEyedropperUI(gpu)
        try verifyShortcutsAndBrushResize(gpu)
        try verifyWhatsNew()
        try verifyWindow(gpu)
    }
}
