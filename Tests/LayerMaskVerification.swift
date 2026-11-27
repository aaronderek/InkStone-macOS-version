import AppKit
import Metal

func verifyLayerMasks(_ gpu: GPU) throws {
    let engine = Engine(gpu, width: 1, height: 1)
    engine.replace(.blank(2050, 48, paper: false))
    let id = engine.doc.active
    func expect(_ value: Bool, _ message: String) throws {
        if !value { throw InkError("图层蒙版：" + message) }
    }
    func rgba(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let start = (y * engine.doc.width + x) * 4
        return Array(pixels[start..<start + 4])
    }
    func gray(_ x: Int, _ y: Int) -> Int {
        Int(((engine.sampleLayerMask(CGPoint(x: x, y: y))?.r ?? -1) * 255).rounded())
    }
    func draw(_ x: Float, color: Int, tool: Tool = .brush, opacity: Float = 1) throws {
        var brush = BrushSettings()
        brush.brush = .hard
        brush.color = InkColor(hex: color)
        brush.opacity = opacity
        try expect(engine.beginStroke(brush, tool), "无法开始蒙版笔迹")
        engine.paint([Dab(shape: V4(x, 24.5, 9, 1), dynamics: V4(0, 1, 1, 0))])
        engine.endStroke()
    }
    engine.editPixels(fill: InkColor(hex: 0xff4000))
    let original = engine.mergedPixels()
    engine.setSelection([0, 64, 127, 192, 255], in: CGRect(x: 254, y: 24, width: 5, height: 1))
    engine.createLayerMask(.revealSelection)
    engine.undo()
    try expect(engine.doc.layers[id]?.layerMask == nil && engine.mask?.coverage(x: 256, y: 24) == 127,
               "撤销从选区创建应同时恢复选区")
    engine.redo()
    let fromSelection = engine.mergedPixels()
    try expect(engine.doc.editingMask && engine.mask == nil, "从选区创建后编辑目标错误")
    try expect(rgba(fromSelection, 256, 24) == [127, 32, 0, 127], "半透明灰边的预乘颜色或透明度错误")
    engine.selectLayerMask(id)
    try expect(engine.mask?.bytes(in: CGRect(x: 254, y: 24, width: 5, height: 1)) == [0, 64, 127, 192, 255], "选区往返丢失灰度")
    engine.applySelection(nil)
    engine.toggleLayerMask()
    try expect(engine.mergedPixels() == original, "停用蒙版应露出完整源像素")
    engine.toggleLayerMask()
    engine.removeLayerMask(applying: true)
    try expect(engine.doc.layers[id]?.layerMask == nil && engine.mergedPixels() == fromSelection, "应用蒙版改变了外观")
    engine.undo()
    try expect(engine.doc.editingMask && engine.activeLayerPixels() == original, "撤销应用未恢复源像素")
    engine.removeLayerMask(applying: false)
    try expect(engine.mergedPixels() == original, "丢弃蒙版损伤了源图")
    engine.setSelection([64], in: CGRect(x: 4, y: 4, width: 1, height: 1))
    engine.createLayerMask(.hideSelection)
    try expect(gray(4, 4) == 191 && gray(5, 4) == 255, "隐藏选区的反向覆盖错误")
    engine.removeLayerMask(applying: false)
    engine.createLayerMask(.white)
    try expect(engine.doc.layers[id]!.layerMask!.tiles.isEmpty, "纯白蒙版应保持稀疏")
    engine.toggleLock()
    try draw(255.5, color: 0, opacity: 0.5)
    try expect(abs(gray(255, 24) - 128) <= 1 && abs(gray(256, 24) - 128) <= 1, "跨图块半透明黑笔有接缝")
    try draw(255.5, color: 0xffffff, tool: .eraser)
    try expect(gray(256, 24) == 0, "锁透明的内容图层阻止了蒙版橡皮")
    try draw(255.5, color: 0xffffff)
    try expect(gray(256, 24) == 255 && engine.activeLayerPixels() == original, "白笔没有恢复图像")
    try draw(255.5, color: 0x606060)
    engine.duplicate()
    engine.active(engine.doc.active, mask: true)
    try draw(255.5, color: 0)
    engine.removeLayer()
    engine.active(id, mask: true)
    try expect(gray(256, 24) == 96, "副本的蒙版改写了原图层")
    engine.invertLayerMask()
    try expect(gray(256, 24) == 159 && gray(0, 0) == 0, "蒙版反相遗漏背景或瓦片")
    try expect(engine.startTransform(), "无法移动蒙版")
    engine.setTransform(CGAffineTransform(translationX: 400, y: 0))
    let preview = engine.mergedPixels()
    engine.applyTransform()
    try expect(engine.mergedPixels() == preview && gray(255, 24) == 0 && gray(655, 24) == 159, "移动蒙版预览与提交不一致")
    let expected = engine.mergedPixels()
    engine.invalidate()
    let command = gpu.command()
    engine.updateCache(command)
    command.commit()
    gpu.sync()
    try expect(engine.mergedPixels() == expected, "共享底图的蒙版瓦片错误复用了合成缓存")
    engine.toggleLayerMask()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".inkstone")
    defer { try? FileManager.default.removeItem(at: url) }
    try PaintingFile.save(engine.doc, gpu, to: url)
    engine.replace(try PaintingFile.load(url, gpu))
    try expect(engine.doc.layers[id]?.layerMask?.enabled == false && gray(655, 24) == 159, "画稿重开后丢失灰度或停用状态")
    engine.toggleLayerMask()
    try expect(engine.mergedPixels() == expected, "重开后启用蒙版的结果不同")
    engine.groupActive()
    let group = engine.doc.parent(of: id)!
    engine.active(group)
    engine.createLayerMask(.black)
    engine.editPixels(fill: InkColor(hex: 0x808080))
    let groupOutput = engine.mergedPixels()
    try expect(abs(Int(rgba(groupOutput, 655, 24)[3]) - 80) <= 1, "组蒙版未与子层覆盖相乘")
    engine.removeLayerMask(applying: true)
    try expect(engine.mergedPixels() == groupOutput && engine.doc.layers[group]?.info.kind == .paint, "应用组蒙版改变了外观")
    engine.undo()
    try expect(engine.doc.layers[id]?.layerMask != nil && engine.doc.layers[group]?.layerMask != nil, "撤销组应用未恢复层级")
    engine.replace(.blank(64, 32, paper: false))
    engine.editPixels(fill: InkColor(hex: 0xff0000))
    let base = engine.doc.active
    engine.createLayerMask(.black)
    let ramp = ColorGradient(stops: [.init(position: 0, color: InkColor(hex: 0)), .init(position: 1, color: InkColor(hex: 0xffffff))],
                             reversed: false)
    engine.applyGradient(ramp, operation: .fill(from: CGPoint(x: 10.5, y: 0), to: CGPoint(x: 50.5, y: 0), shape: .linear),
                         opacity: 1)
    try expect(gray(2, 16) == 0 && abs(gray(30, 16) - 128) <= 1 && gray(60, 16) == 255, "黑白渐变覆盖错误")
    engine.add(.paint)
    engine.toggleClip()
    engine.editPixels(fill: InkColor(hex: 0x0000ff))
    let clipped = engine.mergedPixels()
    try expect(rgba(clipped, 2, 16) == [0, 0, 0, 0] && abs(Int(rgba(clipped, 30, 16)[3]) - 128) <= 1,
               "剪切链没有使用基底的蒙版灰度")
    engine.mergeDown()
    try expect(engine.mergedPixels() == clipped && engine.doc.layers[base]?.layerMask == nil, "合并剪切链重复应用蒙版")
    engine.undo()
    engine.active(base, mask: true)
    engine.toggleMaskPreview()
    let png = url.appendingPathExtension("png")
    defer { try? FileManager.default.removeItem(at: png) }
    try PaintingFile.exportPainting(engine.doc, gpu: gpu, format: .png, to: png)
    let bitmap = try NSBitmapImageRep(data: Data(contentsOf: png))
    let midpoint = bitmap?.colorAt(x: 30, y: 16)?.usingColorSpace(.sRGB)
    try expect(abs(Double(midpoint?.alphaComponent ?? 0) - 0.5) < 0.01 && (midpoint?.blueComponent ?? 0) > 0.99,
               "单独预览蒙版时导出的 PNG 应保留彩色合成与透明度")
    engine.toggleMaskPreview()
    let firstTile = TileKey(x: 0, y: 0)
    engine.pasteIntoLayerMask([firstTile: gpu.paper])
    try expect(gray(2, 16) == 255, "粘贴到蒙版失败")
    engine.setSelection([128], in: CGRect(x: 10, y: 8, width: 1, height: 1))
    engine.clearPixels()
    try expect(gray(10, 8) == 127 && gray(11, 8) == 255, "选区约束蒙版填充时丢失灰度")
    print("PASS: layer mask pixels, selection, compositing, painting, transform, history and native storage")
}

func verifyLayerMaskControls(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let suite = "inkstone.mask-ui." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    defer { studio.window.orderOut(nil) }
    let engine = studio.engine
    engine.replace(.blank(64, 32, paper: false))
    let color = InkColor(hex: 0x38a082)
    studio.setColor(color, remember: false)
    let inspector = studio.inspector
    inspector.actions[5].performClick(nil)
    guard engine.doc.editingMask, studio.settings.color == InkColor(hex: 0) else {
        throw InkError("图层面板未进入蒙版编辑")
    }
    func foregroundField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityLabel() == "前景色十六进制" { return field }
        for child in view.subviews {
            if let field = foregroundField(in: child) { return field }
        }
        return nil
    }
    guard let field = foregroundField(in: inspector.picker), let row = inspector.rows.first else {
        throw InkError("缺少前景色输入框或图层行")
    }
    field.stringValue = "#808080"
    field.sendAction(field.action, to: field.target)
    engine.editPixels(fill: studio.settings.color)
    let point = row.convert(row.maskBox.center, to: nil)
    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: .command,
                                   timestamp: 0, windowNumber: studio.window.windowNumber, context: nil,
                                   eventNumber: 1, clickCount: 1, pressure: 1)!
    row.mouseDown(with: click)
    guard engine.mask?.coverage(x: 31, y: 15) == 128 else { throw InkError("颜色面板选取的中灰未作为蒙版灰度载入选区") }
    let menu = studio.layerMenu().items.compactMap(\.submenu).first { $0.title == "图层蒙版" }
    guard let menu, let index = menu.items.firstIndex(where: { $0.title == "应用蒙版" && $0.isEnabled }) else {
        throw InkError("缺少可用的应用蒙版菜单")
    }
    menu.performActionForItem(at: index)
    guard !engine.doc.editingMask, studio.settings.color == color else {
        throw InkError("应用蒙版后未恢复图层编辑和原画笔颜色")
    }
    print("PASS: native mask controls, foreground color, thumbnail selection and Apply menu")
}
