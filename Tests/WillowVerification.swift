import AppKit
import Metal

func verifyWillow(_ gpu: GPU) throws {
    try verifyWillowPigment(gpu)
    let engine = Engine(gpu, width: 520, height: 520)
    let red = InkColor(hex: 0xff0000), blue = InkColor(hex: 0x0000ff)
    func trace(_ engine: Engine, _ points: [CGPoint], _ mode: WillowMode = .fill, opacity: Float = 1) throws {
        guard engine.beginWillow(at: points[0], zoom: 1, color: red, opacity: opacity, mode: mode, pigment: true)
        else { throw InkError("柳叶笔未开始") }
        for p in points.dropFirst() { engine.willow!.append(p) }
    }
    func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * engine.doc.width + x) * 4
        return Array(bytes[i..<i + 4])
    }
    func display(_ viewport: CGRect) -> [TileKey: Data] {
        let cb = gpu.command()
        let tiles = engine.displayTiles(cb, in: viewport)
        cb.commit()
        cb.waitUntilCompleted()
        return tiles.mapValues(gpu.tileData)
    }
    let thin = [CGPoint(x: 240, y: 10.3), CGPoint(x: 272, y: 10.3),
                CGPoint(x: 272, y: 10.7), CGPoint(x: 240, y: 10.7)]
    for vertical in [false, true] {
        engine.replace(.blank(520, 520, paper: false))
        try trace(engine, vertical ? thin.map { CGPoint(x: $0.y, y: $0.x) } : thin)
        engine.finishWillow()
        let bytes = engine.activeLayerPixels()
        for i in 240..<272 {
            let sample = pixel(bytes, vertical ? 10 : i, vertical ? i : 10)
            guard (98...106).contains(sample[3]), sample[0] == sample[3]
            else { throw InkError("0.4 像素细边在跨块处断裂或颜色错误") }
        }
    }
    engine.replace(.blank(520, 520, paper: false))
    engine.editPixels(fill: red)
    engine.add(.paint)
    engine.editPixels(fill: blue)
    engine.groupActive()
    let shape = [CGPoint(x: 222, y: 72), CGPoint(x: 288, y: 72), CGPoint(x: 256, y: 180)]
    var selected = [UInt8](repeating: 128, count: 70 * 120)
    selected[20 * 70 + 28] = 0
    engine.setSelection(selected, in: CGRect(x: 222, y: 72, width: 70, height: 120))
    let mask = engine.mask
    let earlier = engine.mergedPixels(), history = engine.past.count
    try trace(engine, shape, .erase, opacity: 0.5)
    let preview = display(CGRect(x: 0, y: 0, width: 256, height: 256))
    let left = TileKey(x: 0, y: 0), right = TileKey(x: 1, y: 0)
    let i = (92 * tileSide + 246) * 4
    guard let leftData = preview[left], (63...65).contains(leftData[i]), leftData[i + 3] == 255,
          earlier == engine.mergedPixels(), engine.past.count == history,
          engine.willow?.tiles[right] == nil else { throw InkError("擦除预览须透出下层，且只处理可见图块") }
    engine.finishWillow()
    let committed = display(engine.doc.bounds)
    let after = engine.mergedPixels()
    guard committed[left] == leftData, engine.past.count == history + 1, engine.mask === mask,
          pixel(after, 250, 92) == [0, 0, 255, 255],
          (63...65).contains(pixel(after, 265, 92)[0]),
          pixel(after, 256, 176)[0] > 0, pixel(after, 240, 176)[0] == 0
    else { throw InkError("柳叶预览与提交、离屏图块、V 形尖或部分选区错误") }
    engine.undo()
    guard engine.mergedPixels() == earlier, engine.mask === mask else { throw InkError("柳叶撤销错误") }
    engine.redo()
    guard engine.mergedPixels() == after else { throw InkError("柳叶重做错误") }
    engine.toggleLock()
    guard !engine.beginWillow(at: .zero, zoom: 1, color: red, opacity: 1, mode: .erase, pigment: true)
    else { throw InkError("透明锁应阻止柳叶擦除") }
    let alphaBefore = pixel(engine.activeLayerPixels(), 246, 92)[3]
    try trace(engine, shape)
    engine.finishWillow()
    guard pixel(engine.activeLayerPixels(), 246, 92)[3] == alphaBefore else { throw InkError("铺色改变了锁定的透明度") }

    engine.replace(.blank(520, 520, paper: false))
    let rectangle = [CGPoint(x: 30, y: 20), CGPoint(x: 490, y: 20), CGPoint(x: 490, y: 85), CGPoint(x: 30, y: 85)]
    try trace(engine, rectangle)
    _ = display(engine.doc.bounds)
    for p in rectangle { engine.willow?.append(p) }
    engine.willow?.append(rectangle[0])
    _ = display(engine.doc.bounds)
    engine.finishWillow()
    guard engine.past.isEmpty, engine.doc.layers[engine.doc.active]!.tiles.isEmpty
    else { throw InkError("奇偶规则回绕应清掉所有预览，不产生空历史") }

    // Follow a long curve across a 12 MP canvas at fit-to-window scale. Each tick waits for
    // both coverage and layer composition on the GPU, independent of display refresh rate.
    let large = Engine(gpu, width: 3000, height: 4000)
    let start = CGPoint(x: 180, y: 220)
    large.editPixels(fill: blue)
    try trace(large, [start], opacity: 0.5)
    var timings: [Double] = []
    for n in 1...120 {
        let t = Double(n) / 120
        let began = ProcessInfo.processInfo.systemUptime
        large.willow?.append(CGPoint(x: 180 + 2560 * t, y: 220 + 3260 * t + 450 * sin(t * .pi * 2)))
        let cb = gpu.command()
        _ = large.displayTiles(cb, in: large.doc.bounds)
        cb.commit()
        cb.waitUntilCompleted()
        if n > 8 { timings.append((ProcessInfo.processInfo.systemUptime - began) * 1000) }
    }
    timings.sort()
    print(String(format: "Willow 50%% pigment 3000 × 4000 preview + GPU, P50 %.2f ms, P95 %.2f ms, max %.2f ms",
                 timings[timings.count / 2], timings[timings.count * 95 / 100], timings.last!))
    print("PASS: willow subpixel tips, seams, grouped layer preview, half erase, selection, offscreen commit, lock, parity and history")
}

func verifyWillowControls(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let engine = studio.engine, stage = studio.stage, input = studio.stage.input
    engine.replace(.blank(520, 240, paper: false))
    stage.fit()
    guard let button = studio.root.toolButtons[.willow], !button.isHidden,
          Tool.railTools.contains(.willow), !button.frame.intersects(studio.root.toolButtons[.eraser]!.frame)
    else { throw InkError("左栏缺少独立柳叶笔工具格") }
    button.performClick(nil)
    guard studio.tool == .willow,
          let control = studio.root.optionItems.compactMap({ $0 as? NSSegmentedControl }).first,
          control.label(forSegment: 0) == "铺色", control.label(forSegment: 1) == "擦除",
          control.selectedSegment == 0,
          let pigmentButton = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: {
              $0.toolTip == "开启后模拟真实颜料混色"
          }), pigmentButton.isEnabled
    else { throw InkError("柳叶笔缺少同工具内的铺色和擦除开关") }
    func send(_ type: NSEvent.EventType, _ p: CGPoint) {
        let event = NSEvent.mouseEvent(with: type, location: input.convert(stage.viewPoint(p), to: nil), modifierFlags: [],
                                       timestamp: 0, windowNumber: studio.window.windowNumber, context: nil,
                                       eventNumber: 1, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: input.mouseDown(with: event)
        case .leftMouseDragged: input.mouseDragged(with: event)
        default: input.mouseUp(with: event)
        }
    }
    func key(_ value: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        input.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                             windowNumber: studio.window.windowNumber, context: nil, characters: value,
                                             charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!)
    }
    let a = CGPoint(x: 180, y: 90), b = CGPoint(x: 340, y: 90), c = CGPoint(x: 260, y: 174)
    func drag() {
        send(.leftMouseDown, a)
        send(.leftMouseDragged, b)
        send(.leftMouseDragged, c)
        stage.metal.draw()
    }
    drag()
    guard let live = engine.willow, !live.displayTiles.isEmpty, engine.past.isEmpty
    else { throw InkError("拖动时原生画布没有成形预览") }
    send(.leftMouseUp, c)
    guard engine.willow == nil, engine.past.count == 1 else { throw InkError("抬笔应提交整个柳叶形状") }
    control.selectedSegment = 1
    _ = control.sendAction(control.action, to: control.target)
    key("5", code: 23)
    guard studio.tool == .willow, studio.willowMode == .erase, studio.willowOpacity == 0.5, !pigmentButton.isEnabled
    else { throw InkError("柳叶模式或独立不透明度切换失败") }
    let selectAll = PixelMask([], 520, 240, gpu, in: .zero, outside: 255)
    engine.applySelection(selectAll)
    let before = engine.mergedPixels(), history = engine.past.count
    drag()
    key("\u{1B}", code: 53)
    send(.leftMouseUp, c)
    guard engine.mask === selectAll, engine.willow == nil, engine.past.count == history, engine.mergedPixels() == before
    else { throw InkError("Esc 应只取消当前轮廓") }
    drag()
    send(.leftMouseUp, c)
    let alpha = engine.activeLayerPixels()[(110 * 520 + 260) * 4 + 3]
    guard (126...129).contains(alpha), engine.past.count == history + 1 else { throw InkError("原生窗口 50% 擦除错误") }
    key("K", code: 40, modifiers: .shift)
    guard studio.tool == .willow, control.selectedSegment == 0, pigmentButton.isEnabled
    else { throw InkError("柳叶快捷键未切换并同步模式") }
    engine.replace(.blank(520, 240, paper: false))
    engine.editPixels(fill: InkColor(hex: 0xffff00))
    studio.setColor(InkColor(hex: 0x0000ff))
    for spectral in [true, false] {
        if pigmentButton.chosen != spectral { pigmentButton.performClick(nil) }
        drag()
        send(.leftMouseUp, c)
        let index = (110 * 520 + 260) * 4
        let rgb = Array(engine.activeLayerPixels()[index..<index + 3])
        guard pigmentButton.chosen == spectral, studio.settings.pigment == spectral,
              spectral ? (rgb[1] > 100 && rgb[0] == 0 && rgb[2] < 80) : rgb.allSatisfy({ (127...128).contains($0) })
        else { throw InkError("底栏开关未控制柳叶笔混色，像素为 \(rgb)") }
        engine.undo()
    }
    print("PASS: independent willow slot, native dragging and live Metal preview, mode controls, keyboard, Esc and erase")
}
