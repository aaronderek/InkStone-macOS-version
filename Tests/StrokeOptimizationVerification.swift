import AppKit
import Foundation
import Metal

private func makeStrokeOptSettings(
    brush: Brush = .hard, size: CGFloat = 6, smoothing: Float = 0, predictionMs: Int = 0
) -> BrushSettings {
    var settings = BrushSettings()
    BrushCatalog.factoryPreset(for: brush).recipe.apply(to: &settings)
    settings.color = InkColor(hex: 0x000000)
    settings.size = size
    settings.opacity = 1
    settings.pigment = false
    settings.profile.hardness = 1
    settings.profile.flow = 1
    settings.profile.pressureSizeEnabled = false
    settings.profile.pressureFlowEnabled = false
    settings.profile.smoothing = smoothing
    settings.profile.predictionMs = predictionMs
    return settings
}

private func renderDisplayRGBA(_ engine: Engine, now: TimeInterval) -> [UInt8] {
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

func verifyStrokeOptimization(_ gpu: GPU) throws {
    // 1. New presets default both toggles OFF.
    for brush in Brush.allCases {
        let p = BrushProfile.defaultProfile(for: brush)
        guard p.smoothing == 0, !p.smoothingEnabled, p.predictionMs == 0, !p.predictionEnabled else {
            throw InkError("默认笔刷配置应关闭平滑与预测：\(brush.title)")
        }
    }
    for preset in BrushCatalog.factory {
        let p = preset.recipe.profile
        guard p.smoothing == 0, !p.smoothingEnabled, p.predictionMs == 0, !p.predictionEnabled else {
            throw InkError("出厂预设应默认关闭平滑与预测：\(preset.title)")
        }
    }
    let storeSuite = "inkstone.stroke-opt-store." + UUID().uuidString
    let storeDefaults = UserDefaults(suiteName: storeSuite)!
    defer { storeDefaults.removePersistentDomain(forName: storeSuite) }
    let store = BrushPresetStore(defaults: storeDefaults)
    let created = try store.add(title: "新建测试笔刷", recipe: BrushRecipe(BrushSettings()))
    guard !created.recipe.profile.smoothingEnabled, !created.recipe.profile.predictionEnabled else {
        throw InkError("新建自定义预设应默认关闭平滑与预测")
    }

    // 2. Backward-compatible Codable decoding preserves legacy smoothing value and defaults prediction OFF.
    let legacyWithSmoothingJSON = """
    {
      "id": "custom.legacy-smooth",
      "title": "旧版平滑笔刷",
      "group": "custom",
      "recipe": {
        "brush": 0,
        "size": 24,
        "opacity": 1,
        "pigment": true,
        "profile": {
          "tipShape": 0,
          "hardness": 0.9,
          "roundness": 1.0,
          "angle": 0,
          "followDirection": false,
          "spacing": 0.1,
          "flow": 0.85,
          "pressureSizeEnabled": true,
          "sizePressureMin": 0.2,
          "sizePressureCurve": 1.0,
          "pressureFlowEnabled": false,
          "flowPressureMin": 1.0,
          "flowPressureCurve": 1.0,
          "tiltEnabled": false,
          "smoothing": 0.28
        }
      }
    }
    """
    let legacySmooth = try JSONDecoder().decode(BrushPreset.self, from: Data(legacyWithSmoothingJSON.utf8))
    guard abs(legacySmooth.recipe.profile.smoothing - 0.28) < 0.0001,
          legacySmooth.recipe.profile.smoothingEnabled,
          legacySmooth.recipe.profile.predictionMs == 0,
          !legacySmooth.recipe.profile.predictionEnabled
    else {
        throw InkError("旧版预设解码应保留平滑值 0.28 并默认关闭预测")
    }

    let legacyOffJSON = legacyWithSmoothingJSON.replacingOccurrences(of: "\"smoothing\": 0.28", with: "\"smoothing\": 0.0")
    let legacyOff = try JSONDecoder().decode(BrushPreset.self, from: Data(legacyOffJSON.utf8))
    guard legacyOff.recipe.profile.smoothing == 0,
          !legacyOff.recipe.profile.smoothingEnabled,
          !legacyOff.recipe.profile.predictionEnabled
    else {
        throw InkError("旧版 0 平滑预设解码后两个开关均应关闭")
    }

    var roundTripProfile = BrushProfile.defaultProfile(for: .hard)
    roundTripProfile.smoothing = 0.64
    roundTripProfile.predictionMs = 15
    let encodedProfile = try JSONEncoder().encode(roundTripProfile)
    let decodedProfile = try JSONDecoder().decode(BrushProfile.self, from: encodedProfile)
    guard decodedProfile == roundTripProfile,
          abs(decodedProfile.smoothing - 0.64) < 0.0001,
          decodedProfile.predictionMs == 15
    else {
        throw InkError("笔迹优化参数编码/解码往返不一致")
    }
    roundTripProfile.predictionMs = 99
    guard roundTripProfile.predictionMs == 24 else { throw InkError("预测时长应限制在 24 ms 以内") }
    roundTripProfile.predictionMs = -5
    guard roundTripProfile.predictionMs == 0, !roundTripProfile.predictionEnabled else {
        throw InkError("负预测时长应归一化为关闭")
    }

    // 3. Adaptive smoothing damps slow jitter while keeping fast motion responsive and finishing at measured tip.
    var jitterSampler = StrokeSampler(makeStrokeOptSettings(size: 3, smoothing: 0.85), .brush)
    for i in 0..<60 {
        let x: CGFloat = (i % 2 == 0) ? 60 : 62
        let dabs = jitterSampler.input(Sample(point: CGPoint(x: x, y: 17), pressure: 1, tilt: .zero, time: Double(i) / 120.0))
        if i == 0 {
            guard abs(CGFloat(dabs[0].shape.x) - x) < 0.001 else {
                throw InkError("自适应平滑首笔起点应保持实测位置")
            }
        }
        if i > 20 {
            guard dabs.allSatisfy({ abs(CGFloat($0.shape.x) - 61.0) < 0.6 }) else {
                throw InkError("自适应平滑未有效抑制慢速抖动")
            }
        }
    }
    var last = Sample(point: CGPoint(x: 98, y: 17), pressure: 0.5, tilt: .zero, time: 0.5)
    let moving = jitterSampler.input(last)
    guard let movingLast = moving.last, movingLast.shape.x < 97 else {
        throw InkError("低通滤波器应在快速跳变首帧平滑过渡")
    }
    // Duplicate terminal packet at the same point & timestamp must not stamp or move the measured endpoint.
    last.pressure = 0.001
    guard jitterSampler.input(last).isEmpty else {
        throw InkError("重复终点包不应额外落笔")
    }
    let finishDabs = jitterSampler.finish()
    guard let finalDab = finishDabs.last, abs(CGFloat(finalDab.shape.x) - 98.0) <= 0.25 else {
        throw InkError("抬笔收尾应提交至最终实测笔尖位置")
    }

    // Compare steady slow drift vs fast motion lag at the same smoothing strength (0.85).
    func measureLag(speedPxPerSec: Double) -> CGFloat {
        var s = StrokeSampler(makeStrokeOptSettings(size: 4, smoothing: 0.85), .brush)
        let dt = 1.0 / 120.0
        var lastDabX: CGFloat = 0
        var targetX: CGFloat = 0
        for i in 0...60 {
            targetX = 20 + CGFloat(Double(i) * dt * speedPxPerSec)
            let dabs = s.input(Sample(point: CGPoint(x: targetX, y: 30), pressure: 1, tilt: .zero, time: Double(i) * dt))
            if let last = dabs.last { lastDabX = CGFloat(last.shape.x) }
        }
        return max(0, targetX - lastDabX) / CGFloat(speedPxPerSec * dt)
    }
    let slowLagSamples = measureLag(speedPxPerSec: 30)
    let fastLagSamples = measureLag(speedPxPerSec: 1200)
    guard fastLagSamples < slowLagSamples * 0.45 else {
        throw InkError("自适应平滑在快速移动时滞后过高：slow=\(slowLagSamples) fast=\(fastLagSamples)")
    }

    // 4. Identical stroke input with prediction ON vs OFF produces identical committed layer pixels, undo history, and saved output.
    let strokeSamples: [Sample] = (0...18).map { i in
        let t = Double(i) * 0.008
        let x = 20.0 + Double(i) * 12.0
        let y = 32.0 + sin(Double(i) * 0.22) * 8.0
        return Sample(point: CGPoint(x: x, y: y), pressure: 0.85, tilt: .zero, time: t)
    }
    func runStroke(predictionMs: Int) throws -> (engine: Engine, sawPreviewAhead: Bool) {
        let e = Engine(gpu, width: 320, height: 80)
        e.replace(.blank(320, 80, paper: true))
        let settings = makeStrokeOptSettings(brush: .nineteen, size: 8, smoothing: 0, predictionMs: predictionMs)
        var sampler = StrokeSampler(settings, .brush, viewScale: 1)
        guard e.beginStroke(settings, .brush, grainSeed: 0x51a7beef) else {
            throw InkError("无法启动测试笔画")
        }
        var sawPreviewAhead = false
        for (idx, sample) in strokeSamples.enumerated() {
            let dabs = sampler.input(sample)
            e.paint(dabs)
            let predicted = sampler.predictedDabs()
            if !predicted.isEmpty {
                let now = 100.0 + Double(idx) * 0.008
                e.setPrediction(predicted, expiresIn: 0.05, now: now)
                if idx == 10 {
                    let committedMid = try e.readMergedPixels()
                    let previewMid = renderDisplayRGBA(e, now: now + 0.005)
                    let committedMidAfter = try e.readMergedPixels()
                    guard committedMid == committedMidAfter else {
                        throw InkError("渲染预测预览不应修改已提交像素")
                    }
                    if previewMid != committedMid { sawPreviewAhead = true }
                }
            } else {
                e.clearPrediction()
            }
        }
        e.clearPrediction()
        e.paint(sampler.finish())
        e.endStroke()
        return (e, sawPreviewAhead)
    }

    let offRun = try runStroke(predictionMs: 0)
    let onRun = try runStroke(predictionMs: 20)
    guard !offRun.sawPreviewAhead, onRun.sawPreviewAhead else {
        throw InkError("开启预测时应在显示通道看到临时预测尾迹，关闭时不应出现")
    }
    let offPixels = try offRun.engine.readMergedPixels()
    let onPixels = try onRun.engine.readMergedPixels()
    guard offPixels == onPixels else {
        throw InkError("预测开/关下相同实测笔画的提交画布像素必须完全一致")
    }
    guard offRun.engine.past.count == onRun.engine.past.count, offRun.engine.past.count == 1 else {
        throw InkError("预测开/关下撤销栈条数必须一致")
    }
    // Undo & redo equivalence
    offRun.engine.undo()
    onRun.engine.undo()
    guard try offRun.engine.readMergedPixels() == onRun.engine.readMergedPixels() else {
        throw InkError("撤销后像素应与无预测一致")
    }
    offRun.engine.redo()
    onRun.engine.redo()
    guard try offRun.engine.readMergedPixels() == onRun.engine.readMergedPixels(),
          try onRun.engine.readMergedPixels() == offPixels
    else {
        throw InkError("重做后像素应与无预测完全一致")
    }
    // Saved native file & exported PNG equivalence
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-stroke-opt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let offFile = tmpDir.appendingPathComponent("off.inkstone")
    let onFile = tmpDir.appendingPathComponent("on.inkstone")
    try PaintingFile.save(offRun.engine.doc, gpu, to: offFile)
    try PaintingFile.save(onRun.engine.doc, gpu, to: onFile)
    let reloadedOff = Engine(gpu, width: 320, height: 80)
    reloadedOff.replace(try PaintingFile.load(offFile, gpu))
    let reloadedOn = Engine(gpu, width: 320, height: 80)
    reloadedOn.replace(try PaintingFile.load(onFile, gpu))
    guard try reloadedOff.readMergedPixels() == reloadedOn.readMergedPixels() else {
        throw InkError("保存并重新载入后，预测开/关的作品像素必须完全一致")
    }
    let offPNG = tmpDir.appendingPathComponent("off.png")
    let onPNG = tmpDir.appendingPathComponent("on.png")
    guard let offImg = PaintingFile.image(offPixels, 320, 80),
          let onImg = PaintingFile.image(onPixels, 320, 80)
    else { throw InkError("无法构建导出图像") }
    try PaintingFile.png(offImg, to: offPNG)
    try PaintingFile.png(onImg, to: onPNG)
    guard try Data(contentsOf: offPNG) == Data(contentsOf: onPNG) else {
        throw InkError("导出的 PNG 在预测开/关下必须完全一致")
    }

    // 5. Prediction tail clears immediately on sharp turn, pause, pen-up, and cancel.
    let predEngine = Engine(gpu, width: 300, height: 80)
    predEngine.replace(.blank(300, 80, paper: true))
    let predSettings = makeStrokeOptSettings(brush: .hard, size: 4, smoothing: 0, predictionMs: 20)
    var predSampler = StrokeSampler(predSettings, .brush, viewScale: 1)
    guard predEngine.beginStroke(predSettings, .brush) else { throw InkError("无法开始预测生命周期测试") }
    for s in [
        Sample(point: CGPoint(x: 220, y: 32), pressure: 1, tilt: .zero, time: 0.000),
        Sample(point: CGPoint(x: 230, y: 32), pressure: 1, tilt: .zero, time: 0.008),
        Sample(point: CGPoint(x: 240, y: 32), pressure: 1, tilt: .zero, time: 0.016),
    ] {
        predEngine.paint(predSampler.input(s))
    }
    let initialPredicted = predSampler.predictedDabs()
    guard !initialPredicted.isEmpty else { throw InkError("连续同向笔迹应产生短时预测尾迹") }
    predEngine.setPrediction(initialPredicted, expiresIn: 0.04, now: 10.0)
    let committedBefore = try predEngine.readMergedPixels()
    let previewWithTail = renderDisplayRGBA(predEngine, now: 10.01)
    let aheadIndex = (32 * 300 + 252) * 4
    guard previewWithTail[aheadIndex] < committedBefore[aheadIndex] else {
        throw InkError("预测尾迹未出现在前向显示像素上")
    }
    guard try predEngine.readMergedPixels() == committedBefore else {
        throw InkError("预测显示不应改动底层已提交像素")
    }

    // 5a. Pause expiration clears prediction tail immediately.
    predEngine.expirePredictionIfNeeded(now: 10.05)
    guard !predEngine.hasActivePrediction, renderDisplayRGBA(predEngine, now: 10.05) == committedBefore else {
        throw InkError("停顿超时后预测尾迹未立即清除")
    }
    // Pause in sample timestamps (dt > 0.1s) also yields empty prediction.
    var pauseSampler = predSampler
    _ = pauseSampler.input(Sample(point: CGPoint(x: 250, y: 32), pressure: 1, tilt: .zero, time: 0.25))
    guard pauseSampler.predictedDabs().isEmpty else {
        throw InkError("长停顿后的样本不应立即产生预测")
    }
    // Airbrush hold also clears prediction.
    var holdSampler = predSampler
    _ = holdSampler.airHold(Sample(point: CGPoint(x: 240, y: 32), pressure: 1, tilt: .zero, time: 0.024), elapsed: 0.02)
    guard holdSampler.predictedDabs().isEmpty else {
        throw InkError("静止积色时应清除预测")
    }

    // 5b. Sharp 90-degree turn clears prediction immediately.
    var turn90Sampler = predSampler
    _ = turn90Sampler.input(Sample(point: CGPoint(x: 240, y: 44), pressure: 1, tilt: .zero, time: 0.024))
    guard turn90Sampler.predictedDabs().isEmpty else {
        throw InkError("90° 急转时应立即撤去预测尾迹")
    }

    // 5c. Sharp 180-degree reversal clears prediction immediately.
    predEngine.setPrediction(initialPredicted, expiresIn: 1.0, now: 11.0)
    predEngine.paint(predSampler.input(Sample(point: CGPoint(x: 233, y: 32), pressure: 1, tilt: .zero, time: 0.024)))
    guard predSampler.predictedDabs().isEmpty else {
        throw InkError("180° 折返时应立即撤去预测尾迹")
    }
    predEngine.clearPrediction()
    guard !predEngine.hasActivePrediction,
          renderDisplayRGBA(predEngine, now: 11.01) == (try predEngine.readMergedPixels())
    else {
        throw InkError("折返清除后显示通道应立即回到实测像素")
    }

    // 5d. Pen-up (endStroke) clears prediction immediately and leaves ahead pixel untouched.
    for s in [
        Sample(point: CGPoint(x: 223, y: 32), pressure: 1, tilt: .zero, time: 0.032),
        Sample(point: CGPoint(x: 213, y: 32), pressure: 1, tilt: .zero, time: 0.040),
    ] {
        predEngine.paint(predSampler.input(s))
    }
    let beforeLift = predSampler.predictedDabs()
    guard !beforeLift.isEmpty else { throw InkError("折返后连续移动应重新建立预测") }
    predEngine.setPrediction(beforeLift, expiresIn: 1.0, now: 12.0)
    guard predEngine.hasActivePrediction else { throw InkError("抬笔前预测应处于激活状态") }
    predEngine.endStroke()
    guard !predEngine.hasActivePrediction,
          renderDisplayRGBA(predEngine, now: 12.01) == (try predEngine.readMergedPixels())
    else {
        throw InkError("抬笔结束笔画后应立即清除预测尾迹")
    }
    let finalPredPixels = try predEngine.readMergedPixels()
    guard Array(finalPredPixels[aheadIndex..<(aheadIndex + 4)]) == Array(committedBefore[aheadIndex..<(aheadIndex + 4)]) else {
        throw InkError("曾经预测过的前方像素绝不能残留在最终画布中")
    }

    // 5e. Cancel / restore clears prediction immediately.
    let cancelEngine = Engine(gpu, width: 200, height: 80)
    cancelEngine.replace(.blank(200, 80, paper: true))
    var cancelSampler = StrokeSampler(predSettings, .brush, viewScale: 1)
    guard cancelEngine.beginStroke(predSettings, .brush) else { throw InkError("无法开始取消测试笔画") }
    let cancelBefore = cancelEngine.snapshot
    for s in [
        Sample(point: CGPoint(x: 40, y: 40), pressure: 1, tilt: .zero, time: 0.000),
        Sample(point: CGPoint(x: 52, y: 40), pressure: 1, tilt: .zero, time: 0.008),
        Sample(point: CGPoint(x: 64, y: 40), pressure: 1, tilt: .zero, time: 0.016),
    ] {
        cancelEngine.paint(cancelSampler.input(s))
    }
    cancelEngine.setPrediction(cancelSampler.predictedDabs(), expiresIn: 1.0, now: 20.0)
    guard cancelEngine.hasActivePrediction else { throw InkError("取消前预测应处于激活状态") }
    cancelEngine.restore(cancelBefore)
    guard !cancelEngine.hasActivePrediction,
          renderDisplayRGBA(cancelEngine, now: 20.01) == (try cancelEngine.readMergedPixels())
    else {
        throw InkError("取消/恢复快照后应立即清除预测尾迹")
    }

    // 6. Disabled tools (smudge, willow) keep raw trajectories, while brush-library eraser supports smoothing & prediction.
    let rawJitterSamples: [Sample] = (0..<24).map { i in
        let dx: Double = (i % 2 == 0) ? 0.0 : 2.5
        let dy: Double = (i % 2 == 0) ? -2.0 : 2.0
        let x: Double = 20.0 + Double(i) * 4.0 + dx
        let y: Double = 30.0 + dy
        return Sample(point: CGPoint(x: x, y: y), pressure: 0.8, tilt: .zero, time: Double(i) * 0.008)
    }
    do {
        let tool = Tool.smudge
        let optSettings = makeStrokeOptSettings(brush: .hard, size: 14, smoothing: 0.9, predictionMs: 24)
        let rawSettings = makeStrokeOptSettings(brush: .hard, size: 14, smoothing: 0, predictionMs: 0)

        var optSampler = StrokeSampler(optSettings, tool, viewScale: 1)
        var rawSampler = StrokeSampler(rawSettings, tool, viewScale: 1)
        var optDabs: [Dab] = []
        var rawDabs: [Dab] = []
        for s in rawJitterSamples {
            optDabs.append(contentsOf: optSampler.input(s))
            rawDabs.append(contentsOf: rawSampler.input(s))
            guard optSampler.predictedDabs().isEmpty else {
                throw InkError("\(tool.title) 不应生成笔迹预测")
            }
        }
        optDabs.append(contentsOf: optSampler.finish())
        rawDabs.append(contentsOf: rawSampler.finish())
        guard optDabs.count == rawDabs.count,
              zip(optDabs, rawDabs).allSatisfy({ $0.shape == $1.shape && $0.dynamics == $1.dynamics })
        else {
            throw InkError("\(tool.title) 应维持原始轨迹，不受画笔平滑与预测影响")
        }
    }
    // Eraser supports stroke smoothing and erase-safe display prediction.
    do {
        let eraserOpt = makeStrokeOptSettings(brush: .hard, size: 14, smoothing: 0.85, predictionMs: 16)
        let eraserRaw = makeStrokeOptSettings(brush: .hard, size: 14, smoothing: 0, predictionMs: 0)
        var optSampler = StrokeSampler(eraserOpt, .eraser, viewScale: 1)
        var rawSampler = StrokeSampler(eraserRaw, .eraser, viewScale: 1)
        var optDabs: [Dab] = []
        var rawDabs: [Dab] = []
        for s in rawJitterSamples {
            optDabs.append(contentsOf: optSampler.input(s))
            rawDabs.append(contentsOf: rawSampler.input(s))
        }
        var steadySampler = StrokeSampler(eraserOpt, .eraser, viewScale: 1)
        var sawPrediction = false
        for i in 0..<8 {
            let s = Sample(point: CGPoint(x: 20 + Double(i) * 12, y: 30), pressure: 0.85, tilt: .zero, time: Double(i) * 0.008)
            _ = steadySampler.input(s)
            if !steadySampler.predictedDabs().isEmpty { sawPrediction = true }
        }
        guard sawPrediction,
              zip(optDabs, rawDabs).contains(where: { $0.shape != $1.shape })
        else {
            throw InkError("笔刷库橡皮擦应支持自适应平滑与笔迹预测")
        }
    }
    // Legacy EraserSettings keeps smoothing & prediction off when migrated.
    let appliedEraser = EraserSettings().applying(to: makeStrokeOptSettings(smoothing: 0.8, predictionMs: 20))
    guard !appliedEraser.profile.smoothingEnabled, !appliedEraser.profile.predictionEnabled else {
        throw InkError("旧版橡皮擦迁移配置应保持平滑与预测关闭")
    }
    // Willow keeps raw path independent of brush smoothing/prediction settings.
    let willowEngine = Engine(gpu, width: 80, height: 80)
    willowEngine.replace(.blank(80, 80, paper: false))
    guard willowEngine.beginWillow(at: CGPoint(x: 10, y: 10), zoom: 1, color: InkColor(hex: 0x2244aa),
                                   opacity: 1, mode: .fill, pigment: false)
    else { throw InkError("柳叶笔路径检查初始化失败") }
    for p in [CGPoint(x: 60, y: 10), CGPoint(x: 60, y: 60), CGPoint(x: 10, y: 60)] {
        willowEngine.willow?.append(p)
    }
    willowEngine.finishWillow()
    guard !willowEngine.hasActivePrediction else { throw InkError("柳叶笔不应激活画笔预测") }

    print("PASS: stroke optimization defaults, legacy Codable, adaptive smoothing, display-only prediction, lifecycle clearing, and tool isolation")
}

func verifyStrokeOptimizationUI(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let suite = "inkstone.stroke-opt-ui." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    func settle(_ duration: TimeInterval = 0.12) {
        let until = Date(timeIntervalSinceNow: duration)
        while Date() < until {
            if let ev = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.003),
                                      inMode: .default, dequeue: true) { app.sendEvent(ev) }
            app.updateWindows()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }
    func collect<T: NSView>(_ root: NSView, _ type: T.Type) -> [T] {
        var result: [T] = []
        if let v = root as? T { result.append(v) }
        for sub in root.subviews { result.append(contentsOf: collect(sub, type)) }
        return result
    }

    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    settle()
    defer {
        studio.panels.hideForGallery()
        studio.window.orderOut(nil)
    }

    let inspector = studio.inspector
    guard inspector.tabControl.segmentCount == 3,
          inspector.tabControl.label(forSegment: 1) == "笔刷设置",
          inspector.tabControl.label(forSegment: 2) == "笔迹优化"
    else {
        throw InkError("画笔检查器应在“笔刷设置”右侧提供“笔迹优化”选项卡")
    }
    // Single smoothing control: BrushParametersView should not have a conflicting duplicate smoothing slider.
    guard !collect(inspector.brushParamsView, NSSlider.self).contains(where: { $0.accessibilityLabel() == "平滑度" }) else {
        throw InkError("笔刷设置页不应保留重复冲突的平滑度滑块")
    }

    // Switch to Stroke Optimization tab (docked).
    inspector.selectTab(2)
    settle(0.05)
    let optView = inspector.strokeOptView
    guard !inspector.strokeOptScroll.isHidden, inspector.brushScroll.isHidden, inspector.colorScroll.isHidden else {
        throw InkError("切换到“笔迹优化”页后应仅显示笔迹优化视图")
    }
    let sliders = collect(optView, NSSlider.self)
    guard let smoothSlider = sliders.first(where: { $0.accessibilityLabel() == "平滑强度" }),
          let predSlider = sliders.first(where: { $0.accessibilityLabel() == "预测时长" })
    else {
        throw InkError("笔迹优化页缺少平滑强度或预测时长滑块")
    }
    guard optView.smoothingCheck.state == .off, !smoothSlider.isEnabled,
          optView.predictionCheck.state == .off, !predSlider.isEnabled
    else {
        throw InkError("新预设在笔迹优化页应默认关闭两个开关并禁用滑块")
    }

    // Toggle adaptive smoothing ON independently; prediction remains OFF.
    optView.smoothingCheck.performClick(nil)
    settle(0.04)
    guard studio.settings.profile.smoothingEnabled, !studio.settings.profile.predictionEnabled,
          smoothSlider.isEnabled, !predSlider.isEnabled
    else {
        throw InkError("自适应平滑开关应独立生效且不影响笔迹预测")
    }
    smoothSlider.doubleValue = (72.0 - 1.0) / 99.0
    _ = smoothSlider.sendAction(smoothSlider.action, to: smoothSlider.target)
    settle(0.04)
    guard abs(studio.settings.profile.smoothing - 0.72) < 0.005 else {
        throw InkError("平滑强度滑块应更新同一份平滑参数，实际 \(studio.settings.profile.smoothing)")
    }

    // Toggle prediction ON independently and change horizon to 16 ms.
    optView.predictionCheck.performClick(nil)
    settle(0.04)
    guard studio.settings.profile.predictionEnabled, predSlider.isEnabled,
          abs(studio.settings.profile.smoothing - 0.72) < 0.005
    else {
        throw InkError("笔迹预测开关应独立生效且不改写平滑强度")
    }
    predSlider.doubleValue = (16.0 - 1.0) / 23.0
    _ = predSlider.sendAction(predSlider.action, to: predSlider.target)
    settle(0.04)
    guard studio.settings.profile.predictionMs == 16 else {
        throw InkError("预测时长滑块应精确设置 1–24 ms，实际 \(studio.settings.profile.predictionMs)")
    }

    // Detach Stroke Optimization into a floating panel and verify controls work while floating & sidebar collapsed.
    studio.panels.detach(.strokeOptimization)
    settle(0.08)
    guard let floatingPanel = studio.panels.windows[.strokeOptimization],
          floatingPanel.isVisible, optView.window === floatingPanel, !optView.isHiddenOrHasHiddenAncestor
    else {
        throw InkError("笔迹优化页应支持独立悬浮窗口")
    }
    studio.toggleInspector()
    settle(0.30)
    guard !studio.inspectorShown, floatingPanel.isVisible, optView.window === floatingPanel else {
        throw InkError("侧边栏收起后笔迹优化悬浮窗应保持可见")
    }
    // Toggle smoothing OFF in floating panel -> prediction stays 16 ms.
    optView.smoothingCheck.performClick(nil)
    settle(0.04)
    guard !studio.settings.profile.smoothingEnabled, studio.settings.profile.predictionMs == 16 else {
        throw InkError("悬浮状态下关闭平滑应保持预测开启")
    }
    // Re-enable smoothing in floating panel -> restores remembered 72%.
    optView.smoothingCheck.performClick(nil)
    settle(0.04)
    guard abs(studio.settings.profile.smoothing - 0.72) < 0.005 else {
        throw InkError("重新开启平滑应恢复上次设定的强度 72%，实际 \(studio.settings.profile.smoothing)")
    }

    // Dock back into inspector and verify persistence.
    studio.panels.dock(.strokeOptimization)
    settle(0.30)
    guard studio.inspectorShown, studio.panels.windows[.strokeOptimization] == nil,
          optView.window === studio.window, inspector.tabControl.selectedSegment == 2,
          !inspector.strokeOptScroll.isHidden
    else {
        throw InkError("笔迹优化悬浮窗收回后应恢复停靠到对应选项卡")
    }

    studio.flushWorkspace()
    let restored = WorkspaceState.load(from: defaults)
    let savedProfile = restored.edits[restored.currentBrush]?.profile
    guard let savedProfile, abs(savedProfile.smoothing - 0.72) < 0.005, savedProfile.predictionMs == 16 else {
        throw InkError("工作区持久化应保留笔迹优化的平滑强度与预测时长")
    }

    print("PASS: stroke optimization UI tab, independent toggles/sliders, floating/docking, and workspace persistence")
}
