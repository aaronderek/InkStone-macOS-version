import AppKit

final class TitlebarBackdrop: NSView {
    private struct Style: Equatable {
        let height: CGFloat
        let controls: CGFloat
        let dark: Bool
        let solid: Bool
        let highContrast: Bool

        var stops: [CGFloat] {
            let row = clamp(controls / height, 0, 0.99)
            return [0, row * 0.20, row * 0.67, 1]
        }
        var tintAlphas: [CGFloat] {
            let peak: CGFloat = solid || highContrast ? 0.84 : (dark ? 0.21 : 0.13)
            return [peak, peak, peak * 0.38, 0]
        }
        var materialAlphas: [CGFloat] { [0.28, 0.28, 0.09, 0] }
    }

    private let material = NSVisualEffectView()
    private let tint = NSImageView()
    private var style: Style?
    private var accessibilityObserver: NSObjectProtocol?
    var controlsHeight: CGFloat = 0 { didSet { if oldValue != controlsHeight { needsLayout = true } } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material.material = .titlebar
        material.blendingMode = .withinWindow
        material.state = .followsWindowActiveState
        tint.imageScaling = .scaleAxesIndependently
        addSubview(material)
        addSubview(tint)
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.needsLayout = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        material.frame = bounds
        tint.frame = bounds
        guard bounds.height > 0 else { return }
        let workspace = NSWorkspace.shared
        let current = Style(height: bounds.height, controls: controlsHeight,
                            dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                            solid: workspace.accessibilityDisplayShouldReduceTransparency,
                            highContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
        guard current != style else { return }
        style = current
        material.isHidden = current.solid
        material.maskImage = current.solid ? nil : gradient(height: current.height, stops: current.stops,
                                                              colors: current.materialAlphas.map { NSColor.black.withAlphaComponent($0) })
        let tintColor = InkColor(hex: 0x191B20).ns
        tint.image = gradient(height: current.height, stops: current.stops,
                              colors: current.tintAlphas.map { tintColor.withAlphaComponent($0) })
    }

    private func gradient(height: CGFloat, stops: [CGFloat], colors: [NSColor]) -> NSImage {
        let image = NSImage(size: NSSize(width: 4, height: height), flipped: true) { rect in
            NSGradient(colors: colors, atLocations: stops, colorSpace: .sRGB)?.draw(
                from: CGPoint(x: rect.midX, y: rect.minY), to: CGPoint(x: rect.midX, y: rect.maxY),
                options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
            return true
        }
        image.resizingMode = .stretch
        return image
    }
}

final class DocumentTitleButton: NSButton {
    private static let minimumWidth: CGFloat = 182
    private static let buttonHeight: CGFloat = 36
    private let titleLabel = Theme.label("", 13, .semibold, color: Theme.chromeText)
    private let detailsLabel = Theme.label("", 11, .medium, color: Theme.chromeText)
    private let chevron = NSImageView()

    init(target: AnyObject, action: Selector) {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.minimumWidth, height: Self.buttonHeight))
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        toolTip = "重命名作品"
        setAccessibilityHelp("打开作品名称编辑")
        titleLabel.usesSingleLineMode = true
        detailsLabel.usesSingleLineMode = true
        chevron.image = symbol("chevron.down", 8, weight: .semibold)
        chevron.contentTintColor = Theme.chromeText
        for view in [titleLabel, detailsLabel, chevron] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let detailsWidth = detailsLabel.cell?.cellSize.width ?? detailsLabel.intrinsicContentSize.width
        return NSSize(width: max(Self.minimumWidth, ceil(detailsWidth)), height: Self.buttonHeight)
    }

    func update(name: String, details: String) {
        guard titleLabel.stringValue != name || detailsLabel.stringValue != details else { return }
        titleLabel.stringValue = name
        detailsLabel.stringValue = details
        setAccessibilityLabel("重命名作品")
        setAccessibilityValue(name)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let titleWidth = min(ceil(titleLabel.fittingSize.width), max(0, bounds.width - 18))
        let top = round(bounds.midY) - 15
        titleLabel.frame = CGRect(x: 0, y: top, width: titleWidth, height: 17)
        detailsLabel.frame = CGRect(x: 0, y: top + 16, width: bounds.width, height: 14)
        chevron.frame = CGRect(x: titleWidth + 4, y: top + 4, width: 10, height: 9)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

final class DocumentNamePopover: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    let popover = NSPopover()
    let field = NSTextField()
    private let errorLabel = Theme.label("", 11, color: .systemRed)
    private let confirmButton = NSButton(title: "重命名", target: nil, action: nil)
    private unowned let studio: Studio

    init(_ studio: Studio) {
        self.studio = studio
        super.init()
        let controller = NSViewController()
        let pane = Plane()
        pane.frame = CGRect(x: 0, y: 0, width: 308, height: 76)
        let label = Theme.label("名称", 12, .semibold)
        label.frame = CGRect(x: 14, y: 12, width: 100, height: 16)
        field.frame = CGRect(x: 14, y: 34, width: 193, height: 26)
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel("作品名称")
        confirmButton.frame = CGRect(x: 214, y: 33, width: 80, height: 28)
        confirmButton.bezelStyle = .push
        confirmButton.keyEquivalent = "\r"
        confirmButton.target = self
        confirmButton.action = #selector(confirm)
        errorLabel.frame = CGRect(x: 14, y: 65, width: 280, height: 17)
        for view in [label, field, confirmButton, errorLabel] { pane.addSubview(view) }
        controller.view = pane
        popover.contentViewController = controller
        popover.contentSize = pane.frame.size
        popover.behavior = .transient
        popover.delegate = self
    }

    func show(relativeTo anchor: NSView) {
        guard !popover.isShown else { return }
        field.stringValue = studio.name
        confirmButton.isEnabled = true
        showError(nil)
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func popoverDidShow(_ notification: Notification) {
        field.window?.makeKey()
        field.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ notification: Notification) {
        confirmButton.isEnabled = !editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        showError(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            DispatchQueue.main.async { [weak self] in
                guard let self, self.popover.isShown else { return }
                self.confirm()
            }
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    @objc private func confirm() {
        do {
            try studio.updateDocumentName(editedName)
            dismiss()
            studio.stateChanged()
        } catch {
            showError(error.localizedDescription)
        }
    }

    private var editedName: String { field.currentEditor()?.string ?? field.stringValue }

    private func dismiss() {
        popover.animates = false
        popover.close()
    }

    private func showError(_ message: String?) {
        errorLabel.isHidden = message == nil
        errorLabel.stringValue = message ?? ""
        errorLabel.toolTip = message
        let size = NSSize(width: 308, height: message == nil ? 76 : 94)
        if popover.contentSize != size { popover.contentSize = size }
    }
}

final class DocumentToolbar: NSObject, NSToolbarDelegate, NSToolbarItemValidation {
    private static let documentTitleID = NSToolbarItem.Identifier("documentTitle")
    unowned let studio: Studio
    let toolbar = NSToolbar(identifier: "InkstoneDocumentToolbarV2")
    private(set) lazy var titleButton = DocumentTitleButton(target: self, action: #selector(renameFromTitle))
    private(set) lazy var namePopover = DocumentNamePopover(studio)
    private let commands: [(id: String, label: String, symbol: String, baseTip: String, action: ShortcutAction)] = [
        ("gallery", "图库", "square.grid.2x2", "保存并返回作品库", .fileReturnGallery),
        ("undo", "撤销", "arrow.uturn.backward", "撤销", .editUndo),
        ("redo", "重做", "arrow.uturn.forward", "重做", .editRedo),
        ("brushParams", "笔刷参数", "slider.horizontal.3", "显示笔刷参数", .panelBrushParams),
        ("save", "保存", "square.and.arrow.down", "保存画稿", .fileSave),
        ("export", "导出", "square.and.arrow.up", "导出 PNG / JPEG / 画稿", .fileExport),
        ("fit", "适合窗口", "arrow.down.right.and.arrow.up.left", "适合窗口", .viewFit),
        ("flipH", "水平翻转视图", "arrow.left.and.right.righttriangle.left.righttriangle.right", "水平翻转视图", .viewFlipHorizontal),
        ("inspector", "检查器", "sidebar.trailing", "显示或隐藏检查器", .panelToggleInspector),
    ]

    init(_ s: Studio) {
        studio = s
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
    }

    func attach(to window: NSWindow) {
        window.toolbar = toolbar
        if !toolbar.items.contains(where: { $0.itemIdentifier == Self.documentTitleID }) {
            let gallery = toolbar.items.firstIndex { $0.itemIdentifier.rawValue == "gallery" }
            toolbar.insertItem(withItemIdentifier: Self.documentTitleID, at: gallery.map { $0 + 1 } ?? 0)
        }
    }

    func refreshState() {
        guard let window = studio.window else { return }
        titleButton.update(name: window.title, details: window.subtitle)
        window.toolbar?.validateVisibleItems()
    }

    func syncShortcutTooltips() {
        for item in toolbar.items {
            guard let c = commands.first(where: { $0.id == item.itemIdentifier.rawValue }) else { continue }
            item.toolTip = studio.shortcuts.tooltip(c.baseTip, for: c.action)
        }
    }

    @objc func renameFromTitle() {
        guard titleButton.window?.isVisible == true else { return }
        namePopover.show(relativeTo: titleButton)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids = commands.map { NSToolbarItem.Identifier($0.id) }
            + [Self.documentTitleID, .space, .flexibleSpace]
        if #available(macOS 14.0, *) {
            ids.append(.inspectorTrackingSeparator)
        }
        return ids
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = [
            NSToolbarItem.Identifier("gallery"),
            Self.documentTitleID,
            .flexibleSpace,
            NSToolbarItem.Identifier("undo"),
            NSToolbarItem.Identifier("redo"),
            .space,
            NSToolbarItem.Identifier("save"),
            NSToolbarItem.Identifier("export"),
            .space,
            NSToolbarItem.Identifier("inspector"),
        ]
        if #available(macOS 14.0, *) {
            ids.append(.inspectorTrackingSeparator)
        }
        return ids
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        [Self.documentTitleID]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if id == Self.documentTitleID {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "作品名称"
            item.toolTip = "重命名作品"
            item.visibilityPriority = .high
            if flag { item.view = titleButton }
            return item
        }
        guard let c = commands.first(where: { $0.id == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = c.label
        item.paletteLabel = c.label
        item.toolTip = studio.shortcuts.tooltip(c.baseTip, for: c.action)
        item.image = NSImage(systemSymbolName: c.symbol, accessibilityDescription: c.label)
        item.isBordered = true
        if id.rawValue == "gallery" {
            item.isNavigational = true
        }
        item.target = self
        item.action = #selector(performItem(_:))
        return item
    }

    @objc func performItem(_ item: NSToolbarItem) {
        performCommand(item.itemIdentifier.rawValue)
    }

    func performCommand(_ command: String) {
        switch command {
        case "gallery": studio.returnToGallery()
        case "undo": studio.engine.undo()
        case "redo": studio.engine.redo()
        case "brushParams": studio.showBrushParameters()
        case "save": studio.save()
        case "export": studio.exportDialog()
        case "fit": studio.stage.fit()
        case "flipH": studio.stage.flipHorizontal()
        case "inspector": studio.toggleInspector()
        default: break
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier.rawValue {
        case "undo": return !studio.engine.past.isEmpty || studio.engine.floating != nil
        case "redo": return !studio.engine.future.isEmpty
        default: return true
        }
    }
}
