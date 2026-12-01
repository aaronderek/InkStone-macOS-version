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

    print("PASS: custom shortcuts dispatch, Left-Handed preset, live menu/tooltip sync, hold-drag brush resize, and ⌥+Space coexistence")
}
#endif
