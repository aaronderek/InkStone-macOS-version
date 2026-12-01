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

    func layerMenu() -> NSMenu {
        let m = NSMenu(title: "图层")
        item(m, "新建图层", "n", [.command, .shift]) { self.engine.add(.paint) }
        item(m, "新建空组") { self.engine.add(.group) }
        item(m, "从当前图层建立组", "g") { self.engine.groupActive() }
        item(m, "显示或隐藏当前图层") { self.engine.attribute(self.engine.doc.active, "图层可见性") { $0.visible.toggle() } }
        item(m, "展开或折叠当前组") {
            if self.engine.doc.layers[self.engine.doc.active]?.info.kind == .group {
                self.inspector.toggleFold(self.engine.doc.active)
            }
        }
        item(m, "复制图层", "j") { self.engine.duplicate() }
        item(m, "重命名…") { self.rename(self.engine.doc.active) }
        m.addItem(.separator())
        item(m, "上移一层", "]") { self.engine.shiftLayer(1) }
        item(m, "下移一层", "[") { self.engine.shiftLayer(-1) }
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
        masks.submenu = layerMaskMenu()
        m.addItem(masks)
        item(m, "创建或释放剪切蒙版", "g", [.command, .option]) { self.engine.toggleClip() }
        item(m, "锁定透明像素", "/", []) { self.engine.toggleLock() }
        item(m, "载入图层像素") { self.engine.selectAlpha(self.engine.doc.active) }
        item(m, "渐变映射…") { self.showGradientPanel() }
        m.addItem(.separator())
        item(m, "向下合并", "e") {
            guard let owner = self.window, owner.isKeyWindow || NSApp.keyWindow?.parent === owner else { return }
            self.stage.input.endContact()
            self.engine.mergeDown()
        }
        item(m, "合并当前组") { self.engine.mergeGroup() }
        item(m, "合并可见图层", "e", [.command, .shift]) { self.engine.mergeVisible() }
        item(m, "删除图层") { self.engine.removeLayer() }
        return m
    }

    func layerMaskMenu() -> NSMenu {
        let menu = NSMenu(title: "图层蒙版")
        menu.autoenablesItems = false
        let reveal = item(menu, "显示全部") { self.engine.createLayerMask(.white) }
        let hide = item(menu, "隐藏全部") { self.engine.createLayerMask(.black) }
        let selected = item(menu, "显示选区") { self.engine.createLayerMask(.revealSelection) }
        let inverse = item(menu, "隐藏选区") { self.engine.createLayerMask(.hideSelection) }
        menu.addItem(.separator())
        let pixels = item(menu, "编辑图层内容") { self.engine.active(self.engine.doc.active) }
        let edit = item(menu, "编辑蒙版") { self.engine.active(self.engine.doc.active, mask: true) }
        let preview = item(menu, "单独查看蒙版") { self.engine.toggleMaskPreview() }
        let load = item(menu, "将蒙版载入选区") { self.engine.selectLayerMask(self.engine.doc.active) }
        let invert = item(menu, "反相蒙版") { self.engine.invertLayerMask() }
        let toggle = item(menu, "停用蒙版") { self.engine.toggleLayerMask() }
        menu.addItem(.separator())
        let apply = item(menu, "应用蒙版") { self.engine.removeLayerMask(applying: true) }
        let discard = item(menu, "移除蒙版") { self.engine.removeLayerMask(applying: false) }
        let delegate = MenuStateDelegate { [weak self] in
            guard let engine = self?.engine, let layer = engine.doc.layers[engine.doc.active] else { return }
            let mask = layer.layerMask
            let canCreate = mask == nil && layer.info.kind != .paper
            for action in [reveal, hide] { action.isEnabled = canCreate }
            for action in [selected, inverse] { action.isEnabled = canCreate && engine.mask != nil }
            for action in [pixels, edit, preview, load, invert, toggle, apply, discard] { action.isEnabled = mask != nil }
            pixels.state = mask != nil && !engine.doc.editingMask ? .on : .off
            edit.state = engine.doc.editingMask ? .on : .off
            preview.state = engine.doc.editingMask && engine.soloMask ? .on : .off
            toggle.title = mask?.enabled == false ? "启用蒙版" : "停用蒙版"
            apply.title = layer.info.kind == .group ? "应用蒙版并合并组" : "应用蒙版"
        }
        delegate.update()
        menu.delegate = delegate
        objc_setAssociatedObject(menu, "InkstoneMaskMenu", delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return menu
    }

    func menus() {
        let bar = NSMenu()
        func attach(_ m: NSMenu) {
            let i = NSMenuItem()
            i.submenu = m
            bar.addItem(i)
        }

        let app = NSMenu(title: "砚绘")
        item(app, "关于砚绘") { AboutWindowController.shared.show() }
        app.addItem(.separator())
        item(app, "隐藏砚绘", "h") { NSApp.hide(nil) }
        item(app, "退出砚绘", "q") { NSApp.terminate(nil) }
        attach(app)

        let file = NSMenu(title: "文件")
        file.autoenablesItems = false
        item(file, "新建画布…", "n") {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.createNewCanvas()
            } else {
                self.showNewCanvasSheet()
            }
        }
        item(file, "打开或导入 PSD/图片…", "o") {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.importFilesPanel()
            } else {
                self.openPanel()
            }
        }
        let placeImageItem = item(file, "添加图片为图层…") { self.placeImagePanel() }
        let propsItem = item(file, "画布属性…") { self.showCanvasPropertiesSheet() }
        let renameItem = item(file, "重命名作品…") { self.documentToolbar.renameFromTitle() }
        let returnGalleryItem = item(file, "返回作品库", "g", [.command, .shift]) { self.returnToGallery() }
        file.addItem(.separator())
        let saveItem = item(file, "保存画稿", "s") { self.save() }
        let saveAsItem = item(file, "另存为…", "s", [.command, .shift]) { self.writeProject(forcePanel: true) }
        let exportItem = item(file, "导出 PNG / JPEG…", "e", [.command, .option, .shift]) {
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
        item(edit, "撤销", "z") { self.engine.undo() }
        item(edit, "重做", "z", [.command, .shift]) { self.engine.redo() }
        edit.addItem(.separator())
        for (name, key, sel) in [
            ("剪切", "x", #selector(NSText.cut(_:))),
            ("复制", "c", #selector(NSText.copy(_:))),
            ("粘贴", "v", #selector(NSText.paste(_:))),
        ] {
            edit.addItem(withTitle: name, action: sel, keyEquivalent: key)
        }
        item(edit, "搜索…", "f") {
            if self.gallery?.window?.isKeyWindow == true {
                self.gallery?.focusSearch(nil)
            } else if self.window?.isVisible == true {
                self.showBrushLibrary()
                self.inspector.library.focusSearch()
            }
        }
        item(edit, "用前景色填充") {
            if self.isTransparentForeground {
                self.engine.clearPixels()
            } else {
                self.engine.editPixels(fill: self.settings.color)
            }
        }
        item(edit, "用背景色填充") {
            if self.isTransparentBackground {
                self.engine.clearPixels()
            } else {
                self.engine.editPixels(fill: self.background)
            }
        }
        item(edit, "清除选中像素") { self.engine.clearPixels() }
        edit.addItem(.separator())
        item(edit, "自由变换", "t") { self.use(.transform) }
        item(edit, "水平翻转") {
            self.use(.transform)
            self.engine.relativeTransform(scaleX: -1)
        }
        item(edit, "垂直翻转") {
            self.use(.transform)
            self.engine.relativeTransform(scaleY: -1)
        }
        item(edit, "顺时针旋转 90°") {
            self.use(.transform)
            self.engine.relativeTransform(angle: .pi / 2)
        }
        attach(edit)

        attach(layerMenu())

        let tools = NSMenu(title: "工具")
        for t in Tool.allCases { item(tools, t.title + "    " + t.key) { self.use(t) } }
        item(tools, "切换柳叶铺色与擦除    ⇧K") { self.setWillowMode(self.willowMode == .fill ? .erase : .fill) }
        let eyedropperCurrentLayerItem = item(tools, "吸管仅取样当前图层    ⇧I") { self.toggleEyedropperSampleSource() }
        tools.addItem(.separator())

        item(tools, "打开笔刷库", "b", [.command, .shift]) { self.showBrushLibrary() }
        item(tools, "导入外部笔刷…") {
            self.showBrushLibrary()
            self.inspector.library.importExternalBrushes()
        }
        item(tools, "显示笔刷参数", "b", [.command, .option]) { self.showBrushParameters() }
        item(tools, "橡皮同步当前画笔") { self.syncEraserToCurrentBrush() }
        let pSizeItem = item(tools, "切换笔压控制大小") {
            if !self.tool.isBrushStroke { self.use(.brush) }
            self.settings.profile.pressureSizeEnabled.toggle()
            self.syncBrushUI()
        }
        let pOpacityItem = item(tools, "切换笔压控制不透明度") {
            if !self.tool.isBrushStroke { self.use(.brush) }
            self.settings.profile.pressureOpacityEnabled.toggle()
            self.syncBrushUI()
        }
        let pFlowItem = item(tools, "切换笔压控制流量") {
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
        let transparentFGItem = item(tools, "透明色（画笔橡皮模式）    C") { self.toggleTransparentInk() }
        let transparentBGItem = item(tools, "将背景色设为透明") { self.toggleBackgroundTransparent() }
        item(tools, "交换前景和背景色    X") { self.swapColors() }
        item(tools, "恢复默认黑白色    D") { self.resetDefaultColors() }
        let pigmentItem = item(tools, "切换颜料混色") {
            self.settings.pigment.toggle()
            self.root.updateOptions()
        }
        let axisLockItem = item(tools, "切换涂抹双轴锁定") {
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
        item(select, "取消选择", "d") { self.clearSelection() }
        item(select, "反向", "i", [.command, .shift]) { self.invertSelection() }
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
        item(select, "羽化/扩展选区…") { self.refineSelectionDialog() }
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
        item(view, "适合窗口", "0") { self.stage.fit() }
        item(view, "实际像素", "1") { self.stage.setPixelZoom(1) }
        item(view, "放大", "=") { self.stage.setZoom(self.stage.zoom * 1.25) }
        item(view, "缩小", "-") { self.stage.setZoom(self.stage.zoom / 1.25) }
        view.addItem(.separator())
        let flipHItem = item(view, "水平翻转视图    F") { self.stage.flipHorizontal() }
        let flipVItem = item(view, "垂直翻转视图    ⇧F") { self.stage.flipVertical() }
        item(view, "向左旋转 15°    ,") { self.stage.rotateBy(-.pi / 12) }
        item(view, "向右旋转 15°    .") { self.stage.rotateBy(.pi / 12) }
        item(view, "重置旋转与翻转    \\") { self.stage.resetViewOrientation() }
        view.addItem(.separator())
        item(view, "显示或隐藏检查器", "i", [.command, .option]) { self.toggleInspector() }
        for kind in StudioPanel.allCases {
            item(view, "悬浮" + kind.title) { self.panels.detach(kind) }
        }
        let referenceItem = item(view, "参考图") { self.showReferenceWindow() }
        let viewDelegate = MenuStateDelegate { [weak self] in
            guard let self else { return }
            flipHItem.state = self.stage.flippedH ? .on : .off
            flipVItem.state = self.stage.flippedV ? .on : .off
            referenceItem.state = self.isReferenceWindowVisible ? .on : .off
        }
        view.delegate = viewDelegate
        objc_setAssociatedObject(view, "InkstoneMenuDelegate", viewDelegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        item(view, "自定工具栏…") { self.window.runToolbarCustomizationPalette(nil) }
        item(view, "进入或退出全屏", "f", [.command, .control]) { self.window.toggleFullScreen(nil) }
        attach(view)

        let help = NSMenu(title: "帮助")
        item(help, "键盘快捷键") {
            let a = NSAlert()
            a.messageText = "画室快捷键"
            a.informativeText =
                "B 画笔    E 橡皮    S 涂抹    I 吸管    ⇧I 切换吸管图层    G 油漆桶或渐变\nShift+G 切换填充工具    L 套索    W 魔棒    V 移动    ⌘T 自由变换\n[  ] 调整笔尖    1–9 / 0 不透明度\n按住 ⌥ 临时取色    C 透明色擦除    X 交换颜色    D 黑白色\n空格 抓手    按住 R 拖动 旋转画布    Z 缩放    ⌘0 适合窗口\nF / ⇧F 水平/垂直翻转视图    , / . 旋转 ±15°    \\ 重置视图\n⌃ / ⌘ 点击缩略图 载入图层像素\n⇧ 加选    ⌥ 减选    ⇧⌥ 相交    ⌘D 取消选择\n魔棒拖动左右调节容差\n变换时 ⌥ 拖边手柄斜切，⇧ 约束比例或角度    ↩ 应用    Esc 取消\n⌘Z 撤销    ⇧⌘Z 重做    ⌘S 保存"
            a.runModal()
        }
        attach(help)

        NSApp.mainMenu = bar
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
