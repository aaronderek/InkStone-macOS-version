import AppKit
import CoreText
import ScreenCaptureKit

func openCanvasVerificationWindow(_ gpu: GPU, activation: NSApplication.ActivationPolicy = .accessory) throws -> Studio {
    let app = NSApplication.shared
    app.setActivationPolicy(activation)
    app.finishLaunching()
    let studio = Studio(gpu, defaults: UserDefaults(suiteName: "inkstone.window-tests." + UUID().uuidString)!)
    studio.show()
    app.activate(ignoringOtherApps: true)
    let deadline = Date(timeIntervalSinceNow: 1)
    while !studio.window.isKeyWindow && Date() < deadline {
        if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
    }
    guard studio.window.isKeyWindow else { throw InkError("画布控件测试窗口未取得焦点") }
    studio.window.layoutIfNeeded()
    studio.root.layoutSubtreeIfNeeded()
    return studio
}

func verifyQueuedPaintingSave(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
        studio.window.orderOut(nil)
        try? FileManager.default.removeItem(at: directory)
    }
    let library = ProjectLibrary(directory: directory)
    let initial = Painting.blank(800, 600, colorSpace: .displayP3)
    let project = try library.createProject(title: "连续保存", painting: initial, gpu: gpu)
    studio.library = library
    studio.libraryProjectID = project.id
    studio.engine.replace(initial)
    studio.engine.editPixels(fill: InkColor(hex: 0x2376a6))
    let first = studio.engine.doc.revision
    studio.save()
    studio.engine.editPixels(fill: InkColor(hex: 0x9c6712))
    let deadline = Date(timeIntervalSinceNow: 10)
    while studio.engine.savedRevision != first, Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    guard studio.engine.savedRevision == first, studio.engine.edited, studio.window.isDocumentEdited else {
        throw InkError("后台保存不得错误地把保存后画的内容标为已保存")
    }
    studio.save()
    studio.engine.editPixels(fill: InkColor(hex: 0x334455))
    studio.save()
    studio.engine.editPixels(fill: InkColor(hex: 0x4a6a8a))
    let expected = studio.engine.mergedPixels()
    guard studio.windowShouldClose(studio.window), !studio.engine.edited else { throw InkError("关闭须等待最新画稿保存") }
    let restored = Engine(gpu)
    restored.replace(try library.loadPainting(id: project.id, gpu: gpu))
    guard restored.mergedPixels() == expected else { throw InkError("旧保存请求覆盖了较新的笔迹") }
    print("PASS: background save, intervening edits and close-time flush")
}

private func chromeColorMatchesAppearance(_ color: NSColor?, in view: NSView) -> Bool {
    let appearance = view.effectiveAppearance
    let component: CGFloat = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0
    var matches = false
    appearance.performAsCurrentDrawingAppearance {
        guard let color = color?.usingColorSpace(.sRGB) else { return }
        matches = color.redComponent == component && color.greenComponent == component
            && color.blueComponent == component && color.alphaComponent == 1
    }
    return matches
}

private func titleColorsFollowAppearance(_ title: DocumentTitleButton) -> Bool {
    let labels = title.subviews.compactMap { $0 as? NSTextField }
    guard labels.count == 2, let chevron = title.subviews.compactMap({ $0 as? NSImageView }).first else { return false }
    return labels.allSatisfy { chromeColorMatchesAppearance($0.textColor, in: $0) }
        && chromeColorMatchesAppearance(chevron.contentTintColor, in: chevron)
}

func verifyGradientTools(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let engine = studio.engine
    let stage = studio.stage
    let width = 520, height = 160
    engine.replace(.blank(width, height, paper: false, colorSpace: .displayP3))
    stage.fit()
    let input = stage.input
    func keyG(_ modifiers: NSEvent.ModifierFlags = []) {
        input.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                           windowNumber: studio.window.windowNumber, context: nil,
                                           characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5)!)
    }
    keyG()
    guard studio.tool == .bucket, let bucket = studio.root.toolButtons[.bucket],
          let gradient = studio.root.toolButtons[.gradient], !bucket.isHidden, gradient.isHidden,
          let menu = bucket.menu, menu.items.map(\.title) == ["油漆桶", "渐变"]
    else { throw InkError("G 应打开共享填充工具槽及右键菜单") }
    menu.performActionForItem(at: 1)
    studio.use(.brush)
    keyG()
    guard studio.tool == .gradient, bucket.isHidden, !gradient.isHidden, gradient.frame == bucket.frame,
          studio.inspector.tabControl.selectedSegment == 1,
          studio.inspector.tabControl.label(forSegment: 1) == "渐变", !studio.inspector.gradientScroll.isHidden
    else { throw InkError("渐变应保留在 G 槽并打开侧栏渐变预设") }

    let panel = studio.inspector.gradientPanel
    let buttons = panel.subviews.compactMap { $0 as? NSButton }
    guard let preset = buttons.first(where: { $0.title == GradientPreset.dusk.rawValue }),
          let applyMap = buttons.first(where: { $0.title == "应用渐变映射" }),
          let addStop = buttons.first(where: { $0.toolTip == "新增色标" }),
          let deleteStop = buttons.first(where: { $0.toolTip == "删除色标" })
    else { throw InkError("渐变预设、色标编辑或映射控件缺失") }
    panel.layoutSubtreeIfNeeded()
    guard addStop.frame.minY < preset.frame.minY
    else { throw InkError("色标编辑应位于预设网格之前") }
    preset.performClick(nil)
    let stops = studio.gradientStops
    addStop.performClick(nil)
    guard studio.gradientStops.count == stops.count + 1 else { throw InkError("无法添加渐变色标") }
    deleteStop.performClick(nil)
    guard studio.gradientStops == stops else { throw InkError("无法删除自定义色标") }

    func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: input.convert(stage.viewPoint(point), to: nil), modifierFlags: [],
                           timestamp: 0, windowNumber: studio.window.windowNumber, context: nil,
                           eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    func pixel(_ bytes: [UInt8], at x: Int, _ y: Int) -> [UInt8] {
        let offset = (y * width + x) * 4
        return Array(bytes[offset..<offset + 4])
    }
    let before = engine.past.count
    input.mouseDown(with: event(.leftMouseDown, CGPoint(x: 18, y: 70)))
    input.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 500, y: 70)))
    input.mouseUp(with: event(.leftMouseUp, CGPoint(x: 500, y: 70)))
    let linear = engine.activeLayerPixels()
    let seam = zip(pixel(linear, at: 255, 70), pixel(linear, at: 256, 70))
    guard engine.past.count == before + 1, pixel(linear, at: 0, 70) == [56, 40, 73, 255],
          pixel(linear, at: 519, 70) == [255, 223, 155, 255],
          seam.allSatisfy({ abs(Int($0.0) - Int($0.1)) <= 2 })
    else { throw InkError("线性渐变应一次提交，并平滑跨过瓦片边界") }
    engine.undo()
    guard engine.activeLayerPixels().allSatisfy({ $0 == 0 }) else { throw InkError("渐变撤销失败") }

    studio.gradient.preset = .transparent
    studio.gradient.customStops = nil
    let circleCenter = CGPoint(x: 100.5, y: 60.5)
    engine.applyGradient(studio.colorGradient, operation: .fill(from: circleCenter, to: CGPoint(x: 148.5, y: 60.5), shape: .radial), opacity: 0.6)
    let radial = engine.activeLayerPixels()
    guard pixel(radial, at: 100, 60)[3] == 153, (76...77).contains(pixel(radial, at: 124, 60)[3]),
          pixel(radial, at: 160, 60)[3] == 0
    else { throw InkError("径向渐变应保持透明端和整体不透明度") }
    var selection = [UInt8](repeating: 0, count: width * height)
    selection[60 * width + 100] = 255
    engine.setSelection(selection)
    let mask = engine.mask
    studio.gradient.reversed = true
    studio.gradient.opacity = 1
    preset.performClick(nil)
    applyMap.performClick(nil)
    let mapped = engine.activeLayerPixels()
    guard engine.past.last?.label == "渐变映射", engine.mask === mask,
          pixel(mapped, at: 100, 60) != pixel(radial, at: 100, 60),
          pixel(mapped, at: 124, 60) == pixel(radial, at: 124, 60),
          stride(from: 3, to: mapped.count, by: 4).allSatisfy({ mapped[$0] == radial[$0] })
    else { throw InkError("渐变映射应使用选区，并逐像素保留原有透明度") }
    keyG(.shift)
    guard studio.tool == .bucket, !bucket.isHidden, !studio.inspector.colorScroll.isHidden,
          studio.inspector.gradientScroll.isHidden
    else { throw InkError("Shift+G 应切回油漆桶和颜色页") }
    print("PASS: gradient tool group, shared presets, stop edits, linear/radial fill, map, alpha and undo")
}

func verifyToolInspector(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let inspector = studio.inspector
    func showsColors() -> Bool {
        inspector.tabControl.selectedSegment == 0 && !inspector.colorScroll.isHidden
            && inspector.toolScroll.isHidden && inspector.gradientScroll.isHidden && inspector.brushScroll.isHidden
            && !inspector.scroll.isHidden
    }
    guard showsColors(), inspector.tabControl.label(forSegment: 1) == "笔刷设置"
    else { throw InkError("画笔应默认显示颜色，并保留笔刷页") }

    for tool: Tool in [.bucket, .picker, .lasso, .move, .transform, .hand, .zoom] {
        studio.use(tool)
        guard showsColors(), inspector.tabControl.segmentCount == 1, inspector.tabControl.isHidden,
              !studio.root.optionItems.isEmpty
        else { throw InkError("\(tool.title) 应保留颜色和图层，底栏承载快捷操作") }
    }
    studio.use(.eraser)
    guard showsColors(), inspector.tabControl.segmentCount == 3,
          inspector.tabControl.label(forSegment: 1) == "笔刷设置",
          inspector.tabControl.label(forSegment: 2) == "笔迹优化",
          !studio.root.optionItems.isEmpty
    else { throw InkError("橡皮擦应默认保留颜色，并支持完整的笔刷设置与笔迹优化") }

    let detailedTools: [(Tool, String, [String])] = [
        (.smudge, "涂抹", ["笔尖", "不透明度", "融合"]),
        (.wand, "魔棒", ["容差", "羽化", "扩展"]),
    ]
    func metrics() -> [Metric] {
        inspector.toolScroll.documentView?.subviews.compactMap { $0 as? Metric } ?? []
    }
    for (tool, label, metricLabels) in detailedTools {
        studio.use(tool)
        guard showsColors(), !inspector.tabControl.isHidden, inspector.tabControl.segmentCount == 2,
              inspector.tabControl.label(forSegment: 1) == label
        else { throw InkError("\(tool.title) 应默认保留颜色，并提供可选详情") }
        inspector.selectTab(1)
        guard inspector.tabControl.selectedSegment == 1,
              !inspector.toolScroll.isHidden, inspector.gradientScroll.isHidden, inspector.brushScroll.isHidden,
              !inspector.scroll.isHidden, metrics().map(\.label.stringValue) == metricLabels
        else { throw InkError("侧栏未切换到 \(tool.title) 的参数") }
    }

    studio.use(.bucket)
    guard let bucketTolerance = studio.root.optionItems.compactMap({ $0 as? Metric }).first,
          bucketTolerance.label.stringValue == "容差", showsColors()
    else { throw InkError("油漆桶应保留颜色和底栏容差") }
    bucketTolerance.slider.doubleValue = 0.4
    bucketTolerance.slid()
    guard studio.settings.bucket.tolerance == 102 else { throw InkError("油漆桶底栏容差未生效") }

    studio.use(.wand)
    guard !inspector.toolScroll.isHidden, let tolerance = metrics().first,
          let quick = studio.root.optionItems.compactMap({ $0 as? Metric }).first
    else { throw InkError("魔棒应记住手动打开的详情，并保留两处容差") }
    tolerance.slider.doubleValue = 0.4
    tolerance.slid()
    guard studio.settings.tolerance == 102, quick.value == 102
    else { throw InkError("侧栏容差未同步到底栏") }
    quick.slider.doubleValue = 0.2
    quick.slid()
    guard studio.settings.tolerance == 51, tolerance.value == 51, studio.settings.bucket.tolerance == 102
    else { throw InkError("底栏容差未同步到侧栏") }

    studio.use(.smudge)
    guard let axisLock = inspector.toolScroll.documentView?.subviews.compactMap({ $0 as? ActionButton })
        .first(where: { $0.title == "双轴锁定" }) else { throw InkError("涂抹双轴锁定缺失") }
    axisLock.go()
    guard metrics().contains(where: { $0.label.stringValue == "拖带" }) == !studio.settings.axisLock
    else { throw InkError("涂抹拖带应随双轴锁定显示") }

    studio.use(.gradient)
    guard inspector.tabControl.label(forSegment: 1) == "渐变", !inspector.gradientScroll.isHidden
    else { throw InkError("渐变应默认打开详细编辑") }
    studio.use(.brush)
    guard showsColors() else { throw InkError("首次从渐变回到画笔应继续显示颜色") }
    studio.showBrushParameters()
    guard inspector.tabControl.label(forSegment: 1) == "笔刷设置", !inspector.brushScroll.isHidden,
          inspector.gradientScroll.isHidden
    else { throw InkError("笔刷页仍显示渐变") }
    studio.use(.eraser)
    studio.use(.brush)
    guard !inspector.brushScroll.isHidden else { throw InkError("画笔应记住手动打开的参数页") }
    studio.openColorStudio()
    studio.use(.bucket)
    studio.use(.brush)
    guard showsColors() else { throw InkError("画笔应记住手动返回的颜色页") }

    studio.toggleInspector()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
    studio.use(.gradient)
    guard !studio.inspectorShown, !inspector.gradientScroll.isHidden
    else { throw InkError("检查器收起时也应更新参数页") }
    studio.openColorStudio()
    studio.showGradientPanel()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
    guard studio.inspectorShown, !inspector.gradientScroll.isHidden
    else { throw InkError("显式编辑渐变应打开完整检查器") }
    print("PASS: color-first defaults, optional settings, gradient editor and shared controls")
}

func verifyFullscreenChrome(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu, activation: .regular)
    defer { studio.window.orderOut(nil) }
    let window = studio.window!
    let toolbar = studio.documentToolbar
    studio.menus()
    let originalPresentation = NSApp.presentationOptions
    func waitFor(_ ready: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !ready() && Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02),
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        return ready()
    }
    let originalItems = toolbar.toolbar.items.map(\.itemIdentifier)
    let inspectorWidth = studio.inspector.frame.width
    let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var collapsedBeforeEntry = false
    studio.setInspectorShown(false) { collapsedBeforeEntry = true }
    guard waitFor({ collapsedBeforeEntry }) else { throw InkError("全屏前侧栏未收起") }
    var entryCompletions: [Int] = []
    var completedWhileFullscreen = false
    studio.setInspectorShown(true) {
        entryCompletions.append(1)
        completedWhileFullscreen = window.styleMask.contains(.fullScreen) && NSApp.presentationOptions.contains(.fullScreen)
    }
    studio.setInspectorShown(true)
    studio.setInspectorShown(true) { entryCompletions.append(2) }
    studio.setInspectorShown(true)
    window.toggleFullScreen(nil)
    let windowButtons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    guard waitFor({
        window.styleMask.contains(.fullScreen) && NSApp.presentationOptions.contains(.fullScreen)
            && toolbar.titleButton.window?.isVisible == true && entryCompletions == [1, 2]
    }), window.toolbar === toolbar.toolbar, toolbar.toolbar.isVisible,
       toolbar.toolbar.items.map(\.itemIdentifier) == originalItems,
       titleColorsFollowAppearance(toolbar.titleButton),
       (!animated || completedWhileFullscreen),
       NSApp.presentationOptions.intersection([.hideMenuBar, .hideDock]).isEmpty,
       window.titlebarAppearsTransparent,
       windowButtons.allSatisfy({ window.standardWindowButton($0)?.window != nil })
    else {
        let buttons = windowButtons.map { window.standardWindowButton($0)?.window?.windowNumber }
        throw InkError("全屏控件异常 full=\(window.styleMask.contains(.fullScreen)) toolbar=\(window.toolbar === toolbar.toolbar) visible=\(toolbar.toolbar.isVisible) title=\(toolbar.titleButton.window?.windowNumber ?? -1) presentation=\(NSApp.presentationOptions.rawValue) items=\(toolbar.toolbar.items.map { $0.itemIdentifier.rawValue }) buttons=\(buttons)")
    }
    if #available(macOS 26, *) {
        func toolbarRespectsInspector() -> Bool {
            let inspector = studio.inspector
            guard let host = toolbar.titleButton.window, let titlebar = host.contentView?.superview,
                  inspector.sectionHeaderView.window === host else { return false }
            func buttons(in view: NSView) -> [NSButton] {
                (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
            }
            let controls = buttons(in: titlebar).filter { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > 12 }
            let boundary = window.convertToScreen(inspector.convert(inspector.bounds, to: nil)).minX
            let headerFrame = host.convertToScreen(inspector.sectionHeaderView.convert(inspector.sectionHeaderView.bounds, to: nil))
            return controls.count >= 4 && abs(headerFrame.minX - boundary - 14) < 4 && controls.allSatisfy {
                host.convertToScreen($0.convert($0.bounds, to: nil)).maxX <= boundary + 2
            }
        }
        window.layoutIfNeeded()
        studio.root.layoutSubtreeIfNeeded()
        guard studio.inspectorItem.isCollapsed, studio.inspectorShown,
              let material = studio.inspector.superview as? VisualSurface,
              material.material == .sidebar, material.blendingMode == .withinWindow,
              abs(studio.stage.safeAreaInsets.right - inspectorWidth) < 1,
              abs(material.frame.height - studio.splitController.splitView.bounds.height) < 1,
              studio.stage.bounds.width > studio.stage.viewport.width
        else { throw InkError("全屏检查器应保留磨砂和下方画布，并避开 AppKit 分栏标题背景") }
        guard waitFor({ toolbarRespectsInspector() })
        else { throw InkError("全屏原生工具栏没有为顶部检查器选项卡让位") }
        studio.use(.bucket)
        guard studio.inspector.tabControl.isHidden, !studio.inspector.colorScroll.isHidden,
              waitFor({ toolbarRespectsInspector() })
        else { throw InkError("全屏颜色页标题应维持工具栏让位") }
        studio.splitController.moveDivider(to: studio.splitController.dividerPosition - 30)
        studio.root.layoutSubtreeIfNeeded()
        guard abs(material.frame.width - inspectorWidth - 30) < 1,
              abs(studio.stage.safeAreaInsets.right - material.frame.width) < 1,
              waitFor({ toolbarRespectsInspector() })
        else { throw InkError("全屏检查器改变宽度后应同步画布输入区域") }
        let fullWidth = material.frame.width
        func visibleWidth() -> CGFloat { studio.splitController.splitView.bounds.maxX - material.frame.minX }
        func geometryAgrees() -> Bool {
            studio.root.layoutSubtreeIfNeeded()
            let inset = studio.stage.safeAreaInsets.right
            let headerWidth = studio.inspector.sectionHeaderView.superview?.frame.width ?? -1
            return abs(visibleWidth() - inset) < 1 && abs(visibleWidth() - headerWidth) < 1
                && abs(material.frame.width - fullWidth) < 1
        }

        studio.panels.detach(.layers)
        guard let floatingLayers = studio.panels.windows[.layers], waitFor({ floatingLayers.isVisible })
        else { throw InkError("全屏图层浮窗未显示") }
        let floatingFrame = floatingLayers.frame

        studio.toggleInspector()
        if animated {
            guard waitFor({ !material.isHidden && (8..<(fullWidth - 8)).contains(visibleWidth()) && geometryAgrees() })
            else { throw InkError("全屏侧栏收起过程应同步工具栏和画布，保留侧栏内容宽度") }
            let reversingWidth = visibleWidth()
            studio.toggleInspector()
            guard abs(visibleWidth() - reversingWidth) < 4,
                  waitFor({ abs(visibleWidth() - fullWidth) < 1 && geometryAgrees() }),
                  studio.inspectorShown, abs(studio.workspaceState.sidebarWidth - fullWidth) < 1
            else { throw InkError("全屏侧栏反向切换应从当前显示位置继续并恢复原宽度") }
            studio.toggleInspector()
        }
        guard waitFor({ material.isHidden && geometryAgrees() && studio.stage.viewport == studio.stage.bounds })
        else { throw InkError("收起全屏检查器后应释放全部画布空间") }

        studio.toggleInspector()
        if animated {
            guard waitFor({ !material.isHidden && (8..<(fullWidth - 8)).contains(visibleWidth()) && geometryAgrees() })
            else { throw InkError("全屏侧栏展开过程应同步工具栏和画布") }
        }
        guard waitFor({ !material.isHidden && abs(visibleWidth() - fullWidth) < 1 && geometryAgrees() }),
              studio.inspectorItem.isCollapsed, floatingLayers.isVisible, floatingLayers.frame == floatingFrame
        else { throw InkError("展开全屏检查器后应保持磨砂覆盖和独立浮窗") }

        var finishedWithoutAnimation = false
        _ = studio.splitController.setFullscreenInspectorShown(false, animated: false) { finishedWithoutAnimation = true }
        guard finishedWithoutAnimation, material.isHidden, geometryAgrees()
        else { throw InkError("减少动态效果时全屏侧栏应立即完成收起") }
        _ = studio.splitController.setFullscreenInspectorShown(true, animated: false) {}
        guard !material.isHidden, geometryAgrees() else { throw InkError("全屏侧栏应能立即恢复") }
        studio.panels.dock(.layers)
    }
    window.toggleFullScreen(nil)
    guard waitFor({
        !window.styleMask.contains(.fullScreen) && NSApp.presentationOptions == originalPresentation
            && toolbar.titleButton.window === window
            && windowButtons.allSatisfy { window.standardWindowButton($0)?.window === window }
            && studio.inspector.superview === studio.inspectorItem.viewController.view
    }), window.toolbar === toolbar.toolbar, toolbar.toolbar.items.map(\.itemIdentifier) == originalItems,
       !studio.inspectorItem.isCollapsed
    else { throw InkError("退出全屏后原生工具栏及窗控应回到画布窗口") }
    let restoredWidth = studio.workspaceState.sidebarWidth
    studio.setInspectorShown(false)
    var restored: [Int] = []
    studio.setInspectorShown(true) { restored.append(1) }
    studio.setInspectorShown(true)
    studio.setInspectorShown(true) { restored.append(2) }
    studio.setInspectorShown(true)
    guard waitFor({ restored == [1, 2] && studio.inspectorShown && !studio.inspectorItem.isCollapsed }),
          abs(studio.inspector.frame.width - restoredWidth) < 2
    else { throw InkError("快速反向切换窗口内侧栏后应保持目标和原宽度") }
    print("PASS: native fullscreen toolbar and window controls, clear inspector chrome, canvas overlap, resize and visibility")
}

func verifySmudgeAndWandControls(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let engine = studio.engine
    func button(_ tooltip: String) -> ActionButton? {
        studio.root.optionItems.compactMap { $0 as? ActionButton }.first { $0.toolTip?.hasPrefix(tooltip) == true }
    }

    studio.use(.smudge)
    guard let dither = button("涂抹抖动"), dither.image != nil, !dither.chosen, !studio.settings.smudgeDither
    else { throw InkError("涂抹底栏应提供默认关闭的抖动开关") }
    dither.go()
    guard studio.settings.smudgeDither, dither.chosen else { throw InkError("抖动开关未同步") }
    studio.use(.wand)
    guard button("涂抹抖动") == nil else { throw InkError("抖动只应出现在涂抹工具") }
    studio.use(.smudge)
    guard button("涂抹抖动")?.chosen == true else { throw InkError("切换工具后应记住抖动状态") }

    let width = 128, height = 96
    engine.replace(.blank(width, height, paper: false))
    engine.editPixels(fill: InkColor(hex: 0x9c6842))
    let half: [UInt8] = (0..<(width * height)).map { $0 % width < width / 2 ? 255 : 0 }
    engine.setSelection(half)
    engine.editPixels(fill: InkColor(hex: 0x1d2cc2))
    engine.setSelection(nil)
    studio.use(.wand)
    studio.settings.wandAntiAlias = false
    studio.stage.fit()
    guard button("反选") == nil, button("取消选择") == nil
    else { throw InkError("魔棒没有选区时不应显示选区按钮") }

    let input = studio.stage.input
    let location = input.convert(studio.stage.viewPoint(CGPoint(x: 20, y: 38)), to: nil)
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    input.mouseDown(with: event(.leftMouseDown))
    input.mouseUp(with: event(.leftMouseUp))
    let deadline = Date(timeIntervalSinceNow: 2)
    while button("反选") == nil && Date() < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    let metrics = studio.root.optionItems.compactMap { ($0 as? Metric)?.label.stringValue }
    guard engine.mask?.bytes == half, let invert = button("反选"), button("取消选择") == nil,
          let index = studio.root.optionItems.firstIndex(where: { $0 === invert }),
          let toleranceIndex = studio.root.optionItems.firstIndex(where: { $0 is Metric }), index < toleranceIndex,
          metrics == ["容差", "羽化", "扩展"], button("连续选取") != nil, button("取样所有可见图层") != nil,
          button("抗锯齿平滑") != nil
    else { throw InkError("魔棒完成选区后应保留原有参数和反选，只隐藏取消选择按钮") }

    invert.go()
    let inverted = half.map { 255 - $0 }
    guard engine.mask?.bytes == inverted else { throw InkError("魔棒反选按钮未生效") }
    studio.clearSelection()
    guard engine.mask == nil, button("反选") == nil, button("取消选择") == nil
    else { throw InkError("取消选择后应清空选区并收起反选按钮") }
    engine.undo()
    guard engine.mask?.bytes == inverted, button("反选") != nil, button("取消选择") == nil
    else { throw InkError("撤销取消选择后应恢复选区和反选按钮") }
    studio.use(.lasso)
    guard button("反选") != nil, button("取消选择") != nil
    else { throw InkError("套索应继续提供反选和取消选择按钮") }
    print("PASS: smudge dither toggle and committed wand selection shortcuts")
}

func verifyBucketFill(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let engine = studio.engine
    let width = 520, height = 160
    engine.replace(.blank(width, height))
    let lineArt = engine.doc.active
    var lines = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 268..<276 { lines[y * width + x] = 255 }
    }
    engine.setSelection(lines)
    engine.editPixels(fill: InkColor(hex: 0x12302a))
    engine.setSelection(nil)
    engine.add(.paint)
    let fillLayer = engine.doc.active
    studio.stage.fit()

    let input = studio.stage.input
    let windowNumber = studio.window.windowNumber
    input.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                      timestamp: 0, windowNumber: windowNumber, context: nil,
                                      characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5)!)
    let tolerance = studio.root.optionItems.compactMap { $0 as? Metric }.first { $0.label.stringValue == "容差" }
    guard studio.tool == .bucket, studio.root.toolButtons[.bucket]?.chosen == true,
          studio.root.toolButtons[.bucket]?.image != nil, tolerance?.value == 24
    else { throw InkError("G 没有打开油漆桶和容差选项") }

    func clickCanvas(_ point: CGPoint) {
        let location = input.convert(studio.stage.viewPoint(point), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        input.mouseDown(with: event(.leftMouseDown))
        input.mouseUp(with: event(.leftMouseUp))
    }
    func fillAndWait() throws {
        let revision = engine.doc.revision
        clickCanvas(CGPoint(x: 45, y: 65))
        let deadline = Date(timeIntervalSinceNow: 2)
        while engine.doc.revision == revision && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        guard engine.doc.revision != revision else { throw InkError("油漆桶点击后未提交像素") }
    }
    func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let offset = (y * width + x) * 4
        return Array(bytes[offset..<offset + 4])
    }

    var selected = [UInt8](repeating: 0, count: width * height)
    for y in 28..<140 {
        for x in 0..<310 { selected[y * width + x] = 255 }
    }
    engine.setSelection(selected)
    let selection = engine.mask
    let layerBeforeFill = engine.doc.layers[lineArt]?.contentID
    let historyCount = engine.past.count
    studio.setColor(InkColor(hex: 0x2b78b8))
    try fillAndWait()
    let filled = engine.activeLayerPixels()
    guard pixel(filled, 45, 65) == [43, 120, 184, 255], pixel(filled, 259, 65) == [43, 120, 184, 255],
          pixel(filled, 45, 10)[3] == 0, pixel(filled, 290, 65)[3] == 0,
          engine.doc.active == fillLayer, engine.doc.layers[lineArt]?.contentID == layerBeforeFill,
          engine.mask === selection, engine.past.count == historyCount + 1, engine.past.last?.label == "油漆桶填充"
    else { throw InkError("油漆桶应跨瓦片填充，并遵守参考图层、连通边界和现有选区") }
    engine.undo()
    guard engine.activeLayerPixels().allSatisfy({ $0 == 0 }), engine.mask === selection else {
        throw InkError("一次撤销应恢复填色前的像素与选区")
    }
    engine.redo()
    guard engine.activeLayerPixels() == filled else { throw InkError("重做应准确恢复填色") }

    engine.setSelection(nil)
    engine.toggleLock()
    studio.settings.bucket.sampleAllLayers = false
    studio.setColor(InkColor(hex: 0xda8642))
    try fillAndWait()
    let locked = engine.activeLayerPixels()
    guard pixel(locked, 45, 65) == [218, 134, 66, 255],
          stride(from: 3, to: locked.count, by: 4).allSatisfy({ locked[$0] == filled[$0] })
    else { throw InkError("当前层取样模式填色应保留透明度锁定") }

    engine.toggleLock()
    engine.clearPixels()
    studio.settings.bucket.sampleAllLayers = true
    studio.settings.bucket.contiguous = false
    try fillAndWait()
    let disconnected = engine.activeLayerPixels()
    guard pixel(disconnected, 45, 65)[3] == 255, pixel(disconnected, 290, 65)[3] == 255,
          pixel(disconnected, 272, 65)[3] == 0
    else { throw InkError("非连续填色应填相同颜色的分隔区域并保留边界") }
    print("PASS: bucket shortcut, reference layers, contiguous and global fill, selection, alpha lock, and undo")
}

func verifyInspectorMaterial(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let inspector = studio.inspector
    let split = studio.splitController
    guard studio.window.contentViewController === split,
          split.splitViewItems.last === studio.inspectorItem, studio.inspectorItem.behavior == .inspector,
          studio.inspectorItem.allowsFullHeightLayout, inspector.layer?.backgroundColor?.alpha == 0
    else { throw InkError("检查器应让系统分栏材质透出") }
    if #available(macOS 26.0, *) {
        guard inspector.fallbackSurface == nil, !inspector.subviews.contains(where: { $0 is NSVisualEffectView })
        else { throw InkError("自定义材质覆盖了系统检查器玻璃") }
    } else {
        guard let surface = inspector.fallbackSurface, surface.superview === inspector, surface.frame == inspector.bounds,
              surface.material == .sidebar, surface.blendingMode == .behindWindow
        else { throw InkError("旧版系统缺少侧栏磨砂材质") }
    }
    let initialWidth = inspector.frame.width
    let stage = studio.stage
    stage.setZoom(1, at: stage.viewport.center)
    let canvasCenter = stage.docPoint(stage.viewport.center)
    split.moveDivider(to: split.dividerPosition - 40)
    studio.window.layoutIfNeeded()
    studio.root.layoutSubtreeIfNeeded()
    inspector.layoutSubtreeIfNeeded()
    guard abs(inspector.frame.width - initialWidth - 40) < 2,
          inspector.frame.height >= split.splitView.bounds.height - 2,
          stage.docPoint(stage.viewport.center).distance(canvasCenter) < 0.5
    else { throw InkError("磨砂检查器应保持全高并支持拖宽，画布中心应留在可见区内") }
    if #available(macOS 26.0, *) {
        let inspectorInStage = stage.convert(inspector.bounds, from: inspector)
        let tabInStage = stage.convert(inspector.tabControl.bounds.center, from: inspector.tabControl)
        let hit = split.splitView.hitTest(stage.convert(tabInStage, to: split.splitView.superview))
        let overlap = inspectorInStage.intersection(stage.metal.frame)
        guard !overlap.isNull, abs(overlap.width - inspectorInStage.width) < 1,
              stage.metal.drawableSize.width > stage.viewport.width,
              stage.engine.doc.bounds.contains(stage.docPoint(overlap.center)),
              stage.input.frame == stage.viewport, abs(stage.viewport.maxX - inspectorInStage.minX) < 1,
              studio.root.options.frame.maxX <= stage.viewport.maxX, stage.zoomHUD.frame.maxX <= stage.viewport.maxX,
              hit === inspector.tabControl || hit?.isDescendant(of: inspector.tabControl) == true
        else { throw InkError("检查器下方应显示同一画布，且侧栏与可见画布的输入范围应独立") }
    }
    inspector.selectTab(1)
    guard !inspector.brushScroll.isHidden, inspector.colorScroll.isHidden, inspector.scroll.visibleRect.height > 0 else {
        throw InkError("磨砂检查器中笔刷或图层区不可见")
    }
    inspector.selectTab(0)
    guard !inspector.colorScroll.isHidden, inspector.brushScroll.isHidden else {
        throw InkError("磨砂检查器中颜色区不可见")
    }
    let widenedWidth = inspector.frame.width
    studio.toggleInspector()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
    guard studio.inspectorItem.isCollapsed, stage.viewport == stage.bounds, stage.input.frame == stage.bounds else {
        throw InkError("收起检查器后未恢复全宽画布编辑区")
    }
    studio.toggleInspector()
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
    guard !studio.inspectorItem.isCollapsed, abs(inspector.frame.width - widenedWidth) < 2,
          stage.input.frame == stage.viewport, stage.input.frame.maxX <= stage.convert(inspector.bounds, from: inspector).minX + 1
    else { throw InkError("展开检查器后未恢复侧栏宽度和画布编辑区") }
    print("PASS: live canvas under inspector glass, isolated input and controls, resize, collapse, and reopen")
}

func verifyBottomOptions(_ gpu: GPU) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    guard let content = studio.window.contentView else { throw InkError("画布窗口缺少内容视图") }
    let metrics = studio.root.optionItems.compactMap { $0 as? Metric }
    guard metrics.map({ $0.label.stringValue }) == ["笔尖", "不透明度", "流量"] else { throw InkError("画笔底栏缺少参数") }

    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        studio.window.appearance = NSAppearance(named: appearance)
        studio.window.layoutIfNeeded()
        guard metrics.flatMap({ $0.subviews.compactMap { $0 as? NSTextField } })
            .allSatisfy({ chromeColorMatchesAppearance($0.textColor, in: $0) })
        else { throw InkError("底栏文字应在浅色模式为纯黑，深色模式为纯白") }
    }

    func hit(_ view: NSView, at point: CGPoint) -> NSView? {
        content.hitTest(view.convert(point, to: content.superview))
    }
    for (metric, (value, unit)) in zip(metrics, [("19.0", "px"), ("100", "%"), ("88", "%")]) {
        metric.show(Double(value)!)
        metric.layoutSubtreeIfNeeded()
        let digitWidth = (String(value) as NSString).size(withAttributes: [.font: metric.field.font!]).width
        guard let unitLabel = metric.subviews.compactMap({ $0 as? NSTextField }).first(where: {
                  $0.stringValue.trimmingCharacters(in: .whitespaces) == unit
              }), !unitLabel.isEditable, !unitLabel.isSelectable,
              metric.field.isEditable, metric.field.stringValue == String(value),
              metric.field.frame.width >= ceil(digitWidth)
        else { throw InkError("\(metric.label.stringValue)应显示标签和可独立编辑的数字") }
        let gap = CGPoint(x: (metric.label.frame.maxX + metric.field.frame.minX) / 2, y: metric.field.frame.midY)
        let valueHit = hit(metric.field, at: metric.field.bounds.center)
        let gapHit = hit(metric, at: gap)
        let sliderHit = hit(metric.slider, at: metric.slider.bounds.center)
        guard metric.label.frame.maxX < gap.x,
              valueHit === metric.field,
              hit(metric.label, at: metric.label.bounds.center) !== metric.field,
              hit(unitLabel, at: unitLabel.bounds.center) !== metric.field,
              gapHit !== metric.field,
              (sliderHit === metric.slider || sliderHit?.isDescendant(of: metric.slider) == true)
        else {
            throw InkError("\(metric.label.stringValue)的文本输入范围异常 label=\(metric.label.frame) field=\(metric.field.frame) gap=\(gap) valueHit=\(String(describing: valueHit)) gapHit=\(String(describing: gapHit)) sliderHit=\(String(describing: sliderHit))")
        }
    }

    let size = metrics[0]
    let initialWidth = size.field.frame.width
    guard studio.window.makeFirstResponder(size.field), let editor = size.field.currentEditor() as? NSTextView else {
        throw InkError("笔尖数值未进入 AppKit 编辑状态")
    }
    editor.insertText("256.1", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    size.layoutSubtreeIfNeeded()
    guard size.field.frame.width > initialWidth,
          studio.window.makeFirstResponder(studio.stage.input), studio.settings.size == 256.1
    else { throw InkError("笔尖输入扩展到三位数后无法保存小数") }
    print("PASS: bottom brush labels and values follow appearance and confine editing to numbers")
}

func verifyCanvasChrome(_ gpu: GPU, titlebarOnly: Bool = false) throws {
    let studio = try openCanvasVerificationWindow(gpu)
    defer { studio.window.orderOut(nil) }
    let app = NSApplication.shared

    let backdrop = studio.root.titlebarBackdrop
    let title = studio.documentToolbar.titleButton
    let titlePoint = title.convert(title.bounds.center, to: nil)
    let titleInBackdrop = backdrop.convert(titlePoint, from: nil)
    guard !backdrop.isHidden, backdrop.bounds.contains(titleInBackdrop), titleInBackdrop.y < backdrop.controlsHeight,
          backdrop.frame.width == studio.root.bounds.width,
          (0...12).contains(backdrop.bounds.height - backdrop.controlsHeight),
          let material = backdrop.subviews.compactMap({ $0 as? NSVisualEffectView }).first,
          let tint = backdrop.subviews.compactMap({ $0 as? NSImageView }).first
    else { throw InkError("渐变背景未覆盖整个原生标题控件行") }
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    guard material.material == .titlebar, material.blendingMode == .withinWindow,
          material.isHidden == reduced, reduced || material.maskImage != nil
    else { throw InkError("标题栏材料未应用渐变蒙版或减少透明度设置") }

    func gradientStops(_ image: NSImage?) throws -> (top: NSColor, middle: NSColor, bottom: NSColor) {
        guard let image else { throw InkError("标题栏缺少渐变图层") }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        else { throw InkError("无法读取标题栏背景色") }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let top = bitmap.colorAt(x: 1, y: 2)?.usingColorSpace(.sRGB),
              let middle = bitmap.colorAt(x: 1, y: Int(backdrop.controlsHeight / backdrop.bounds.height * CGFloat(bitmap.pixelsHigh) * 0.5)),
              let bottom = bitmap.colorAt(x: 1, y: bitmap.pixelsHigh - 2)?.usingColorSpace(.sRGB)
        else { throw InkError("无法读取标题栏渐变") }
        return (top, middle, bottom)
    }
    let strongerTint = reduced || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    for (appearance, dark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
        studio.window.appearance = NSAppearance(named: appearance)
        studio.root.layoutSubtreeIfNeeded()
        let stops = try gradientStops(tint.image)
        let peak: CGFloat = strongerTint ? 0.84 : dark ? 0.21 : 0.13
        guard abs(stops.top.alphaComponent - peak) < 0.02,
              stops.middle.alphaComponent < stops.top.alphaComponent * 0.65, stops.bottom.alphaComponent < 0.04,
              stops.top.redComponent < 0.18
        else { throw InkError("标题栏浅色遮罩须在控件行内开始淡出") }
        if !reduced {
            let blur = try gradientStops(material.maskImage)
            guard (0.24...0.32).contains(blur.top.alphaComponent),
                  blur.middle.alphaComponent < blur.top.alphaComponent * 0.65, blur.bottom.alphaComponent < 0.03
            else { throw InkError("系统材质应只保留一层轻微且提前淡出的模糊") }
        }
    }

    if titlebarOnly {
        studio.engine.replace(.blank(512, 512, paper: false))
        studio.stage.fit()
        studio.stage.setZoom(6, at: studio.stage.viewport.center)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            studio.window.appearance = NSAppearance(named: appearance)
            studio.root.layoutSubtreeIfNeeded()
            for paint: Float in [0, 1] {
                studio.engine.editPixels(fill: InkColor(paint, paint, paint))
                studio.stage.metal.draw()
                studio.engine.gpu.sync()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
                guard titleColorsFollowAppearance(title)
                else { throw InkError("作品标题色应只跟随系统深浅外观") }
            }
        }
        print("PASS: AppKit titlebar material fades within the controls row and document text follows appearance")
        return
    }

    let stage = studio.stage
    stage.setZoom(1, at: stage.bounds.center)
    let input = stage.input
    let center = input.convert(input.bounds.center, to: nil)
    func moved(_ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: studio.window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
    }
    input.mouseMoved(with: moved(center))
    let brushCursor = NSCursor.current
    guard brushCursor !== NSCursor.arrow && brushCursor !== NSCursor.crosshair else { throw InkError("画布须显示笔尖光标") }

    let slider = studio.root.optionItems.compactMap({ $0 as? Metric }).first!.slider
    let controls: [(String, NSView)] = [("左侧工具", studio.root.toolButtons[.smudge]!), ("前景色", studio.root.pair),
                                       ("底部滑块", slider), ("缩放", stage.zoomHUD), ("标题", title)]
    for (label, control) in controls {
        input.mouseMoved(with: moved(center))
        let point = control.convert(control.bounds.center, to: nil)
        let documentPoint = stage.docPoint(input.convert(point, from: nil))
        guard studio.engine.doc.bounds.contains(documentPoint) else { throw InkError("\(label)未覆盖绘图区域，测试条件无效") }
        app.sendEvent(moved(point))
        guard NSCursor.current === NSCursor.arrow else { throw InkError("移到\(label)后未恢复箭头光标") }
        input.mouseMoved(with: moved(point))
        guard NSCursor.current === NSCursor.arrow else { throw InkError("重叠的画布追踪事件在\(label)上改变了箭头光标") }
    }
    input.mouseMoved(with: moved(center))
    guard NSCursor.current === brushCursor && studio.engine.past.isEmpty else { throw InkError("返回画布后笔尖未恢复") }
    print("PASS: AppKit titlebar gradient and arrow over rail, color, sliders, zoom, and title")
    try verifyLayerCommands(studio)
}

private func verifyLayerCommands(_ studio: Studio) throws {
    let engine = studio.engine
    engine.replace(.blank(200, 120, paper: false))
    let base = engine.doc.active
    engine.editPixels(fill: InkColor(hex: 0xffdc35))
    engine.add(.paint)
    let clip = engine.doc.active
    engine.editPixels(fill: InkColor(hex: 0x594acc))
    engine.toggleClip()
    let inspector = studio.inspector
    let blend = inspector.blend
    guard let menu = blend.menu, menu.delegate === inspector,
          let multiply = menu.item(at: Blend.multiply.rawValue), let action = blend.action
    else { throw InkError("混合模式菜单未接入悬停预览") }
    let pixels = engine.mergedPixels()
    let history = engine.past.count
    let revision = engine.doc.revision
    inspector.menuWillOpen(menu)
    inspector.menu(menu, willHighlight: multiply)
    let preview = engine.mergedPixels()
    guard preview != pixels, engine.past.count == history, engine.doc.revision == revision,
          engine.doc.layers[clip]?.info.blend == .normal
    else { throw InkError("悬停须更新画布预览并保留图层参数与历史") }
    inspector.menu(menu, willHighlight: nil)
    guard engine.mergedPixels() == pixels else { throw InkError("移出菜单项后未还原画布") }
    inspector.menu(menu, willHighlight: multiply)
    inspector.menuDidClose(menu)
    guard engine.mergedPixels() == pixels, engine.past.count == history else { throw InkError("取消预览后未还原画布") }
    inspector.menuWillOpen(menu)
    inspector.menu(menu, willHighlight: multiply)
    blend.selectItem(at: Blend.multiply.rawValue)
    _ = blend.sendAction(action, to: blend.target)
    inspector.menuDidClose(menu)
    guard engine.mergedPixels() == preview, engine.doc.layers[clip]?.info.blend == .multiply, engine.past.count == history + 1
    else { throw InkError("确认混合模式后应保留预览结果并记录一步历史") }

    studio.menus()
    let command = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: studio.window.windowNumber,
                                  context: nil, characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14)!
    guard NSApp.mainMenu?.performKeyEquivalent(with: command) == true, engine.doc.active == base,
          engine.doc.layers[clip] == nil, engine.mergedPixels() == preview
    else { throw InkError("⌘E 未在图层菜单执行保留剪切效果的向下合并") }
    print("PASS: Native blend highlights preview and cancel, with ⌘E clipping-aware merge")
}

func verifyBrushDirectionDial(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let studio = Studio(gpu, defaults: UserDefaults(suiteName: "inkstone.window-tests." + UUID().uuidString)!)
    studio.show()
    defer { studio.window.orderOut(nil) }
    app.activate(ignoringOtherApps: true)
    let keyDeadline = Date(timeIntervalSinceNow: 1)
    while !studio.window.isKeyWindow && Date() < keyDeadline {
        if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
    }
    guard studio.window.isKeyWindow else { throw InkError("笔向测试窗口未取得焦点") }
    studio.stage.layoutSubtreeIfNeeded()
    studio.stage.fit()
    studio.showBrushParameters()
    studio.settings.profile.tipShape = .flat
    studio.settings.profile.roundness = 0.18
    studio.settings.profile.angle = 30
    studio.syncBrushUI()

    let params = studio.inspector.brushParamsView
    guard let dial = params.subviews.first(where: { $0 is TipShapeDial }) as? TipShapeDial,
        let follow = params.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "跟随笔向" })
    else { throw InkError("检查器缺少笔向罗盘或跟随开关") }
    follow.performClick(nil)
    guard studio.settings.profile.followDirection else { throw InkError("跟随笔向未启用") }

    let input = studio.stage.input
    let center = input.convert(studio.stage.viewPoint(studio.engine.doc.bounds.center), to: nil)
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint, timestamp: Double) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: timestamp,
            windowNumber: studio.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
    }
    func hover(_ x: Double, _ y: Double) throws {
        guard let event = mouse(.mouseMoved, center, timestamp: ProcessInfo.processInfo.systemUptime).cgEvent?.copy()
        else { throw InkError("无法构造悬停事件") }
        event.setIntegerValueField(.mouseEventSubtype, value: 1)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(studio.window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(studio.window.windowNumber))
        event.setDoubleValueField(.tabletEventTiltX, value: x)
        event.setDoubleValueField(.tabletEventTiltY, value: y)
        guard let tablet = NSEvent(cgEvent: event), tablet.subtype == .tabletPoint
        else { throw InkError("无法构造带倾角的悬停事件") }
        app.sendEvent(tablet)
    }

    try hover(0.5, 0)
    guard abs(dial.displayedAngle - .pi / 6) < 0.02 else { throw InkError("罗盘未显示水平倾斜及设定偏移") }
    try hover(0, -0.5)
    guard abs(dial.displayedAngle - 2 * .pi / 3) < 0.02, studio.settings.profile.angle == 30,
        studio.engine.past.isEmpty
    else { throw InkError("悬停转笔未实时更新罗盘，或写入了画布与角度设定。实际角度 \(dial.displayedAngle)") }

    follow.performClick(nil)
    try hover(0, -0.5)
    guard abs(dial.displayedAngle - .pi / 6) < 0.02 else { throw InkError("关闭跟随笔向后罗盘仍随笔旋转") }

    follow.performClick(nil)
    let t = ProcessInfo.processInfo.systemUptime
    let end = CGPoint(x: center.x, y: center.y - 16)
    input.mouseMoved(with: mouse(.mouseMoved, center, timestamp: t))
    let brushCursor = NSCursor.current
    guard brushCursor !== NSCursor.arrow && brushCursor !== NSCursor.crosshair
    else { throw InkError("画布内仍显示系统光标") }
    var cursorRect = CGRect(origin: .zero, size: brushCursor.image.size)
    guard let cursorImage = brushCursor.image.cgImage(forProposedRect: &cursorRect, context: nil, hints: nil)
    else { throw InkError("无法读取画布光标图像") }
    let pixels = NSBitmapImageRep(cgImage: cursorImage)
    guard (0..<pixels.pixelsHigh).allSatisfy({ y in
        (0..<pixels.pixelsWide).allSatisfy { x in pixels.colorAt(x: x, y: y)?.alphaComponent == 0 }
    }) else { throw InkError("绘画光标图像应完全透明") }
    input.mouseDown(with: mouse(.leftMouseDown, center, timestamp: t))
    input.mouseDragged(with: mouse(.leftMouseDragged, end, timestamp: t + 0.02))
    guard abs(dial.displayedAngle - 2 * .pi / 3) < 0.02, NSCursor.current === brushCursor
    else { throw InkError("绘画时罗盘未跟随鼠标笔迹，或系统光标重新显示") }
    input.mouseUp(with: mouse(.leftMouseUp, end, timestamp: t + 0.04))
    guard abs(dial.displayedAngle - .pi / 6) < 0.02, studio.engine.past.count == 1
    else { throw InkError("结束笔画后罗盘未恢复设定角度，或笔画没有写入画布") }

    studio.use(.hand)
    guard NSCursor.current === NSCursor.openHand else { throw InkError("切换到抓手工具后未恢复系统光标") }
    studio.use(.brush)
    let margin = input.convert(CGPoint(x: 2, y: input.bounds.midY), to: nil)
    input.mouseMoved(with: mouse(.mouseMoved, margin, timestamp: t + 0.06))
    guard NSCursor.current === NSCursor.crosshair else { throw InkError("离开可绘制区域后未恢复系统光标") }
}

func verifyWindow(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let s = Studio(gpu, defaults: UserDefaults(suiteName: "inkstone.window-tests." + UUID().uuidString)!)
    s.menus()
    s.show()
    app.activate(ignoringOtherApps: true)
    func pump(_ seconds: TimeInterval) {
        let until = Date(timeIntervalSinceNow: seconds)
        while Date() < until {
            if let ev = app.nextEvent(
                matching: .any, until: Date(timeIntervalSinceNow: 0.008), inMode: .default, dequeue: true)
            {
                app.sendEvent(ev)
            }
            app.updateWindows()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }
    pump(0.4)
    s.stage.layoutSubtreeIfNeeded()
    s.stage.fit()
    let center = CGPoint(x: 1400, y: 1750)
    let windowPoint = s.stage.input.convert(s.stage.viewPoint(center), to: nil)
    var eventNumber = 0
    func mouse(_ kind: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat) {
        eventNumber += 1
        let pt = CGPoint(x: windowPoint.x + dx, y: windowPoint.y + dy)
        let ev = NSEvent.mouseEvent(
            with: kind, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: s.window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 0)!
        s.window.sendEvent(ev)
    }
    let content = s.window.contentView!
    let hit = content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint)
    print(
        "native window", s.window.frame, "stage", s.stage.frame, "zoom", s.stage.zoom, "point", windowPoint, "hit",
        String(describing: hit.map { type(of: $0) }), "key", s.window.isKeyWindow)
    mouse(.leftMouseDown, 0, 0)
    mouse(.leftMouseDragged, 4, -3)
    mouse(.leftMouseUp, 7, -6)
    pump(0.18)
    print("native stroke tiles", s.engine.doc.layers[s.engine.doc.active]!.tiles.count, "undo entries", s.engine.past.count)
    guard !s.engine.doc.layers[s.engine.doc.active]!.tiles.isEmpty, s.engine.past.count == 1 else {
        throw InkError("画布未接收原生鼠标笔画")
    }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    guard s.stage.input.copyPixels(to: pasteboard) else { throw InkError("无法复制画布像素") }
    s.stage.input.pastePixels(from: pasteboard)
    guard s.engine.doc.layers.count == 3 else { throw InkError("粘贴没有创建图层") }
    s.engine.undo()
    let row = s.inspector.rows.first { $0.id == s.engine.doc.active }!
    let thumb = row.convert(row.thumbBox.center, to: nil)
    let ctrl = NSEvent.mouseEvent(
        with: .rightMouseDown, location: thumb, modifierFlags: .control, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: s.window.windowNumber, context: nil, eventNumber: 12, clickCount: 1, pressure: 0)!
    row.rightMouseDown(with: ctrl)
    guard let loaded = s.engine.mask, !loaded.bounds.isNull, loaded.bounds.width < 150 else {
        throw InkError("Control 点击缩略图没有载入像素")
    }
    s.engine.setSelection(nil)
    guard
        let seed = NSEvent.mouseEvent(
            with: .leftMouseDragged, location: windowPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: s.window.windowNumber, context: nil,
            eventNumber: 14, clickCount: 1, pressure: 0)?.cgEvent?.copy()
    else { throw InkError("无法构造平板输入") }
    seed.setIntegerValueField(.mouseEventSubtype, value: 1)
    seed.setDoubleValueField(.mouseEventPressure, value: 0.23)
    seed.setDoubleValueField(.tabletEventPointPressure, value: 0.23)
    seed.setDoubleValueField(.tabletEventTiltX, value: 0.35)
    seed.setDoubleValueField(.tabletEventTiltY, value: -0.2)
    guard let pen = NSEvent(cgEvent: seed) else { throw InkError("平板事件转换失败") }
    let nativeSample = s.stage.input.penSample(pen)
    guard pen.subtype == .tabletPoint, abs(nativeSample.pressure - 0.23) < 0.02, abs(nativeSample.tilt.x - 0.35) < 0.04
    else { throw InkError("AppKit 压力或倾角未传递给笔刷 \(nativeSample)") }
    print("Synthetic AppKit tablet pressure", nativeSample.pressure, "tilt", nativeSample.tilt)
    guard let preset = s.root.brushPresetButton else { throw InkError("底栏缺少笔刷库入口") }
    let brushControls = s.root.optionItems
    preset.performClick(nil)
    let library = s.inspector.library
    guard !library.isHiddenOrHasHiddenAncestor,
          let air = library.row(forPresetID: BrushCatalog.factoryPreset(for: .air).id)
    else { throw InkError("底栏未打开独立笔刷库") }
    library.table.selectRowIndexes(IndexSet(integer: air), byExtendingSelection: false)
    guard s.settings.brush == .air, s.root.brushPresetButton === preset, preset.title == s.selectedPreset.title,
          zip(s.root.optionItems, brushControls).allSatisfy({ $0.0 === $0.1 })
    else { throw InkError("库内选笔未生效，或底栏被重建") }
    s.inspector.selectLower(library: false)
    s.toggleInspector()
    pump(0.30)
    s.showBrushParameters()
    pump(0.30)
    guard s.inspectorShown, !s.inspector.brushScroll.isHidden,
        s.inspector.brushScroll.documentView === s.inspector.brushParamsView
    else { throw InkError("笔刷参数命令未打开检查器参数页") }

    for _ in 0..<4 {
        for tool in Tool.allCases {
            let previous = s.root.optionItems
            let switched = tool != s.tool
            s.use(tool)
            guard !switched || previous.allSatisfy({ $0.superview == nil }),
                s.stage.layerStatusTitle == s.engine.doc.layers[s.engine.doc.active]?.info.name
            else { throw InkError("工具切换后仍有旧控件，或图层状态显示了工具提示") }
        }
    }
    s.use(.brush)
    s.note("画稿已保存")
    guard s.stage.layerStatusTitle == s.engine.doc.layers[s.engine.doc.active]?.info.name else {
        throw InkError("操作提示覆盖了左下角图层名称")
    }
    let statusPill = s.stage.statusHUD.pill
    s.stage.statusHUD.layoutSubtreeIfNeeded()
    guard let layerLabel = statusPill.contentHost.subviews.compactMap({ $0 as? NSTextField }).first,
        layerLabel.alignment == .center,
        statusPill.convert(layerLabel.frame, from: statusPill.contentHost).center.distance(statusPill.bounds.center) < 0.5
    else { throw InkError("活动图层名称未居中于玻璃胶囊") }
    s.stage.showMessage(nil)
    guard s.root.options.contentHost.superview === s.root.options else {
        throw InkError("底栏控件仍随 Liquid Glass 内容一起过渡")
    }
    print("PASS: Independent brush library, stable controls, inspector parameters, and rapid tool switching")

    let renameDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-rename-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: renameDirectory) }
    let renameLibrary = ProjectLibrary(directory: renameDirectory)
    let renameProject = try renameLibrary.createProject(title: "未命名作品", painting: .blank(128, 128), gpu: gpu)
    s.library = renameLibrary
    s.libraryProjectID = renameProject.id
    s.projectURL = renameLibrary.projectURL(for: renameProject.id)
    s.stateChanged()
    let titleButton = s.documentToolbar.titleButton
    for colorSpace in [CanvasColorSpace.sRGB, .displayP3, .adobeRGB, .sRGB] {
        let details = "3000 × 4000 px · 300 DPI · \(colorSpace.title)"
        titleButton.update(name: s.name, details: details)
        pump(0.04)
        s.window.layoutIfNeeded()
        titleButton.layoutSubtreeIfNeeded()
        guard let label = titleButton.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == details }),
            let cell = label.cell, label.bounds.width >= cell.cellSize.width
        else { throw InkError("宽窗口的画布副标题被截断：\(details)") }
    }
    s.stateChanged()
    titleButton.performClick(nil)
    pump(0.32)
    let nameEditor = s.documentToolbar.namePopover
    guard nameEditor.popover.isShown, let editor = nameEditor.field.currentEditor() as? NSTextView,
        editor.selectedRange().length == "未命名作品".utf16.count
    else { throw InkError("点击作品标题未打开带有选中文本的重命名编辑器") }
    editor.insertText("笔触习作", replacementRange: editor.selectedRange())
    guard nameEditor.control(nameEditor.field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    else { throw InkError("作品名称输入框未处理回车命令") }
    pump(0.55)
    let savedTitle = ProjectLibrary(directory: renameDirectory).project(renameProject.id)?.title
    guard !nameEditor.popover.isShown, s.window.title == "笔触习作", savedTitle == "笔触习作"
    else { throw InkError("标题改名结果异常：弹窗=\(nameEditor.popover.isShown) 标题=\(s.window.title) 已保存=\(savedTitle ?? "无")") }
    s.libraryProjectID = nil
    s.projectURL = nil
    s.sourceName = nil
    s.library = nil
    s.stateChanged()
    print("PASS: Title button, native rename popover, and project library persistence")

    // Color Studio mode switching
    for mode in [ColorPickerMode.rgb, .hsl, .lab, .wheel] {
        s.inspector.picker.setMode(mode)
        pump(0.02)
        guard s.inspector.picker.mode == mode else { throw InkError("颜色模式切换失败: \(mode)") }
    }

    // Native Liquid Glass Slider (Bug #3) & Layer Opacity 100% Regression Test (Bug #4)
    func collectAllViews<T: NSView>(in root: NSView, as type: T.Type) -> [T] {
        var found: [T] = []
        if let match = root as? T { found.append(match) }
        for sub in root.subviews { found.append(contentsOf: collectAllViews(in: sub, as: type)) }
        return found
    }

    s.showBrushParameters()
    let params = s.inspector.brushParamsView
    guard let tip = collectAllViews(in: params, as: NSSegmentedControl.self).first,
        let tipAction = tip.action
    else { throw InkError("检查器缺少笔尖形状选择") }
    let originalProfile = s.settings.profile
    tip.selectedSegment = BrushTipShape.grain.rawValue
    _ = tip.sendAction(tipAction, to: tip.target)
    let parameterSliders = collectAllViews(in: params, as: NSSlider.self)
    for (name, value) in [("颗粒强度", 0.55), ("颗粒大小", 0.5)] {
        guard let slider = parameterSliders.first(where: { $0.accessibilityLabel() == name }),
            !slider.isHiddenOrHasHiddenAncestor, let action = slider.action
        else { throw InkError("炭笔颗粒未显示\(name)控件") }
        slider.doubleValue = value
        _ = slider.sendAction(action, to: slider.target)
    }
    guard s.settings.profile.tipShape == .grain, abs(s.settings.profile.grain.intensity - 0.55) < 0.001,
        abs(s.settings.profile.grain.size - 2.5) < 0.001,
        s.inspector.brushScroll.documentView === params, !s.inspector.brushScroll.isHidden
    else { throw InkError("炭笔参数无法在同一个检查器里连续调整") }
    s.settings.profile = originalProfile
    s.syncBrushUI()
    s.inspector.selectTab(0)

    guard let alphaCell = s.inspector.alpha.cell, type(of: alphaCell) == NSSliderCell.self else {
        throw InkError("图层不透明度滑块未使用原生 NSSliderCell: \(String(describing: s.inspector.alpha.cell.map { type(of: $0) }))")
    }
    guard s.inspector.alpha.minValue == 0, s.inspector.alpha.maxValue == 100 else {
        throw InkError("图层不透明度滑块量程异常: \(s.inspector.alpha.minValue)...\(s.inspector.alpha.maxValue)")
    }
    let metricsInStudio = collectAllViews(in: content, as: Metric.self)
    guard !metricsInStudio.isEmpty else {
        throw InkError("未找到 Metric 滑块控件")
    }
    for metric in metricsInStudio {
        guard let cell = metric.slider.cell, type(of: cell) == NSSliderCell.self else {
            throw InkError("Metric 滑块未使用原生 NSSliderCell: \(String(describing: metric.slider.cell.map { type(of: $0) }))")
        }
    }
    let allStudioSliders = collectAllViews(in: content, as: NSSlider.self)
    for slider in allStudioSliders {
        guard let cell = slider.cell, type(of: cell) == NSSliderCell.self else {
            throw InkError("Studio 中存在非原生滑块 cell: \(String(describing: slider.cell.map { type(of: $0) }))")
        }
    }

    let opacityLayerID = s.engine.doc.active
    s.inspector.alpha.doubleValue = 50
    s.inspector.opacityChanged()
    s.inspector.finishOpacity()
    pump(0.03)
    guard let halfActive = s.engine.doc.layers[opacityLayerID]?.info,
        abs(halfActive.opacity - 0.5) < 0.005,
        s.inspector.alphaText.stringValue == "50%"
    else {
        throw InkError("图层不透明度设为 50% 失败: opacity=\(s.engine.doc.layers[opacityLayerID]?.info.opacity ?? -1) text=\(s.inspector.alphaText.stringValue)")
    }
    s.inspector.alpha.doubleValue = 100
    s.inspector.opacityChanged()
    s.inspector.finishOpacity()
    pump(0.03)
    guard let fullActive = s.engine.doc.layers[opacityLayerID]?.info,
        fullActive.opacity == 1.0,
        s.inspector.alphaText.stringValue == "100%"
    else {
        throw InkError("图层不透明度恢复 100% 回归失败: opacity=\(s.engine.doc.layers[opacityLayerID]?.info.opacity ?? -1) text=\(s.inspector.alphaText.stringValue)")
    }
    print("PASS: Native NSSliderCell (LayerOpacitySlider + \(metricsInStudio.count) Metrics + \(allStudioSliders.count) sliders) & Layer Opacity 50%->100% regression")

    // Verify Full-Height ("顶天立地") Split Inspector & Tracking Toolbar
    guard s.window.contentViewController === s.splitController else {
        throw InkError("窗口未使用 NSSplitViewController 作为 contentViewController")
    }
    guard s.inspector.frame.height >= content.bounds.height - 2,
        s.inspector.frame.width >= 252
    else {
        throw InkError("顶天立地右侧检查器布局异常 inspector=\(s.inspector.frame) content=\(content.bounds)")
    }
    if #available(macOS 14.0, *) {
        let toolbarItems = s.window.toolbar?.items ?? []
        guard let sepIdx = toolbarItems.firstIndex(where: { $0.itemIdentifier == .inspectorTrackingSeparator }) else {
            throw InkError("工具栏缺少 .inspectorTrackingSeparator")
        }
        let expectedLeftIDs = ["gallery", "undo", "redo", "save", "export", "inspector"]
        for id in expectedLeftIDs {
            guard let idx = toolbarItems.firstIndex(where: { $0.itemIdentifier.rawValue == id }), idx < sepIdx else {
                throw InkError("工具栏按钮 \(id) 未位于 .inspectorTrackingSeparator 左侧: items=\(toolbarItems.map(\.itemIdentifier.rawValue))")
            }
        }
        let inspectorInWin = s.inspector.convert(s.inspector.bounds, to: nil)
        if let titlebarContainer = s.window.contentView?.superview {
            let toolbarButtons = collectAllViews(in: titlebarContainer, as: NSButton.self)
            for btn in toolbarButtons {
                let winRect = btn.convert(btn.bounds, to: nil)
                if winRect.minY >= s.window.frame.height - 60 && winRect.width > 12 && winRect.height > 12 {
                    if btn.isDescendant(of: s.inspector) { continue }
                    guard winRect.maxX <= inspectorInWin.minX + 2 else {
                        throw InkError("工具栏按钮悬浮在右侧检查器之上: btn=\(winRect) inspectorMinX=\(inspectorInWin.minX)")
                    }
                }
            }
        }
    }

    // Verify Detached Left colorPill & Concentric rail
    guard s.stage.frame.contains(s.root.rail.frame),
        s.root.rail.frame.width == 44,
        s.root.rail.cornerRadiusOverride == 22,
        s.root.colorPill.frame.size == CGSize(width: 44, height: 44),
        s.root.colorPill.cornerRadiusOverride == 22,
        abs(s.root.colorPill.frame.midX - s.root.rail.frame.midX) <= 0.5,
        abs(s.root.colorPill.frame.minY - (s.root.rail.frame.maxY + 10)) <= 0.5,
        !s.root.colorPill.frame.intersects(s.root.rail.frame),
        !s.root.colorPill.frame.intersects(s.root.options.frame),
        (s.stage.statusHUD.isHidden || !s.root.colorPill.frame.intersects(s.stage.statusHUD.frame))
    else {
        throw InkError("左侧工具胶囊或独立颜色胶囊布局异常 rail=\(s.root.rail.frame) colorPill=\(s.root.colorPill.frame) opt=\(s.root.options.frame) status=\(s.stage.statusHUD.frame)")
    }
    for (tool, btn) in s.root.toolButtons {
        let expectedR = min(btn.bounds.width, btn.bounds.height) * 0.5
        guard abs((btn.layer?.cornerRadius ?? -1) - expectedR) < 0.5, (btn.layer?.borderWidth ?? -1) == 0 else {
            throw InkError("工具按钮非同心圆或存在边框 (\(tool.title)) r=\(btn.layer?.cornerRadius ?? -1) expected=\(expectedR) bw=\(btn.layer?.borderWidth ?? -1)")
        }
    }

    // Verify clean orientationHUD: hidden at 0°, visible with non-"0°" text when rotated
    s.stage.resetViewOrientation()
    pump(0.03)
    guard s.stage.orientationHUD.isHidden else {
        throw InkError("0° 旋转时 orientationHUD 应隐藏，实际可见: \(s.stage.orientationResetBtn.title)")
    }
    s.stage.rotateBy(.pi / 12)
    pump(0.03)
    guard !s.stage.orientationHUD.isHidden,
        s.stage.orientationResetBtn.title != "0°",
        s.stage.orientationResetBtn.title.contains("15°")
    else {
        throw InkError("旋转 15° 后 orientationHUD 未正确显示: hidden=\(s.stage.orientationHUD.isHidden) title=\(s.stage.orientationResetBtn.title)")
    }
    s.stage.setScreenRotation(0.009)
    pump(0.03)
    guard !s.stage.orientationHUD.isHidden,
        s.stage.orientationResetBtn.title != "0°",
        s.stage.orientationResetBtn.title.contains("0.5°")
    else {
        throw InkError("微角旋转 (~0.5°) orientationHUD 格式错误: hidden=\(s.stage.orientationHUD.isHidden) title=\(s.stage.orientationResetBtn.title)")
    }
    s.stage.resetViewOrientation()
    pump(0.03)
    guard s.stage.orientationHUD.isHidden else {
        throw InkError("重置旋转后 orientationHUD 未重新隐藏")
    }

    // Verify content-hugging & horizontally centered bottom options pill on .picker and .lasso, plus non-truncation of ToolBadgeView
    for centeredTool in [Tool.picker, .lasso] {
        s.use(centeredTool)
        s.root.layoutSubtreeIfNeeded()
        pump(0.04)
        let availW = s.root.availableOptionsWidth
        let expectedMidX = s.stage.viewport.midX
        let optF = s.root.options.frame
        guard optF.minY > s.root.bounds.height - 70,
            optF.height == 40,
            s.root.options.cornerRadiusOverride == 20,
            optF.width < availW - 80,
            abs(optF.midX - expectedMidX) <= 4.0,
            let badge = s.root.optionItems.first as? ToolBadgeView,
            badge.titleLabel.frame.width >= ceil(badge.titleLabel.fittingSize.width) - 0.5,
            let lastItem = s.root.optionItems.last,
            lastItem.frame.maxX <= s.root.options.bounds.width
        else {
            throw InkError("\(centeredTool.title) 底部选项胶囊布局或标签截断异常: frame=\(optF) availW=\(availW) expectedMidX=\(expectedMidX)")
        }
    }
    s.use(.brush)
    print("PASS: Full-height split inspector, tracking toolbar, detached colorPill, concentric rail, orientationHUD 0° hide, and centered bottom options pill (.picker/.lasso)")

    s.engine.replace(.blank(3000, 4000))
    s.choose(.nineteen)
    s.engine.savedRevision = s.engine.doc.revision
    s.stateChanged()
    guard s.stage.metal.currentDrawable != nil, s.inspector.rows.count == 2 else { throw InkError("窗口画布或图层面板未就绪") }
    s.use(.smudge)
    guard s.settings.axisLock else { throw InkError("双轴应默认锁定") }
    s.use(.brush)
    s.stage.metal.draw()
    pump(0.25)

    func resizeInspector(by delta: CGFloat) {
        let split = s.splitController
        split.moveDivider(to: split.dividerPosition - delta)
        pump(0.07)
    }
    let initialSide = s.inspector.frame.width
    let originalWindow = s.window.frame
    s.stage.setPixelZoom(1.5)
    let centerBeforeDrag = s.stage.docPoint(s.stage.viewport.center)
    resizeInspector(by: 72)
    guard abs(s.inspector.frame.width - (initialSide + 72)) < 4,
        s.stage.docPoint(s.stage.viewport.center).distance(centerBeforeDrag) < 0.5,
        s.window.frame == originalWindow
    else { throw InkError("拖动分隔线未加宽检查器或改变了画布中心：\(initialSide) → \(s.inspector.frame.width)") }
    resizeInspector(by: -36)
    let side = s.inspector.frame.width
    guard abs(side - (initialSide + 36)) < 4 else {
        throw InkError("向右拖动分隔线未缩窄检查器：\(side)")
    }
    s.stage.fit()
    let expandedWidth = s.root.frame.width
    let fullWidth = s.splitController.splitView.bounds.width
    s.toggleInspector()
    var observedIntermediateWidth = false
    for _ in 0..<6 {
        pump(0.025)
        let width = s.root.layer?.presentation()?.frame.width ?? s.root.frame.width
        if width > expandedWidth + 2 && width < fullWidth - 2 {
            observedIntermediateWidth = true
        }
    }
    pump(0.20)
    guard NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || expandedWidth >= fullWidth - 2 || observedIntermediateWidth else {
        throw InkError("未观察到检查器折叠时的中间动画帧")
    }
    guard s.inspectorItem.isCollapsed, !s.inspectorShown,
        s.inspector.isHiddenOrHasHiddenAncestor || s.inspector.visibleRect.width < 2,
        abs(s.stage.viewport.width - fullWidth) < 2, s.window.frame == originalWindow
    else {
        throw InkError("检查器隐藏未释放画布空间: collapsed=\(s.inspectorItem.isCollapsed) visible=\(s.inspector.visibleRect) stageW=\(s.stage.frame.width)")
    }
    // Verify bottom options pill re-centers when inspector is collapsed
    s.use(.picker)
    s.root.layoutSubtreeIfNeeded()
    pump(0.04)
    let collapsedExpectedMidX = s.stage.viewport.midX
    guard abs(s.root.options.frame.midX - collapsedExpectedMidX) <= 4.0 else {
        throw InkError("检查器折叠后底部选项胶囊未重新居中: \(s.root.options.frame) vs expectedMidX=\(collapsedExpectedMidX)")
    }
    s.use(.brush)
    s.toggleInspector()
    pump(0.34)
    guard !s.inspectorItem.isCollapsed, s.inspectorShown, !s.inspector.isHiddenOrHasHiddenAncestor,
        abs(s.inspector.frame.width - side) < 3, s.window.frame == originalWindow
    else {
        throw InkError("检查器宽度未恢复: before=\(side) after=\(s.inspector.frame.width) collapsed=\(s.inspectorItem.isCollapsed)")
    }
    print("PASS: Inspector divider drag, native collapse animation, and restored width")

    // GPU view-level Canvas Flip & Rotation around viewport center
    s.use(.brush)
    s.choose(.hard)
    s.settings.color = InkColor(hex: 0x112233)
    s.settings.opacity = 1.0
    s.stage.setPixelZoom(2.0)
    s.stage.offset.x += 180
    s.stage.offset.y -= 140
    s.stage.redraw()
    pump(0.04)

    let vpCenter = s.stage.viewport.center
    let beforeDocCenter = s.stage.docPoint(vpCenter)
    let testDocP = CGPoint(x: beforeDocCenter.x + 120, y: beforeDocCenter.y)
    let beforeViewP = s.stage.viewPoint(testDocP)
    let beforePixels = s.engine.mergedPixels()
    let beforeUndoCount = s.engine.past.count

    s.stage.flipHorizontal()
    guard s.stage.flippedH else { throw InkError("水平翻转标志未更新") }
    guard s.stage.docPoint(vpCenter).distance(beforeDocCenter) < 0.5 else {
        throw InkError("水平翻转未锚定视口中心: \(s.stage.docPoint(vpCenter)) vs \(beforeDocCenter)")
    }
    let afterViewP = s.stage.viewPoint(testDocP)
    guard abs((afterViewP.x - vpCenter.x) + (beforeViewP.x - vpCenter.x)) < 0.5,
        abs(afterViewP.y - beforeViewP.y) < 0.5
    else { throw InkError("水平翻转镜像点坐标不对称: \(beforeViewP) -> \(afterViewP)") }
    guard s.engine.mergedPixels() == beforePixels, s.engine.past.count == beforeUndoCount else {
        throw InkError("视图级水平翻转不应修改像素或历史栈")
    }

    s.stage.rotateBy(.pi / 6)
    guard s.stage.docPoint(vpCenter).distance(beforeDocCenter) < 0.5 else {
        throw InkError("翻转+旋转未锚定视口中心: \(s.stage.docPoint(vpCenter)) vs \(beforeDocCenter)")
    }
    let roundTripView = CGPoint(x: vpCenter.x + 75, y: vpCenter.y - 40)
    guard s.stage.viewPoint(s.stage.docPoint(roundTripView)).distance(roundTripView) < 1e-3 else {
        throw InkError("viewPoint/docPoint 往返误差超标")
    }
    s.stage.metal.draw()
    guard s.stage.metal.currentDrawable != nil else { throw InkError("翻转旋转后 Metal drawable 不可用") }

    // Draw stroke near viewport center while flipped & rotated and verify pixels land at docPoint
    let strokeViewPt = CGPoint(x: vpCenter.x + 30, y: vpCenter.y - 20)
    let expectedDocPt = s.stage.docPoint(strokeViewPt)
    let strokeWinPt = s.stage.input.convert(strokeViewPt, to: nil)
    for (idx, kind, dx, dy) in [
        (200, NSEvent.EventType.leftMouseDown, CGFloat(0), CGFloat(0)),
        (201, NSEvent.EventType.leftMouseDragged, CGFloat(3), CGFloat(2)),
        (202, NSEvent.EventType.leftMouseUp, CGFloat(5), CGFloat(3)),
    ] {
        let ev = NSEvent.mouseEvent(
            with: kind, location: CGPoint(x: strokeWinPt.x + dx, y: strokeWinPt.y + dy), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: s.window.windowNumber, context: nil,
            eventNumber: idx, clickCount: 1, pressure: 1)!
        s.window.sendEvent(ev)
    }
    pump(0.12)
    s.engine.gpu.sync()
    let dxInt = clamp(Int(expectedDocPt.x.rounded()), 0, s.engine.doc.width - 1)
    let dyInt = clamp(Int(expectedDocPt.y.rounded()), 0, s.engine.doc.height - 1)
    let tileKey = TileKey(x: dxInt / tileSide, y: dyInt / tileSide)
    guard let paintedTex = s.engine.doc.layers[s.engine.doc.active]?.tiles[tileKey] else {
        throw InkError("翻转旋转下笔画未落入目标瓦片 \(tileKey)")
    }
    var pxBytes = [UInt8](repeating: 0, count: 4)
    paintedTex.getBytes(
        &pxBytes, bytesPerRow: 4, from: MTLRegionMake2D(dxInt % tileSide, dyInt % tileSide, 1, 1), mipmapLevel: 0)
    guard pxBytes[3] > 200 else {
        throw InkError("翻转旋转下笔画未命中期望文档坐标 \(expectedDocPt) alpha=\(pxBytes[3])")
    }
    s.engine.undo()

    s.stage.resetViewOrientation()
    guard !s.stage.flippedH, !s.stage.flippedV, abs(s.stage.rotation) < 1e-5,
        s.stage.docPoint(vpCenter).distance(beforeDocCenter) < 0.5
    else { throw InkError("重置视图方向失败或未保持视口中心") }

    let rotationRevision = s.engine.doc.revision
    let rotationUndoCount = s.engine.past.count
    let input = s.stage.input
    func viewKey(_ type: NSEvent.EventType, _ characters: String, _ code: UInt16,
                 modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: s.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: code)!
    }
    func rotationMouse(_ type: NSEvent.EventType, angle: CGFloat) -> NSEvent {
        let point = CGPoint(x: vpCenter.x + 100 * cos(angle), y: vpCenter.y + 100 * sin(angle))
        return NSEvent.mouseEvent(
            with: type, location: input.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: s.window.windowNumber,
            context: nil, eventNumber: 204, clickCount: 1, pressure: 1)!
    }
    input.keyDown(with: viewKey(.keyDown, "r", 15))
    input.mouseDown(with: rotationMouse(.leftMouseDown, angle: 0))
    input.mouseDragged(with: rotationMouse(.leftMouseDragged, angle: 0.371))
    guard abs(s.stage.screenRotation - 0.371) < 0.002,
        s.stage.docPoint(vpCenter).distance(beforeDocCenter) < 0.5
    else { throw InkError("按住 R 拖动未连续旋转或未保持视口中心") }
    input.keyUp(with: viewKey(.keyUp, "r", 15))
    input.mouseDragged(with: rotationMouse(.leftMouseDragged, angle: 0.8))
    input.mouseUp(with: rotationMouse(.leftMouseUp, angle: 0.8))
    guard abs(s.stage.screenRotation - 0.371) < 0.002, s.tool == .brush,
        s.engine.doc.revision == rotationRevision, s.engine.past.count == rotationUndoCount
    else { throw InkError("松开 R 后仍在旋转，或旋转影响了画笔与文档") }
    input.keyDown(with: viewKey(.keyDown, "r", 15))
    input.mouseDown(with: rotationMouse(.leftMouseDown, angle: 0.1))
    input.mouseDragged(with: rotationMouse(.leftMouseDragged, angle: 0.5))
    input.keyDown(with: viewKey(.keyDown, "\u{1b}", 53))
    input.mouseUp(with: rotationMouse(.leftMouseUp, angle: 0.5))
    input.keyUp(with: viewKey(.keyUp, "r", 15))
    guard abs(s.stage.screenRotation - 0.371) < 0.002 else { throw InkError("Escape 未还原本次旋转") }
    input.keyDown(with: viewKey(.keyDown, "\\", 42))
    guard abs(s.stage.screenRotation) < 1e-5 else { throw InkError("反斜杠键未回正画布") }
    input.keyDown(with: viewKey(.keyDown, "s", 1))
    guard s.tool == .smudge else { throw InkError("S 未切换到涂抹") }
    s.use(.brush)
    print("PASS: Hold R for continuous view rotation, release to resume drawing, Escape and reset")

    let originalHardness = s.settings.profile.hardness
    let originalSize = s.settings.size
    s.settings.profile.hardness = 1
    input.keyDown(with: viewKey(.keyDown, "{", 33, modifiers: .shift))
    input.keyDown(with: viewKey(.keyDown, "【", 33, modifiers: .shift, repeated: true))
    guard abs(s.settings.profile.hardness - 0.90) < 0.001, s.settings.size == originalSize else {
        throw InkError("Shift+[ 未逐次降低硬度，或意外改变了笔尖大小")
    }
    input.keyDown(with: viewKey(.keyDown, "}", 30, modifiers: .shift))
    input.keyDown(with: viewKey(.keyDown, "】", 30, modifiers: .shift))
    input.keyDown(with: viewKey(.keyDown, "}", 30, modifiers: .shift))
    guard s.settings.profile.hardness == 1 else { throw InkError("Shift+] 未将硬度限制在 100%") }
    input.keyDown(with: viewKey(.keyDown, "【", 33))
    guard s.settings.size < originalSize, s.settings.profile.hardness == 1 else {
        throw InkError("单按 [ 未独立缩小笔尖")
    }
    s.settings.size = 3
    input.keyDown(with: viewKey(.keyDown, "】", 30))
    let smallStep = s.settings.size - 3
    input.keyDown(with: viewKey(.keyDown, "[", 33))
    guard smallStep > 0, smallStep < 1, abs(s.settings.size - 3) < 0.0001 else {
        throw InkError("小笔尖的步进应低于一像素且往返可逆")
    }
    for _ in 0..<8 { input.keyDown(with: viewKey(.keyDown, "]", 30)) }
    guard abs(s.settings.size - 6) < 0.0001 else { throw InkError("增大笔尖八次应使直径翻倍") }
    s.settings.size = 300
    input.keyDown(with: viewKey(.keyDown, "]", 30))
    guard abs((s.settings.size - 300) / smallStep - 100) < 0.0001 else {
        throw InkError("大笔尖应以同一比例迈出更大的步进")
    }
    s.settings.size = originalSize
    s.settings.profile.hardness = 0.03
    input.keyDown(with: viewKey(.keyDown, "{", 33, modifiers: .shift))
    guard s.settings.profile.hardness == 0 else { throw InkError("Shift+[ 未将硬度限制在 0%") }
    s.use(.willow)
    input.keyDown(with: viewKey(.keyDown, "}", 30, modifiers: .shift))
    guard s.tool == .willow, s.settings.profile.hardness == 0 else {
        throw InkError("硬度快捷键不应改变柳叶笔或切换工具")
    }
    s.use(.brush)
    s.settings.profile.hardness = originalHardness
    print("PASS: Brush hardness shortcuts repeat, clamp, and preserve size and Willow")

    s.stage.fit()
    s.choose(.nineteen)
    s.engine.savedRevision = s.engine.doc.revision
    s.stateChanged()
    print("PASS: GPU viewport flip/rotation around viewport center, stroke mapping, and reset")
    for appearanceName in [
        NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ] {
        let appearance = NSAppearance(named: appearanceName)!
        var observedPanel: CGFloat = 0
        var observedCard: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            func contrast(_ fg: NSColor, on bgColor: NSColor) -> CGFloat {
                let bg = bgColor.usingColorSpace(.sRGB)!
                let fgSRGB = fg.usingColorSpace(.sRGB)!
                func light(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
                    func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
                }
                let alpha = fgSRGB.alphaComponent
                let back = light(bg.redComponent, bg.greenComponent, bg.blueComponent)
                let front = light(
                    fgSRGB.redComponent * alpha + bg.redComponent * (1 - alpha),
                    fgSRGB.greenComponent * alpha + bg.greenComponent * (1 - alpha),
                    fgSRGB.blueComponent * alpha + bg.blueComponent * (1 - alpha))
                return (max(back, front) + 0.05) / (min(back, front) + 0.05)
            }
            observedPanel = contrast(Theme.secondary, on: Theme.panel)
            observedCard = contrast(Theme.secondary, on: Theme.card)
            print(String(format: "%@ secondary contrast: panel=%.2f:1 card=%.2f:1", appearanceName.rawValue, observedPanel, observedCard))
        }
        if observedPanel < 4.5 || observedCard < 4.5 {
            throw InkError("次要文字对比度低于 4.5:1 (panel=\(observedPanel), card=\(observedCard))")
        }
    }

    // Verify the bottom options layout at both regular and compact window sizes.
    func assertStudioLayout(size targetSize: CGSize, label: String, isCompactWindow: Bool) throws {
        s.window.setFrame(CGRect(origin: s.window.frame.origin, size: targetSize), display: true)
        s.window.layoutIfNeeded()
        for (tool, unlockSmudge) in [
            (Tool.brush, false), (Tool.smudge, true), (Tool.wand, false), (Tool.picker, false), (Tool.lasso, false),
            (Tool.willow, false), (Tool.eraser, false),
        ] {
            s.use(tool)
            if unlockSmudge {
                s.settings.axisLock = false
                s.root.updateOptions()
            }
            s.root.layoutSubtreeIfNeeded()
            pump(0.05)

            let optF = s.root.options.frame
            let zoomF = s.root.convert(s.stage.zoomHUD.bounds, from: s.stage.zoomHUD)
            let statusF = s.root.convert(s.stage.statusHUD.bounds, from: s.stage.statusHUD)
            let railF = s.root.rail.frame
            let colorF = s.root.colorPill.frame
            let optInContent = content.convert(s.root.options.bounds, from: s.root.options)
            let inspInContent = content.convert(s.inspector.bounds, from: s.inspector)

            guard let last = s.root.optionItems.last, let controls = last.superview,
                last.frame.maxX <= controls.bounds.width,
                s.inspector.frame.width >= 251,
                s.inspector.frame.height >= content.bounds.height - 2,
                s.stage.viewport.width > 400,
                s.stage.frame.contains(railF),
                s.stage.frame.contains(colorF),
                !railF.intersects(optF),
                !colorF.intersects(railF),
                !colorF.intersects(optF),
                (s.stage.statusHUD.isHidden || !colorF.intersects(statusF)),
                !optInContent.intersects(inspInContent),
                !optF.intersects(zoomF),
                (s.stage.statusHUD.isHidden || !statusF.intersects(optF)),
                (s.stage.statusHUD.isHidden || !statusF.intersects(zoomF)),
                optF.minY > s.root.bounds.height - 70,
                optF.height == 40,
                s.root.options.cornerRadiusOverride == 20,
                zoomF.height == 40,
                s.stage.zoomHUD.pill.cornerRadiusOverride == 20,
                abs(optF.minY - zoomF.minY) <= 0.5
            else {
                throw InkError("\(label) 窗口控件越界或底部胶囊重叠 (\(tool.title)) last=\(String(describing: s.root.optionItems.last?.frame)) opt=\(optF) zoom=\(zoomF) status=\(statusF)(hidden=\(s.stage.statusHUD.isHidden)) insp=\(s.inspector.frame) rail=\(railF) color=\(colorF)")
            }

            if !isCompactWindow {
                guard !s.stage.isCompactZoomHUD,
                    zoomF.width > 60,
                    !s.stage.statusHUD.isHidden,
                    statusF.height == 40,
                    s.stage.statusHUD.pill.cornerRadiusOverride == 20,
                    abs(optF.minY - statusF.minY) <= 0.5
                else {
                    throw InkError("\(label) 常规宽度底部三胶囊统一规格异常 (\(tool.title)) compactZoom=\(s.stage.isCompactZoomHUD) zoom=\(zoomF) status=\(statusF)(hidden=\(s.stage.statusHUD.isHidden)) opt=\(optF)")
                }
                if tool == .picker || tool == .lasso {
                    let availW = s.root.availableOptionsWidth
                    let expectedMidX = s.stage.viewport.midX
                    guard optF.width < availW - 80,
                        abs(optF.midX - expectedMidX) <= 4.0,
                        let badge = s.root.optionItems.first as? ToolBadgeView,
                        badge.titleLabel.frame.width >= ceil(badge.titleLabel.fittingSize.width) - 0.5
                    else {
                        throw InkError("\(label) \(tool.title) 底部选项胶囊未居中或标题截断: opt=\(optF) availW=\(availW)")
                    }
                }
            } else if tool == .brush || tool == .smudge || tool == .wand || tool == .eraser {
                if s.stage.isCompactZoomHUD {
                    guard s.stage.statusHUD.isHidden, s.stage.zoomHUD.frame.size == CGSize(width: 40, height: 40) else {
                        throw InkError("\(label) 紧凑底栏缩放控件布局异常 (\(tool.title))")
                    }
                }
                for metric in collectAllViews(in: s.root.options, as: Metric.self) {
                    guard metric.label.frame.width >= ceil(metric.label.fittingSize.width) - 0.5,
                        metric.field.frame.width >= ceil(metric.field.fittingSize.width) - 0.5
                    else {
                        throw InkError("\(label) 紧凑窗口下 Metric 标签或数值截断 (\(tool.title) / \(metric.label.stringValue) = \(metric.field.stringValue)): label=\(metric.label.frame) fit=\(metric.label.fittingSize) field=\(metric.field.frame) fit=\(metric.field.fittingSize)")
                    }
                }
            }
        }
        s.settings.axisLock = true
        s.use(.brush)
    }
    func assertCompactLayout() throws {
        let savedSize = s.window.frame.size
        try assertStudioLayout(size: CGSize(width: 1376, height: 910), label: "1376×910", isCompactWindow: false)
        try assertStudioLayout(size: CGSize(width: 850, height: 650), label: "850×650", isCompactWindow: true)
        s.splitController.splitView.setPosition(440, ofDividerAt: 0)
        s.stage.rotateBy(.pi / 12)
        pump(0.05)
        guard let scroll = collectAllViews(in: s.root.options, as: NSScrollView.self).first,
            scroll.hasHorizontalScroller, let last = s.root.optionItems.last
        else { throw InkError("极窄底栏未提供滚动") }
        last.scrollToVisible(last.bounds)
        guard scroll.documentVisibleRect.maxX >= last.frame.maxX else {
            throw InkError("极窄底栏的右侧控件无法滚动到可见区域")
        }
        s.stage.resetViewOrientation()
        s.splitController.splitView.setPosition(s.window.frame.width - 290, ofDividerAt: 0)
        s.window.setFrame(CGRect(origin: s.window.frame.origin, size: savedSize), display: true)
        s.stage.fit()
        pump(0.1)
    }

    let captureDir: URL?
    if #available(macOS 14.4, *), let arg = CommandLine.arguments.firstIndex(of: "--capture-window"),
        arg + 1 < CommandLine.arguments.count
    {
        let rawURL = URL(fileURLWithPath: CommandLine.arguments[arg + 1])
        let dir = rawURL.pathExtension.lowercased() == "png" ? rawURL.deletingLastPathComponent() : rawURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        captureDir = dir
    } else {
        captureDir = nil
    }

    if #available(macOS 14.4, *), let dir = captureDir {
        makeBrushProof(s)
        s.stage.input.mouseExited(with: NSEvent())
        s.window.orderFrontRegardless()
        pump(0.25)
        func capture(_ filename: String, _ appearance: NSAppearance.Name) throws {
            let switched = s.window.appearance?.name != appearance
            s.window.appearance = NSAppearance(named: appearance)
            s.window.makeKeyAndOrderFront(nil)
            s.root.needsLayout = true
            s.root.layoutSubtreeIfNeeded()
            CATransaction.flush()
            s.window.displayIfNeeded()
            s.stage.redraw()
            s.stage.metal.draw()
            pump(switched ? 0.65 : 0.22)
            var done = false
            var problem: Error?
            let u = dir.appendingPathComponent(filename)
            Task { @MainActor in
                defer { done = true }
                var lastErr: Error?
                for attempt in 0..<3 {
                    do {
                        let own = try await SCShareableContent.currentProcess
                        guard let win = own.windows.first(where: { $0.windowID == CGWindowID(s.window.windowNumber) }) else {
                            throw InkError("找不到测试窗口")
                        }
                        let filter = SCContentFilter(desktopIndependentWindow: win)
                        let config = SCStreamConfiguration()
                        config.width = Int(s.window.frame.width)
                        config.height = Int(s.window.frame.height)
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        try PaintingFile.png(img, to: u)
                        lastErr = nil
                        break
                    } catch {
                        lastErr = error
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                        }
                    }
                }
                problem = lastErr
            }
            let deadline = Date(timeIntervalSinceNow: 10)
            while !done && Date() < deadline { pump(0.04) }
            if let problem { throw problem }
            if !done { throw InkError("窗口截图等待超时") }
        }

        // Capture all Dark Mode scenarios sequentially first (avoids Liquid Glass appearance crossfade artifacts)
        s.use(.brush)
        s.inspector.selectTab(0)
        s.inspector.picker.setMode(.wheel)
        s.stage.resetViewOrientation()
        s.stage.fit()
        pump(0.06)
        try capture("studio-dark-brush.png", .darkAqua)

        s.use(.smudge)
        s.settings.axisLock = false
        s.root.updateOptions()
        try capture("studio-dark-smudge.png", .darkAqua)
        s.settings.axisLock = true

        // 2. Studio Dark Eyedropper (.picker)
        s.use(.picker)
        s.root.layoutSubtreeIfNeeded()
        pump(0.06)
        try capture("studio-dark-picker.png", .darkAqua)

        // 3. Studio Dark Lasso (.lasso) with active selection to verify badge + hint + 反选/取消 buttons
        let lassoMask = PixelMask.lasso(
            [CGPoint(x: 900, y: 1200), CGPoint(x: 1950, y: 1150), CGPoint(x: 2050, y: 2300), CGPoint(x: 980, y: 2350)],
            s.engine.doc.width, s.engine.doc.height
        )
        s.engine.setSelection(lassoMask)
        s.use(.lasso)
        s.root.layoutSubtreeIfNeeded()
        pump(0.06)
        try capture("studio-dark-lasso.png", .darkAqua)
        s.engine.setSelection(nil)

        // 4. Studio Dark Collapsed Sidebar (options re-centered)
        s.use(.brush)
        s.toggleInspector()
        pump(0.32)
        s.root.layoutSubtreeIfNeeded()
        s.stage.fit()
        pump(0.06)
        try capture("studio-dark-collapsed.png", .darkAqua)
        s.toggleInspector()
        pump(0.32)
        s.root.layoutSubtreeIfNeeded()
        s.stage.fit()
        pump(0.06)

        // 5. Studio Brush Params & Color Sliders
        s.inspector.selectTab(1)
        pump(0.08)
        s.inspector.brushScroll.contentView.scroll(to: .zero)
        s.inspector.brushScroll.reflectScrolledClipView(s.inspector.brushScroll.contentView)
        pump(0.05)
        try capture("studio-dark-brush-params.png", .darkAqua)

        s.inspector.selectTab(0)
        s.inspector.picker.setMode(.lab)
        pump(0.08)
        try capture("studio-dark-color-sliders.png", .darkAqua)

        // 6. Studio Light Brush (with settled Liquid Glass transition)
        s.inspector.picker.setMode(.wheel)
        s.use(.brush)
        s.stage.fit()
        pump(0.06)
        try capture("studio-light-brush.png", .aqua)

        // 7. Compact 850x650 Studio
        try assertCompactLayout()
        s.window.setFrame(CGRect(origin: s.window.frame.origin, size: CGSize(width: 850, height: 650)), display: true)
        s.inspector.picker.setMode(.wheel)
        s.use(.brush)
        s.root.updateOptions()
        s.stage.fit()
        pump(0.1)
        guard let last = s.root.optionItems.last, last.frame.maxX <= s.root.options.bounds.width,
            s.inspector.frame.width >= 251, s.stage.viewport.width > 400
        else { throw InkError("紧凑窗口控件越界") }
        for metric in collectAllViews(in: s.root.options, as: Metric.self) {
            guard metric.label.frame.width >= ceil(metric.label.fittingSize.width) - 0.5,
                metric.field.frame.width >= ceil(metric.field.fittingSize.width) - 0.5
            else {
                throw InkError("紧凑窗口下 Metric 标签或数值截断 (\(metric.label.stringValue) = \(metric.field.stringValue)): label=\(metric.label.frame) fit=\(metric.label.fittingSize) field=\(metric.field.frame) fit=\(metric.field.fittingSize)")
            }
        }
        try capture("studio-compact.png", .darkAqua)
        print("PASS: 9 Studio captures (dark/light brush, smudge, picker, lasso, collapsed, brush-params, color-sliders, compact); 850 × 650 layout")
    } else {
        try assertCompactLayout()
    }
    s.window.orderOut(nil)
    try verifyZoomScrubAndPerformance(gpu)
    try verifyVaultTouchIDFirst(pump: pump)
    try verifyGalleryWindow(gpu, pump: pump, captureDir: captureDir)
    print("PASS: native window, canvas event routing, brush picker, undo, panels, Vault Touch ID-first, Gallery, NewCanvasSheet and Metal drawable")
}

private func verifyVaultTouchIDFirst(pump: (TimeInterval) -> Void) throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-vault-bio-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let vault = VaultManager(directory: tempDir)
    try vault.setPassword("inkstone-bio-pass", enableTouchID: true)
    try vault.setTouchIDEnabled(true)

    let hostWin = NSWindow(
        contentRect: CGRect(x: 100, y: 100, width: 360, height: 220),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    hostWin.orderFront(nil)
    pump(0.05)
    defer {
        hostWin.orderOut(nil)
        hostWin.close()
    }

    func collectAll<T: NSView>(in root: NSView, as type: T.Type) -> [T] {
        var found: [T] = []
        if let m = root as? T { found.append(m) }
        for sub in root.subviews { found.append(contentsOf: collectAll(in: sub, as: type)) }
        return found
    }

    // 1. .succeeded -> unlocks immediately with ZERO NSAlert sheet opened
    var evalCount = 0
    var succeededResult: Bool?
    vault.biometricEvaluator = { _, cb in
        evalCount += 1
        cb(.succeeded)
    }
    vault.promptUnlock(title: "解锁测试画稿", over: hostWin) { ok in
        succeededResult = ok
    }
    pump(0.05)
    guard evalCount == 1, succeededResult == true, hostWin.attachedSheet == nil else {
        throw InkError("Touch ID .succeeded 验证失败: calls=\(evalCount) result=\(String(describing: succeededResult)) sheet=\(String(describing: hostWin.attachedSheet))")
    }

    // 2. .cancelled -> returns false immediately with ZERO fallback password sheet
    var cancelledResult: Bool?
    vault.biometricEvaluator = { _, cb in
        evalCount += 1
        cb(.cancelled)
    }
    vault.promptUnlock(title: "解锁测试画稿", over: hostWin) { ok in
        cancelledResult = ok
    }
    pump(0.05)
    guard evalCount == 2, cancelledResult == false, hostWin.attachedSheet == nil else {
        throw InkError("Touch ID .cancelled 不应弹出密码回退框: calls=\(evalCount) result=\(String(describing: cancelledResult)) sheet=\(String(describing: hostWin.attachedSheet))")
    }

    // 3. .fallback("test") -> runs biometricEvaluator first, then opens password fallback sheet with notice, and cancels cleanly
    var fallbackCancelResult: Bool?
    vault.biometricEvaluator = { _, cb in
        evalCount += 1
        cb(.fallback("test"))
    }
    vault.promptUnlock(title: "解锁测试画稿", over: hostWin) { ok in
        fallbackCancelResult = ok
    }
    pump(0.1)
    guard evalCount == 3, let fallbackSheet = hostWin.attachedSheet, let sheetContent = fallbackSheet.contentView else {
        throw InkError("Touch ID .fallback(\"test\") 未弹出密码回退表单: calls=\(evalCount) sheet=\(String(describing: hostWin.attachedSheet))")
    }
    let labels = collectAll(in: sheetContent, as: NSTextField.self).map(\.stringValue)
    guard labels.contains(where: { $0.contains("未能通过") && $0.contains("请输入密码") }) else {
        throw InkError("Touch ID .fallback 表单缺少初始提示文案: \(labels)")
    }
    guard let cancelBtn = collectAll(in: sheetContent, as: NSButton.self).first(where: { $0.title == "取消" }) else {
        throw InkError("Touch ID .fallback 表单缺少取消按钮")
    }
    cancelBtn.performClick(nil)
    pump(0.1)
    guard hostWin.attachedSheet == nil, fallbackCancelResult == false else {
        throw InkError("Touch ID .fallback 取消后未干净关闭: sheet=\(String(describing: hostWin.attachedSheet)) result=\(String(describing: fallbackCancelResult))")
    }

    // 4. .fallback(nil) -> enters valid password and unlocks cleanly
    var fallbackUnlockResult: Bool?
    vault.biometricEvaluator = { _, cb in
        evalCount += 1
        cb(.fallback(nil))
    }
    vault.promptUnlock(title: "解锁测试画稿", over: hostWin) { ok in
        fallbackUnlockResult = ok
    }
    pump(0.1)
    guard evalCount == 4, let unlockSheet = hostWin.attachedSheet, let unlockContent = unlockSheet.contentView,
        let pwdField = collectAll(in: unlockContent, as: NSSecureTextField.self).first,
        let unlockBtn = collectAll(in: unlockContent, as: NSButton.self).first(where: { $0.title == "解锁" })
    else {
        throw InkError("Touch ID .fallback(nil) 未打开密码输入框")
    }
    pwdField.stringValue = "inkstone-bio-pass"
    unlockBtn.performClick(nil)
    pump(0.1)
    guard hostWin.attachedSheet == nil, fallbackUnlockResult == true else {
        throw InkError("Touch ID .fallback 密码解锁失败: sheet=\(String(describing: hostWin.attachedSheet)) result=\(String(describing: fallbackUnlockResult))")
    }

    print("PASS: VaultManager Touch ID-first unlock (.succeeded / .cancelled / .fallback cancel & password unlock)")
}

private func verifyGalleryWindow(_ gpu: GPU, pump: (TimeInterval) -> Void, captureDir: URL?) throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-gallery-win-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let lib = ProjectLibrary(directory: tempDir)

    func makePainted(_ w: Int, _ h: Int, _ hex: Int) -> Painting {
        let e = Engine(gpu, width: w, height: h)
        e.replace(.blank(w, h, paper: true, colorSpace: .displayP3, dpi: 300))
        var s = BrushSettings()
        s.brush = .hard
        s.color = InkColor(hex: hex)
        _ = e.beginStroke(s, .brush)
        e.paint([Dab(shape: V4(Float(w) * 0.5, Float(h) * 0.5, Float(min(w, h)) * 0.25, 1), dynamics: V4(0, 1, 1, 1))])
        e.endStroke()
        return e.doc
    }

    _ = try lib.createProject(title: "海景写生", painting: makePainted(256, 192, 0x2B7A78), gpu: gpu)
    let stackA = try lib.createProject(title: "角色立绘 A", painting: makePainted(200, 260, 0xD9534F), gpu: gpu)
    let stackB = try lib.createProject(title: "角色立绘 B", painting: makePainted(200, 260, 0x5BC0DE), gpu: gpu)
    _ = lib.createStack(title: "角色设定", projectIDs: [stackA.id, stackB.id])
    let lockedProj = try lib.createProject(title: "未公开草图", painting: makePainted(220, 220, 0x6C5CE7), gpu: gpu)
    lib.setLocked(id: lockedProj.id, locked: true)

    let suite = "inkstone.gallery-tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let gallery = GalleryController(library: lib, studio: nil, gpu: gpu, defaults: defaults)
    guard let galleryWin = gallery.window else {
        throw InkError("GalleryController 未创建窗口")
    }
    galleryWin.setFrame(CGRect(x: 80, y: 80, width: 1180, height: 780), display: true)
    gallery.show()
    pump(0.25)

    guard galleryWin.isVisible, let contentView = galleryWin.contentView else {
        throw InkError("作品库窗口未显示")
    }

    func collectViews<T: NSView>(in root: NSView, as type: T.Type) -> [T] {
        var found: [T] = []
        if let match = root as? T { found.append(match) }
        for sub in root.subviews { found.append(contentsOf: collectViews(in: sub, as: type)) }
        return found
    }

    guard let sidebar = collectViews(in: contentView, as: GallerySidebar.self).first,
        let gridView = collectViews(in: contentView, as: GalleryGridView.self).first,
        let scrollView = gridView.enclosingScrollView
    else {
        throw InkError("作品库侧边栏或网格视图缺失")
    }

    let labels = collectViews(in: sidebar, as: NSTextField.self)
    guard let brand = labels.first(where: { $0.stringValue == "InkStone" }),
          let section = labels.first(where: { $0.stringValue == "作品库" }),
          let traffic = galleryWin.standardWindowButton(.closeButton),
          sidebar.convert(brand.bounds, from: brand).minY > sidebar.convert(traffic.bounds, from: traffic).maxY,
          brand.frame.maxY < section.frame.minY,
          brand.intrinsicContentSize.width <= brand.frame.width else {
        throw InkError("InkStone 字标须在红绿灯与作品库分组之间完整显示")
    }
    func checkBrandSpacing() throws {
        func inkEdges(of label: NSTextField) -> (top: CGFloat, bottom: CGFloat) {
            let line = CTLineCreateWithAttributedString(label.attributedStringValue)
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let baseline = sidebar.convert(label.bounds, from: label).minY + label.firstBaselineOffsetFromTop
            return (baseline - ink.maxY, baseline - ink.minY)
        }
        let title = inkEdges(of: brand)
        let height = title.bottom - title.top
        let above = title.top - sidebar.convert(traffic.bounds, from: traffic).maxY
        let below = inkEdges(of: section).top - title.bottom
        guard abs(above - height) <= 1, abs(below - height) <= 1 else {
            throw InkError("字标留白应为一份字高，实测上 \(above)、字高 \(height)、下 \(below)")
        }
    }
    try checkBrandSpacing()
    if #available(macOS 26.0, *), brand.accessibilityRole() != .headingRole {
        throw InkError("品牌标题未公开为辅助功能标题")
    }
    guard let stacks = collectViews(in: sidebar, as: NSButton.self).first(where: { $0.accessibilityLabel() == "堆叠分组" }),
          let stack = collectViews(in: sidebar, as: NSControl.self).first(where: { $0.accessibilityLabel() == "角色设定" })
    else { throw InkError("作品库缺少可操作的堆叠分组") }
    let wasExpanded = stacks.isAccessibilityExpanded()
    stacks.performClick(nil)
    pump(0.22)
    let didToggle = stacks.isAccessibilityExpanded() != wasExpanded && stack.isHiddenOrHasHiddenAncestor == wasExpanded
    stacks.performClick(nil)
    pump(0.22)
    guard didToggle, stacks.isAccessibilityExpanded() == wasExpanded,
          stack.isHiddenOrHasHiddenAncestor != wasExpanded else { throw InkError("堆叠折叠状态与实际内容不同步") }

    guard gridView.cards.count == 3 else {
        throw InkError("作品库顶层应渲染 3 张卡片（1 普通 + 1 堆叠 + 1 锁定），实际 \(gridView.cards.count)")
    }
    let hasStack2 = gridView.cards.contains {
        if case .stack(_, let children) = $0.content { return children.count == 2 }
        return false
    }
    let hasLockedCard = gridView.cards.contains {
        if case .project(let p) = $0.content { return p.id == lockedProj.id && p.isLocked }
        return false
    }
    guard hasStack2 && hasLockedCard else {
        throw InkError("作品库卡片未正确包含 2 作品堆叠与已锁定作品")
    }

    // Force rendering across Light & Dark appearances
    for appName in [NSAppearance.Name.aqua, .darkAqua] {
        galleryWin.appearance = NSAppearance(named: appName)
        galleryWin.displayIfNeeded()
        pump(0.05)
    }
    galleryWin.appearance = nil

    // Theme.secondary contrast across all 4 appearances (panel, card, matte, gallery canvas)
    for appearanceName in [
        NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
    ] {
        let appearance = NSAppearance(named: appearanceName)!
        var panelContrast: CGFloat = 0
        var cardContrast: CGFloat = 0
        var matteContrast: CGFloat = 0
        var canvasContrast: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            func contrast(_ fg: NSColor, on bgColor: NSColor) -> CGFloat {
                let bg = bgColor.usingColorSpace(.sRGB)!
                let fgSRGB = fg.usingColorSpace(.sRGB)!
                func light(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGFloat {
                    func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                    return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
                }
                let alpha = fgSRGB.alphaComponent
                let back = light(bg.redComponent, bg.greenComponent, bg.blueComponent)
                let front = light(
                    fgSRGB.redComponent * alpha + bg.redComponent * (1 - alpha),
                    fgSRGB.greenComponent * alpha + bg.greenComponent * (1 - alpha),
                    fgSRGB.blueComponent * alpha + bg.blueComponent * (1 - alpha))
                return (max(back, front) + 0.05) / (min(back, front) + 0.05)
            }
            panelContrast = contrast(Theme.secondary, on: Theme.panel)
            cardContrast = contrast(Theme.secondary, on: Theme.card)
            matteContrast = contrast(Theme.secondary, on: Theme.matte)
            canvasContrast = contrast(Theme.secondary, on: GalleryPalette.canvas)
            print(
                String(
                    format: "Gallery %@ Theme.secondary contrast: panel=%.2f:1 card=%.2f:1 matte=%.2f:1 canvas=%.2f:1",
                    appearanceName.rawValue, panelContrast, cardContrast, matteContrast, canvasContrast))
        }
        guard panelContrast >= 4.5, cardContrast >= 4.5, matteContrast >= 4.5, canvasContrast >= 4.5 else {
            throw InkError("作品库次要文字对比度低于 4.5:1 (\(appearanceName.rawValue))")
        }
    }

    // Switch to "新建与模板" view and verify template cards + CanvasPropertiesPanel at 1180x780 & 850x650
    let sidebarControls = collectViews(in: sidebar, as: NSControl.self)
    guard let templatesBtn = sidebarControls.first(where: { $0.accessibilityLabel() == "新建与模板" }),
        let allBtn = sidebarControls.first(where: { $0.accessibilityLabel() == "全部作品" })
    else {
        throw InkError("作品库侧边栏缺少“新建与模板”或“全部作品”入口")
    }
    _ = templatesBtn.accessibilityPerformPress()
    pump(0.12)
    contentView.layoutSubtreeIfNeeded()
    guard gallery.isShowingTemplates else {
        throw InkError("切换到“新建与模板”视图失败")
    }
    let templateCards = collectViews(in: contentView, as: CanvasTemplateCard.self)
    guard templateCards.count == CanvasPreset.allTemplates.count else {
        throw InkError("模板卡片数量不一致: 期望 \(CanvasPreset.allTemplates.count)，实际 \(templateCards.count)")
    }
    guard let propsPanel = collectViews(in: contentView, as: CanvasPropertiesPanel.self).first,
        !propsPanel.isHidden, propsPanel.frame.width >= 250
    else {
        throw InkError("新建与模板视图缺少可见的 CanvasPropertiesPanel")
    }
    let propsPanelInRoot = contentView.convert(propsPanel.bounds, from: propsPanel)
    guard propsPanelInRoot.maxX <= contentView.bounds.width + 0.5,
        propsPanelInRoot.minX >= sidebar.frame.maxX,
        propsPanel.convert(propsPanel.firstKeyView.bounds, from: propsPanel.firstKeyView).minY < 55
    else {
        throw InkError("1180×780 下 CanvasPropertiesPanel 越界: \(propsPanelInRoot) vs \(contentView.bounds)")
    }

    func verifyTemplateToolbarAlignment() throws {
        guard let split = galleryWin.contentViewController as? NSSplitViewController,
            let toolbar = galleryWin.toolbar,
            let separator = toolbar.items.last as? NSTrackingSeparatorToolbarItem,
            separator.splitView === split.splitView, separator.dividerIndex == 0,
            let titlebarHost = contentView.superview
        else {
            throw InkError("模板工具栏未跟随画布属性栏的分隔线")
        }
        let visibleItems = toolbar.visibleItems ?? []
        let labels = ["新建画布", "导入", "排序", "隐私锁", "搜索模板"]
        guard labels.allSatisfy({ label in visibleItems.contains { $0.label == label } }) else {
            throw InkError("模板工具栏在 \(galleryWin.frame.width) pt 下有按钮不可见")
        }
        let panelStart = propsPanel.convert(propsPanel.bounds, to: nil).minX
        let controls = collectViews(in: titlebarHost, as: NSButton.self)
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.isDescendant(of: contentView) }
            .map { $0.convert($0.bounds, to: nil) }
            .filter { $0.width > 12 && $0.height > 12 && $0.minX > 80 && $0.minY >= galleryWin.frame.height - 60 }
        guard !controls.isEmpty, controls.allSatisfy({ $0.maxX <= panelStart + 1 }) else {
            throw InkError("模板工具栏按钮侵入右侧画布属性栏: \(controls) 分隔线=\(panelStart)")
        }
    }
    try verifyTemplateToolbarAlignment()

    if #available(macOS 14.4, *), let dir = captureDir {
        func captureGallery(_ filename: String, _ appearance: NSAppearance.Name) throws {
            galleryWin.appearance = NSAppearance(named: appearance)
            galleryWin.makeKeyAndOrderFront(nil)
            galleryWin.displayIfNeeded()
            pump(0.2)
            var done = false
            var problem: Error?
            let u = dir.appendingPathComponent(filename)
            Task { @MainActor in
                defer { done = true }
                var lastErr: Error?
                for attempt in 0..<3 {
                    do {
                        let own = try await SCShareableContent.currentProcess
                        guard let win = own.windows.first(where: { $0.windowID == CGWindowID(galleryWin.windowNumber) }) else {
                            throw InkError("找不到作品库窗口")
                        }
                        let filter = SCContentFilter(desktopIndependentWindow: win)
                        let config = SCStreamConfiguration()
                        config.width = Int(galleryWin.frame.width)
                        config.height = Int(galleryWin.frame.height)
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        try PaintingFile.png(img, to: u)
                        lastErr = nil
                        break
                    } catch {
                        lastErr = error
                        if attempt < 2 { try? await Task.sleep(nanoseconds: 250_000_000) }
                    }
                }
                problem = lastErr
            }
            let deadline = Date(timeIntervalSinceNow: 10)
            while !done && Date() < deadline { pump(0.04) }
            if let problem { throw problem }
            if !done { throw InkError("作品库截图等待超时") }
        }
        try captureGallery("gallery-templates.png", .darkAqua)
        gallery.focusSearch(nil)
        pump(0.24)
        try captureGallery("gallery-templates-search.png", .darkAqua)
        _ = allBtn.accessibilityPerformPress()
        pump(0.1)
        try captureGallery("gallery-dark.png", .darkAqua)
        try captureGallery("gallery-light.png", .aqua)
        galleryWin.appearance = nil
        _ = templatesBtn.accessibilityPerformPress()
        pump(0.08)
    }

    // Verify "新建与模板" at compact 850x650
    galleryWin.setFrame(CGRect(origin: galleryWin.frame.origin, size: CGSize(width: 850, height: 650)), display: true)
    pump(0.12)
    contentView.layoutSubtreeIfNeeded()
    let compactPropsInRoot = contentView.convert(propsPanel.bounds, from: propsPanel)
    try checkBrandSpacing()
    guard compactPropsInRoot.maxX <= contentView.bounds.width + 0.5,
        compactPropsInRoot.minX >= sidebar.frame.maxX + 180
    else {
        throw InkError("850×650 下新建与模板布局越界: panel=\(compactPropsInRoot) content=\(contentView.bounds)")
    }
    try verifyTemplateToolbarAlignment()

    guard let searchControl = galleryWin.toolbar?.items.first(where: { $0.label == "搜索模板" })?.view as? InlineSearchControl,
        !searchControl.openButton.isHidden, searchControl.field.isHidden,
        collectViews(in: contentView, as: NSSearchField.self).isEmpty
    else {
        throw InkError("新建与模板的搜索应从工具栏中的放大镜开始")
    }
    let search = searchControl.field
    let compactSearchFrame = searchControl.convert(searchControl.bounds, to: nil)
    let visibleWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
    let reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    func verifyIntermediateSearchFrame() throws {
        let deadline = Date(timeIntervalSinceNow: 0.16)
        var frame = searchControl.convert(searchControl.bounds, to: nil)
        while (frame.width <= compactSearchFrame.width + 5 || frame.width >= 179) && Date() < deadline {
            pump(0.012)
            frame = searchControl.convert(searchControl.bounds, to: nil)
        }
        let fieldFrame = search.convert(search.bounds, to: nil)
        let panelStart = propsPanel.convert(propsPanel.bounds, to: nil).minX
        guard frame.width > compactSearchFrame.width + 5, frame.width < 179,
            abs(frame.maxX - compactSearchFrame.maxX) <= 2, abs(frame.width - fieldFrame.width) <= 1,
            fieldFrame.maxX <= panelStart + 1, !search.isHidden, searchControl.openButton.isHidden
        else { throw InkError("模板搜索过渡应保留一颗放大镜，字段宽度必须介于收起与展开之间：\(frame)，字段 \(fieldFrame)") }
        print("Template search intermediate width: \(frame.width) pt, relative trailing edge \(frame.maxX), divider \(panelStart)")
        try verifyTemplateToolbarAlignment()
    }
    _ = searchControl.openButton.sendAction(searchControl.openButton.action, to: searchControl.openButton.target)
    guard !search.isHidden, searchControl.openButton.isHidden else {
        throw InkError("模板搜索展开应只显示原生搜索框")
    }
    if !reducesMotion {
        try verifyIntermediateSearchFrame()
    }
    pump(0.24)
    let expandedSearchFrame = searchControl.convert(searchControl.bounds, to: nil)
    guard searchControl.isExpanded, !search.isHidden,
        search.window === galleryWin, let editor = search.currentEditor() as? NSTextView,
        galleryWin.firstResponder === editor,
        expandedSearchFrame.width > compactSearchFrame.width + 80,
        abs(expandedSearchFrame.maxX - compactSearchFrame.maxX) <= 2,
        Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)) == visibleWindows
    else {
        throw InkError("模板搜索应在同一窗口、同一工具栏位置展开并聚焦：\(compactSearchFrame) → \(expandedSearchFrame)")
    }
    try verifyTemplateToolbarAlignment()
    editor.insertText("4000 × 3000", replacementRange: editor.selectedRange())
    pump(0.06)
    let matches = templateCards.filter { !$0.isHidden }
    guard gallery.isShowingTemplates, matches.map(\.preset.id) == ["illustration-landscape"] else {
        throw InkError("按尺寸搜索模板未返回插画横版，或离开了模板视图（\(editor.string)：\(matches.map(\.preset.id))）")
    }
    _ = search.delegate?.control?(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    pump(0.06)
    guard gallery.isShowingTemplates, !searchControl.isExpanded, galleryWin.firstResponder === matches[0],
        propsPanel.spec.width == 4000, propsPanel.spec.height == 3000
    else {
        throw InkError("模板搜索返回键应选择结果并更新画布规格")
    }
    gallery.focusSearch(nil)
    pump(0.24)
    guard let refocused = search.currentEditor() as? NSTextView else { throw InkError("模板搜索未再次聚焦") }
    refocused.insertText("不存在关键词", replacementRange: NSRange(location: 0, length: refocused.string.utf16.count))
    pump(0.06)
    guard templateCards.allSatisfy(\.isHidden) else { throw InkError("模板搜索无结果时仍显示模板卡片") }
    guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: galleryWin.windowNumber, context: nil,
                                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
    else { throw InkError("无法创建模板搜索 Escape 测试事件") }
    galleryWin.sendEvent(escape)
    pump(0.24)
    guard gallery.isShowingTemplates, !searchControl.isExpanded, search.isHidden, !searchControl.openButton.isHidden,
        search.currentEditor() == nil, search.stringValue.isEmpty, !templateCards.contains(where: \.isHidden),
        propsPanel.spec.width == 4000, propsPanel.spec.height == 3000
    else {
        throw InkError("Escape 应关闭模板搜索、恢复全部卡片并保留画布规格")
    }
    func clickGallery(_ point: CGPoint) throws {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: galleryWin.windowNumber, context: nil, eventNumber: 1,
                                                 clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)
            else { throw InkError("无法创建作品库点击测试事件") }
            NSApp.sendEvent(event)
        }
    }
    gallery.focusSearch(nil)
    pump(0.24)
    guard let clickEditor = search.currentEditor() as? NSTextView else { throw InkError("模板搜索未重新聚焦") }
    clickEditor.insertText("2400×2400", replacementRange: clickEditor.selectedRange())
    pump(0.06)
    let clickMatches = templateCards.filter { !$0.isHidden }
    guard clickMatches.map(\.preset.id) == ["square"], let square = clickMatches.first else {
        throw InkError("模板搜索未筛出方形画稿")
    }
    try clickGallery(square.convert(square.previewRect().center, to: nil))
    pump(0.025)
    guard !searchControl.isExpanded, search.isHidden == reducesMotion, searchControl.openButton.isHidden != reducesMotion,
        galleryWin.firstResponder === square, propsPanel.spec.width == 2400, propsPanel.spec.height == 2400,
        !templateCards.contains(where: \.isHidden)
    else { throw InkError("首击应选中原过滤结果，再恢复所有模板并收回搜索") }
    if !reducesMotion {
        try verifyIntermediateSearchFrame()
    }

    // Reopen while the result-click collapse is still running; the previous animation must not hide the field.
    gallery.focusSearch(nil)
    pump(0.24)
    guard searchControl.isExpanded, !search.isHidden, search.currentEditor() === galleryWin.firstResponder else {
        throw InkError("快速收起后再展开应保留搜索焦点")
    }
    guard let subtitle = collectViews(in: contentView, as: NSTextField.self).first(where: {
        $0.stringValue == "选择模板，或在右侧调整画布属性"
    }) else { throw InkError("找不到模板内容区的空白点击参照") }
    let blank = CGPoint(x: propsPanel.convert(propsPanel.bounds, to: nil).minX - 24,
                        y: subtitle.convert(subtitle.bounds, to: nil).midY)
    try clickGallery(blank)
    pump(0.24)
    guard gallery.isShowingTemplates, !searchControl.isExpanded, search.isHidden, !searchControl.openButton.isHidden,
        search.currentEditor() == nil, propsPanel.spec.width == 2400, propsPanel.spec.height == 2400
    else { throw InkError("点空白应收起模板搜索并保留画布规格") }

    // Switch back to "全部作品" and verify 850x650 grid layout
    _ = allBtn.accessibilityPerformPress()
    pump(0.15)
    contentView.layoutSubtreeIfNeeded()
    galleryWin.displayIfNeeded()
    guard !gallery.isShowingTemplates else {
        throw InkError("从“新建与模板”切回“全部作品”失败")
    }
    guard galleryWin.toolbar?.items.contains(where: { $0 is NSTrackingSeparatorToolbarItem }) == false else {
        throw InkError("回到作品库后模板检查器仍占用标题栏空间")
    }

    let cb = contentView.bounds
    guard sidebar.frame.width == GallerySidebar.defaultWidth,
        sidebar.frame.maxX <= cb.width,
        scrollView.frame.minX >= sidebar.frame.maxX - 0.5,
        scrollView.frame.maxX <= cb.width + 0.5,
        scrollView.frame.height <= cb.height + 0.5,
        gridView.currentColumns >= 2
    else {
        throw InkError("作品库 850×650 布局越界 sidebar=\(sidebar.frame) scroll=\(scrollView.frame) content=\(cb)")
    }
    for (i, card) in gridView.cards.enumerated() {
        guard card.frame.minX >= 0, card.frame.maxX <= gridView.bounds.width + 0.5,
            card.frame.width >= 200, card.frame.height >= 180
        else {
            throw InkError("作品库卡片在 850×650 下裁剪或过小: \(card.frame) vs \(gridView.bounds)")
        }
        for j in (i + 1)..<gridView.cards.count {
            guard !card.frame.intersects(gridView.cards[j].frame) else {
                throw InkError("作品库卡片重叠: \(card.frame) vs \(gridView.cards[j].frame)")
            }
        }
    }

    guard let artworkSearch = galleryWin.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first?.searchField else {
        throw InkError("离开新建与模板后没有恢复作品搜索")
    }
    artworkSearch.stringValue = "海景"
    gallery.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: artworkSearch))
    guard gridView.cards.count == 1 else { throw InkError("作品搜索未筛选作品") }
    _ = templatesBtn.accessibilityPerformPress()
    _ = allBtn.accessibilityPerformPress()
    pump(0.06)
    let restoredSearch = galleryWin.toolbar?.items.compactMap { $0 as? NSSearchToolbarItem }.first?.searchField
    guard restoredSearch?.stringValue == "海景", gridView.cards.count == 1 else {
        throw InkError("模板和作品搜索之间切换时未保留作品查询")
    }

    // Open NewCanvasSheetController briefly and verify presets & color space selection
    var sheetConfirmed = false
    let sheet = NewCanvasSheetController(mode: .create, initial: CanvasSpec()) { _ in
        sheetConfirmed = true
    }
    sheet.present(over: galleryWin)
    pump(0.12)

    guard let sheetWin = sheet.window, galleryWin.attachedSheet === sheetWin, sheetWin.isVisible,
        let sheetContent = sheetWin.contentView
    else {
        throw InkError("NewCanvasSheetController 未能作为表单弹出")
    }

    let controls = collectViews(in: sheetContent, as: NSControl.self)
    let presetControls = controls.filter { ($0.accessibilityLabel() ?? "").contains("DPI") && !($0 is NSTextField) }
    guard presetControls.count == CanvasPreset.defaults.count else {
        throw InkError("画布预设数量不一致: 期望 \(CanvasPreset.defaults.count)，实际 \(presetControls.count)")
    }
    guard let a4Preset = presetControls.first(where: { ($0.accessibilityLabel() ?? "").contains("A4 印刷") }) else {
        throw InkError("未找到 A4 印刷预设行")
    }
    _ = a4Preset.accessibilityPerformPress()
    pump(0.05)

    let textFields = collectViews(in: sheetContent, as: NSTextField.self)
    let widthField = textFields.first { $0.accessibilityLabel() == "画布宽度（像素）" }
    let heightField = textFields.first { $0.accessibilityLabel() == "画布高度（像素）" }
    let dpiField = textFields.first { $0.accessibilityLabel() == "分辨率 DPI" }
    let colorPopup = collectViews(in: sheetContent, as: NSPopUpButton.self).first {
        $0.accessibilityLabel() == "色彩空间"
    }

    guard widthField?.stringValue == "2480", heightField?.stringValue == "3508", dpiField?.stringValue == "300" else {
        throw InkError("选择 A4 印刷预设后尺寸/DPI 未更新: \(widthField?.stringValue ?? "")×\(heightField?.stringValue ?? "") @ \(dpiField?.stringValue ?? "")")
    }
    guard let popup = colorPopup, popup.numberOfItems == CanvasColorSpace.allCases.count,
        popup.titleOfSelectedItem == CanvasColorSpace.adobeRGB.title
    else {
        throw InkError("选择 A4 印刷预设后色彩空间未切换到 Adobe RGB: \(colorPopup?.titleOfSelectedItem ?? "nil")")
    }

    popup.selectItem(withTitle: CanvasColorSpace.displayP3.title)
    if let action = popup.action {
        NSApp.sendAction(action, to: popup.target, from: popup)
    }
    pump(0.05)
    guard popup.titleOfSelectedItem == CanvasColorSpace.displayP3.title else {
        throw InkError("色彩空间下拉切换 Display P3 失败")
    }

    let cancelBtn = collectViews(in: sheetContent, as: NSButton.self).first { $0.title == "取消" }
    guard let cancelBtn else { throw InkError("NewCanvasSheetController 缺少取消按钮") }
    cancelBtn.performClick(nil)
    pump(0.12)
    guard galleryWin.attachedSheet == nil, !sheetConfirmed else {
        throw InkError("NewCanvasSheetController 取消后未正确关闭")
    }

    galleryWin.orderOut(nil)
    galleryWin.close()
    pump(0.05)
    print("PASS: GalleryController (1180×780 & 850×650), inspector-aligned toolbar, scoped search, Theme.secondary contrast, and canvas presets")
}

private func verifyZoomScrubAndPerformance(_ gpu: GPU) throws {
    let s = try openCanvasVerificationWindow(gpu)
    defer { s.window.orderOut(nil) }
    s.use(.brush)
    s.stage.fit()
    let input = s.stage.input
    let anchor = input.bounds.center
    let startZoom = s.stage.zoom
    let startHUDFrame = s.stage.zoomHUD.frame
    let startOptionItems = s.root.optionItems.map(ObjectIdentifier.init)

    func keyEvent(_ type: NSEvent.EventType, chars: String, keyCode: UInt16, isRepeat: Bool = false) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: s.window.windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: keyCode)!
    }
    func mouseEvent(
        _ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat, modifiers: NSEvent.ModifierFlags = [],
        subtype: Int32 = 0, pressure: Float = 0
    ) -> NSEvent {
        let pt = input.convert(CGPoint(x: anchor.x + dx, y: anchor.y + dy), to: nil)
        let ev = NSEvent.mouseEvent(
            with: type, location: pt, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: s.window.windowNumber, context: nil, eventNumber: 100, clickCount: 1, pressure: pressure)!
        if subtype == 1, let cg = ev.cgEvent?.copy() {
            cg.setIntegerValueField(.mouseEventSubtype, value: 1)
            cg.setDoubleValueField(.mouseEventPressure, value: Double(pressure))
            cg.setDoubleValueField(.tabletEventPointPressure, value: Double(pressure))
            if let penEv = NSEvent(cgEvent: cg) { return penEv }
        }
        return ev
    }

    // 1. Holding Z + repeated keyDown events must not switch tools or rebuild bottom options.
    input.keyDown(with: keyEvent(.keyDown, chars: "z", keyCode: 6, isRepeat: false))
    for _ in 0..<8 {
        input.keyDown(with: keyEvent(.keyDown, chars: "z", keyCode: 6, isRepeat: true))
    }
    guard s.tool == .brush,
        s.root.optionItems.map(ObjectIdentifier.init) == startOptionItems
    else { throw InkError("按住 Z 键重复触发了工具切换或底栏重建") }

    // 2. Dragging down zooms in smoothly, dragging up zooms out, keeping anchor and zoomHUD frame stable.
    let docAnchorBefore = s.stage.docPoint(anchor)
    input.mouseDown(with: mouseEvent(.leftMouseDown, 0, 0))
    for step in stride(from: CGFloat(10), through: 80, by: 10) {
        input.mouseDragged(with: mouseEvent(.leftMouseDragged, 0, step))
    }
    let zoomedIn = s.stage.zoom
    guard zoomedIn > startZoom * 1.4,
        s.stage.docPoint(anchor).distance(docAnchorBefore) < 0.25,
        s.stage.zoomHUD.frame == startHUDFrame,
        s.root.optionItems.map(ObjectIdentifier.init) == startOptionItems
    else {
        throw InkError("按住 Z 向下拖动缩放失败或触发了底栏重建 zoom=\(zoomedIn) start=\(startZoom) hud=\(s.stage.zoomHUD.frame) vs \(startHUDFrame)")
    }

    input.mouseDragged(with: mouseEvent(.leftMouseDragged, 0, -80))
    let zoomedOut = s.stage.zoom
    guard zoomedOut < startZoom * 0.7,
        s.stage.docPoint(anchor).distance(docAnchorBefore) < 0.25,
        s.stage.zoomHUD.frame == startHUDFrame
    else { throw InkError("按住 Z 向上拖动缩小失败 zoom=\(zoomedOut) start=\(startZoom)") }

    input.mouseUp(with: mouseEvent(.leftMouseUp, 0, -80))
    input.keyUp(with: keyEvent(.keyUp, chars: "z", keyCode: 6))
    guard s.tool == .brush else { throw InkError("按住 Z 拖动缩放释放后应保留原画笔工具") }

    // 3. Tapping Z without dragging selects .zoom; click without drag steps 1.25x / Option 0.8x.
    input.keyDown(with: keyEvent(.keyDown, chars: "z", keyCode: 6, isRepeat: false))
    input.keyUp(with: keyEvent(.keyUp, chars: "z", keyCode: 6))
    guard s.tool == .zoom else { throw InkError("轻按 Z 未切换到缩放工具") }

    let preClickZoom = s.stage.zoom
    input.mouseDown(with: mouseEvent(.leftMouseDown, 0, 0))
    input.mouseUp(with: mouseEvent(.leftMouseUp, 0, 0))
    guard abs(s.stage.zoom - preClickZoom * 1.25) < 0.001 else {
        throw InkError("缩放工具单击未放大 1.25x")
    }
    input.mouseDown(with: mouseEvent(.leftMouseDown, 0, 0, modifiers: .option))
    input.mouseUp(with: mouseEvent(.leftMouseUp, 0, 0, modifiers: .option))
    guard abs(s.stage.zoom - preClickZoom) < 0.01 else {
        throw InkError("Option+单击未缩小回原倍率")
    }

    // 4. Stylus tabletPoint packets during .zoom drag scrub smoothly instead of jumping 1.25^N.
    let preTabletZoom = s.stage.zoom
    input.tabletPoint(with: mouseEvent(.leftMouseDragged, 0, 0, subtype: 1, pressure: 0.5))
    for step in stride(from: CGFloat(10), through: 40, by: 10) {
        input.tabletPoint(with: mouseEvent(.leftMouseDragged, 0, step, subtype: 1, pressure: 0.5))
    }
    let postTabletZoom = s.stage.zoom
    input.tabletPoint(with: mouseEvent(.leftMouseDragged, 0, 40, subtype: 1, pressure: 0))
    let expectedTabletZoom = preTabletZoom * exp(40 * 0.007)
    guard abs(postTabletZoom - expectedTabletZoom) < 0.05 else {
        throw InkError("数位笔拖动缩放应平滑跟随，而非逐包跳变 got=\(postTabletZoom) expected=\(expectedTabletZoom)")
    }

    // 5. Zooming in and back out must not evict cached tiles below the 256-tile working-set limit.
    let cb = gpu.command()
    s.engine.updateCache(cb, in: s.engine.doc.bounds)
    cb.commit()
    let cachedCount = s.engine.cache.count
    let cbZoomed = gpu.command()
    s.engine.updateCache(cbZoomed, in: CGRect(x: 0, y: 0, width: 128, height: 128))
    cbZoomed.commit()
    guard cachedCount <= 256, s.engine.cache.count == cachedCount, s.engine.dirty.isEmpty else {
        throw InkError("缩放缩小视口时不应清空 256 块以内的合成缓存 count=\(s.engine.cache.count)/\(cachedCount) dirty=\(s.engine.dirty.count)")
    }

    print("PASS: spring-loaded Z scrub zoom, tabletPoint scrub, stable zoomHUD, and cache retention")
}
