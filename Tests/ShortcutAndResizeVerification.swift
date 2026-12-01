#if INKSTONE_VERIFICATION
import AppKit

func verifyShortcutsAndBrushResize(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let suite = "inkstone.shortcuts-integration." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)

    let studio = Studio(gpu, defaults: defaults)
    studio.engine.replace(.blank(640, 480, paper: true))
    studio.menus()
    studio.show()
    defer {
        studio.window.orderOut(nil)
        defaults.removePersistentDomain(forName: suite)
    }

    app.activate(ignoringOtherApps: true)
    let deadline = Date(timeIntervalSinceNow: 1.0)
    while !studio.window.isKeyWindow && Date() < deadline {
        if let ev = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            app.sendEvent(ev)
        }
    }
    studio.stage.layoutSubtreeIfNeeded()
    studio.stage.fit()

    let input = studio.stage.input
    let winNum = studio.window.windowNumber

    func keyEvent(_ type: NSEvent.EventType, _ chars: String, code: UInt16,
                  mods: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: winNum, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeated, keyCode: code
        )!
    }

    func flagsEvent(_ mods: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: winNum, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58
        )!
    }

    func mouseEvent(_ type: NSEvent.EventType, viewPoint: CGPoint, mods: NSEvent.ModifierFlags = []) -> NSEvent {
        let winPt = input.convert(viewPoint, to: nil)
        return NSEvent.mouseEvent(
            with: type, location: winPt, modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: winNum, context: nil,
            eventNumber: 400, clickCount: 1, pressure: 1
        )!
    }

    // 1. Verify App menu (快捷键设置… ⌘,), Help menu (砚绘新特性, 键盘快捷键…, NSApp.helpMenu), and Layer menu '/' safety.
    let appMenu = NSApp.mainMenu?.items.first?.submenu
    guard let settingsItem = appMenu?.item(withTitle: "快捷键设置…"),
          settingsItem.keyEquivalent == ",",
          settingsItem.keyEquivalentModifierMask == .command
    else {
        throw InkError("应用菜单缺少「快捷键设置… ⌘,」")
    }

    let helpMenu = NSApp.helpMenu
    guard helpMenu?.title == "帮助",
          helpMenu?.item(withTitle: "砚绘新特性") != nil,
          helpMenu?.item(withTitle: "键盘快捷键…") != nil
    else {
        throw InkError("帮助菜单未正确挂载 NSApp.helpMenu 或缺少「砚绘新特性」/「键盘快捷键…」")
    }

    let layerMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "图层" })?.submenu
    guard let alphaItem = layerMenu?.items.first(where: { $0.title.hasPrefix("锁定透明像素") }),
          alphaItem.keyEquivalent.isEmpty,
          alphaItem.title.hasSuffix("/")
    else {
        throw InkError("默认方案下「锁定透明像素」不应设置单键 keyEquivalent，应以标题后缀显示 /")
    }

    // 2. Verify Default preset dispatch (C, ⇧I, X, D, /, CJK 【/】, digit opacity yielding to explicit binding).
    studio.use(.brush)
    studio.setColor(InkColor(hex: 0x2244aa))
    input.keyDown(with: keyEvent(.keyDown, "c", code: KeyCodeMap.c))
    guard studio.isTransparentForeground else { throw InkError("默认快捷键 C 未切换透明色模式") }
    input.keyDown(with: keyEvent(.keyDown, "c", code: KeyCodeMap.c))
    guard !studio.isTransparentForeground else { throw InkError("再次按 C 未退出透明色模式") }

    let prevSource = studio.eyedropperSampleSource
    input.keyDown(with: keyEvent(.keyDown, "I", code: KeyCodeMap.i, mods: .shift))
    guard studio.eyedropperSampleSource != prevSource else { throw InkError("⇧I 未切换吸管取样范围") }
    input.keyDown(with: keyEvent(.keyDown, "I", code: KeyCodeMap.i, mods: .shift))

    input.keyDown(with: keyEvent(.keyDown, "/", code: KeyCodeMap.slash))
    let lockedAfterSlash = studio.engine.doc.layers[studio.engine.doc.active]?.info.alphaLock == true
    guard lockedAfterSlash else { throw InkError("单键 / 未切换锁定透明像素") }
    input.keyDown(with: keyEvent(.keyDown, "/", code: KeyCodeMap.slash))

    let sizeBeforeCJK = studio.settings.size
    input.keyDown(with: keyEvent(.keyDown, "】", code: KeyCodeMap.rightBracket))
    guard studio.settings.size > sizeBeforeCJK else { throw InkError("中文输入法 】 未增大笔尖大小") }
    input.keyDown(with: keyEvent(.keyDown, "【", code: KeyCodeMap.leftBracket))

    // Digit key 5 sets opacity to 50%, then explicitly binding '5' to toolEraser overrides digit opacity.
    input.keyDown(with: keyEvent(.keyDown, "5", code: KeyCodeMap.digit5))
    guard abs(studio.settings.opacity - 0.5) < 0.01 else { throw InkError("数字键 5 未设置 50% 不透明度") }
    _ = studio.shortcuts.assign(.key(KeyStroke(keyCode: KeyCodeMap.digit5)), to: .toolEraser)
    input.keyDown(with: keyEvent(.keyDown, "5", code: KeyCodeMap.digit5))
    guard studio.tool == .eraser else { throw InkError("显式绑定数字键 5 到橡皮擦后应优先触发自定义绑定") }
    studio.shortcuts.reset(.toolEraser)
    studio.use(.brush)
    studio.settings.opacity = 1

    // 3. Switch to Left-Handed preset: verify live menu sync, live tooltip sync, right-hand tools & ⌘⌫ Undo!
    studio.shortcuts.applyPreset(.leftHanded)

    guard studio.root.toolButtons[.brush]?.toolTip?.contains("J") == true,
          studio.root.toolButtons[.eraser]?.toolTip?.contains("K") == true,
          studio.root.pair.toolTip?.contains("'") == true,
          studio.documentToolbar.toolbar.items.first(where: { $0.itemIdentifier.rawValue == "undo" })?.toolTip?.contains("⌘⌫") == true,
          studio.stage.orientationResetBtn.toolTip?.contains("\\") == true
    else {
        throw InkError("切换左手绘图预设后工具栏/左侧栏/画布 HUD 提示未实时同步")
    }

    let editMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "编辑" })?.submenu
    guard let undoItem = editMenu?.item(withTitle: "撤销"),
          undoItem.keyEquivalent == "\u{08}",
          undoItem.keyEquivalentModifierMask == .command,
          let alphaLH = layerMenu?.items.first(where: { $0.title == "锁定透明像素" }),
          alphaLH.keyEquivalent == "'",
          alphaLH.keyEquivalentModifierMask == .command
    else {
        throw InkError("切换左手绘图预设后主菜单 keyEquivalent 未实时同步（期望 ⌘⌫ 撤销与 ⌘' 锁定透明像素）")
    }

    input.keyDown(with: keyEvent(.keyDown, "k", code: KeyCodeMap.k))
    guard studio.tool == .eraser else { throw InkError("左手预设 K 未切换到橡皮擦") }
    input.keyDown(with: keyEvent(.keyDown, "j", code: KeyCodeMap.j))
    guard studio.tool == .brush else { throw InkError("左手预设 J 未切换到画笔") }
    input.keyDown(with: keyEvent(.keyDown, "l", code: KeyCodeMap.l))
    guard studio.isTransparentForeground else { throw InkError("左手预设 L 未切换透明色") }
    input.keyDown(with: keyEvent(.keyDown, "l", code: KeyCodeMap.l))
    input.keyDown(with: keyEvent(.keyDown, "/", code: KeyCodeMap.slash))
    guard studio.stage.flippedH else { throw InkError("左手预设 / 未水平翻转视图") }
    studio.stage.resetViewOrientation()

    // Execute Undo via menu performKeyEquivalent using Left-Handed ⌘⌫!
    let layerCountBefore = studio.engine.doc.layers.count
    studio.engine.add(.paint)
    guard studio.engine.doc.layers.count == layerCountBefore + 1 else { throw InkError("新建图层失败") }
    let cmdDelete = keyEvent(.keyDown, "\u{08}", code: KeyCodeMap.delete, mods: .command)
    guard NSApp.mainMenu?.performKeyEquivalent(with: cmdDelete) == true,
          studio.engine.doc.layers.count == layerCountBefore
    else {
        throw InkError("左手预设 ⌘⌫ 未通过主菜单执行撤销")
    }

    // Restore Default preset for Hold+Drag Brush Resize tests.
    studio.shortcuts.applyPreset(.inkstoneDefault)
    studio.use(.brush)
    studio.settings.size = 40
    studio.settings.profile.hardness = 0.5
    studio.flushWorkspace()

    let center = studio.stage.viewport.center
    let revBeforeResize = studio.engine.doc.revision
    let pastBeforeResize = studio.engine.past.count

    // 4. Default ⌃⌥ + Drag horizontal resize (size changes, hardness locked, zero stray strokes).
    let ctrlOpt: NSEvent.ModifierFlags = [.control, .option]
    input.flagsChanged(with: flagsEvent(ctrlOpt))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: ctrlOpt))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 25, y: center.y + 4), mods: ctrlOpt))
    let expectedHoriz = clamp(40 + (25 * 2) / max(studio.stage.zoom, 0.05), 1, 512)
    guard abs(studio.activeTipSize - expectedHoriz) < 0.2,
          abs(studio.settings.profile.hardness - 0.5) < 0.001,
          studio.pendingWorkspaceSave == nil
    else {
        throw InkError("⌃⌥+水平拖动调整笔尖大小失败或意外改变硬度: got=\(studio.activeTipSize) expected=\(expectedHoriz) hard=\(studio.settings.profile.hardness)")
    }
    // Release ⌃⌥ early before mouseUp — must stay locked in resize and paint ZERO stray strokes!
    input.flagsChanged(with: flagsEvent([]))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 30, y: center.y + 4), mods: []))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x + 30, y: center.y + 4), mods: []))
    guard studio.engine.doc.revision == revBeforeResize,
          studio.engine.past.count == pastBeforeResize,
          studio.activeTipSize > expectedHoriz
    else {
        throw InkError("提前松开 ⌃⌥ 导致了误画笔触或未提交最终尺寸")
    }

    // 5. Default ⌃⌥ + Drag vertical hardness (up = harder +, down = softer -, size locked).
    let sizeBeforeVert = studio.activeTipSize
    input.flagsChanged(with: flagsEvent(ctrlOpt))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: ctrlOpt))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 2, y: center.y - 36), mods: ctrlOpt))
    guard abs(studio.settings.profile.hardness - 0.8) < 0.02,
          abs(studio.activeTipSize - sizeBeforeVert) < 0.01
    else {
        throw InkError("⌃⌥+向上拖动未提高硬度或意外改变笔尖大小: hard=\(studio.settings.profile.hardness)")
    }
    // Press Esc mid-resize -> reverts hardness & size cleanly, subsequent drag/up paints nothing.
    input.keyDown(with: keyEvent(.keyDown, "\u{1b}", code: KeyCodeMap.escape))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 40, y: center.y - 60), mods: ctrlOpt))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x + 40, y: center.y - 60), mods: ctrlOpt))
    input.flagsChanged(with: flagsEvent([]))
    guard abs(studio.settings.profile.hardness - 0.5) < 0.01,
          abs(studio.activeTipSize - sizeBeforeVert) < 0.01,
          studio.engine.doc.revision == revBeforeResize
    else {
        throw InkError("按 Esc 取消拖动调笔尖未能恢复原尺寸/硬度或产生了误画")
    }

    // 6. Custom ⌥ + Space + Drag brush resize coexistence with Space Pan, ⌥ Eyedropper, and Spring-Loaded Z Zoom!
    let altSpaceDrag = ShortcutBinding.gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: .option))
    studio.shortcuts.replaceConflicts(assigning: altSpaceDrag, to: .gestureResizeBrush)
    studio.settings.size = 32
    let offsetBeforeAltSpace = studio.stage.offset

    // 6a. Press ⌥ FIRST, then Space, then drag -> must resize brush (NOT pan, NOT eyedropper!).
    input.flagsChanged(with: flagsEvent(.option))
    input.keyDown(with: keyEvent(.keyDown, " ", code: KeyCodeMap.space, mods: .option))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: .option))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 20, y: center.y), mods: .option))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x + 20, y: center.y), mods: .option))
    input.keyUp(with: keyEvent(.keyUp, " ", code: KeyCodeMap.space, mods: .option))
    input.flagsChanged(with: flagsEvent([]))
    guard studio.activeTipSize > 45,
          studio.stage.offset == offsetBeforeAltSpace,
          studio.engine.doc.revision == revBeforeResize
    else {
        throw InkError("先按 ⌥ 再按空格拖动调笔尖失败或误触发平移/绘画: size=\(studio.activeTipSize)")
    }

    // 6b. Press Space FIRST, then ⌥, then drag -> must ALSO resize brush!
    let sizeAfterA = studio.activeTipSize
    input.keyDown(with: keyEvent(.keyDown, " ", code: KeyCodeMap.space))
    input.flagsChanged(with: flagsEvent(.option))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: .option))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x - 15, y: center.y), mods: .option))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x - 15, y: center.y), mods: .option))
    input.flagsChanged(with: flagsEvent([]))
    input.keyUp(with: keyEvent(.keyUp, " ", code: KeyCodeMap.space))
    guard studio.activeTipSize < sizeAfterA - 10,
          studio.stage.offset == offsetBeforeAltSpace
    else {
        throw InkError("先按空格再按 ⌥ 拖动缩小笔尖失败: before=\(sizeAfterA) after=\(studio.activeTipSize)")
    }

    // 6c. Space alone + drag -> still pans canvas cleanly!
    input.keyDown(with: keyEvent(.keyDown, " ", code: KeyCodeMap.space))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 30, y: center.y + 15)))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x + 30, y: center.y + 15)))
    input.keyUp(with: keyEvent(.keyUp, " ", code: KeyCodeMap.space))
    guard abs(studio.stage.offset.x - (offsetBeforeAltSpace.x + 30)) < 0.5,
          abs(studio.stage.offset.y - (offsetBeforeAltSpace.y + 15)) < 0.5
    else {
        throw InkError("自定义 ⌥+空格 调笔尖后，单按空格拖动平移画布失效")
    }

    // 6d. ⌥ alone + click -> still temporary eyedropper cleanly!
    studio.stage.fit()
    studio.engine.editPixels(fill: InkColor(hex: 0x00cc44))
    studio.setColor(InkColor(hex: 0x111111))
    input.flagsChanged(with: flagsEvent(.option))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: .option))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: center, mods: .option))
    input.flagsChanged(with: flagsEvent([]))
    guard studio.settings.color.g > 0.7 && studio.settings.color.r < 0.1 else {
        throw InkError("自定义 ⌥+空格 调笔尖后，单按 ⌥ 临时吸管取色失效: got=\(studio.settings.color.hex)")
    }

    // 6e. Spring-loaded Z + drag zoom still works and returns to .brush!
    let zoomBeforeZ = studio.stage.zoom
    input.keyDown(with: keyEvent(.keyDown, "z", code: KeyCodeMap.z))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x, y: center.y + 50)))
    input.mouseUp(with: mouseEvent(.leftMouseUp, viewPoint: CGPoint(x: center.x, y: center.y + 50)))
    input.keyUp(with: keyEvent(.keyUp, "z", code: KeyCodeMap.z))
    guard studio.stage.zoom > zoomBeforeZ * 1.2, studio.tool == .brush else {
        throw InkError("自定义手势后按住 Z 临时缩放或回弹原工具失效")
    }

    // 7. Regression #1 & #7: ShortcutActionRowView + ShortcutRecorderCapsule deinit across rebuildDetail(),
    //    viewWillMove(toWindow: nil) stops recording, and applySearch / conflict fallback sync sidebar & title.
    do {
        let memSuite = "inkstone.shortcuts-audit." + UUID().uuidString
        let memDefaults = UserDefaults(suiteName: memSuite)!
        memDefaults.removePersistentDomain(forName: memSuite)
        defer { memDefaults.removePersistentDomain(forName: memSuite) }

        let memStore = ShortcutStore(defaults: memDefaults)
        var controller: ShortcutSettingsWindowController!
        weak var weakCapsule: ShortcutRecorderCapsule?
        weak var weakRow: NSView?
        weak var weakIdleRow: NSView?
        autoreleasepool {
            controller = ShortcutSettingsWindowController(store: memStore)
            controller.show(anchorWindow: studio.window)
            controller.window?.layoutIfNeeded()
            let capsule = controller.recorder(for: .toolBrush)
            weakCapsule = capsule
            weakRow = capsule?.superview
            weakIdleRow = controller.recorder(for: .toolSmudge)?.superview
            capsule?.beginRecording()
        }
        defer { controller.close() }
        guard weakCapsule != nil, weakRow != nil, weakIdleRow != nil, weakCapsule?.isRecording == true else {
            throw InkError("回归 #1 前置状态异常：未能获取 ShortcutActionRowView 或开启录制")
        }

        // Rebuilding detail via search must stop recording and deallocate all prior row & capsule instances.
        autoreleasepool {
            controller.applySearch("橡皮")
            controller.window?.layoutIfNeeded()
            CATransaction.flush()
        }
        guard weakCapsule == nil, weakRow == nil, weakIdleRow == nil, !controller.isRecording else {
            throw InkError("回归 #1 失败：rebuildDetail() 后 ShortcutActionRowView 或 ShortcutRecorderCapsule 未释放 (capsule=\(weakCapsule != nil) row=\(weakRow != nil) idleRow=\(weakIdleRow != nil) rec=\(controller.isRecording))")
        }

        // Clearing search via applySearch("") must re-select the sidebar filter row and restore full list.
        controller.applySearch("")
        guard controller.selectedFilter == .all,
              controller.visibleActions.count == ShortcutAction.allCases.count
        else {
            throw InkError("回归 #7 失败：applySearch(\"\") 未恢复全部快捷键列表")
        }

        // Removing a recording capsule from its window directly must cleanly stop recording.
        autoreleasepool {
            if let capsule = controller.recorder(for: .toolEraser) {
                capsule.beginRecording()
                guard capsule.isRecording else { return }
                capsule.removeFromSuperview()
                if capsule.isRecording {
                    weakCapsule = capsule
                }
            }
        }
        guard weakCapsule == nil else {
            throw InkError("回归 #1 失败：ShortcutRecorderCapsule 移出窗口后未停止录制")
        }

        // Verify simplified static title, hidden titlebar visibility, sidebar header under traffic lights,
        // and native NSMenuToolbarItem for ⋯ actions menu.
        guard let win = controller.window,
              win.title == "键盘快捷键",
              win.titleVisibility == .hidden,
              controller.sidebarTitleLabel.stringValue == "键盘快捷键",
              let moreItem = controller.moreToolbarItem,
              moreItem.isBordered,
              !moreItem.showsIndicator,
              moreItem.image != nil,
              moreItem.menu.items.count == 4,
              moreItem.menu.items.first?.title == "导出快捷键方案…"
        else {
            throw InkError("快捷键窗口标题隐藏、侧栏标题或原生 NSMenuToolbarItem 配置异常")
        }
        if let closeBtn = win.standardWindowButton(.closeButton), let sidebarView = controller.sidebarTitleLabel.superview {
            let lightsBottom = sidebarView.convert(closeBtn.bounds, from: closeBtn).maxY
            guard controller.sidebarTitleLabel.frame.minY > lightsBottom else {
                throw InkError("侧栏「键盘快捷键」标题未位于红绿灯下方: titleY=\(controller.sidebarTitleLabel.frame.minY) lightsBottom=\(lightsBottom)")
            }
        }
        controller.selectFilter(.category(.canvasGestures))
        guard win.title == "键盘快捷键" else {
            throw InkError("切换分类后窗口标题不应拼接分类后缀: \(win.title)")
        }

        // Conflict filter fallback must reset persisted LastFilter and keep static window title.
        let forcedKey = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.e))
        _ = memStore.assign(forcedKey, to: .toolBrush, force: true)
        controller.selectFilter(.conflicts)
        guard controller.selectedFilter == .conflicts,
              win.title == "键盘快捷键"
        else {
            throw InkError("回归 #7 前置状态异常：未能进入冲突过滤器或标题不正确")
        }
        memStore.reset(.toolBrush)
        guard controller.selectedFilter == .all,
              win.title == "键盘快捷键",
              memDefaults.string(forKey: "Inkstone.Shortcuts.LastFilter") == "all"
        else {
            throw InkError("回归 #7 失败：冲突清空回退到全部时未同步持久化过滤键或静态标题")
        }
    }

    // 8. Regression #2: Every non-gesture ShortcutAction is registered in main menu, rebound ⌘/⌃ shortcuts
    //    on the 5 newly-registered tool/brush actions dispatch via mainMenu, and 工具 → 自由变换 updates dynamically.
    studio.shortcuts.applyPreset(.inkstoneDefault)
    for action in ShortcutAction.allCases where action.kind != .canvasGesture {
        guard studio.shortcutMenuEntries.contains(where: { $0.action == action && !$0.titleOnly }) else {
            throw InkError("回归 #2 失败：非手势动作 \(action.rawValue) 未注册到主菜单 shortcutMenuEntries")
        }
    }

    let toolsMenu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "工具" })?.submenu
    guard let toolsTransformItem = toolsMenu?.items.first(where: { $0.title.hasPrefix("自由变换") }),
          toolsTransformItem.keyEquivalent.isEmpty,
          toolsTransformItem.title.hasSuffix("⌘T")
    else {
        throw InkError("回归 #2 失败：工具菜单「自由变换」初始状态应为无 keyEquivalent 且标题后缀 ⌘T")
    }
    let shiftCmdT = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.t, modifiers: [.command, .shift]))
    studio.shortcuts.replaceConflicts(assigning: shiftCmdT, to: .toolTransform)
    guard toolsTransformItem.keyEquivalent.isEmpty,
          toolsTransformItem.title.hasSuffix("⇧⌘T"),
          let editTransformItem = editMenu?.items.first(where: { $0.title == "自由变换" }),
          editTransformItem.keyEquivalent == "t",
          editTransformItem.keyEquivalentModifierMask == [.command, .shift]
    else {
        throw InkError("回归 #2 失败：重绑自由变换为 ⇧⌘T 后工具/编辑菜单未动态同步: tools=\(toolsTransformItem.title)")
    }
    studio.shortcuts.reset(.toolTransform)
    guard toolsTransformItem.title.hasSuffix("⌘T") else {
        throw InkError("回归 #2 失败：重置自由变换后工具菜单标题未恢复 ⌘T")
    }

    // Rebind the 5 newly-registered actions to ⌃ chords and verify mainMenu.performKeyEquivalent dispatches each!
    studio.use(.bucket)
    let ctrlFill = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.g, modifiers: .control))
    studio.shortcuts.replaceConflicts(assigning: ctrlFill, to: .toolCycleFill)
    guard NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(.keyDown, "g", code: KeyCodeMap.g, mods: .control)) == true,
          studio.tool == .gradient
    else {
        throw InkError("回归 #2 失败：重绑 toolCycleFill 为 ⌃G 后主菜单未触发切换油漆桶/渐变")
    }

    studio.use(.brush)
    studio.settings.size = 40
    studio.settings.profile.hardness = 0.5
    let ctrlSizeInc = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.digit8, modifiers: .control))
    let ctrlSizeDec = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.digit7, modifiers: .control))
    let ctrlHardInc = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.digit9, modifiers: .control))
    let ctrlHardDec = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.digit6, modifiers: .control))
    studio.shortcuts.replaceConflicts(assigning: ctrlSizeInc, to: .brushSizeIncrease)
    studio.shortcuts.replaceConflicts(assigning: ctrlSizeDec, to: .brushSizeDecrease)
    studio.shortcuts.replaceConflicts(assigning: ctrlHardInc, to: .brushHardnessIncrease)
    studio.shortcuts.replaceConflicts(assigning: ctrlHardDec, to: .brushHardnessDecrease)

    guard NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(.keyDown, "8", code: KeyCodeMap.digit8, mods: .control)) == true,
          studio.settings.size > 40.5
    else {
        throw InkError("回归 #2 失败：重绑 brushSizeIncrease 为 ⌃8 后主菜单未增大笔尖")
    }
    let sizeAfterInc = studio.settings.size
    guard NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(.keyDown, "7", code: KeyCodeMap.digit7, mods: .control)) == true,
          studio.settings.size < sizeAfterInc - 0.5
    else {
        throw InkError("回归 #2 失败：重绑 brushSizeDecrease 为 ⌃7 后主菜单未减小笔尖")
    }
    guard NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(.keyDown, "9", code: KeyCodeMap.digit9, mods: .control)) == true,
          studio.settings.profile.hardness > 0.52
    else {
        throw InkError("回归 #2 失败：重绑 brushHardnessIncrease 为 ⌃9 后主菜单未提高硬度")
    }
    let hardAfterInc = studio.settings.profile.hardness
    guard NSApp.mainMenu?.performKeyEquivalent(with: keyEvent(.keyDown, "6", code: KeyCodeMap.digit6, mods: .control)) == true,
          studio.settings.profile.hardness < hardAfterInc - 0.02
    else {
        throw InkError("回归 #2 失败：重绑 brushHardnessDecrease 为 ⌃6 后主菜单未降低硬度")
    }
    studio.shortcuts.applyPreset(.inkstoneDefault)

    // 9. Regression #3: shouldCaptureGestureKey must NOT hijack explicit key bindings sharing a gesture keyCode.
    studio.use(.brush)
    let shiftR = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.r, modifiers: .shift))
    studio.shortcuts.replaceConflicts(assigning: shiftR, to: .toolEraser)
    input.keyDown(with: keyEvent(.keyDown, "R", code: KeyCodeMap.r, mods: .shift))
    guard studio.tool == .eraser else {
        throw InkError("回归 #3 失败：显式绑定 ⇧R 到橡皮擦被 R+拖动 旋转手势劫持")
    }
    let optR = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.r, modifiers: .option))
    studio.shortcuts.replaceConflicts(assigning: optR, to: .toolSmudge)
    input.keyDown(with: keyEvent(.keyDown, "r", code: KeyCodeMap.r, mods: .option))
    guard studio.tool == .smudge else {
        throw InkError("回归 #3 失败：显式绑定 ⌥R 到涂抹工具被 R+拖动 旋转手势劫持")
    }
    // Rebind gestureRotate to ⌥+R and bind bare R to toolWand -> bare R must invoke toolWand, not pre-capture.
    let altRDrag = ShortcutBinding.gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.r, modifiers: .option))
    studio.shortcuts.replaceConflicts(assigning: altRDrag, to: .gestureRotate)
    studio.shortcuts.replaceConflicts(assigning: .key(KeyStroke(keyCode: KeyCodeMap.r)), to: .toolWand)
    input.keyDown(with: keyEvent(.keyDown, "r", code: KeyCodeMap.r))
    guard studio.tool == .wand else {
        throw InkError("回归 #3 失败：当手势为 ⌥+R 时显式绑定单键 R 到魔棒被手势预捕获劫持")
    }
    // Under Left-Handed preset (gestureRotate == '.'), explicit ⇧. must dispatch normally.
    studio.shortcuts.applyPreset(.leftHanded)
    studio.use(.bucket)
    studio.use(.brush)
    studio.shortcuts.replaceConflicts(assigning: .key(KeyStroke(keyCode: KeyCodeMap.period, modifiers: .shift)), to: .toolBucket)
    input.keyDown(with: keyEvent(.keyDown, ">", code: KeyCodeMap.period, mods: .shift))
    guard studio.tool == .bucket else {
        throw InkError("回归 #3 失败：左手预设下显式绑定 ⇧. 到油漆桶被 .+拖动 手势劫持 (tool=\(studio.tool))")
    }

    // Regression #8: ColorStudioView tooltips dynamically reflect Left-Handed preset shortcuts.
    func allTooltips(in view: NSView) -> [String] {
        var tips: [String] = []
        if let tip = view.toolTip, !tip.isEmpty { tips.append(tip) }
        for sub in view.subviews { tips.append(contentsOf: allTooltips(in: sub)) }
        return tips
    }
    let leftHandColorTips = allTooltips(in: studio.inspector.picker)
    guard leftHandColorTips.contains(where: { $0.contains("L") && $0.contains("透明色") }),
          leftHandColorTips.contains(where: { $0.contains("(')") && $0.contains("交换") }),
          leftHandColorTips.contains(where: { $0.contains("(⇧')") && $0.contains("黑白") }),
          !leftHandColorTips.contains(where: { $0.contains("(X)") || $0.contains("(D)") })
    else {
        throw InkError("回归 #8 失败：左手预设下 ColorStudioView 悬停提示仍残留硬编码 X/C/D: \(leftHandColorTips)")
    }

    // 10. Regression #4: cancelGesture() and resignFirstResponder() both revert mid-drag brush resize cleanly.
    studio.shortcuts.applyPreset(.inkstoneDefault)
    studio.use(.brush)
    studio.settings.size = 44
    studio.settings.profile.hardness = 0.55
    studio.stashActiveBrush()
    studio.flushWorkspace()
    let revBeforeCancel = studio.engine.doc.revision

    // 10a. cancelGesture() mid-drag reverts size & hardness and leaves gesture idle.
    input.flagsChanged(with: flagsEvent(ctrlOpt))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: ctrlOpt))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x + 28, y: center.y), mods: ctrlOpt))
    guard studio.activeTipSize > 60 else {
        throw InkError("回归 #4a 前置状态异常：拖动调笔尖未增大尺寸")
    }
    input.cancelGesture()
    input.flagsChanged(with: flagsEvent([]))
    guard abs(studio.activeTipSize - 44) < 0.01,
          abs(studio.currentBrushRecipe.size - 44) < 0.01,
          abs(studio.settings.profile.hardness - 0.55) < 0.001,
          !input.cancelBrushResize(),
          studio.engine.doc.revision == revBeforeCancel
    else {
        throw InkError("回归 #4a 失败：cancelGesture() 未恢复拖动前笔尖尺寸/硬度或未重置手势状态")
    }

    // 10b. resignFirstResponder() mid-drag reverts vertical hardness resize and exits .resizeBrush cleanly.
    studio.window.makeFirstResponder(input)
    input.flagsChanged(with: flagsEvent(ctrlOpt))
    input.mouseDown(with: mouseEvent(.leftMouseDown, viewPoint: center, mods: ctrlOpt))
    input.mouseDragged(with: mouseEvent(.leftMouseDragged, viewPoint: CGPoint(x: center.x, y: center.y - 36), mods: ctrlOpt))
    guard studio.settings.profile.hardness > 0.75 else {
        throw InkError("回归 #4b 前置状态异常：向上拖动调笔尖未提高硬度")
    }
    guard studio.window.makeFirstResponder(nil) else {
        throw InkError("回归 #4b 前置状态异常：未能使画布失去第一响应者焦点")
    }
    guard abs(studio.settings.profile.hardness - 0.55) < 0.01,
          abs(studio.currentBrushRecipe.profile.hardness - 0.55) < 0.01,
          abs(studio.activeTipSize - 44) < 0.01,
          !input.cancelBrushResize(),
          studio.engine.doc.revision == revBeforeCancel
    else {
        throw InkError("回归 #4b 失败：resignFirstResponder() 未恢复拖动前笔刷硬度/尺寸或未清理调笔尖状态")
    }

    print("PASS: custom shortcuts dispatch, Left-Handed preset, live menu/tooltip sync, hold-drag brush resize, ⌥+Space coexistence, and audit regressions (#1–#4, #7–#8)")
}
#endif
