#if INKSTONE_VERIFICATION
import AppKit

func verifyShortcutCore() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    func freshDefaults() -> UserDefaults {
        let suite = "inkstone.shortcut-core-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func keyEvent(_ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode
        )!
    }

    // 1. All 4 curated presets must validate cleanly with zero internal conflicts.
    for preset in ShortcutPresetID.allCases {
        let store = ShortcutStore(defaults: freshDefaults())
        store.applyPreset(preset)
        let conflicts = store.allConflicts()
        guard conflicts.isEmpty else {
            throw InkError("预设 \(preset.title) 存在内部快捷键冲突: \(conflicts)")
        }
        for action in ShortcutAction.allCases {
            if let binding = store.binding(for: action), let reason = store.validate(binding, for: action) {
                throw InkError("预设 \(preset.title) 中 \(action.rawValue) 绑定无效: \(reason)")
            }
        }
    }

    // 2. Verify required v1.2.0 actions & preset defaults (aligned with #6 & #7).
    let defaults = freshDefaults()
    let store = ShortcutStore(defaults: defaults)
    guard store.activePreset == .inkstoneDefault,
          store.displayString(for: .colorToggleTransparent) == "C",
          store.binding(for: .colorToggleBackgroundTransparent) == nil,
          store.displayString(for: .colorSwap) == "X",
          store.displayString(for: .colorResetDefault) == "D",
          store.binding(for: .eraserSyncToCurrentBrush) == nil,
          store.displayString(for: .eyedropperToggleSampleSource) == "⇧I",
          store.displayString(for: .gestureResizeBrush) == "⌃⌥ + 拖动",
          store.displayString(for: .gesturePan) == "空格 + 拖动",
          store.displayString(for: .gestureRotate) == "R + 拖动",
          store.displayString(for: .gestureRotateAlt) == "⌥ + 空格 + 拖动",
          store.displayString(for: .gestureEyedropper) == "⌥ + 点击/拖动"
    else {
        throw InkError("默认方案缺少或偏离 v1.2.0 预期绑定")
    }

    // Verify Apple HIG modifier ordering (⌃ ⌥ ⇧ ⌘).
    let allMods: ShortcutModifiers = [.command, .shift, .option, .control]
    guard allMods.displayString == "⌃⌥⇧⌘" else {
        throw InkError("修饰键显示顺序未遵守 Apple HIG ⌃⌥⇧⌘: \(allMods.displayString)")
    }

    // 3. Verify Left-Handed, CSP, and Photoshop presets.
    store.applyPreset(.leftHanded)
    guard store.displayString(for: .toolBrush) == "J",
          store.displayString(for: .toolEraser) == "K",
          store.displayString(for: .colorToggleTransparent) == "L",
          store.displayString(for: .toolPicker) == ";",
          store.displayString(for: .eyedropperToggleSampleSource) == "⇧;",
          store.displayString(for: .colorSwap) == "'",
          store.displayString(for: .colorResetDefault) == "⇧'",
          store.displayString(for: .editUndo) == "⌘⌫",
          store.displayString(for: .editRedo) == "⇧⌘⌫",
          store.displayString(for: .gestureResizeBrush) == "⌘⌥ + 拖动" || store.displayString(for: .gestureResizeBrush) == "⌥⌘ + 拖动",
          store.binding(for: .colorToggleBackgroundTransparent) == nil,
          store.binding(for: .eraserSyncToCurrentBrush) == nil
    else {
        throw InkError("左手绘图预设绑定不符合设计规范: resize=\(store.displayString(for: .gestureResizeBrush) ?? "nil")")
    }
    guard store.displayString(for: .gestureResizeBrush) == "⌥⌘ + 拖动" else {
        throw InkError("左手绘图调笔尖手势应遵循 HIG 修饰键顺序 ⌥⌘ + 拖动")
    }

    store.applyPreset(.cspFriendly)
    guard store.displayString(for: .toolBrush) == "P",
          store.displayString(for: .colorToggleTransparent) == "C",
          store.displayString(for: .gestureResizeBrush) == "⌥⌘ + 拖动",
          store.displayString(for: .gestureRotateAlt) == "⇧ + 空格 + 拖动"
    else {
        throw InkError("CSP 习惯预设绑定不符合预期")
    }

    store.applyPreset(.photoshopFriendly)
    guard store.displayString(for: .toolLiquify) == "⇧⌘X",
          store.displayString(for: .colorToggleTransparent) == "C",
          store.displayString(for: .gestureResizeBrush) == "⌃⌥ + 拖动"
    else {
        throw InkError("Photoshop 习惯预设绑定不符合预期")
    }

    // 4. Isolated UserDefaults persistence & sparse-override round-trip.
    store.applyPreset(.inkstoneDefault)
    let customBrushKey = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.t))
    let assignRes = store.assign(customBrushKey, to: .toolBrush)
    guard assignRes == .assigned, store.isCustomized(.toolBrush), store.customOverrideCount == 1 else {
        throw InkError("自定义画笔快捷键失败: \(assignRes)")
    }
    store.resizeGestureAdjustsHardness = false
    store.digitKeysSetOpacity = false

    let reloaded = ShortcutStore(defaults: defaults)
    guard reloaded.activePreset == .inkstoneDefault,
          reloaded.binding(for: .toolBrush) == customBrushKey,
          reloaded.isCustomized(.toolBrush),
          !reloaded.resizeGestureAdjustsHardness,
          !reloaded.digitKeysSetOpacity
    else {
        throw InkError("ShortcutStore 持久化重载后状态不一致")
    }

    // 5. JSON export & import round-trip + corrupted JSON rejection.
    let jsonData = try reloaded.exportJSON()
    let importedStore = ShortcutStore(defaults: freshDefaults())
    try importedStore.importJSON(jsonData)
    guard importedStore.configuration == reloaded.configuration else {
        throw InkError("JSON 导出/导入往返配置不一致")
    }
    var rejectedBadJSON = false
    do {
        try importedStore.importJSON(Data("not-json".utf8))
    } catch {
        rejectedBadJSON = true
    }
    guard rejectedBadJSON else { throw InkError("无效 JSON 应抛出导入错误") }

    // 6. Conflict detection, replace, swap, and reserved system shortcut rejection.
    let conflictStore = ShortcutStore(defaults: freshDefaults())
    let reservedCmdQ = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.q, modifiers: .command))
    if case .rejected = conflictStore.assign(reservedCmdQ, to: .fileSave) {
        // expected
    } else {
        throw InkError("系统保留快捷键 ⌘Q 应被拦截")
    }
    let reservedSpotlight = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.space, modifiers: .command))
    if case .rejected = conflictStore.assign(reservedSpotlight, to: .editSearch) {
        // expected
    } else {
        throw InkError("系统保留快捷键 ⌘空格 应被拦截")
    }
    let reservedInputSource = ShortcutBinding.gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: [.control, .option]))
    if case .rejected = conflictStore.assign(reservedInputSource, to: .gestureResizeBrush) {
        // expected
    } else {
        throw InkError("系统保留手势 ⌃⌥+空格 应被拦截")
    }

    // Assigning ⌥+Space+Drag to gestureResizeBrush must conflict with gestureRotateAlt, then replace cleanly.
    let altSpaceDrag = ShortcutBinding.gesture(CanvasGestureTrigger(keyCode: KeyCodeMap.space, modifiers: .option))
    guard conflictStore.assign(altSpaceDrag, to: .gestureResizeBrush) == .conflict([.gestureRotateAlt]) else {
        throw InkError("绑定 ⌥+空格+拖动 到调笔尖应检出与备用旋转手势冲突")
    }
    conflictStore.replaceConflicts(assigning: altSpaceDrag, to: .gestureResizeBrush)
    guard conflictStore.binding(for: .gestureResizeBrush) == altSpaceDrag,
          conflictStore.binding(for: .gestureRotateAlt) == nil,
          conflictStore.allConflicts().isEmpty
    else {
        throw InkError("替换冲突后应将 ⌥+空格+拖动 分配给调笔尖并解绑备用旋转")
    }

    // Swap B (brush) and E (eraser) atomically.
    let keyE = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.e))
    guard conflictStore.assign(keyE, to: .toolBrush) == .conflict([.toolEraser]),
          conflictStore.swapBinding(assigning: keyE, to: .toolBrush, with: .toolEraser),
          conflictStore.displayString(for: .toolBrush) == "E",
          conflictStore.displayString(for: .toolEraser) == "B",
          conflictStore.allConflicts().isEmpty
    else {
        throw InkError("交换画笔与橡皮擦快捷键失败")
    }

    // Cross-conflict: binding R as a key command must conflict with R+Drag canvas rotate gesture.
    let keyR = ShortcutBinding.key(KeyStroke(keyCode: KeyCodeMap.r))
    guard conflictStore.assign(keyR, to: .panelReference) == .conflict([.gestureRotate]) else {
        throw InkError("按键 R 应检出与 R+拖动 画布旋转手势的跨类型冲突")
    }

    // 7. CJK IME keyCode matching & menu accelerator safety (bare '/' must NOT be NSMenuItem.keyEquivalent).
    let cjkStore = ShortcutStore(defaults: freshDefaults())
    guard cjkStore.action(forKeyDown: keyEvent("【", keyCode: KeyCodeMap.leftBracket)) == .brushSizeDecrease,
          cjkStore.action(forKeyDown: keyEvent("】", keyCode: KeyCodeMap.rightBracket)) == .brushSizeIncrease,
          cjkStore.action(forKeyDown: keyEvent("【", keyCode: KeyCodeMap.leftBracket, modifiers: .shift)) == .brushHardnessDecrease,
          cjkStore.action(forKeyDown: keyEvent("】", keyCode: KeyCodeMap.rightBracket, modifiers: .shift)) == .brushHardnessIncrease,
          cjkStore.action(forKeyDown: keyEvent("、", keyCode: KeyCodeMap.backslash)) == .viewResetOrientation,
          cjkStore.action(forKeyDown: keyEvent("／", keyCode: KeyCodeMap.slash)) == .layerToggleAlphaLock,
          cjkStore.action(forKeyDown: keyEvent("\u{7f}", keyCode: KeyCodeMap.forwardDelete)) == .editClearPixels
    else {
        throw InkError("中文输入法符号或 ForwardDelete 键码匹配失败")
    }
    let alphaMenu = cjkStore.menuDisplay(for: .layerToggleAlphaLock)
    guard alphaMenu.keyEquivalent.isEmpty && alphaMenu.titleSuffix == "/" else {
        throw InkError("单键 / 不应直接绑定为 NSMenuItem.keyEquivalent，以免劫持文本输入")
    }
    let mergeMenu = cjkStore.menuDisplay(for: .layerMergeDown)
    guard mergeMenu.keyEquivalent == "e" && mergeMenu.modifiers == .command && mergeMenu.titleSuffix.isEmpty else {
        throw InkError("⌘E 应生成原生菜单快捷键映射")
    }

    // 8. Gesture specificity resolver (⌃⌥+Drag, ⌥+Space+Drag, Space+Drag, ⌥ Eyedropper, Z+⌥ Zoom).
    let gestureStore = ShortcutStore(defaults: freshDefaults())
    // Default preset: ⌃⌥ beats ⌥; ⌥+Space beats Space & ⌥; Z+⌥ beats ⌥; Space beats none; ⌥ alone -> eyedropper.
    guard gestureStore.resolveCanvasGesture(heldKeyCodes: [], modifiers: [.control, .option]) == .gestureResizeBrush,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [], modifiers: .option) == .gestureEyedropper,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.space], modifiers: []) == .gesturePan,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.space], modifiers: .option) == .gestureRotateAlt,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.z], modifiers: .option) == .toolZoom,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.r], modifiers: .shift) == .gestureRotate,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [], modifiers: [.command, .option]) == nil
    else {
        throw InkError("默认画布手势优先级解析失败")
    }

    // Rebind gestureResizeBrush to ⌥+Space+Drag: must beat Space pan and ⌥ eyedropper regardless of press order!
    gestureStore.replaceConflicts(assigning: altSpaceDrag, to: .gestureResizeBrush)
    guard gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.space], modifiers: .option) == .gestureResizeBrush,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.space], modifiers: []) == .gesturePan,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [], modifiers: .option) == .gestureEyedropper,
          gestureStore.resolveCanvasGesture(heldKeyCodes: [KeyCodeMap.space], modifiers: .option, toolSupportsBrushResize: false) == .gesturePan
    else {
        throw InkError("自定义 ⌥+空格+拖动 调笔尖手势共存解析失败")
    }

    // 9. ShortcutSettingsWindowController instantiation, live search, category filter, and preset switching.
    let uiStore = ShortcutStore(defaults: freshDefaults())
    let controller = ShortcutSettingsWindowController(store: uiStore)
    controller.window?.layoutIfNeeded()
    guard controller.window != nil, controller.visibleActions.count == ShortcutAction.allCases.count else {
        throw InkError("快捷键设置窗口初始化或全部列表计数异常")
    }

    controller.applySearch("透明")
    guard controller.visibleActions.contains(.colorToggleTransparent),
          controller.visibleActions.contains(.colorToggleBackgroundTransparent)
    else {
        throw InkError("搜索「透明」未命中透明色相关操作")
    }

    controller.applySearch("eyedropper")
    guard controller.visibleActions.contains(.toolPicker),
          controller.visibleActions.contains(.eyedropperToggleSampleSource)
    else {
        throw InkError("英文别名搜索「eyedropper」未命中吸管命令")
    }

    controller.applySearch("")
    controller.selectFilter(.category(.canvasGestures))
    guard controller.visibleActions.count == 5,
          controller.visibleActions.contains(.gestureResizeBrush)
    else {
        throw InkError("切换至画布手势分类过滤异常")
    }

    controller.selectPreset(.leftHanded, skipConfirmation: true)
    guard uiStore.activePreset == .leftHanded,
          controller.presetPopUp.titleOfSelectedItem?.contains("左手绘图") == true
    else {
        throw InkError("设置窗口切换左手绘图预设未同步")
    }

    // Exercise inline conflict/rejection feedback and recorder lookup on the settings UI.
    controller.selectPreset(.inkstoneDefault, skipConfirmation: true)
    controller.selectFilter(.category(.canvasGestures))
    guard controller.recorder(for: .gestureResizeBrush) != nil else {
        throw InkError("画布手势分类未创建拖动调笔尖录制胶囊")
    }
    controller.simulateRecord(altSpaceDrag, for: .gestureResizeBrush)
    guard uiStore.binding(for: .gestureResizeBrush) != altSpaceDrag else {
        throw InkError("存在冲突时应展示内联冲突提示而非静默覆盖")
    }
    controller.simulateRecord(.key(KeyStroke(keyCode: KeyCodeMap.q, modifiers: .command)), for: .gestureResizeBrush)
    guard uiStore.binding(for: .gestureResizeBrush) == .gesture(CanvasGestureTrigger(keyCode: nil, modifiers: [.control, .option])) else {
        throw InkError("无效或保留快捷键应被内联拒绝并保持原绑定")
    }

    controller.close()
    print("PASS: ShortcutStore presets, persistence, JSON roundtrip, conflicts, CJK IME, gesture specificity, and settings UI")
}
#endif
