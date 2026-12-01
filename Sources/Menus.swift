import AppKit

private final class CommandBox: NSObject {
    let call: () -> Void
    init(_ call: @escaping () -> Void) { self.call = call }
    @objc func run(_ sender: Any?) { call() }
}

private final class MenuStateDelegate: NSObject, NSMenuDelegate {
    let update: () -> Void
    init(_ update: @escaping () -> Void) { self.update = update }
    func menuNeedsUpdate(_ menu: NSMenu) { update() }
}

extension Studio {
    @discardableResult func item(
        _ menu: NSMenu, _ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
        _ fn: @escaping () -> Void
    ) -> NSMenuItem {
        let box = CommandBox(fn)
        let item = NSMenuItem(title: title, action: #selector(CommandBox.run(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.representedObject = box
        item.target = box
        menu.addItem(item)
        return item
    }

    @discardableResult func menuItem(
        _ menu: NSMenu, _ baseTitle: String, action: ShortcutAction, register: Bool = true,
        titleOnly: Bool = false, _ fn: @escaping () -> Void
    ) -> NSMenuItem {
        let mi = item(menu, baseTitle, "", [], fn)
        applyShortcut(action, baseTitle: baseTitle, to: mi, titleOnly: titleOnly)
        if register {
            shortcutMenuEntries.append((action, mi, baseTitle, titleOnly))
        }
        return mi
    }

    @discardableResult func contextItem(
        _ menu: NSMenu, _ baseTitle: String, action: ShortcutAction, _ fn: @escaping () -> Void
    ) -> NSMenuItem {
        let mi = item(menu, baseTitle, "", [], fn)
        if let key = shortcuts.displayString(for: action), !key.isEmpty {
            mi.title = "\(baseTitle)    \(key)"
        }
        return mi
    }

    func applyShortcut(_ action: ShortcutAction, baseTitle: String, to item: NSMenuItem, titleOnly: Bool = false) {
        if titleOnly {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
            let key = shortcuts.displayString(for: action) ?? ""
            item.title = key.isEmpty ? baseTitle : "\(baseTitle)    \(key)"
            return
        }
        let display = shortcuts.menuDisplay(for: action)
        item.keyEquivalent = display.keyEquivalent
        item.keyEquivalentModifierMask = display.modifiers
        item.title = display.titleSuffix.isEmpty ? baseTitle : "\(baseTitle)    \(display.titleSuffix)"
    }

    func syncShortcutMenus() {
        for entry in shortcutMenuEntries {
            applyShortcut(entry.action, baseTitle: entry.baseTitle, to: entry.item, titleOnly: entry.titleOnly)
        }
    }

    func layerMenu(registerShortcuts: Bool = false) -> NSMenu {
        let m = NSMenu(title: "图层")
        menuItem(m, "新建图层", action: .layerNew, register: registerShortcuts) { self.engine.add(.paint) }
        menuItem(m, "新建空组", action: .layerNewGroup, register: registerShortcuts) { self.engine.add(.group) }
        menuItem(m, "从当前图层建立组", action: .layerGroupActive, register: registerShortcuts) { self.engine.groupActive() }
        menuItem(m, "显示或隐藏当前图层", action: .layerToggleVisible, register: registerShortcuts) {
            self.engine.attribute(self.engine.doc.active, "图层可见性") { $0.visible.toggle() }
        }
        item(m, "展开或折叠当前组") {
            if self.engine.doc.layers[self.engine.doc.active]?.info.kind == .group {
                self.inspector.toggleFold(self.engine.doc.active)
            }
        }
        menuItem(m, "复制图层", action: .layerDuplicate, register: registerShortcuts) { self.engine.duplicate() }
        menuItem(m, "重命名…", action: .layerRename, register: registerShortcuts) { self.rename(self.engine.doc.active) }
        m.addItem(.separator())
        menuItem(m, "上移一层", action: .layerMoveUp, register: registerShortcuts) { self.engine.shiftLayer(1) }
        menuItem(m, "下移一层", action: .layerMoveDown, register: registerShortcuts) { self.engine.shiftLayer(-1) }
        item(m, "移出当前组") {
            let d = self.engine.doc
            let id = d.active
            guard let p = d.parent(of: id) else { return }
            let gp = d.parent(of: p)
            let list = d.children(gp)
            self.engine.moveLayer(id, into: gp, at: (list.firstIndex(of: p) ?? 0) + 1)
        }
        m.addItem(.separator())
        let masks = NSMenuItem()
        masks.title = "图层蒙版"
        masks.submenu = layerMaskMenu(registerShortcuts: registerShortcuts)
        m.addItem(masks)
        menuItem(m, "创建或释放剪切蒙版", action: .layerToggleClipping, register: registerShortcuts) { self.engine.toggleClip() }
        menuItem(m, "锁定透明像素", action: .layerToggleAlphaLock, register: registerShortcuts) { self.engine.toggleLock() }
        menuItem(m, "载入图层像素", action: .layerLoadAlpha, register: registerShortcuts) { self.engine.selectAlpha(self.engine.doc.active) }
        menuItem(m, "渐变映射…", action: .panelGradientMap, register: registerShortcuts) { self.showGradientPanel() }
        m.addItem(.separator())
        menuItem(m, "向下合并", action: .layerMergeDown, register: registerShortcuts) {
            guard let owner = self.window, owner.isKeyWindow || NSApp.keyWindow?.parent === owner else { return }
            self.stage.input.endContact()
            self.engine.mergeDown()
        }
        menuItem(m, "合并当前组", action: .layerMergeGroup, register: registerShortcuts) { self.engine.mergeGroup() }
        menuItem(m, "合并可见图层", action: .layerMergeVisible, register: registerShortcuts) { self.engine.mergeVisible() }
        menuItem(m, "删除图层", action: .layerDelete, register: registerShortcuts) { self.engine.removeLayer() }
        return m
    }

    func layerMaskMenu(registerShortcuts: Bool = false) -> NSMenu {
        let menu = NSMenu(title: "图层蒙版")
        menu.autoenablesItems = false
        let reveal = item(menu, "显示全部") { self.engine.createLayerMask(.white) }
        let hide = item(menu, "隐藏全部") { self.engine.createLayerMask(.black) }
        let selected = item(menu, "显示选区") { self.engine.createLayerMask(.revealSelection) }
        let inverse = item(menu, "隐藏选区") { self.engine.createLayerMask(.hideSelection) }
        menu.addItem(.separator())
        let pixels = item(menu, "编辑图层内容") { self.engine.active(self.engine.doc.active) }
        let edit = item(menu, "编辑蒙版") { self.engine.active(self.engine.doc.active, mask: true) }
        let preview = menuItem(menu, "单独查看蒙版", action: .layerMaskToggleSolo, register: registerShortcuts) {
            self.engine.toggleMaskPreview()
        }
        let load = item(menu, "将蒙版载入选区") { self.engine.selectLayerMask(self.engine.doc.active) }
        let invert = item(menu, "反相蒙版") { self.engine.invertLayerMask() }
        let toggle = menuItem(menu, "停用蒙版", action: .layerMaskToggleEnabled, register: registerShortcuts) {
            self.engine.toggleLayerMask()
        }
        menu.addItem(.separator())
        let apply = item(menu, "应用蒙版") { self.engine.removeLayerMask(applying: true) }
        let discard = item(menu, "移除蒙版") { self.engine.removeLayerMask(applying: false) }
        let delegate = MenuStateDelegate { [weak self] in
            guard let self, let layer = self.engine.doc.layers[self.engine.doc.active] else { return }
            let engine = self.engine
            let mask = layer.layerMask
            let canCreate = mask == nil && layer.info.kind != .paper
            for action in [reveal, hide] { action.isEnabled = canCreate }
            for action in [selected, inverse] { action.isEnabled = canCreate && engine.mask != nil }
            for action in [pixels, edit, preview, load, invert, toggle, apply, discard] { action.isEnabled = mask != nil }
            pixels.state = mask != nil && !engine.doc.editingMask ? .on : .off
            edit.state = engine.doc.editingMask ? .on : .off
            preview.state = engine.doc.editingMask && engine.soloMask ? .on : .off
            self.applyShortcut(.layerMaskToggleEnabled, baseTitle: mask?.enabled == false ? "启用蒙版" : "停用蒙版", to: toggle)
            apply.title = layer.info.kind == .group ? "应用蒙版并合并组" : "应用蒙版"
        }
        delegate.update()
        menu.delegate = delegate
        objc_setAssociatedObject(menu, "InkstoneMaskMenu", delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return menu
    }

    func menus() {
        shortcutMenuEntries.removeAll()
        let bar = NSMenu()
        func attach(_ m: NSMenu) {
            let i = NSMenuItem()
            i.submenu = m
            bar.addItem(i)
        }

        let app = NSMenu(title: "砚绘")
        item(app, "关于砚绘") { AboutWindowController.shared.show() }
        app.addItem(.separator())
        item(app, "快捷键设置…", ",", .command) { self.openShortcutSettings() }
        app.addItem(.separator())
        item(app, "隐藏砚绘", "h") { NSApp.hide(nil) }
        item(app, "退出砚绘", "q") { NSApp.terminate(nil) }
        attach(app)

        let file = NSMenu(title: "文件")
        file.autoenablesItems = false
        menuItem(file, "新建画布…", action: .fileNew) {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.createNewCanvas()
            } else {
                self.showNewCanvasSheet()
            }
        }
        menuItem(file, "打开或导入 PSD/图片…", action: .fileOpen) {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.importFilesPanel()
            } else {
                self.openPanel()
            }
        }
        let placeImageItem = menuItem(file, "添加图片为图层…", action: .filePlaceImage) { self.placeImagePanel() }
        let propsItem = menuItem(file, "画布属性…", action: .fileCanvasProperties) { self.showCanvasPropertiesSheet() }
        let renameItem = item(file, "重命名作品…") { self.documentToolbar.renameFromTitle() }
        let returnGalleryItem = menuItem(file, "返回作品库", action: .fileReturnGallery) { self.returnToGallery() }
        file.addItem(.separator())
        let saveItem = menuItem(file, "保存画稿", action: .fileSave) { self.save() }
        let saveAsItem = menuItem(file, "另存为…", action: .fileSaveAs) { self.writeProject(forcePanel: true) }
        let exportItem = menuItem(file, "导出 PNG / JPEG…", action: .fileExport) {
            if self.gallery?.window?.isKeyWindow == true, let g = self.gallery {
                g.exportSelectedProject()
            } else {
                self.exportDialog()
            }
        }
        file.addItem(.separator())
        item(file, "作品锁与触控 ID 设置…") { self.openVaultSettings() }
        file.addItem(.separator())
        let closeItem = item(file, "关闭", "w") {
            (NSApp.keyWindow ?? self.window ?? self.gallery?.window)?.performClose(nil)
        }
        let fileDelegate = MenuStateDelegate { [weak self] in
            guard let self else { return }
            let studioVisible = self.window?.isVisible == true
            let galleryKey = self.gallery?.window?.isKeyWindow == true
            placeImageItem.isEnabled = studioVisible && !galleryKey
            propsItem.isEnabled = studioVisible && !galleryKey
            renameItem.isEnabled = studioVisible && !galleryKey
            returnGalleryItem.isEnabled = studioVisible
            saveItem.isEnabled = studioVisible && !galleryKey
            saveAsItem.isEnabled = studioVisible && !galleryKey
            if galleryKey {
                exportItem.isEnabled = self.gallery?.selectedProject != nil
            } else {
                exportItem.isEnabled = studioVisible
            }
            closeItem.isEnabled = NSApp.keyWindow != nil || studioVisible || (self.gallery?.window?.isVisible == true)
        }
        file.delegate = fileDelegate
        objc_setAssociatedObject(file, "InkstoneMenuDelegate", fileDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        attach(file)

        let edit = NSMenu(title: "编辑")
        menuItem(edit, "撤销", action: .editUndo) { self.engine.undo() }
        menuItem(edit, "重做", action: .editRedo) { self.engine.redo() }
        edit.addItem(.separator())
        for (name, key, sel) in [
            ("剪切", "x", #selector(NSText.cut(_:))),
            ("复制", "c", #selector(NSText.copy(_:))),
            ("粘贴", "v", #selector(NSText.paste(_:))),
        ] {
            edit.addItem(withTitle: name, action: sel, keyEquivalent: key)
        }
        menuItem(edit, "搜索…", action: .editSearch) {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.focusSearch(nil)
            } else if self.window?.isVisible == true {
                self.showBrushLibrary()
                self.inspector.library.focusSearch()
            }
        }
        menuItem(edit, "用前景色填充", action: .editFillForeground) {
            if self.isTransparentForeground {
                self.engine.clearPixels()
            } else {
                self.engine.editPixels(fill: self.settings.color)
            }
        }
        menuItem(edit, "用背景色填充", action: .editFillBackground) {
            if self.isTransparentBackground {
                self.engine.clearPixels()
            } else {
                self.engine.editPixels(fill: self.background)
            }
        }
        menuItem(edit, "清除选中像素", action: .editClearPixels) { self.engine.clearPixels() }
        edit.addItem(.separator())
        menuItem(edit, "自由变换", action: .toolTransform) { self.use(.transform) }
        menuItem(edit, "水平翻转", action: .transformFlipH) {
            self.use(.transform)
            self.engine.relativeTransform(scaleX: -1)
        }
        menuItem(edit, "垂直翻转", action: .transformFlipV) {
            self.use(.transform)
            self.engine.relativeTransform(scaleY: -1)
        }
        menuItem(edit, "顺时针旋转 90°", action: .transformRotate90) {
            self.use(.transform)
            self.engine.relativeTransform(angle: .pi / 2)
        }
        attach(edit)

        attach(layerMenu(registerShortcuts: true))

        let tools = NSMenu(title: "工具")
        for t in Tool.allCases {
            if t == .transform {
                menuItem(tools, t.title, action: .toolTransform, titleOnly: true) { self.use(.transform) }
            } else {
                menuItem(tools, t.title, action: ShortcutAction.forTool(t)) { self.use(t) }
            }
        }
        menuItem(tools, "切换油漆桶与渐变", action: .toolCycleFill) { _ = self.performShortcutAction(.toolCycleFill) }
        menuItem(tools, "切换柳叶铺色与擦除", action: .toolWillowMode) { self.setWillowMode(self.willowMode == .fill ? .erase : .fill) }
        let eyedropperCurrentLayerItem = menuItem(tools, "吸管仅取样当前图层", action: .eyedropperToggleSampleSource) {
            self.toggleEyedropperSampleSource()
        }
        tools.addItem(.separator())

        menuItem(tools, "减小笔尖大小", action: .brushSizeDecrease) { _ = self.performShortcutAction(.brushSizeDecrease) }
        menuItem(tools, "增大笔尖大小", action: .brushSizeIncrease) { _ = self.performShortcutAction(.brushSizeIncrease) }
        menuItem(tools, "降低笔刷硬度", action: .brushHardnessDecrease) { _ = self.performShortcutAction(.brushHardnessDecrease) }
        menuItem(tools, "提高笔刷硬度", action: .brushHardnessIncrease) { _ = self.performShortcutAction(.brushHardnessIncrease) }
        tools.addItem(.separator())

        menuItem(tools, "打开笔刷库", action: .panelBrushLibrary) { self.showBrushLibrary() }
        item(tools, "导入外部笔刷…") {
            self.showBrushLibrary()
            self.inspector.library.importExternalBrushes()
        }
        menuItem(tools, "显示笔刷参数", action: .panelBrushParams) { self.showBrushParameters() }
        menuItem(tools, "橡皮同步当前画笔", action: .eraserSyncToCurrentBrush) { self.syncEraserToCurrentBrush() }
        let pSizeItem = menuItem(tools, "切换笔压控制大小", action: .brushTogglePressureSize) {
            if !self.tool.isBrushStroke { self.use(.brush) }
            self.settings.profile.pressureSizeEnabled.toggle()
            self.syncBrushUI()
        }
        let pOpacityItem = menuItem(tools, "切换笔压控制不透明度", action: .brushTogglePressureOpacity) {
            if !self.tool.isBrushStroke { self.use(.brush) }
            self.settings.profile.pressureOpacityEnabled.toggle()
            self.syncBrushUI()
        }
        let pFlowItem = menuItem(tools, "切换笔压控制流量", action: .brushTogglePressureFlow) {
            if !self.tool.isBrushStroke { self.use(.brush) }
            self.settings.profile.pressureFlowEnabled.toggle()
            self.syncBrushUI()
        }
        tools.addItem(.separator())

        let colorModes = NSMenu(title: "颜色模式")
        var colorModeItems: [(ColorPickerMode, NSMenuItem)] = []
        for mode in ColorPickerMode.allCases {
            let mi = item(colorModes, mode.title) {
                self.inspector.selectTab(0)
                self.inspector.picker.setMode(mode)
                self.colorPopover.colorView.setMode(mode)
            }
            colorModeItems.append((mode, mi))
        }
        let cmItem = NSMenuItem()
        cmItem.title = "颜色模式"
        cmItem.submenu = colorModes
        tools.addItem(cmItem)

        item(tools, "前景色…") { self.colorPanel() }
        let transparentFGItem = menuItem(tools, "透明色（画笔橡皮模式）", action: .colorToggleTransparent) { self.toggleTransparentInk() }
        let transparentBGItem = menuItem(tools, "将背景色设为透明", action: .colorToggleBackgroundTransparent) { self.toggleBackgroundTransparent() }
        menuItem(tools, "交换前景和背景色", action: .colorSwap) { self.swapColors() }
        menuItem(tools, "恢复默认黑白色", action: .colorResetDefault) { self.resetDefaultColors() }
        let pigmentItem = menuItem(tools, "切换颜料混色", action: .brushTogglePigment) {
            self.settings.pigment.toggle()
            self.root.updateOptions()
        }
        let axisLockItem = menuItem(tools, "切换涂抹双轴锁定", action: .smudgeToggleAxisLock) {
            self.settings.axisLock.toggle()
            self.root.updateOptions()
        }
        let toolsDelegate = MenuStateDelegate { [weak self] in
            guard let self else { return }
            eyedropperCurrentLayerItem.state = self.eyedropperSampleSource == .currentLayer ? .on : .off
            transparentFGItem.state = self.isTransparentForeground ? .on : .off
            transparentBGItem.state = self.isTransparentBackground ? .on : .off
            pSizeItem.state = self.settings.profile.pressureSizeEnabled ? .on : .off
            pOpacityItem.state = self.settings.profile.pressureOpacityEnabled ? .on : .off
            pFlowItem.state = self.settings.profile.pressureFlowEnabled ? .on : .off
            pigmentItem.state = self.settings.pigment ? .on : .off
            axisLockItem.state = self.settings.axisLock ? .on : .off
            for (mode, mi) in colorModeItems {
                mi.state = self.inspector.picker.mode == mode ? .on : .off
            }
        }
        tools.delegate = toolsDelegate
        objc_setAssociatedObject(tools, "InkstoneMenuDelegate", toolsDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        attach(tools)

        let select = NSMenu(title: "选择")
        select.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menuItem(select, "取消选择", action: .selectionDeselect) { self.clearSelection() }
        menuItem(select, "反向", action: .selectionInvert) { self.invertSelection() }
        item(select, "载入当前图层像素") { self.engine.selectAlpha(self.engine.doc.active) }
        let loadMask = item(select, "将蒙版载入选区") { self.engine.selectLayerMask(self.engine.doc.active) }
        select.addItem(.separator())
        let wandContiguousItem = item(select, "魔棒连续选取") {
            self.settings.wandContiguous.toggle()
            self.root.updateOptions()
        }
        let wandAllLayersItem = item(select, "魔棒取样所有图层") {
            self.settings.wandSampleAllLayers.toggle()
            self.root.updateOptions()
        }
        let wandAntiAliasItem = item(select, "魔棒平滑边缘") {
            self.settings.wandAntiAlias.toggle()
            self.root.updateOptions()
        }
        menuItem(select, "羽化/扩展选区…", action: .selectionRefine) { self.refineSelectionDialog() }
        let selectDelegate = MenuStateDelegate { [weak self] in
            guard let self else { return }
            loadMask.isHidden = self.engine.doc.layers[self.engine.doc.active]?.layerMask == nil
            wandContiguousItem.state = self.settings.wandContiguous ? .on : .off
            wandAllLayersItem.state = self.settings.wandSampleAllLayers ? .on : .off
            wandAntiAliasItem.state = self.settings.wandAntiAlias ? .on : .off
        }
        select.delegate = selectDelegate
        objc_setAssociatedObject(select, "InkstoneMenuDelegate", selectDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        attach(select)

        let view = NSMenu(title: "视图")
        menuItem(view, "适合窗口", action: .viewFit) { self.stage.fit() }
        menuItem(view, "实际像素", action: .viewActualPixels) { self.stage.setPixelZoom(1) }
        menuItem(view, "放大", action: .viewZoomIn) { self.stage.setZoom(self.stage.zoom * 1.25) }
        menuItem(view, "缩小", action: .viewZoomOut) { self.stage.setZoom(self.stage.zoom / 1.25) }
        view.addItem(.separator())
        let flipHItem = menuItem(view, "水平翻转视图", action: .viewFlipHorizontal) { self.stage.flipHorizontal() }
        let flipVItem = menuItem(view, "垂直翻转视图", action: .viewFlipVertical) { self.stage.flipVertical() }
        menuItem(view, "向左旋转 15°", action: .viewRotateLeft) { self.stage.rotateBy(-.pi / 12) }
        menuItem(view, "向右旋转 15°", action: .viewRotateRight) { self.stage.rotateBy(.pi / 12) }
        menuItem(view, "重置旋转与翻转", action: .viewResetOrientation) { self.stage.resetViewOrientation() }
        view.addItem(.separator())
        menuItem(view, "显示或隐藏检查器", action: .panelToggleInspector) { self.toggleInspector() }
        for kind in StudioPanel.allCases {
            item(view, "悬浮" + kind.title) { self.panels.detach(kind) }
        }
        let referenceItem = menuItem(view, "参考图", action: .panelReference) { self.showReferenceWindow() }
        let viewDelegate = MenuStateDelegate { [weak self] in
            guard let self else { return }
            flipHItem.state = self.stage.flippedH ? .on : .off
            flipVItem.state = self.stage.flippedV ? .on : .off
            referenceItem.state = self.isReferenceWindowVisible ? .on : .off
        }
        view.delegate = viewDelegate
        objc_setAssociatedObject(view, "InkstoneMenuDelegate", viewDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        item(view, "自定工具栏…") { self.window.runToolbarCustomizationPalette(nil) }
        menuItem(view, "进入或退出全屏", action: .viewToggleFullScreen) { self.window.toggleFullScreen(nil) }
        attach(view)

        let help = NSMenu(title: "帮助")
        item(help, "砚绘新特性") { [weak self] in
            WhatsNewWindowController.shared.show(
                anchorWindow: NSApp.mainWindow ?? self?.window ?? self?.gallery?.window,
                replay: true,
                onOpenShortcutSettings: { [weak self] in self?.openShortcutSettings() }
            )
        }
        help.addItem(.separator())
        item(help, "键盘快捷键…") { self.openShortcutSettings() }
        attach(help)

        NSApp.mainMenu = bar
        NSApp.helpMenu = help
    }

    func refineSelectionDialog() {
        guard engine.mask != nil else {
            note("请先建立选区")
            return
        }
        let alert = NSAlert()
        alert.messageText = "羽化/扩展选区"
        alert.informativeText = "正数向外扩展选区，负数向内收缩；羽化半径以像素为单位。"
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")

        let panel = Plane()
        panel.frame.size = CGSize(width: 260, height: 54)
        let expandField = NSTextField(string: "\(settings.wandExpand)")
        let featherField = NSTextField(string: "\(Int(settings.wandFeather.rounded()))")

        for (i, pair) in [("扩展/收缩 (px)", expandField), ("羽化半径 (px)", featherField)].enumerated() {
            let x = CGFloat(i) * 134
            let label = Theme.label(pair.0, 11, .medium, color: Theme.secondary)
            label.frame = CGRect(x: x, y: 0, width: 120, height: 16)
            panel.addSubview(label)
            pair.1.frame = CGRect(x: x, y: 20, width: 120, height: 24)
            panel.addSubview(pair.1)
        }
        alert.accessoryView = panel
        alert.window.initialFirstResponder = expandField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let expand = clamp(expandField.integerValue, -64, 64)
        let feather = clamp(featherField.floatValue, 0, 64)
        settings.wandExpand = expand
        settings.wandFeather = feather
        root.updateOptions()
        engine.refineSelection(expand: expand, feather: feather)
    }
}
