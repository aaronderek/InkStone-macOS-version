import AppKit
import ScreenCaptureKit

func verifyPanelWorkspace(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let suite = "inkstone.workspace-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    app.activate(ignoringOtherApps: true)
    func settle(_ duration: TimeInterval = 0.28) {
        let until = Date(timeIntervalSinceNow: duration)
        while Date() < until {
            if let ev = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.003),
                                      inMode: .default, dequeue: true) { app.sendEvent(ev) }
            app.updateWindows()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }
    func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
    }
    func click(_ window: NSWindow, at point: CGPoint) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 9, clickCount: 1, pressure: 1)!
        }
        app.postEvent(event(.leftMouseUp), atStart: true)
        app.postEvent(event(.leftMouseDown), atStart: true)
    }
    settle()
    try verifyPanelCursor(in: studio)
    studio.window.makeKeyAndOrderFront(nil)
    settle(0.05)
    let inspector = studio.inspector
    guard let quickOpacity = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.toolTip == "压感控制不透明度" }),
          let opacityCheck = descendants(inspector.brushParamsView, NSButton.self).first(where: { $0.title == "压感控制不透明度" })
    else { throw InkError("笔刷参数与底栏缺少压感不透明度开关") }
    quickOpacity.performClick(nil)
    studio.flushWorkspace()
    let savedState = WorkspaceState.load(from: defaults)
    guard opacityCheck.state == .on, quickOpacity.chosen,
          savedState.edits[savedState.currentBrush]?.profile.pressureOpacityEnabled == true
    else { throw InkError("底栏压感不透明度未同步到参数面板和工作区") }
    opacityCheck.performClick(nil)
    guard !quickOpacity.chosen, !studio.settings.profile.pressureOpacityEnabled
    else { throw InkError("参数面板未同步压感不透明度开关") }
    let picker = inspector.picker
    guard let wheel = descendants(picker, ColorWheelCanvas.self).first,
          abs(wheel.frame.midX - picker.bounds.midX) < 1,
          let disclosure = descendants(picker, NSButton.self).first(where: { $0.title == "色板" }),
          let palette = descendants(picker, NSPopUpButton.self).first, palette.isHidden
    else { throw InkError("初次工作区应居中色环并收起色板") }
    disclosure.performClick(nil)
    guard !palette.isHidden else { throw InkError("色板未展开") }
    studio.root.brushPresetButton?.performClick(nil)
    let library = inspector.library
    guard !library.isHiddenOrHasHiddenAncestor, library.isFolderExpanded(.painting),
          !library.isFolderExpanded(.sketching), library.search.isHidden,
          descendants(library, NSSegmentedControl.self).isEmpty,
          let searchControl = descendants(library, InlineSearchControl.self).first
    else { throw InkError("笔刷库应默认显示可展开的文件夹") }
    settle(0.05)
    let compactFrame = searchControl.frame
    let unfilteredCount = library.table.numberOfRows
    guard let soft = BrushCatalog.factory.first(where: { $0.title.contains("6B") }) else { throw InkError("缺少 6B 测试笔刷") }
    func searchFor(_ query: String) throws {
        searchControl.openButton.performClick(nil)
        settle(0.25)
        guard searchControl.isExpanded, !library.search.isHidden, let editor = library.search.currentEditor() as? NSTextView,
              let window = library.window, window.isKeyWindow, window.firstResponder === editor
        else { throw InkError("放大镜未在原位展开并聚焦搜索框") }
        editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        settle(0.14)
        guard library.search.stringValue == query else { throw InkError("原生输入未更新笔刷搜索") }
    }
    try searchFor("6B")
    let searchButtons = searchControl.subviews.filter { $0 !== library.search }.flatMap { descendants($0, NSButton.self) }
    guard searchButtons.count == 1, searchButtons.first === searchControl.openButton
    else { throw InkError("笔刷搜索仍包含独立的取消按钮") }
    guard library.row(forPresetID: soft.id) != nil, !library.isFolderExpanded(.sketching),
          searchControl.frame.width > compactFrame.width,
          abs(searchControl.frame.maxX - compactFrame.maxX) < 1
    else { throw InkError("笔刷搜索未按原位展开或未找到收起文件夹中的结果") }
    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
                                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
                                  keyCode: 53)!
    app.postEvent(escape, atStart: true)
    settle(0.03)
    guard !searchControl.isExpanded else { throw InkError("Escape 未触发笔刷搜索的收起") }
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        settle(0.05)
        guard !library.search.isHidden else { throw InkError("Escape 应先在原位播放笔刷搜索收起动画") }
    }
    settle(0.23)
    guard !searchControl.isExpanded, library.search.isHidden, !searchControl.openButton.isHidden,
          searchControl.frame == compactFrame, library.row(forPresetID: soft.id) == nil,
          library.table.numberOfRows == unfilteredCount, !library.isFolderExpanded(.sketching),
          studio.window.firstResponder === searchControl.openButton
    else {
        throw InkError("Escape 未恢复笔刷搜索初态：fieldHidden=\(library.search.isHidden) buttonHidden=\(searchControl.openButton.isHidden) frame=\(searchControl.frame)/\(compactFrame) rows=\(library.table.numberOfRows)/\(unfilteredCount) result=\(String(describing: library.row(forPresetID: soft.id))) responder=\(String(describing: studio.window.firstResponder))")
    }

    try searchFor("6B")
    guard let result = library.row(forPresetID: soft.id), studio.selectedPreset.id != soft.id
    else { throw InkError("缺少可首次点击的 6B 搜索结果") }
    library.table.scrollRowToVisible(result)
    settle(0.03)
    let resultPoint = library.table.convert(CGPoint(x: 82, y: library.table.rect(ofRow: result).midY), to: nil)
    click(studio.window, at: resultPoint)
    settle(0.28)
    guard studio.selectedPreset.id == soft.id, !searchControl.isExpanded, library.search.isHidden,
          library.search.stringValue.isEmpty, let revealedRow = library.row(forPresetID: soft.id),
          library.table.selectedRow == revealedRow,
          library.isFolderExpanded(.painting), library.isFolderExpanded(.sketching)
    else {
        throw InkError("首次点击搜索笔刷未完成选择、展开祖先和定位：selected=\(studio.selectedPreset.title) expanded=\(searchControl.isExpanded) fieldHidden=\(library.search.isHidden) query=\(library.search.stringValue) rows=\(library.table.numberOfRows)/\(unfilteredCount) selectedRow=\(library.table.selectedRow) target=\(resultPoint)")
    }

    let folderRow = (0..<library.table.numberOfRows).first { row in
        let cell = library.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView
        return cell?.textField?.stringValue == BrushPresetGroup.texture.title
    }
    guard let folderRow else { throw InkError("缺少质感文件夹") }
    library.table.scrollRowToVisible(folderRow)
    settle(0.06)
    let at = library.table.convert(CGPoint(x: 82, y: library.table.rect(ofRow: folderRow).midY), to: nil)
    click(studio.window, at: at)
    settle(0.08)
    guard library.isFolderExpanded(.painting), library.isFolderExpanded(.sketching), library.isFolderExpanded(.texture),
          library.row(forPresetID: soft.id) != nil, studio.selectedPreset.id == soft.id
    else { throw InkError("多个文件夹未同时展开，或展开其他文件夹时改变了当前笔刷") }
    studio.settings.size = 37
    studio.settings.profile.flow = 0.37
    studio.settings.opacity = 0.62
    studio.syncBrushUI()
    let wanted = studio.currentBrushRecipe
    let save = descendants(library, NSButton.self).first { $0.title == "存为新笔刷" }
    save?.performClick(nil)
    settle(0.12)
    guard let sheet = studio.window.attachedSheet, let sheetBody = sheet.contentView,
          let field = descendants(sheetBody, NSTextField.self).first(where: { $0.isEditable }),
          let button = descendants(sheetBody, NSButton.self).first(where: { $0.title == "保存" })
    else { throw InkError("命名笔刷表单未打开") }
    field.stringValue = "工作区试笔"
    button.performClick(nil)
    settle()
    guard studio.selectedPreset.title == "工作区试笔", studio.currentBrushRecipe == wanted,
          studio.selectedPreset.group == .custom else { throw InkError("自定义笔刷参数储存错误") }
    // Tear out the real dock handle using its window-space mouse events.
    guard let grip = descendants(inspector, PanelGrip.self).first(where: { $0.kind() == .library }) else {
        throw InkError("笔刷库缺少拖动手柄")
    }
    let gripOrigin = grip.convert(grip.bounds.center, to: nil)
    for (eventType, dx) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, -345), (.leftMouseUp, -345)] {
        let event = NSEvent.mouseEvent(with: eventType, location: CGPoint(x: gripOrigin.x + CGFloat(dx), y: gripOrigin.y),
                                       modifierFlags: [], timestamp: 0, windowNumber: studio.window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        switch eventType {
        case .leftMouseDown: grip.mouseDown(with: event)
        case .leftMouseDragged: grip.mouseDragged(with: event)
        default: grip.mouseUp(with: event)
        }
    }
    studio.panels.detach(.color)
    studio.toggleInspector()
    settle()
    guard !studio.inspectorShown, let floating = studio.panels.windows[.library],
          floating.isVisible, library.window === floating, !library.isHiddenOrHasHiddenAncestor,
          let colorPanel = studio.panels.windows[.color], colorPanel.isVisible, picker.window === colorPanel
    else { throw InkError("侧边栏收起后悬浮面板未保留原控件") }

    let owner = studio.window!
    let input = studio.stage.input
    studio.stage.fit()
    let artboard = studio.engine.doc.bounds
    let canvasPoints = [0.28, 0.50, 0.72].flatMap { x in
        [0.28, 0.50, 0.72].map { y in
            input.convert(studio.stage.viewPoint(CGPoint(x: artboard.width * x, y: artboard.height * y)), to: nil)
        }
    }
    guard let content = owner.contentView, let canvasPoint = canvasPoints.first(where: { point in
        owner.contentLayoutRect.contains(point) && content.hitTest(content.superview?.convert(point, from: nil) ?? point) === input
            && !studio.panels.coversCanvas(at: owner.convertPoint(toScreen: point))
    }) else { throw InkError("浮窗之外缺少可点击的测试画布区域") }
    studio.showBrushLibrary()
    try searchFor("6B")
    let historyCount = studio.engine.past.count
    click(owner, at: canvasPoint)
    settle(0.31)
    guard !searchControl.isExpanded, library.search.isHidden, library.search.stringValue.isEmpty,
          owner.isKeyWindow, owner.firstResponder === input, studio.engine.past.count == historyCount + 1
    else { throw InkError("点击主画布未同时收起浮窗搜索并将焦点和首次落笔交给画布") }
    studio.engine.undo()

    guard let colorField = descendants(picker, NSTextField.self).first(where: { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor })
    else { throw InkError("颜色浮窗缺少可编辑的文本框") }
    let fieldPoint = colorField.convert(colorField.bounds.center, to: nil)
    if floating.frame.contains(colorPanel.convertPoint(toScreen: fieldPoint)) {
        studio.panels.move(.color, topLeft: CGPoint(x: owner.frame.minX + 68, y: owner.frame.maxY - 92))
        settle(0.05)
    }
    studio.showBrushLibrary()
    try searchFor("6B")
    let fieldTarget = colorField.convert(colorField.bounds.center, to: nil)
    guard !floating.frame.contains(colorPanel.convertPoint(toScreen: fieldTarget))
    else { throw InkError("颜色浮窗的输入框被笔刷浮窗覆盖") }
    click(colorPanel, at: fieldTarget)
    settle(0.31)
    guard !searchControl.isExpanded, library.search.isHidden, library.search.stringValue.isEmpty,
          colorPanel.isKeyWindow, let editor = colorField.currentEditor(), colorPanel.firstResponder === editor
    else { throw InkError("点击颜色浮窗未同时收起笔刷搜索并保留目标文本焦点") }
    print("PASS: inline brush search Escape, first result click, and focus across canvas and palettes")

    let expandedHeight = colorPanel.frame.height
    let expandedTop = colorPanel.frame.maxY
    disclosure.performClick(nil)
    settle(0.08)
    let bottomSpace = picker.bounds.maxY - disclosure.frame.maxY
    guard (4...12).contains(bottomSpace), colorPanel.frame.height < expandedHeight - 35,
          abs(colorPanel.frame.maxY - expandedTop) < 1
    else { throw InkError("颜色浮窗折叠后没有贴合内容：底距 " + String(describing: bottomSpace)) }
    disclosure.performClick(nil)
    settle(0.08)
    guard abs(colorPanel.frame.height - expandedHeight) < 1 else { throw InkError("色板重新展开后浮窗高度错误") }
    studio.settings.profile.flow = 0.53
    studio.settings.size = 41
    studio.settings.opacity = 0.73
    let changed = studio.currentBrushRecipe
    let expectedFrame = floating.frame

    func eraserMetric(_ name: String, in studio: Studio) throws -> Metric {
        guard let metric = studio.root.optionItems.compactMap({ $0 as? Metric }).first(where: { $0.label.stringValue == name })
        else { throw InkError("橡皮擦缺少\(name)控件") }
        return metric
    }
    func eraserToggle(_ tip: String, in studio: Studio) throws -> ActionButton {
        guard let button = studio.root.optionItems.compactMap({ $0 as? ActionButton }).first(where: { $0.toolTip == tip })
        else { throw InkError("橡皮擦缺少\(tip)开关") }
        return button
    }
    studio.use(.eraser)
    let initialOpacity = try eraserMetric("不透明度", in: studio)
    guard initialOpacity.value == 100 else { throw InkError("橡皮擦首次使用应有独立的 100% 不透明度") }
    initialOpacity.slider.doubleValue = (73.0 - 1) / 99
    initialOpacity.slid()
    studio.use(.brush)
    studio.use(.eraser)
    let opacity = try eraserMetric("不透明度", in: studio)
    guard opacity.field.stringValue == "73" else { throw InkError("切换工具后应恢复橡皮擦的 73% 不透明度") }
    opacity.slider.doubleValue = 1
    opacity.slid()
    let size = try eraserMetric("笔尖", in: studio)
    size.slider.doubleValue = log(105.0) / log(512.0)
    size.slid()
    let hardness = try eraserMetric("硬度", in: studio)
    hardness.slider.doubleValue = 0.35
    hardness.slid()
    try eraserToggle("压感控制大小", in: studio).performClick(nil)
    try eraserToggle("压感控制不透明度", in: studio).performClick(nil)
    let expectedEraser = EraserSettings(size: 105, opacity: 1, hardness: 0.35,
                                       pressureSizeEnabled: false, pressureOpacityEnabled: true).recipe
    studio.use(.brush)
    guard studio.currentBrushRecipe == changed, studio.currentEraserRecipe == expectedEraser
    else { throw InkError("笔刷配方与橡皮擦参数应分别保留") }
    studio.use(.eraser)
    guard try eraserMetric("不透明度", in: studio).value == 100
    else { throw InkError("橡皮擦调回 100% 后切换工具不能退回 73%") }

    // Let autosave run before constructing a fresh Studio with the same defaults.
    settle()
    studio.panels.hideForGallery()
    studio.window.orderOut(nil)
    let reopened = Studio(gpu, defaults: defaults)
    reopened.show()
    settle()
    guard !reopened.inspectorShown, reopened.selectedPreset.title == "工作区试笔", reopened.currentBrushRecipe == changed,
          reopened.selectedPreset.recipe == wanted, reopened.workspaceState.paletteExpanded,
          reopened.workspaceState.showsLibrary, reopened.inspector.library.isFolderExpanded(.custom),
          reopened.inspector.library.isFolderExpanded(.sketching), reopened.inspector.library.isFolderExpanded(.painting),
          reopened.panels.windows[.library]?.frame == expectedFrame, reopened.panels.windows[.color]?.isVisible == true
    else { throw InkError("重开工作区未正确还原预设、微调、色板或悬浮面板") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-new-canvas-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let projects = ProjectLibrary(directory: dir)
    let blank = try projects.createProject(title: "新画布", painting: .blank(96, 128), gpu: gpu)
    reopened.library = projects
    reopened.use(.eraser)
    guard reopened.currentEraserRecipe == expectedEraser, try eraserMetric("不透明度", in: reopened).value == 100,
          try eraserMetric("硬度", in: reopened).value.rounded() == 35,
          try !eraserToggle("压感控制大小", in: reopened).chosen, try eraserToggle("压感控制不透明度", in: reopened).chosen
    else { throw InkError("重开工作区未恢复橡皮擦的数值和压感开关") }
    reopened.openLibraryProject(blank)
    guard reopened.currentBrushRecipe == changed, reopened.currentEraserRecipe == expectedEraser, reopened.engine.doc.width == 96,
          reopened.engine.doc.layers[reopened.engine.doc.active]?.tiles.isEmpty == true,
          !reopened.inspectorShown, reopened.panels.windows[.color]?.isVisible == true
    else { throw InkError("新画布未继承画笔工作区，或混入了旧画布的像素") }
    print("PASS: eraser 100% → 73% → 100%, independent controls, autosave and workspace restore")
    reopened.panels.detach(.layers)
    reopened.panels.detach(.parameters)
    let layers = reopened.inspector
    let before = layers.rows.count
    layers.actions[0].performClick(nil)
    settle(0.1)
    guard layers.rows.count == before + 1, layers.rows.first?.frame.width ?? 0 > 80,
          layers.rows.first?.window === reopened.panels.windows[.layers],
          layers.brushParamsView.window === reopened.panels.windows[.parameters]
    else { throw InkError("侧栏收起时浮动图层或画笔设置未响应") }
    reopened.panels.dock(.layers)
    reopened.panels.dock(.parameters)
    reopened.panels.dock(.library)
    settle()
    guard reopened.inspectorShown, reopened.inspector.library.window === reopened.window,
          reopened.panels.windows[.library] == nil else { throw InkError("浮窗未收回侧边栏") }
    reopened.panels.dock(.color)
    reopened.inspector.selectLower(library: true)
    if #available(macOS 14.4, *), let arg = CommandLine.arguments.firstIndex(of: "--panel-capture"),
       CommandLine.arguments.indices.contains(arg + 1) {
        let dir = URL(fileURLWithPath: CommandLine.arguments[arg + 1], isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        reopened.window.appearance = NSAppearance(named: .darkAqua)
        reopened.selectPreset(BrushCatalog.defaultPreset)
        reopened.workspaceState.expandedBrushGroups = [.painting]
        reopened.inspector.library.reload()
        let disc = descendants(reopened.inspector.picker, NSButton.self).first { $0.title == "色板" }
        disc?.performClick(nil)
        makeBrushProof(reopened)
        reopened.inspector.selectTab(0)
        reopened.inspector.selectLower(library: true)
        reopened.stage.fit()
        settle(0.7)
        func capture(_ window: NSWindow, _ name: String) throws {
            var result: Result<Void, Error>?
            Task { @MainActor in
                do {
                    let own = try await SCShareableContent.currentProcess
                    guard let win = own.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
                    else { throw InkError("找不到画室测试窗口") }
                    let config = SCStreamConfiguration()
                    config.width = Int(window.frame.width * 1.5)
                    config.height = Int(window.frame.height * 1.5)
                    config.includeChildWindows = window === reopened.window
                    config.ignoreShadowsSingleWindow = true
                    config.showsCursor = false
                    let cg = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win),
                                                                        configuration: config)
                    try PaintingFile.png(cg, to: dir.appendingPathComponent(name))
                    result = .success(())
                } catch { result = .failure(error) }
            }
            let deadline = Date(timeIntervalSinceNow: 10)
            while result == nil && Date() < deadline { settle(0.03) }
            guard let result else { throw InkError("窗口截图超时") }
            try result.get()
        }
        try capture(reopened.window, "侧边栏.png")
        reopened.panels.detach(.library)
        reopened.panels.detach(.color)
        reopened.toggleInspector()
        let owner = reopened.window.frame
        reopened.panels.move(.library, topLeft: CGPoint(x: owner.maxX - 445, y: owner.maxY - 92))
        reopened.panels.move(.color, topLeft: CGPoint(x: owner.minX + 140, y: owner.maxY - 96))
        settle(0.7)
        guard owner.contains(reopened.panels.windows[.color]!.frame.center),
              owner.contains(reopened.panels.windows[.library]!.frame.center)
        else { throw InkError("面板跨显示器拖动位置不正确") }
        try capture(reopened.window, "悬浮工作区.png")
        reopened.showBrushLibrary()
        let picker = reopened.inspector.library
        picker.focusSearch()
        picker.search.stringValue = "石墨"
        if let action = picker.search.action { picker.search.sendAction(action, to: picker.search.target) }
        settle(0.2)
        try capture(reopened.panels.windows[.library]!, "搜索笔刷.png")
    }
    reopened.panels.hideForGallery()
    reopened.window.orderOut(nil)
    print("PASS: centered color wheel, disclosure, library selection and custom capture, tear-off, hidden sidebar, automatic restoration and docking")
}
