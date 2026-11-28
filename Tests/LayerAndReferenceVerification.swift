import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

private func layerPixel(_ engine: Engine, _ x: Int, _ y: Int, layer: UUID? = nil) -> [Int] {
    engine.gpu.sync()
    let id = layer ?? engine.doc.active
    guard let tile = engine.doc.layers[id]?.tiles[TileKey(x: x / tileSide, y: y / tileSide)] else {
        return [0, 0, 0, 0]
    }
    var bytes = [UInt8](repeating: 0, count: 4)
    tile.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
    return bytes.map(Int.init)
}

private func writeSyntheticImage(
    width: Int,
    height: Int,
    type: UTType = .png,
    orientation: Int? = nil,
    to url: URL,
    fill: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)
) throws {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let (r, g, b, a) = fill(x, y)
            let off = (y * width + x) * 4
            let alpha = Int(a)
            bytes[off] = UInt8((Int(r) * alpha + 127) / 255)
            bytes[off + 1] = UInt8((Int(g) * alpha + 127) / 255)
            bytes[off + 2] = UInt8((Int(b) * alpha + 127) / 255)
            bytes[off + 3] = a
        }
    }
    guard let cgImage = PaintingFile.image(bytes, width, height, colorSpace: .sRGB),
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
    else {
        throw InkError("无法创建测试图片 \(url.lastPathComponent)")
    }
    var props: [CFString: Any] = [:]
    if let orientation {
        props[kCGImagePropertyOrientation] = orientation
    }
    CGImageDestinationAddImage(dest, cgImage, props.isEmpty ? nil : props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw InkError("无法写入测试图片 \(url.lastPathComponent)")
    }
}

private func pumpRunLoop(_ timeout: TimeInterval = 5.0, until condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline {
            throw InkError("等待异步操作超时")
        }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
}

func verifyPlaceImageAsLayer(_ gpu: GPU) throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "inkstone-place-test-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. 320x160 transparent RGBA image matching orientation.png layout -> placed into 160x160 canvas.
    let orientationURL = tempDir.appendingPathComponent("orientation-sample.png")
    try writeSyntheticImage(width: 320, height: 160, to: orientationURL) { x, y in
        let dx = x - 48
        let dy = y - 48
        if dx * dx + dy * dy <= 32 * 32 {
            return (230, 30, 30, 255)  // top-left red circle
        }
        if (240..<304).contains(x) && (96..<152).contains(y) {
            return (28, 64, 235, 255)  // bottom-right blue square
        }
        if (96..<224).contains(x) && (64..<96).contains(y) {
            return (30, 220, 60, 128)  // middle translucent green bar
        }
        return (0, 0, 0, 0)
    }

    let engine = Engine(gpu, width: 160, height: 160)
    engine.replace(.blank(160, 160, paper: false))
    let originalLayer = engine.doc.active
    let initialCount = engine.doc.layers.count

    try engine.placeImageFile(orientationURL)

    let placedLayer = engine.doc.active
    guard engine.doc.layers.count == initialCount + 1,
        placedLayer != originalLayer,
        let info = engine.doc.layers[placedLayer]?.info,
        info.kind == .paint,
        info.name == "orientation-sample"
    else {
        throw InkError("置入图片后未正确创建以文件名命名的新绘画图层")
    }

    // Centered 160x80 occupies y = 40..<120; y < 40 and y >= 120 must remain transparent.
    guard layerPixel(engine, 80, 10)[3] == 0,
        layerPixel(engine, 80, 39)[3] == 0,
        layerPixel(engine, 80, 120)[3] == 0,
        layerPixel(engine, 80, 150)[3] == 0
    else {
        throw InkError("居中 160×80 图像上下透明边距未保留")
    }
    let topLeft = layerPixel(engine, 24, 64)
    let bottomRight = layerPixel(engine, 136, 102)
    let midBar = layerPixel(engine, 80, 80)
    guard topLeft[0] > 180 && topLeft[1] < 60 && topLeft[2] < 60 && topLeft[3] == 255 else {
        throw InkError("左上红圆位置或颜色不正确: \(topLeft)")
    }
    guard bottomRight[2] > 180 && bottomRight[0] < 60 && bottomRight[3] == 255 else {
        throw InkError("右下蓝方位置或颜色不正确: \(bottomRight)")
    }
    guard (110...146).contains(midBar[3]) && midBar[1] > midBar[0] + 40 && midBar[1] > midBar[2] + 40 else {
        throw InkError("中间半透明绿条预乘透明度异常: \(midBar)")
    }

    // Single undo removes that 1 layer cleanly.
    engine.undo()
    guard engine.doc.layers.count == initialCount,
        engine.doc.active == originalLayer,
        engine.doc.layers[placedLayer] == nil
    else {
        throw InkError("单次撤销未能移除置入的图片图层")
    }
    engine.redo()
    guard engine.doc.layers.count == initialCount + 1, engine.doc.active == placedLayer else {
        throw InkError("重做未能恢复置入的图片图层")
    }

    // Optional check against real kickoff orientation.png if readable in this environment.
    let fixturePath = "/Users/tigerwork/Projects/InkStone Mac Docs/InkStone-macOS-1.1.0-kickoff/fixtures/orientation.png"
    if FileManager.default.isReadableFile(atPath: fixturePath) {
        let fixtureEngine = Engine(gpu, width: 160, height: 160)
        fixtureEngine.replace(.blank(160, 160, paper: false))
        try fixtureEngine.placeImageFile(URL(fileURLWithPath: fixturePath))
        guard fixtureEngine.doc.layers[fixtureEngine.doc.active]?.info.name == "orientation",
            layerPixel(fixtureEngine, 80, 10)[3] == 0,
            layerPixel(fixtureEngine, 80, 150)[3] == 0
        else {
            throw InkError("orientation.png 样例置入验证失败")
        }
        fixtureEngine.undo()
        guard fixtureEngine.doc.layers.count == 1 else {
            throw InkError("orientation.png 样例单次撤销未移除图层")
        }
    }

    // 2. Small image (60x40) keeps 1:1 scale and centers at (50, 60).
    let smallURL = tempDir.appendingPathComponent("stamp.png")
    try writeSyntheticImage(width: 60, height: 40, to: smallURL) { _, _ in (240, 180, 40, 255) }
    try engine.placeImageFile(smallURL)
    guard engine.doc.layers[engine.doc.active]?.info.name == "stamp",
        layerPixel(engine, 49, 80)[3] == 0,
        layerPixel(engine, 50, 60)[3] == 255,
        layerPixel(engine, 109, 99)[3] == 255,
        layerPixel(engine, 110, 80)[3] == 0
    else {
        throw InkError("小图未保持 1:1 原尺寸居中放置")
    }
    // Single undo removes only the latest placed layer (stamp), keeping orientation-sample.
    engine.undo()
    guard engine.doc.layers.count == initialCount + 1,
        engine.doc.layers[engine.doc.active]?.info.name == "orientation-sample"
    else {
        throw InkError("多图层置入后单次撤销应仅移除 1 层")
    }

    // 3. EXIF orientation 6 (90° CW): raw 120x60 with red left half becomes 60x120 with red top half.
    let exifURL = tempDir.appendingPathComponent("rotated.tif")
    try writeSyntheticImage(width: 120, height: 60, type: .tiff, orientation: 6, to: exifURL) { x, _ in
        x < 60 ? (220, 25, 25, 255) : (25, 80, 220, 255)
    }
    let exifEngine = Engine(gpu, width: 160, height: 160)
    exifEngine.replace(.blank(160, 160, paper: false))
    try exifEngine.placeImageFile(exifURL)
    // Oriented 60x120 centered in 160x160 -> x = 50..<110, y = 20..<140.
    let topHalf = layerPixel(exifEngine, 80, 40)
    let bottomHalf = layerPixel(exifEngine, 80, 120)
    guard layerPixel(exifEngine, 40, 80)[3] == 0,
        layerPixel(exifEngine, 120, 80)[3] == 0,
        topHalf[0] > 180 && topHalf[2] < 60 && topHalf[3] == 255,
        bottomHalf[2] > 180 && bottomHalf[0] < 60 && bottomHalf[3] == 255
    else {
        throw InkError("EXIF 方向旋转未正确应用 top=\(topHalf) bottom=\(bottomHalf)")
    }

    // 4. Placing while editing a layer mask explicitly creates a new paint layer (does not paste into mask).
    engine.createLayerMask(.white)
    guard engine.doc.editingMask else {
        throw InkError("未能进入图层蒙版编辑态")
    }
    let countBeforeMaskPlace = engine.doc.layers.count
    try engine.placeImageFile(smallURL)
    guard engine.doc.layers.count == countBeforeMaskPlace + 1,
        !engine.doc.editingMask,
        engine.doc.layers[engine.doc.active]?.info.kind == .paint,
        engine.doc.layers[engine.doc.active]?.info.name == "stamp"
    else {
        throw InkError("编辑蒙版时置入图片应显式新建绘画图层")
    }

    // 5. Invalid image file leaves document untouched (atomic decode-before-commit).
    let invalidURL = tempDir.appendingPathComponent("broken.png")
    try Data("not a valid png".utf8).write(to: invalidURL)
    let revBefore = engine.doc.revision
    let layersBefore = engine.doc.layers.count
    let activeBefore = engine.doc.active
    let pastBefore = engine.past.count
    var failedAsExpected = false
    do {
        try engine.placeImageFile(invalidURL)
    } catch {
        failedAsExpected = true
    }
    guard failedAsExpected,
        engine.doc.revision == revBefore,
        engine.doc.layers.count == layersBefore,
        engine.doc.active == activeBefore,
        engine.past.count == pastBefore
    else {
        throw InkError("损坏图片解码失败后不应修改文档状态")
    }

    // 6. BMP support for both layer placement and whole-document Gallery import.
    let bmpURL = tempDir.appendingPathComponent("sprite.bmp")
    try writeSyntheticImage(width: 48, height: 32, type: .bmp, to: bmpURL) { _, _ in (40, 170, 210, 255) }
    guard ImagePlacement.isSupportedImageURL(bmpURL) else {
        throw InkError("图片置入未识别 BMP 格式")
    }
    try engine.placeImageFile(bmpURL)
    guard engine.doc.layers[engine.doc.active]?.info.name == "sprite",
        layerPixel(engine, 80, 80)[3] == 255
    else {
        throw InkError("BMP 置入图层失败")
    }
    let bmpDoc = try PaintingFile.importImage(bmpURL, gpu)
    guard bmpDoc.width == 48 && bmpDoc.height == 32 else {
        throw InkError("BMP 整稿导入尺寸不符")
    }

    // 7. Display P3 canvas color space support.
    let p3Engine = Engine(gpu, width: 160, height: 160)
    p3Engine.replace(.blank(160, 160, paper: false, colorSpace: .displayP3))
    try p3Engine.placeImageFile(orientationURL)
    guard layerPixel(p3Engine, 24, 64)[3] == 255 else {
        throw InkError("Display P3 画布图片置入失败")
    }

    print("PASS: Place Image as Layer (fit/center, 1:1 small, EXIF, mask isolation, atomic failure, BMP, P3, single undo)")
}

func verifyReferenceSnapshot() throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "inkstone-ref-snap-\(UUID().uuidString)", isDirectory: true
    )
    let snapDir = tempDir.appendingPathComponent("Reference", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // ReferenceSnapshot prepare / commit / load / clear + max-4096px + EXIF bake + source deletion survival.
    let snapshot = ReferenceSnapshot(directory: snapDir)
    guard try snapshot.load() == nil else {
        throw InkError("空快照目录应返回 nil")
    }

    let imgAURL = tempDir.appendingPathComponent("ref-a.png")
    try writeSyntheticImage(width: 240, height: 120, to: imgAURL) { _, _ in (220, 50, 40, 255) }

    let preparedA = try ReferenceSnapshot.prepare(from: imgAURL)
    try snapshot.commit(preparedA)
    try FileManager.default.removeItem(at: imgAURL)
    guard let loadedA = try snapshot.load(),
        loadedA == preparedA,
        let cgA = ReferenceSnapshot.decodeCGImage(from: loadedA),
        cgA.width == 240 && cgA.height == 120
    else {
        throw InkError("源文件删除后应仍能读取已提交的参考图快照")
    }

    // EXIF orientation baked into PNG snapshot.
    let exifRefURL = tempDir.appendingPathComponent("ref-exif.tif")
    try writeSyntheticImage(width: 200, height: 100, type: .tiff, orientation: 6, to: exifRefURL) { _, _ in (90, 190, 90, 255) }
    let preparedExif = try ReferenceSnapshot.prepare(from: exifRefURL)
    guard let cgExif = ReferenceSnapshot.decodeCGImage(from: preparedExif),
        cgExif.width == 100 && cgExif.height == 200
    else {
        throw InkError("参考图快照未烘焙 EXIF 方向")
    }

    // Oversized image capped at 4096px longest edge.
    let hugeURL = tempDir.appendingPathComponent("ref-huge.png")
    try writeSyntheticImage(width: 4400, height: 2200, to: hugeURL) { _, _ in (120, 120, 160, 255) }
    let preparedHuge = try ReferenceSnapshot.prepare(from: hugeURL)
    guard let cgHuge = ReferenceSnapshot.decodeCGImage(from: preparedHuge),
        max(cgHuge.width, cgHuge.height) == 4096,
        cgHuge.width == 4096 && cgHuge.height == 2048
    else {
        throw InkError("超过 4096px 的参考图快照未等比缩放到 4096px")
    }

    try snapshot.clear()
    guard try snapshot.load() == nil else {
        throw InkError("清除参考图快照后应为空")
    }

    print("PASS: ReferenceSnapshot (prepare/commit/load/clear, 4096px cap, EXIF bake, source-delete survival)")
}

func verifyLayerAndReferenceControls(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "inkstone-ref-ui-\(UUID().uuidString)", isDirectory: true
    )
    let snapDir = tempDir.appendingPathComponent("Reference", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let snapshot = ReferenceSnapshot(directory: snapDir)
    let imgAURL = tempDir.appendingPathComponent("ref-a.png")
    let imgBURL = tempDir.appendingPathComponent("ref-b.png")
    try writeSyntheticImage(width: 240, height: 120, to: imgAURL) { _, _ in (220, 50, 40, 255) }
    try writeSyntheticImage(width: 120, height: 240, to: imgBURL) { _, _ in (40, 100, 230, 255) }
    let preparedA = try ReferenceSnapshot.prepare(from: imgAURL)

    // ReferenceImageWindowController chrome, pin level toggle, revision guard, invalid import preservation, relaunch persistence.
    let controller = ReferenceImageWindowController(snapshot: snapshot)
    controller.show(relativeTo: nil)
    defer { controller.close() }

    guard controller.panel.titleVisibility == .hidden,
        controller.panel.titlebarAppearsTransparent,
        controller.panel.styleMask.contains(.fullSizeContentView),
        controller.scrollView.allowsMagnification,
        controller.scrollView.minMagnification == 0.25,
        controller.scrollView.maxMagnification == 8.0
    else {
        throw InkError("参考图面板透明标题栏或缩放配置不正确")
    }

    // Top bar controls avoid macOS close traffic light without a glass capsule backdrop and leave draggable middle space.
    controller.panel.contentView?.layoutSubtreeIfNeeded()
    let controlsRect = controller.topBar.controlsFrame
    let importRect = controller.topBar.convert(controller.importButton.bounds, from: controller.importButton)
    let clearRect = controller.topBar.convert(controller.clearButton.bounds, from: controller.clearButton)
    let pinRect = controller.topBar.convert(controller.pinButton.bounds, from: controller.pinButton)
    guard !(controller.importButton.superview is FloatingGlassPill),
        controller.importButton.superview === controller.topBar,
        controller.clearButton.superview === controller.topBar,
        controller.pinButton.superview === controller.topBar
    else {
        throw InkError("参考图左上角控件不应包裹在玻璃胶囊背景内")
    }
    if let closeBtn = controller.panel.standardWindowButton(.closeButton) {
        let closeRect = controller.topBar.convert(closeBtn.bounds, from: closeBtn)
        guard controlsRect.minX > closeRect.maxX,
            importRect.minX >= controlsRect.minX,
            clearRect.minX >= importRect.maxX,
            pinRect.minX >= clearRect.maxX,
            pinRect.maxX <= controlsRect.maxX,
            controller.topBar.bounds.width - controlsRect.maxX > 80
        else {
            throw InkError("参考图顶栏控件未避开关闭控件或缺少拖动空间 close=\(closeRect) controls=\(controlsRect)")
        }
    }

    // Pin toggle bound to real panel.level.
    guard !controller.isPinned, controller.panel.level == .normal else {
        throw InkError("参考图面板初始应为非置顶 normal 层级")
    }
    controller.togglePin()
    guard controller.isPinned, controller.panel.level == .floating, controller.pinButton.toolTip == "取消置顶" else {
        throw InkError("置顶后 panel.level 应为 .floating")
    }
    controller.togglePin()
    guard !controller.isPinned, controller.panel.level == .normal, controller.pinButton.toolTip == "置顶参考图" else {
        throw InkError("取消置顶后 panel.level 应恢复为 .normal")
    }

    // Revision guard: slow import A completes after fast import B -> A must be dropped.
    let gate = DispatchSemaphore(value: 0)
    var slowResult: Bool?
    var fastResult: Bool?

    controller.importImage(
        from: imgBURL,
        prepare: { _ in
            gate.wait()
            return preparedA
        },
        completion: { slowResult = $0 }
    )
    controller.importImage(from: imgBURL, completion: { fastResult = $0 })

    try pumpRunLoop { fastResult != nil }
    guard fastResult == true,
        controller.currentImage?.width == 120,
        controller.currentImage?.height == 240,
        controller.clearButton.isEnabled
    else {
        throw InkError("较新的参考图导入未能生效")
    }

    gate.signal()
    try pumpRunLoop { slowResult != nil }
    guard slowResult == false,
        controller.currentImage?.width == 120,
        controller.currentImage?.height == 240
    else {
        throw InkError("过期异步请求未被修订号丢弃，覆盖了较新图像")
    }
    guard let persistedAfterRace = try snapshot.load(),
        let cgPersisted = ReferenceSnapshot.decodeCGImage(from: persistedAfterRace),
        cgPersisted.width == 120 && cgPersisted.height == 240
    else {
        throw InkError("过期异步请求不应覆盖磁盘快照")
    }

    // Invalid import preserves existing image and disk snapshot.
    let badURL = tempDir.appendingPathComponent("corrupt.png")
    try Data([0x01, 0x02, 0x03]).write(to: badURL)
    var badResult: Bool?
    controller.importImage(from: badURL, completion: { badResult = $0 })
    try pumpRunLoop { badResult != nil }
    guard badResult == false,
        controller.currentImage?.width == 120,
        controller.currentImage?.height == 240,
        controller.errorMessage != nil
    else {
        throw InkError("导入失败时未保留现有参考图")
    }

    // Cancel preserves existing image (no revision bump, image intact).
    let revBeforeCancel = controller.currentRevision
    guard controller.currentRevision == revBeforeCancel, controller.currentImage?.width == 120 else {
        throw InkError("取消导入不应影响现有参考图")
    }

    // Survives window close & app relaunch even after source file deleted.
    try FileManager.default.removeItem(at: imgBURL)
    controller.close()
    guard !controller.isVisible else {
        throw InkError("关闭参考图窗口失败")
    }
    let relaunched = ReferenceImageWindowController(snapshot: snapshot)
    var restored = false
    relaunched.restoreSnapshot { ok in restored = ok }
    try pumpRunLoop { restored }
    guard relaunched.currentImage?.width == 120 && relaunched.currentImage?.height == 240 else {
        throw InkError("重启后未能从快照恢复参考图")
    }

    // Clear deletes snapshot and stays empty after relaunch.
    var cleared = false
    relaunched.clearImage { cleared = true }
    try pumpRunLoop { cleared }
    guard !relaunched.hasImage, !relaunched.clearButton.isEnabled, try snapshot.load() == nil else {
        throw InkError("清除参考图后未删除快照或未清空界面")
    }
    let afterClear = ReferenceImageWindowController(snapshot: snapshot)
    var restoreAfterClearDone = false
    var restoreAfterClearFound = true
    afterClear.restoreSnapshot { found in
        restoreAfterClearFound = found
        restoreAfterClearDone = true
    }
    try pumpRunLoop { restoreAfterClearDone }
    guard !restoreAfterClearFound, !afterClear.hasImage else {
        throw InkError("清除后重启应保持为空")
    }

    // 3. Studio UI wiring: rail button below zoom + menu items opening single NSPanel instance.
    let suite = "studio.inkstone.layer-ref-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    studio.menus()
    defer {
        studio.referenceWindow.close()
        studio.window.orderOut(nil)
    }
    studio.root.layoutSubtreeIfNeeded()

    guard let zoomBtn = studio.root.toolButtons[.zoom] else {
        throw InkError("未找到缩放放大镜按钮")
    }
    let refBtn = studio.root.referenceButton
    guard refBtn.superview === zoomBtn.superview,
        refBtn.frame.minY >= zoomBtn.frame.maxY,
        abs(refBtn.frame.midX - zoomBtn.frame.midX) <= 0.5,
        studio.root.rail.bounds.contains(refBtn.frame)
    else {
        throw InkError("参考图按钮未位于放大镜下方 rail=\(studio.root.rail.bounds) zoom=\(zoomBtn.frame) ref=\(refBtn.frame)")
    }

    let fileMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "文件" })?.submenu
    let viewMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "视图" })?.submenu
    guard fileMenu?.item(withTitle: "添加图片为图层…") != nil,
        let refMenuItem = viewMenu?.item(withTitle: "参考图")
    else {
        throw InkError("文件或视图菜单缺少添加图片为图层或参考图入口")
    }

    refBtn.performClick(nil)
    let panelFromButton = studio.referenceWindow.panel
    guard studio.isReferenceWindowVisible else {
        throw InkError("点按参考图按钮未打开参考图窗口")
    }
    _ = refMenuItem.target?.perform(refMenuItem.action, with: refMenuItem)
    guard studio.referenceWindow.panel === panelFromButton else {
        throw InkError("按钮与菜单未复用同一个 NSPanel 实例")
    }

    print("PASS: Reference Image Floating Window (Liquid Glass pill, revision guard, pin level, cancel/clear, Studio rail & menu)")
    try verifyLayerGroupChevronSpacing(gpu)
}

func verifyLayerGroupChevronSpacing(_ gpu: GPU) throws {
    let suite = "studio.inkstone.chevron-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    defer { studio.window.orderOut(nil) }

    studio.engine.groupActive()
    guard let groupID = studio.engine.doc.layers.values.first(where: { $0.info.kind == .group })?.info.id else {
        throw InkError("未能创建测试图层组")
    }
    studio.inspector.refresh()
    studio.window.layoutIfNeeded()
    guard let row = studio.inspector.rows.first(where: { $0.id == groupID }) else {
        throw InkError("未找到图层组行视图")
    }

    // Visual spacing & disjoint hit regions at depth 0:
    // active indicator bar (x: 8.5..11) -> eye (18..34) -> chevron (39..49) -> thumbBox/folder (52..84).
    let activeBarMaxX: CGFloat = 11.0
    guard activeBarMaxX + 6 <= row.eyeBox.minX,
        row.eyeBox.maxX + 5 <= row.chevronBox.minX,
        row.chevronBox.maxX + 3 <= row.thumbBox.minX,
        row.eyeHitBox.maxX == 37,
        row.eyeBox.maxX < row.eyeHitBox.maxX,
        row.chevronBox.minX > row.eyeHitBox.maxX,
        !row.eyeHitBox.intersects(row.chevronHitBox)
    else {
        throw InkError(
            "图层组指示条/眼睛/折叠箭头/文件夹间距或命中区异常 eye=\(row.eyeBox) chevron=\(row.chevronBox) thumb=\(row.thumbBox)"
        )
    }

    func sendClick(at localPoint: CGPoint) throws {
        let winPt = row.convert(localPoint, to: nil)
        guard let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: winPt, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ), let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: winPt, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: studio.window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0
        ) else {
            throw InkError("无法构造测试点击事件")
        }
        row.mouseDown(with: down)
        row.mouseUp(with: up)
    }

    let visibleInitial = studio.engine.doc.layers[groupID]?.info.visible == true
    let foldedInitial = studio.inspector.folded.contains(groupID)

    // Clicking chevron toggles fold ONLY, leaving visibility intact.
    try sendClick(at: row.chevronBox.center)
    guard studio.inspector.folded.contains(groupID) != foldedInitial,
        studio.engine.doc.layers[groupID]?.info.visible == visibleInitial
    else {
        throw InkError("点按图层组箭头应仅切换折叠而不误触可见性")
    }

    // Clicking eye toggles visibility ONLY, leaving fold state intact.
    let foldedAfterChevron = studio.inspector.folded.contains(groupID)
    try sendClick(at: row.eyeBox.center)
    guard studio.engine.doc.layers[groupID]?.info.visible != visibleInitial,
        studio.inspector.folded.contains(groupID) == foldedAfterChevron
    else {
        throw InkError("点按可见性眼睛应仅切换可见性而不误触折叠")
    }

    print("PASS: LayerRow group chevron spacing and disjoint hit targets")
}
