import AppKit
import Metal

private func liquifyFixture(_ gpu: GPU, width: Int = 520, height: Int = 128,
                            pixel: (Int, Int) -> SIMD4<UInt8>) -> Painting {
    var doc = Painting.blank(width, height, paper: false)
    for key in keys(in: doc.bounds, canvas: doc.bounds) {
        var data = [SIMD4<UInt8>](repeating: .zero, count: tileSide * tileSide)
        let r = key.rect.intersection(doc.bounds)
        for y in 0..<Int(r.height) {
            for x in 0..<Int(r.width) { data[y * tileSide + x] = pixel(key.x * tileSide + x, key.y * tileSide + y) }
        }
        guard data.contains(where: { $0 != .zero }) else { continue }
        let tile = gpu.texture()
        data.withUnsafeBytes {
            tile.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                         withBytes: $0.baseAddress!, bytesPerRow: tileSide * 4)
        }
        doc.layers[doc.active]!.tiles[key] = tile
    }
    return doc
}

func verifyLiquify(_ gpu: GPU) throws {
    let engine = Engine(gpu, width: 1, height: 1)
    func sample(_ x: CGFloat, _ y: CGFloat, _ t: Double = 0) -> Sample {
        Sample(point: CGPoint(x: x, y: y), pressure: 1, tilt: .zero, time: t)
    }
    func begin(_ mode: LiquifyMode, _ x: CGFloat, _ y: CGFloat, size: CGFloat) throws {
        guard engine.beginLiquify(sample(x,y), mode: mode, size: size) else { throw InkError("液化无法开始") }
    }
    let line = liquifyFixture(gpu) { x, _ in x == 244 ? SIMD4(170, 34, 0, 170) : .zero }
    engine.replace(line)
    let original = try engine.readActiveLayerPixels()
    func channel(_ bytes: [UInt8], _ x: Int, _ y: Int, _ c: Int = 3) -> Int {
        Int(bytes[(y * engine.doc.width + x) * 4 + c])
    }
    try begin(.push, 244.5, 64.5, size: 128)
    engine.endStroke()
    guard engine.past.isEmpty else { throw InkError("推移点按产生了空撤销") }
    try begin(.push, 244.5, 64.5, size: 128)
    for i in 1...120 { engine.moveLiquify(sample(244.5 + CGFloat(i)*0.75, 64.5, Double(i)/120)) }
    engine.endStroke()
    let pushed = try engine.readActiveLayerPixels()
    guard channel(pushed,334,64) >= 164, channel(pushed,244,64) <= 1,
          channel(pushed,334,64,0) == channel(pushed,334,64),
          channel(pushed,244,0) == 170, engine.past.count == 1
    else { throw InkError("跨瓦片推移导致细线模糊、重影或预乘透明度错误") }
    engine.undo()
    guard try engine.readActiveLayerPixels() == original else { throw InkError("液化撤销未逐像素还原") }
    engine.redo()
    guard try engine.readActiveLayerPixels() == pushed else { throw InkError("液化重做错误") }

    engine.replace(line)
    try begin(.expand, 100, 64, size: 70)
    engine.endStroke()
    guard engine.past.isEmpty, engine.doc.revision == line.revision,
          engine.doc.layers[line.active]!.tiles[TileKey(x: 0, y: 0)] === line.layers[line.active]!.tiles[TileKey(x: 0, y: 0)]
    else { throw InkError("空白处的液化不应修改画稿或占用撤销") }

    let ramp = liquifyFixture(gpu) { x, y in SIMD4(UInt8(x / 3), UInt8(y), 20, 255) }
    let probeX = 280, probeY = 64
    for mode in [LiquifyMode.expand, .pinch, .clockwise, .counterclockwise] {
        engine.replace(ramp)
        try begin(mode, 255.5, 64.5, size: 128)
        for i in 1...12 { engine.moveLiquify(sample(255.5, 64.5, Double(i)/60)) }
        engine.endStroke()
        let actual = try engine.readActiveLayerPixels()
        let red = channel(actual, probeX, probeY, 0), green = channel(actual, probeX, probeY, 1)
        let center = channel(actual,255,64,0)
        let passes: Bool
        switch mode {
        case .expand: passes = red < probeX/3-1 && green == probeY
        case .pinch: passes = red > probeX/3+1 && green == probeY
        case .clockwise: passes = green < probeY-4
        case .counterclockwise: passes = green > probeY+4
        case .push: passes = false
        }
        guard passes, center == 85, channel(actual,400,64,0) == 400/3, channel(actual,0,0) == 255
        else { throw InkError("液化中心、方向或作用范围错误 \(mode.title) \(red),\(green)") }
    }

    engine.replace(line)
    let selection = PixelMask([128], 520, 128, gpu, in: CGRect(x: 260, y: 64, width: 1, height: 1))
    engine.mask = selection
    try begin(.push, 244.5, 64.5, size: 100)
    for x in 245...260 { engine.moveLiquify(sample(CGFloat(x) + 0.5,64.5)) }
    engine.endStroke()
    let feather = try engine.readActiveLayerPixels()
    guard (83...87).contains(channel(feather,260,64)), channel(feather,260,65) == 0,
          channel(feather,244,64) == 170, engine.mask === selection
    else { throw InkError("羽化选区或选区外保护错误") }

    var locked = ramp
    locked.layers[locked.active]!.info.alphaLock = true
    let semi = liquifyFixture(gpu) { x,_ in
        let a = UInt8(x % 251)
        return SIMD4(a, a/2, 0, a)
    }
    locked.layers[locked.active]!.tiles = semi.layers[semi.active]!.tiles
    engine.replace(locked)
    let alphas = try engine.readActiveLayerPixels()
    try begin(.push, 253, 60, size: 110)
    engine.moveLiquify(sample(282,62))
    engine.endStroke()
    let result = try engine.readActiveLayerPixels()
    guard stride(from: 3, to: alphas.count, by: 4).allSatisfy({ result[$0] == alphas[$0] }) else {
        throw InkError("液化未保持锁定的透明度")
    }
    var masked = ramp
    var plane = LayerMask(255, gpu: gpu)
    var gray = [UInt8](repeating: 255, count: tileSide*tileSide)
    for y in 0..<128 { gray[y*tileSide+244] = 0 }
    try plane.store(gray, at: TileKey(x: 0, y: 0), gpu: gpu)
    masked.layers[masked.active]!.layerMask = plane
    masked.maskTarget = masked.active
    engine.replace(masked)
    try begin(.push, 244.5,64.5, size: 100)
    engine.moveLiquify(sample(265.5,64.5))
    engine.endStroke()
    let mask = engine.doc.layers[masked.active]!.layerMask!
    gpu.sync()
    let maskTile = gpu.tileData(mask.tile(TileKey(x:1,y:0)))
    let idx = (64*tileSide+9)*4
    guard maskTile[idx] < 3, maskTile[idx+3] == 255, maskTile[0] == 255,
          engine.doc.layers[masked.active]!.tiles[TileKey(x: 0, y: 0)] === masked.layers[masked.active]!.tiles[TileKey(x: 0, y: 0)]
    else { throw InkError("液化蒙版跨块或默认白底错误") }

    let inkEdge = liquifyFixture(gpu) { x, _ in
        let gray: UInt8 = x <= 245 ? 52 : 168
        return SIMD4(gray, gray, gray, 255)
    }
    engine.replace(inkEdge)
    try begin(.push, 245.5, 64.5, size: 120)
    engine.moveLiquify(sample(256.15, 64.5))
    engine.endStroke()
    let limited = try engine.readActiveLayerPixels()
    guard stride(from: 0, to: limited.count, by: 4).allSatisfy({ (52...168).contains(limited[$0]) }) else {
        throw InkError("重采样在墨线两侧产生了超出原始对比度的亮边或暗边")
    }
    // Keep canvas-edge sampling opaque on an opaque photo, including partial tiles.
    engine.replace(ramp)
    try begin(.push, 0.5, 0.5, size: 128)
    engine.moveLiquify(sample(24.5, 16.5))
    engine.endStroke()
    let edge = try engine.readActiveLayerPixels()
    guard stride(from: 3, to: edge.count, by: 4).allSatisfy({ edge[$0] == 255 }) else {
        throw InkError("液化在画布边缘引入透明裂缝")
    }
    let sharp = liquifyFixture(gpu) { x, _ in SIMD4(repeating: x >= 267 ? 255 : 0) }
    func packetized(_ count: Int) throws -> [UInt8] {
        engine.replace(sharp)
        try begin(.push, 244.5, 64.5, size: 8)
        for i in 1...count { engine.moveLiquify(sample(244.5 + 40 * CGFloat(i)/CGFloat(count), 64.5)) }
        engine.endStroke()
        return try engine.readActiveLayerPixels()
    }
    guard try packetized(1) == packetized(40) else { throw InkError("推移结果受到系统输入分包影响") }

    let horizontal = liquifyFixture(gpu) { _, y in SIMD4(repeating: y >= 60 ? 255 : 0) }
    func crossEdge(_ count: Int) throws -> [UInt8] {
        engine.replace(horizontal)
        try begin(.push, 500.5, 20.5, size: 8)
        for i in 1...count {
            let f = CGFloat(i) / CGFloat(count)
            engine.moveLiquify(sample(500.5 + 40 * f, 20.5 + 80 * f))
        }
        engine.endStroke()
        return try engine.readActiveLayerPixels()
    }
    guard try crossEdge(1) == crossEdge(80) else { throw InkError("斜拖出画布的路径受事件分包影响") }

    engine.replace(line)
    try begin(.push, 244.5, 64.5, size: 128)
    engine.moveLiquify(sample(246.5,64.5))
    engine.endStroke()
    engine.undo()
    try begin(.push, 244.5, 64.5, size: 128)
    engine.moveLiquify(sample(260.5,64.5))
    engine.redo()
    guard engine.stroke == nil, engine.past.count == 1 else { throw InkError("重做未结束当前液化") }
    engine.undo()
    guard try engine.readActiveLayerPixels() == original else { throw InkError("重做将液化预览写入撤销快照") }
    engine.mask = PixelMask([255], 520, 128, gpu, in: CGRect(x: 244, y: 64, width: 1, height: 1))
    try begin(.push, 244.5,64.5, size: 128)
    engine.moveLiquify(sample(245.5,64.5))
    guard try engine.readActiveLayerPixels() != original else { throw InkError("净零回归缺少中途变化") }
    engine.moveLiquify(sample(244.5,64.5))
    engine.endStroke()
    guard try engine.readActiveLayerPixels() == original, engine.past.isEmpty,
          engine.future.count == 1, engine.doc.revision == line.revision else { throw InkError("净零笔清除了重做") }

    engine.replace(line)
    try begin(.push, 244.5,64.5, size: 128)
    gpu.injectNextCommandFailure()
    engine.moveLiquify(sample(250.5,64.5))
    engine.moveLiquify(sample(272.5,64.5))
    engine.endStroke()
    guard try engine.readActiveLayerPixels() == original, engine.past.isEmpty,
          engine.doc.revision == line.revision else { throw InkError("前序 GPU 失败后提交了部分液化") }
    try begin(.push, 244.5,64.5, size: 128)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
    guard engine.stroke?.liquify != nil else { throw InkError("延迟失败通知取消了下一笔") }
    engine.cancelLiquify()
    gpu.clearLastCommandFailure()
    print("PASS: five liquify modes, sharp subpixel push across tiles, soft selection, mask base, alpha lock, canvas edges, undo and redo")
}

func profileLiquify(_ gpu: GPU) throws {
    let engine = Engine(gpu, width: 1, height: 1)
    let doc = liquifyFixture(gpu, width: 3000, height: 4000) { x,y in
        SIMD4(UInt8(x % 251), UInt8(y % 245), UInt8((x+y) % 255), 255)
    }
    for size: CGFloat in [180, 512, 1024] {
        engine.replace(doc)
        let warm = gpu.command()
        engine.updateCache(warm)
        try gpu.commitAndWait(warm)
        var input = Sample(point: CGPoint(x: 1400, y: 1800), pressure: 1, tilt: .zero, time: 0)
        guard engine.beginLiquify(input, mode: .push, size: size) else { throw InkError("液化性能测量未启动") }
        var times = [Double]()
        for i in 0..<70 {
            input.point.x += 2.5
            input.point.y += sin(Double(i)*0.2)*3
            let start = ProcessInfo.processInfo.systemUptime
            engine.moveLiquify(input)
            let frame = gpu.command()
            engine.updateCache(frame)
            try gpu.commitAndWait(frame)
            if i >= 10 { times.append((ProcessInfo.processInfo.systemUptime-start)*1000) }
        }
        engine.endStroke()
        times.sort()
        print(String(format: "Liquify 3000×4000, %.0f px, warp + layer composite + fence: p50 %.2f ms, p95 %.2f ms",
                     size, times[times.count/2], times[times.count*95/100]))
    }
}

func verifyLiquifyControls(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let input = studio.stage.input
    guard let button = studio.root.toolButtons[.liquify], !button.isHidden, button.image != nil,
          let i = Tool.railTools.firstIndex(of: .liquify),
          Tool.railTools[i-1] == .move, Tool.railTools[i+1] == .transform,
          button.frame.maxY <= studio.root.toolButtons[.transform]!.frame.minY
    else { throw InkError("液化按钮应在变形分组内、自由变换正上方") }
    studio.engine.replace(liquifyFixture(gpu) { x, _ in x == 244 ? SIMD4(repeating: 255) : .zero })
    studio.stage.fit()
    button.performClick(nil)
    guard studio.tool == .liquify, button.chosen,
          let mode = studio.root.optionItems.compactMap({ $0 as? NSPopUpButton }).first,
          let size = studio.root.optionItems.compactMap({ $0 as? Metric }).first,
          mode.itemTitles == LiquifyMode.allCases.map(\.title)
    else { throw InkError("原生底部工具栏未显示液化模式或大小控件") }
    mode.selectItem(at: LiquifyMode.pinch.rawValue)
    _ = mode.sendAction(mode.action, to: mode.target)
    let brushSize = studio.settings.size
    size.field.stringValue = "128"
    size.entered()
    guard studio.liquifySize == 128, studio.liquifyMode == .pinch, studio.settings.size == brushSize else {
        throw InkError("液化模式或独立大小设置错误")
    }
    studio.flushWorkspace()
    let saved = WorkspaceState.load(from: studio.workspaceDefaults)
    guard saved.liquifySize == 128, saved.liquifyMode == .pinch else { throw InkError("液化设置没有保存在工作区") }
    mode.selectItem(at: LiquifyMode.push.rawValue)
    _ = mode.sendAction(mode.action, to: mode.target)
    let selection = PixelMask([], 520, 128, gpu, in: .zero, outside: 255)
    studio.engine.mask = selection
    let before = try studio.engine.readActiveLayerPixels()
    func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
        let location = input.convert(studio.stage.viewPoint(CGPoint(x: x, y: 64.5)), to: nil)
        return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                  windowNumber: studio.window.windowNumber, context: nil, eventNumber: 1,
                                  clickCount: 1, pressure: 1)!
    }
    input.mouseDown(with: event(.leftMouseDown,244.5))
    input.mouseDragged(with: event(.leftMouseDragged,266.5))
    guard try studio.engine.readActiveLayerPixels() != before else { throw InkError("液化拖动缺少实时反馈") }
    let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                               windowNumber: studio.window.windowNumber, context: nil, characters: "\u{1b}",
                               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    input.keyDown(with: esc)
    input.mouseUp(with: event(.leftMouseUp,266.5))
    guard try studio.engine.readActiveLayerPixels() == before, studio.engine.mask === selection, studio.engine.past.isEmpty
    else { throw InkError("Esc 应还原当前液化手势并保留选区") }
    input.mouseDown(with: event(.leftMouseDown,244.5))
    input.mouseUp(with: event(.leftMouseUp,270.5))
    guard studio.engine.past.last?.label == "液化", try studio.engine.readActiveLayerPixels() != before
    else { throw InkError("抬笔没有提交液化") }
    let ramp = liquifyFixture(gpu) { _, y in SIMD4(UInt8(y), UInt8(y), UInt8(y), 255) }
    studio.engine.replace(ramp)
    studio.stage.fit()
    studio.stage.flipHorizontal()
    mode.selectItem(at: LiquifyMode.clockwise.rawValue)
    _ = mode.sendAction(mode.action, to: mode.target)
    input.mouseDown(with: event(.leftMouseDown,255.5))
    input.mouseUp(with: event(.leftMouseUp,255.5))
    let reflected = try studio.engine.readActiveLayerPixels()
    guard reflected[(64 * 520 + 274) * 4] > 65 else { throw InkError("镜像视图中顺时针旋转方向错误") }
    mode.selectItem(at: LiquifyMode.push.rawValue)
    _ = mode.sendAction(mode.action, to: mode.target)
    let history = studio.engine.past.count
    let down = event(.leftMouseDown, 192.5)
    let up = event(.leftMouseUp, 192.5)
    input.mouseDown(with: down)
    studio.stage.flipHorizontal()
    input.mouseUp(with: up)
    guard studio.engine.past.count == history else { throw InkError("切换视图后静止指针产生推移") }

    func pen(_ pressure: Double, device: Int64 = 7) -> NSEvent {
        let cg = event(.leftMouseDragged, 255.5).cgEvent!.copy()!
        cg.setIntegerValueField(.mouseEventSubtype, value: 1)
        cg.setIntegerValueField(.tabletEventDeviceID, value: device)
        cg.setDoubleValueField(.mouseEventPressure, value: pressure)
        cg.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        return NSEvent(cgEvent: cg)!
    }
    mode.selectItem(at: LiquifyMode.expand.rawValue)
    _ = mode.sendAction(mode.action, to: mode.target)
    input.tabletPoint(with: pen(0.8))
    guard studio.engine.stroke?.liquify != nil else { throw InkError("模拟压感未开启液化") }
    input.cancelGesture() // Window resigns key during contact.
    input.tabletPoint(with: pen(0.8))
    guard studio.engine.stroke == nil else { throw InkError("失焦后持续压力开启了新笔") }
    input.tabletPoint(with: pen(0))
    input.tabletPoint(with: pen(0.8))
    guard studio.engine.stroke?.liquify != nil else { throw InkError("抬笔后不能开启下一笔") }
    let proximity = pen(0.8).cgEvent!.copy()!
    proximity.type = .tabletProximity
    proximity.setIntegerValueField(.tabletProximityEventDeviceID, value: 7)
    proximity.setIntegerValueField(.tabletProximityEventEnterProximity, value: 0)
    input.tabletProximity(with: NSEvent(cgEvent: proximity)!)
    guard studio.engine.stroke == nil else { throw InkError("离开感应区后仍在液化") }
    print("PASS: native liquify sidebar placement, mode and diameter controls, live gesture, Escape and commit")
}
