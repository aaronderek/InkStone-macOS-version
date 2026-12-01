import AppKit
import Foundation
import Metal

private func readPixel(_ engine: Engine, _ x: Int, _ y: Int, layer: UUID? = nil) -> [Int] {
    engine.gpu.sync()
    guard let tile = engine.doc.layers[layer ?? engine.doc.active]?.tiles[TileKey(x: x / tileSide, y: y / tileSide)] else {
        return [0, 0, 0, 0]
    }
    var pixel = [UInt8](repeating: 0, count: 4)
    tile.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
    return pixel.map(Int.init)
}

private func readMaskPixel(_ engine: Engine, _ x: Int, _ y: Int, layer: UUID? = nil) -> Int {
    engine.gpu.sync()
    guard let mask = engine.doc.layers[layer ?? engine.doc.active]?.layerMask else { return -1 }
    guard let tile = mask.tiles[TileKey(x: x / tileSide, y: y / tileSide)] else { return Int(mask.background) }
    var pixel = [UInt8](repeating: 0, count: 4)
    tile.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
    return Int(pixel[0])
}

private func renderDisplayPixels(_ engine: Engine, now: TimeInterval) -> [UInt8] {
    let w = engine.doc.width, h = engine.doc.height
    let cb = engine.gpu.command()
    let tiles = engine.displayTiles(cb, in: engine.doc.bounds, now: now)
    let ground = engine.ground!
    cb.commit()
    cb.waitUntilCompleted()

    var bg: UInt32 = 0
    ground.getBytes(&bg, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
    var out = [UInt8](repeating: 0, count: w * h * 4)
    out.withUnsafeMutableBytes { raw in
        raw.bindMemory(to: UInt32.self).initialize(repeating: bg)
        for (key, tile) in tiles {
            let rect = key.rect.intersection(engine.doc.bounds)
            guard !rect.isNull, !rect.isEmpty else { continue }
            let tx = Int(rect.minX), ty = Int(rect.minY)
            let rw = Int(rect.width), rh = Int(rect.height)
            tile.getBytes(
                raw.baseAddress!.advanced(by: (ty * w + tx) * 4),
                bytesPerRow: w * 4,
                from: MTLRegionMake2D(0, 0, rw, rh),
                mipmapLevel: 0)
        }
    }
    return out
}

private func makeBrushSettings(_ brush: Brush, size: CGFloat = 28, opacity: Float = 1, color: Int = 0x3060a0) -> BrushSettings {
    var settings = BrushSettings()
    BrushCatalog.factoryPreset(for: brush).recipe.apply(to: &settings)
    settings.size = size
    settings.opacity = opacity
    settings.color = InkColor(hex: color)
    return settings
}

private func fillRectOnActiveLayer(_ engine: Engine, _ rect: CGRect, color: Int) {
    let w = engine.doc.width, h = engine.doc.height
    var sel = [UInt8](repeating: 0, count: w * h)
    let x0 = max(0, Int(rect.minX)), x1 = min(w, Int(rect.maxX))
    let y0 = max(0, Int(rect.minY)), y1 = min(h, Int(rect.maxY))
    for y in y0..<y1 {
        for x in x0..<x1 {
            sel[y * w + x] = 255
        }
    }
    engine.setSelection(sel)
    engine.editPixels(fill: InkColor(hex: color))
    engine.setSelection(nil)
}

private func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
}

private func colorClose(_ a: InkColor?, _ b: InkColor, tol: Float = 0.03) -> Bool {
    guard let a else { return false }
    return abs(a.r - b.r) <= tol && abs(a.g - b.g) <= tol && abs(a.b - b.b) <= tol
}

func verifyEraserAndEyedropper(_ gpu: GPU) throws {
    try verifyEraserAndEyedropperCore(gpu)
    try verifyEraserAndEyedropperUI(gpu)
    print("PASS: eraser (transparent ink + brush-library eraser) and eyedropper full suite")
}

func verifyEraserAndEyedropperCore(_ gpu: GPU) throws {
    // 1. Method A: Textured brushes erasing via transparent foreground ink (Tool.brush, erasing: true).
    do {
        let engine = Engine(gpu, width: 512, height: 128)
        engine.replace(.blank(512, 128, paper: false))
        fillRectOnActiveLayer(engine, CGRect(x: 0, y: 0, width: 256, height: 128), color: 0x3060a0)
        guard engine.doc.layers[engine.doc.active]?.tiles[TileKey(x: 1, y: 0)] == nil else {
            throw InkError("测试初始化应保持右侧瓦片稀疏未分配")
        }

        for brush in [Brush.pencil, .bristle, .air, .nineteen] {
            var s = makeBrushSettings(brush, size: 32, opacity: 1, color: 0x00ff00)
            s.profile.pressureSizeEnabled = false
            s.profile.pressureFlowEnabled = false
            s.profile.pressureOpacityEnabled = false
            guard engine.beginStroke(s, .brush, erasing: true, grainSeed: 1337) else {
                throw InkError("透明色笔刷擦除未启动：\(brush.title)")
            }
            var sampler = StrokeSampler(s, .brush)
            var dabs: [Dab] = []
            for i in 0...10 {
                let sample = Sample(point: CGPoint(x: 40 + Double(i) * 14, y: 64), pressure: 0.9, tilt: .zero, time: Double(i) * 0.01)
                dabs.append(contentsOf: sampler.input(sample))
            }
            engine.paint(dabs)
            engine.endStroke()

            let alphaAfter = readPixel(engine, 110, 64)[3]
            guard alphaAfter < 255 else {
                throw InkError("透明色笔刷（\(brush.title)）未降低中心像素不透明度：alpha=\(alphaAfter)")
            }
            guard engine.past.last?.label == "透明色擦除" else {
                throw InkError("透明色笔刷擦除撤销标题错误：\(engine.past.last?.label ?? "nil")")
            }
            engine.undo()
            guard readPixel(engine, 110, 64)[3] == 255 else {
                throw InkError("透明色擦除撤销后未恢复满不透明度：\(brush.title)")
            }
        }

        // Sparse empty tile must NOT be allocated when erasing over bare canvas.
        let sparseErase = makeBrushSettings(.hard, size: 36, opacity: 1, color: 0xff0000)
        guard engine.beginStroke(sparseErase, .brush, erasing: true) else {
            throw InkError("空瓦片透明色擦除应允许开始")
        }
        engine.paint([Dab(shape: V4(360, 64, 18, 1), dynamics: V4(0, 1, 1, 0))])
        engine.endStroke()
        guard engine.doc.layers[engine.doc.active]?.tiles[TileKey(x: 1, y: 0)] == nil else {
            throw InkError("在空瓦片上使用透明色擦除不应分配新瓦片")
        }

        // 2. Alpha Lock guards: transparent brush, dedicated eraser, willow erase, and clearBucket must all be blocked.
        engine.toggleLock()
        guard !engine.beginStroke(sparseErase, .brush, erasing: true) else {
            throw InkError("锁定透明像素时应阻止透明色画笔擦除")
        }
        guard !engine.beginStroke(sparseErase, .eraser) else {
            throw InkError("锁定透明像素时应阻止橡皮擦工具")
        }
        guard !engine.beginWillow(at: CGPoint(x: 40, y: 40), zoom: 1, color: InkColor(hex: 0), opacity: 1, mode: .erase, pigment: false) else {
            throw InkError("锁定透明像素时应阻止柳叶擦除")
        }
        let lockedBefore = readPixel(engine, 64, 64)
        var bucketCov = [UInt8](repeating: 0, count: 512 * 128)
        for y in 40..<88 {
            for x in 40..<88 { bucketCov[y * 512 + x] = 255 }
        }
        engine.clearBucket(bucketCov)
        guard readPixel(engine, 64, 64) == lockedBefore else {
            throw InkError("锁定透明像素时透明油漆桶清除不应修改像素")
        }

        // Unlock Alpha Lock -> clearBucket clears contiguous area cleanly.
        engine.toggleLock()
        engine.clearBucket(bucketCov)
        guard readPixel(engine, 64, 64)[3] == 0, readPixel(engine, 10, 10)[3] == 255,
              engine.past.last?.label == "油漆桶擦除" else {
            throw InkError("透明油漆桶未正确清除选定区域像素：center=\(readPixel(engine, 64, 64)) corner=\(readPixel(engine, 10, 10)) label=\(engine.past.last?.label ?? "nil")")
        }
        engine.undo()
        guard readPixel(engine, 64, 64)[3] == 255 else {
            throw InkError("透明油漆桶撤销未恢复像素")
        }

        // 3. Layer Mask + transparent brush paints black (0) onto mask without erasing mask alpha.
        engine.createLayerMask(.white)
        var maskBrush = makeBrushSettings(.hard, size: 32, opacity: 1, color: 0x000000)
        maskBrush.profile.hardness = 1
        guard engine.beginStroke(maskBrush, .brush, erasing: true) else {
            throw InkError("图层蒙版编辑下应允许透明色画笔涂黑隐藏")
        }
        engine.paint([Dab(shape: V4(64, 64, 16, 1), dynamics: V4(0, 1, 1, 0))])
        engine.endStroke()
        guard readMaskPixel(engine, 64, 64) == 0, readMaskPixel(engine, 10, 10) == 255 else {
            throw InkError("蒙版上透明色画笔应涂黑隐藏，实际 mask=\(readMaskPixel(engine, 64, 64))")
        }
        engine.active(engine.doc.active)
        engine.removeLayerMask(applying: false)
    }

    // 4. Gradient transparent stops are halo-free.
    do {
        let red = InkColor(hex: 0xff0000)
        let blue = InkColor(hex: 0x0000ff)
        let fgTrans = GradientPreset.colors.stops(foreground: red, background: blue, foregroundTransparent: true, backgroundTransparent: false)
        guard fgTrans.count == 2, fgTrans[0].opacity == 0, fgTrans[0].color == blue, fgTrans[1].opacity == 1, fgTrans[1].color == blue else {
            throw InkError("前景透明渐变起点应采用背景色 RGB 避免灰边")
        }
        let bgTrans = GradientPreset.colors.stops(foreground: red, background: blue, foregroundTransparent: false, backgroundTransparent: true)
        guard bgTrans.count == 2, bgTrans[0].opacity == 1, bgTrans[0].color == red, bgTrans[1].opacity == 0, bgTrans[1].color == red else {
            throw InkError("背景透明渐变终点应采用前景色 RGB 避免灰边")
        }
        let bothTrans = GradientPreset.colors.stops(foreground: red, background: blue, foregroundTransparent: true, backgroundTransparent: true)
        guard bothTrans.count == 2, bothTrans[0].opacity == 0, bothTrans[1].opacity == 0 else {
            throw InkError("双透明渐变两端不透明度均应为 0")
        }
    }

    // 5. Display-only StrokePrediction during erase (both Method A and Method B): reduces alpha ahead without pigment flash, skips empty tiles.
    do {
        for (label, tool, erasing) in [("透明色画笔", Tool.brush, true), ("笔刷库橡皮擦", Tool.eraser, false)] {
            let engine = Engine(gpu, width: 512, height: 96)
            engine.replace(.blank(512, 96, paper: false))
            fillRectOnActiveLayer(engine, CGRect(x: 0, y: 0, width: 256, height: 96), color: 0xff0000)

            var settings = makeBrushSettings(.hard, size: 18, opacity: 1, color: 0x00ff00) // bright green to catch any pigment flash
            settings.pigment = true
            settings.profile.hardness = 1
            settings.profile.flow = 1
            settings.profile.pressureSizeEnabled = false
            settings.profile.pressureFlowEnabled = false
            settings.profile.predictionMs = 20
            var sampler = StrokeSampler(settings, tool, viewScale: 1)

            guard engine.beginStroke(settings, tool, erasing: erasing, grainSeed: 42) else {
                throw InkError("预测擦除测试未能开始：\(label)")
            }
            var sawPredictedErase = false
            for idx in 0...10 {
                let sample = Sample(point: CGPoint(x: 20 + Double(idx) * 14, y: 48), pressure: 1, tilt: .zero, time: Double(idx) * 0.008)
                engine.paint(sampler.input(sample))
                let predicted = sampler.predictedDabs()
                if idx == 8, !predicted.isEmpty {
                    let now = 10.0
                    let committedBefore = try engine.readMergedPixels()
                    engine.setPrediction(predicted, expiresIn: 0.1, now: now)
                    let display = renderDisplayPixels(engine, now: now + 0.005)
                    let committedAfter = try engine.readMergedPixels()
                    guard committedBefore == committedAfter else {
                        throw InkError("预测擦除预览不得修改已提交图层像素：\(label)")
                    }
                    // Scan pixels ahead of current stroke tip (x in 140..<210, y == 48) for lower alpha and ZERO green flash.
                    for x in 140..<210 {
                        let off = (48 * 512 + x) * 4
                        let commA = Int(committedBefore[off + 3])
                        let dispG = Int(display[off + 1])
                        let dispA = Int(display[off + 3])
                        guard dispG == 0 else {
                            throw InkError("预测擦除闪烁了不透明颜料（G=\(dispG) at x=\(x)）：\(label)")
                        }
                        if commA == 255 && dispA < 200 {
                            sawPredictedErase = true
                        }
                    }
                }
            }
            guard sawPredictedErase else {
                throw InkError("预测擦除未在笔尖前方显示透明擦除预览：\(label)")
            }

            // Predict over sparse empty tile (1, 0): must stay completely transparent with zero pigment flash.
            let emptyDab = Dab(shape: V4(340, 48, 12, 1), dynamics: V4(0, 1, 1, 0))
            engine.setPrediction([emptyDab], expiresIn: 0.1, now: 20.0)
            let displayEmpty = renderDisplayPixels(engine, now: 20.005)
            let offEmpty = (48 * 512 + 340) * 4
            guard displayEmpty[offEmpty] == 0 && displayEmpty[offEmpty + 1] == 0 && displayEmpty[offEmpty + 2] == 0 && displayEmpty[offEmpty + 3] == 0 else {
                throw InkError("空瓦片上的擦除预测不应合成任何像素：\(label)")
            }
            engine.endStroke()
        }
    }

    // 6. Method B: Brush-Library Eraser supports textured stamps & airHold buildup.
    do {
        let engine = Engine(gpu, width: 128, height: 128)
        engine.replace(.blank(128, 128, paper: false))
        engine.editPixels(fill: InkColor(hex: 0x204080))

        // Airbrush eraser with airHold reduces alpha progressively while stationary.
        var air = makeBrushSettings(.air, size: 42, opacity: 1)
        air.profile.pressureSizeEnabled = false
        air.profile.pressureFlowEnabled = false
        var airSampler = StrokeSampler(air, .eraser)
        guard engine.beginStroke(air, .eraser) else { throw InkError("喷枪橡皮擦未启动") }
        let holdSample = Sample(point: CGPoint(x: 64, y: 64), pressure: 0.8, tilt: .zero, time: 0)
        engine.paint(airSampler.input(holdSample))
        let afterTap = readPixel(engine, 64, 64)[3]
        var holdDabs: [Dab] = []
        for i in 1...12 {
            let s = Sample(point: CGPoint(x: 64, y: 64), pressure: 0.8, tilt: .zero, time: Double(i) * 0.05)
            holdDabs.append(contentsOf: airSampler.airHold(s, elapsed: 0.05))
        }
        guard !holdDabs.isEmpty else { throw InkError("喷枪橡皮擦应支持停留持续出墨（airHold）") }
        engine.paint(holdDabs)
        engine.endStroke()
        let afterHold = readPixel(engine, 64, 64)[3]
        guard afterHold < afterTap else {
            throw InkError("喷枪橡皮擦停留应持续加深擦除：tap=\(afterTap), hold=\(afterHold)")
        }

        // Grain pencil eraser produces textured non-uniform alpha vs solid hard eraser.
        engine.editPixels(fill: InkColor(hex: 0x204080))
        var pencil = makeBrushSettings(.pencil, size: 30, opacity: 1)
        pencil.profile.pressureSizeEnabled = false
        pencil.profile.pressureFlowEnabled = false
        var pencilSampler = StrokeSampler(pencil, .eraser)
        guard engine.beginStroke(pencil, .eraser, grainSeed: 777) else { throw InkError("铅笔质感橡皮擦未启动") }
        var pencilDabs: [Dab] = []
        for i in 0...14 {
            pencilDabs.append(contentsOf: pencilSampler.input(Sample(point: CGPoint(x: 24 + Double(i) * 5, y: 64), pressure: 0.7, tilt: .zero, time: Double(i) * 0.01)))
        }
        engine.paint(pencilDabs)
        engine.endStroke()
        var alphas: Set<Int> = []
        for x in 32..<92 { alphas.insert(readPixel(engine, x, 64)[3]) }
        guard alphas.count >= 4, alphas.min()! < 255 else {
            throw InkError("质感笔刷作为橡皮擦应保留纸纹质感差异：uniqueAlphas=\(alphas.count)")
        }
    }

    // 7. Eyedropper Engine.sample(_:source:) thorough verification (allLayers vs currentLayer).
    do {
        let engine = Engine(gpu, width: 512, height: 256)
        engine.replace(.blank(512, 256, paper: true))
        let paperID = engine.doc.roots.first!
        fillRectOnActiveLayer(engine, CGRect(x: 0, y: 0, width: 256, height: 256), color: 0xff0000)

        engine.add(.paint)
        let blueLayerID = engine.doc.active
        fillRectOnActiveLayer(engine, CGRect(x: 16, y: 16, width: 80, height: 80), color: 0x0000ff)
        engine.attribute(blueLayerID, "blend") {
            $0.opacity = 0.5
            $0.blend = .multiply
        }

        let pureBlue = InkColor(hex: 0x0000ff)
        let pureRed = InkColor(hex: 0xff0000)
        let pureWhite = InkColor(hex: 0xffffff)

        // (a) Composite vs Current Layer ignoring opacity & multiply blend mode
        let allAtBlue = engine.sample(CGPoint(x: 48, y: 48), source: .allLayers)
        let curAtBlue = engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer)
        guard !colorClose(allAtBlue, pureBlue, tol: 0.1), colorClose(curAtBlue, pureBlue) else {
            throw InkError("吸管当前图层取色应忽略图层不透明度和混合模式，还原纯蓝：all=\(String(describing: allAtBlue)) cur=\(String(describing: curAtBlue))")
        }

        // (b) Transparent pixel in non-empty tile & sparse empty tile return nil for .currentLayer
        guard colorClose(engine.sample(CGPoint(x: 160, y: 48), source: .allLayers), pureRed),
              engine.sample(CGPoint(x: 160, y: 48), source: .currentLayer) == nil,
              colorClose(engine.sample(CGPoint(x: 300, y: 48), source: .allLayers), pureWhite),
              engine.sample(CGPoint(x: 300, y: 48), source: .currentLayer) == nil else {
            throw InkError("当前图层透明像素及稀疏空瓦片应返回 nil")
        }

        // (c) Opacity == 0 and visible == false return nil for .currentLayer
        engine.attribute(blueLayerID, "zero") { $0.opacity = 0 }
        guard engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer) == nil else {
            throw InkError("0% 不透明度的当前图层应返回 nil")
        }
        engine.attribute(blueLayerID, "restore") { $0.opacity = 0.5 }
        engine.attribute(blueLayerID, "hide") { $0.visible = false }
        guard engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer) == nil else {
            throw InkError("隐藏的当前图层应返回 nil")
        }
        engine.attribute(blueLayerID, "show") { $0.visible = true }

        // (d) Enabled Layer Mask masks out pixels where mask == 0; disabled mask ignores mask; uniform hidden mask returns nil
        engine.createLayerMask(.white)
        engine.active(blueLayerID)
        guard colorClose(engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer), pureBlue) else {
            throw InkError("全白蒙版下当前图层应可正常取色")
        }
        engine.active(blueLayerID, mask: true)
        var blackBrush = makeBrushSettings(.hard, size: 24, opacity: 1, color: 0x000000)
        blackBrush.profile.hardness = 1
        _ = engine.beginStroke(blackBrush, .brush)
        engine.paint([Dab(shape: V4(48, 48, 12, 1), dynamics: V4(0, 1, 1, 0))])
        engine.endStroke()
        engine.active(blueLayerID)

        guard engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer) == nil,
              colorClose(engine.sample(CGPoint(x: 80, y: 48), source: .currentLayer), pureBlue) else {
            throw InkError("启用的图层蒙版黑色区域应返回 nil，白色区域正常取色")
        }
        engine.toggleLayerMask()
        guard colorClose(engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer), pureBlue) else {
            throw InkError("停用图层蒙版后应忽略蒙版并返回当前图层颜色")
        }
        engine.removeLayerMask(applying: false)
        engine.createLayerMask(.black)
        engine.active(blueLayerID)
        guard engine.sample(CGPoint(x: 80, y: 48), source: .currentLayer) == nil else {
            throw InkError("全黑默认背景蒙版应返回 nil")
        }
        engine.removeLayerMask(applying: false)

        // (e) Uncommitted floating transform moved to sparse tile (1, 0) samples at transformed location
        guard engine.startTransform(), let floating = engine.floating else {
            throw InkError("吸管自由变换测试未能启动变换")
        }
        engine.setTransform(floating.transform.concatenating(CGAffineTransform(translationX: 260, y: 0)))
        guard colorClose(engine.sample(CGPoint(x: 308, y: 48), source: .currentLayer), pureBlue),
              engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer) == nil else {
            throw InkError("当前图层吸管取色应反映未提交的自由变换位置")
        }
        engine.cancelTransform()

        // (e2) Regression #5: sampleCurrentLayer while doc.editingMask == true with an active mask transform
        //      must sample transformed mask coverage and underlying untransformed paint pixels (never white mask as paint!).
        engine.add(.paint)
        let maskTransformLayerID = engine.doc.active
        fillRectOnActiveLayer(engine, CGRect(x: 0, y: 0, width: 256, height: 128), color: 0x0000ff)
        engine.createLayerMask(.black)
        var whiteMaskBrush = makeBrushSettings(.hard, size: 48, opacity: 1, color: 0xffffff)
        whiteMaskBrush.profile.hardness = 1
        _ = engine.beginStroke(whiteMaskBrush, .brush)
        engine.paint([Dab(shape: V4(64, 64, 24, 1), dynamics: V4(0, 1, 1, 0))])
        engine.endStroke()
        guard engine.doc.editingMask,
              colorClose(engine.sample(CGPoint(x: 64, y: 64), source: .currentLayer), pureBlue),
              engine.sample(CGPoint(x: 184, y: 64), source: .currentLayer) == nil
        else {
            throw InkError("回归 #5 前置状态异常：蒙版变换前当前图层吸管取样不符合预期")
        }
        guard engine.startTransform(), let maskFloating = engine.floating else {
            throw InkError("回归 #5 前置状态异常：未能启动图层蒙版自由变换")
        }
        engine.setTransform(maskFloating.transform.concatenating(CGAffineTransform(translationX: 120, y: 0)))
        let oldSpotColor = engine.sample(CGPoint(x: 64, y: 64), source: .currentLayer)
        let movedSpotColor = engine.sample(CGPoint(x: 184, y: 64), source: .currentLayer)
        guard oldSpotColor == nil, colorClose(movedSpotColor, pureBlue) else {
            throw InkError("回归 #5 失败：编辑蒙版并存在未提交蒙版变换时 sampleCurrentLayer 取样错误: old=\(String(describing: oldSpotColor)) moved=\(String(describing: movedSpotColor))")
        }
        engine.cancelTransform()
        engine.active(maskTransformLayerID)
        engine.removeLayerMask(applying: false)
        engine.removeLayer()
        engine.active(blueLayerID)

        // (f) Active .paper layer samples white when visible, nil when hidden
        engine.active(paperID)
        guard colorClose(engine.sample(CGPoint(x: 300, y: 48), source: .currentLayer), pureWhite) else {
            throw InkError("纸张图层作为当前图层时应取样纯白色")
        }
        engine.attribute(paperID, "hidePaper") { $0.visible = false }
        guard engine.sample(CGPoint(x: 300, y: 48), source: .currentLayer) == nil else {
            throw InkError("隐藏纸张图层时应返回 nil")
        }
        engine.attribute(paperID, "showPaper") { $0.visible = true }

        // (g) Active .group layer composites only group children, ignoring outside layers
        engine.active(blueLayerID)
        engine.groupActive()
        let groupID = engine.doc.parent(of: blueLayerID)!
        engine.active(groupID)
        let groupAtBlue = engine.sample(CGPoint(x: 48, y: 48), source: .currentLayer)
        let groupOutsideBlue = engine.sample(CGPoint(x: 160, y: 48), source: .currentLayer)
        guard colorClose(groupAtBlue, pureBlue), groupOutsideBlue == nil else {
            throw InkError("图层组作为当前图层时应仅合成组内子图层：blue=\(String(describing: groupAtBlue)) outside=\(String(describing: groupOutsideBlue))")
        }
    }

    print("PASS: eraser & eyedropper core engine (Method A, Method B, prediction, alpha lock, mask, gradient, sample currentLayer)")
}

func verifyEraserAndEyedropperUI(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let suite = "inkstone.eraser-eyedropper-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    defer { studio.window.orderOut(nil) }
    studio.window.layoutIfNeeded()
    studio.root.layoutSubtreeIfNeeded()

    func sendKey(_ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        let ev = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: studio.window.windowNumber, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: keyCode)!
        return studio.key(ev)
    }

    // 1. Transparent Color 3-State Machine & ColorStudio / Bottom Bar UI
    guard studio.transparentSlot == .none, !studio.isTransparentForeground, !studio.isTransparentBackground else {
        throw InkError("初始透明色槽应为 .none")
    }

    let picker = studio.inspector.picker
    guard let addSwatch = descendants(picker, NSButton.self).first(where: { $0.toolTip == "保存当前前景色到自定色板" }),
          addSwatch.isEnabled else {
        throw InkError("缺少添加色板按钮或初始未启用")
    }

    // C toggles .none -> .foreground (swappedFromTransparentBG == false)
    guard sendKey("c", keyCode: 8),
          studio.transparentSlot == .foreground, studio.isTransparentForeground, !studio.swappedFromTransparentBG else {
        throw InkError("按 C 应进入透明色（画笔擦除模式）")
    }

    // ColorStudio indicators: wheel dimmed, hex displays "透明", + swatch disabled
    guard let wheel = descendants(picker, ColorWheelCanvas.self).first, wheel.dimmedForTransparent else {
        throw InkError("透明前景时色环应降低不透明度提示")
    }
    let hexFields = descendants(picker, NSTextField.self).filter { $0.stringValue == "透明" }
    guard !hexFields.isEmpty else {
        throw InkError("透明前景时颜色十六进制输入栏应显示“透明”")
    }
    guard !addSwatch.isEnabled, addSwatch.toolTip == "透明色无需保存到色板" else {
        throw InkError("透明前景时应禁用添加色板按钮")
    }
    guard let eraseToggle = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.title == "擦除" }),
          eraseToggle.chosen else {
        throw InkError("画笔底栏“擦除”开关在透明前景时应处于选中状态")
    }
    guard let pigmentBtn = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.title == "颜料混色" }),
          !pigmentBtn.isEnabled else {
        throw InkError("透明前景擦除时应禁用画笔底栏的颜料混色开关")
    }

    // C again returns to .none
    guard sendKey("c", keyCode: 8),
          studio.transparentSlot == .none, !wheel.dimmedForTransparent, addSwatch.isEnabled, !eraseToggle.chosen, pigmentBtn.isEnabled else {
        throw InkError("再次按 C 应退出透明色模式并恢复颜色控件")
    }

    // CSP BG=Transparent + X swap + smart color-pick auto-exit preserving BG=Transparent
    studio.setColor(InkColor(hex: 0xdd2233), remember: false)
    studio.toggleBackgroundTransparent()
    guard studio.transparentSlot == .background, studio.isTransparentBackground, !studio.isTransparentForeground else {
        throw InkError("切换背景色透明后应进入 .background 状态")
    }
    guard sendKey("x", keyCode: 7),
          studio.transparentSlot == .foreground, studio.isTransparentForeground, studio.swappedFromTransparentBG else {
        throw InkError("按 X 交换透明背景后应进入透明前景并记录 swappedFromTransparentBG")
    }
    studio.setColor(InkColor(hex: 0x11aa44), remember: true)
    guard studio.transparentSlot == .background, studio.isTransparentBackground, !studio.swappedFromTransparentBG,
          studio.settings.color == InkColor(hex: 0x11aa44) else {
        throw InkError("由透明背景交换进入透明前景后，重新选色应保留透明背景槽")
    }

    // Entered directly via C -> picking color returns to .none
    studio.setBackgroundTransparent(false)
    studio.toggleTransparentInk()
    guard studio.transparentSlot == .foreground, !studio.swappedFromTransparentBG else {
        throw InkError("直接按 C 切换不应标记 swappedFromTransparentBG")
    }
    studio.setColor(InkColor(hex: 0x336699), remember: true)
    guard studio.transparentSlot == .none, studio.settings.color == InkColor(hex: 0x336699) else {
        throw InkError("由 C 进入透明前景后重新选色应恢复 .none")
    }

    // D resets default black/white and clears transparency
    studio.toggleBackgroundTransparent()
    studio.swapColors()
    guard sendKey("d", keyCode: 2),
          studio.transparentSlot == .none, !studio.swappedFromTransparentBG,
          studio.settings.color == InkColor(hex: 0x000000), studio.background == InkColor(hex: 0xffffff) else {
        throw InkError("按 D 应重置为不透明黑/白色")
    }

    // Layer Mask enter/exit preserves painting transparentSlot & swappedFromTransparentBG
    // AND Regression #6: stateChanged() immediately updates bottom bar "擦除" & "颜料混色" controls.
    studio.use(.brush)
    studio.settings.pigment = true
    studio.root.updateOptions()
    studio.toggleBackgroundTransparent()
    studio.swapColors()
    guard studio.transparentSlot == .foreground, studio.swappedFromTransparentBG else {
        throw InkError("蒙版保留测试前置状态错误")
    }
    guard let maskEraseBtn = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.title == "擦除" }),
          let maskPigmentBtn = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.title == "颜料混色" }),
          maskEraseBtn.chosen, !maskPigmentBtn.isEnabled
    else {
        throw InkError("回归 #6 前置状态异常：透明前景时底栏「擦除」应选中且「颜料混色」应禁用")
    }
    studio.engine.createLayerMask(.white)
    guard studio.transparentSlot == .none, !studio.swappedFromTransparentBG else {
        throw InkError("进入图层蒙版编辑后不应沿用彩色画布的透明前景状态")
    }
    guard !maskEraseBtn.chosen, maskPigmentBtn.isEnabled, maskPigmentBtn.chosen else {
        throw InkError("回归 #6 失败：进入图层蒙版编辑后底栏「擦除」与「颜料混色」按钮未立即刷新")
    }
    studio.engine.active(studio.engine.doc.active)
    guard studio.transparentSlot == .foreground, studio.swappedFromTransparentBG else {
        throw InkError("退出图层蒙版后未恢复原有透明色状态")
    }
    guard maskEraseBtn.chosen, !maskPigmentBtn.isEnabled else {
        throw InkError("回归 #6 失败：退出图层蒙版回到透明前景后底栏「擦除」与「颜料混色」按钮未立即刷新")
    }
    studio.engine.removeLayerMask(applying: false)

    // 2. Method B: Brush-Library Eraser UI, isolation, sync & workspace persistence
    studio.resetDefaultColors()
    studio.use(.brush)
    let initialBrushPreset = studio.selectedPreset
    studio.settings.size = 41
    studio.settings.profile.hardness = 0.72
    studio.stashActiveBrush()
    let initialBrushRecipe = studio.currentBrushRecipe

    studio.use(.eraser)
    guard studio.tool == .eraser, studio.inspector.tabControl.segmentCount == 3 else {
        throw InkError("橡皮擦应显示 3 个检查器标签页")
    }
    let library = studio.inspector.library
    let bannerLabels = descendants(library, NSTextField.self).filter { $0.stringValue == "为橡皮擦选择笔刷" }
    guard let bannerLabel = bannerLabels.first, !bannerLabel.isHiddenOrHasHiddenAncestor || !(bannerLabel.superview?.isHidden ?? true) else {
        throw InkError("橡皮擦模式下笔刷库应显示上下文提示横幅")
    }
    guard descendants(library, ActionButton.self).contains(where: { $0.title == "同步画笔" }) else {
        throw InkError("橡皮擦笔刷库横幅缺少“同步画笔”按钮")
    }

    let airPreset = BrushCatalog.factoryPreset(for: .air)
    studio.selectPreset(airPreset)
    guard studio.tool == .eraser, studio.selectedEraserPreset.id == airPreset.id,
          studio.selectedPreset.id == initialBrushPreset.id else {
        throw InkError("橡皮擦模式下选择笔刷库预设应保持橡皮擦工具且不改动画笔预设")
    }
    studio.settings.size = 72
    studio.settings.profile.hardness = 0.35
    studio.settings.profile.smoothing = 0.45
    studio.stashActiveBrush()
    let editedEraserRecipe = studio.currentEraserRecipe

    // Switch back to brush -> brush preset & settings untouched, banner hidden
    studio.use(.brush)
    guard studio.selectedPreset.id == initialBrushPreset.id,
          studio.currentBrushRecipe == initialBrushRecipe,
          bannerLabel.superview?.isHidden == true else {
        throw InkError("切回画笔后应保留原画笔配置并隐藏橡皮擦横幅")
    }

    // Switch back to eraser -> air eraser edits intact
    studio.use(.eraser)
    guard studio.selectedEraserPreset.id == airPreset.id,
          studio.currentEraserRecipe == editedEraserRecipe else {
        throw InkError("切回橡皮擦后未恢复之前编辑的橡皮擦预设参数")
    }

    // Sync eraser to current brush
    studio.use(.brush)
    studio.syncEraserToCurrentBrush()
    guard studio.tool == .eraser,
          studio.selectedEraserPreset.id == initialBrushPreset.id,
          studio.currentEraserRecipe == initialBrushRecipe else {
        throw InkError("同步画笔未将当前画笔预设和参数复制到橡皮擦")
    }

    // Workspace persistence round-trip
    studio.selectPreset(airPreset)
    studio.settings.size = 66
    studio.toggleBackgroundTransparent()
    studio.setEyedropperSampleSource(.currentLayer)
    studio.flushWorkspace()

    let restored = Studio(gpu, defaults: defaults)
    guard restored.selectedEraserPreset.id == airPreset.id,
          abs(restored.currentEraserRecipe.size - 66) < 0.01,
          restored.transparentSlot == .background,
          restored.eyedropperSampleSource == .currentLayer else {
        throw InkError("工作区重启后未完整恢复橡皮擦笔刷、透明槽和吸管取样范围")
    }

    // 3. Legacy v1.1.x WorkspaceState EraserSettings migration
    do {
        let legacySuite = "inkstone.legacy-eraser-test." + UUID().uuidString
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }

        var legacyState = WorkspaceState()
        legacyState.eraser = EraserSettings(size: 64, opacity: 0.8, hardness: 0.25, pressureSizeEnabled: false, pressureOpacityEnabled: true)
        legacyState.currentEraserBrush = nil
        legacyState.eraserEdits = nil
        let encoded = try JSONEncoder().encode(legacyState)
        legacyDefaults.set(encoded, forKey: WorkspaceState.key)

        let migratedStudio = Studio(gpu, defaults: legacyDefaults)
        let migratedRecipe = migratedStudio.currentEraserRecipe
        guard migratedStudio.selectedEraserPreset.id == Studio.defaultEraserPreset.id,
              abs(migratedRecipe.size - 64) < 0.01,
              abs(migratedRecipe.profile.hardness - 0.25) < 0.001,
              abs(migratedRecipe.opacity - 0.8) < 0.001,
              !migratedRecipe.profile.pressureSizeEnabled,
              migratedRecipe.profile.pressureOpacityEnabled else {
            throw InkError("旧版 EraserSettings 迁移到笔刷库橡皮擦失败：recipe=\(migratedRecipe)")
        }
    }

    // 4. Eyedropper UI, Shift+I shortcut, Menus, and Hold-Option temporary eyedropper
    studio.setEyedropperSampleSource(.allLayers)
    studio.use(.picker)
    guard let sourceSeg = studio.root.optionItems.compactMap({ $0 as? NSSegmentedControl }).first,
          sourceSeg.segmentCount == 2,
          sourceSeg.label(forSegment: 0) == "所有图层",
          sourceSeg.label(forSegment: 1) == "当前图层",
          sourceSeg.selectedSegment == 0 else {
        throw InkError("吸管底栏应包含“所有图层 / 当前图层”分段控件")
    }
    guard sendKey("I", keyCode: 34, modifiers: [.shift]),
          studio.eyedropperSampleSource == .currentLayer,
          sourceSeg.selectedSegment == 1 else {
        throw InkError("按 ⇧I 应切换吸管取样范围为当前图层并同步底栏")
    }
    // Hold-Option temporary eyedropper while on .brush respects .currentLayer
    studio.use(.brush)
    studio.engine.replace(.blank(256, 256, paper: true))
    fillRectOnActiveLayer(studio.engine, CGRect(x: 0, y: 0, width: 256, height: 256), color: 0xff0000)
    studio.engine.add(.paint)
    fillRectOnActiveLayer(studio.engine, CGRect(x: 32, y: 32, width: 120, height: 120), color: 0x0000ff)
    studio.engine.attribute(studio.engine.doc.active, "half") {
        $0.opacity = 0.5
        $0.blend = .multiply
    }
    studio.stage.fit()
    studio.setColor(InkColor(hex: 0x111111), remember: false)
    let input = studio.stage.input
    let pickWinPt = input.convert(studio.stage.viewPoint(CGPoint(x: 80, y: 80)), to: nil)
    let optDown = NSEvent.mouseEvent(
        with: .leftMouseDown, location: pickWinPt, modifierFlags: [.option],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
        context: nil, eventNumber: 101, clickCount: 1, pressure: 1)!
    let optUp = NSEvent.mouseEvent(
        with: .leftMouseUp, location: pickWinPt, modifierFlags: [.option],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
        context: nil, eventNumber: 102, clickCount: 1, pressure: 0)!
    input.mouseDown(with: optDown)
    input.mouseUp(with: optUp)
    guard colorClose(studio.settings.color, InkColor(hex: 0x0000ff)) else {
        throw InkError("按住 ⌥ 临时取色未遵守当前图层取样设置：got=\(studio.settings.color.hex)")
    }

    // Verify Tools menu includes new items
    studio.menus()
    let toolTitles = (NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "工具" })?.submenu?.items ?? []).map(\.title)
    for required in ["透明色（画笔橡皮模式）", "将背景色设为透明", "吸管仅取样当前图层", "橡皮同步当前画笔"] {
        guard toolTitles.contains(where: { $0.hasPrefix(required) }) else {
            throw InkError("工具菜单缺少菜单项：\(required)")
        }
    }

    // 5. Wave 2B integration hooks: activeTipSize, activeTipHardness, applyInteractiveTipResize, commitInteractiveTipResize
    studio.use(.brush)
    studio.flushWorkspace()
    guard studio.pendingWorkspaceSave == nil else { throw InkError("flushWorkspace 后 pendingWorkspaceSave 应为空") }
    studio.applyInteractiveTipResize(size: 88, hardness: 0.4)
    guard abs(studio.activeTipSize - 88) < 0.01,
          let brushHard = studio.activeTipHardness, abs(brushHard - 0.4) < 0.01,
          studio.pendingWorkspaceSave == nil else {
        throw InkError("交互式拖拽调整画笔尺寸/硬度期间不应触发磁盘写入调度")
    }
    studio.commitInteractiveTipResize()
    guard abs(studio.currentBrushRecipe.size - 88) < 0.01,
          abs(studio.currentBrushRecipe.profile.hardness - 0.4) < 0.01,
          studio.pendingWorkspaceSave != nil else {
        throw InkError("commitInteractiveTipResize 应提交画笔变更并调度工作区保存")
    }

    studio.use(.eraser)
    studio.flushWorkspace()
    studio.applyInteractiveTipResize(size: 52, hardness: 0.75)
    guard abs(studio.activeTipSize - 52) < 0.01,
          let eraserHard = studio.activeTipHardness, abs(eraserHard - 0.75) < 0.01,
          studio.pendingWorkspaceSave == nil else {
        throw InkError("交互式调整橡皮擦尺寸/硬度异常")
    }
    studio.commitInteractiveTipResize()
    guard abs(studio.currentEraserRecipe.size - 52) < 0.01,
          abs(studio.currentEraserRecipe.profile.hardness - 0.75) < 0.01 else {
        throw InkError("commitInteractiveTipResize 未提交橡皮擦变更")
    }

    studio.use(.smudge)
    guard studio.activeTipHardness == nil else { throw InkError("涂抹工具 activeTipHardness 应为 nil") }
    studio.applyInteractiveTipResize(size: 40, hardness: 0.5)
    studio.commitInteractiveTipResize()
    guard abs(studio.activeTipSize - 40) < 0.01, abs(studio.smudgeSize - 40) < 0.01 else {
        throw InkError("涂抹工具交互式尺寸调节失败")
    }

    studio.use(.liquify)
    guard studio.activeTipHardness == nil else { throw InkError("液化工具 activeTipHardness 应为 nil") }
    studio.applyInteractiveTipResize(size: 120, hardness: 0.5)
    studio.commitInteractiveTipResize()
    guard abs(studio.activeTipSize - 120) < 0.01, abs(studio.liquifySize - 120) < 0.01 else {
        throw InkError("液化工具交互式尺寸调节失败")
    }

    print("PASS: eraser & eyedropper UI, state machine, persistence, legacy migration, menus & Wave 2B hooks")
}
