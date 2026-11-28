import AppKit
import UniformTypeIdentifiers

private final class PresetCell: NSTableCellView {
    let nameLabel = Theme.label("", 12, .medium)
    let sample = NSImageView()
    let mark = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [nameLabel, sample, mark] as [NSView] { addSubview(view) }
        sample.imageScaling = .scaleProportionallyDown
        sample.contentTintColor = .labelColor
        mark.image = symbol("checkmark", 11, weight: .semibold)
        mark.contentTintColor = .controlAccentColor
        textField = nameLabel
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let sampleWidth = min(136, bounds.width * 0.47)
        nameLabel.frame = CGRect(x: 5, y: 0, width: max(30, bounds.width - sampleWidth - 26), height: bounds.height)
        nameLabel.sizeToFit()
        nameLabel.frame.size.width = max(30, bounds.width - sampleWidth - 26)
        nameLabel.frame.origin.y = floor((bounds.height - nameLabel.frame.height) / 2)
        sample.frame = CGRect(x: bounds.width - sampleWidth - 18, y: 2, width: sampleWidth, height: bounds.height - 4)
        mark.frame = CGRect(x: bounds.width - 16, y: bounds.midY - 7, width: 14, height: 14)
    }
}

private final class BrushFolderCell: NSTableCellView {
    let nameLabel = Theme.label("", 12, .semibold)
    let icon = NSImageView()
    let separator = Plane(Theme.line)

    override var isFlipped: Bool { true }

    override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        icon.image = symbol("folder", 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        textField = nameLabel
        for view in [separator, icon, nameLabel] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        separator.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 3), height: 1)
        icon.frame = CGRect(x: 3, y: bounds.midY - 8, width: 16, height: 16)
        let height = nameLabel.intrinsicContentSize.height
        nameLabel.frame = CGRect(x: 26, y: floor((bounds.height - height) / 2),
                                 width: max(0, bounds.width - 30), height: height)
    }
}

private final class BrushLibraryItem: NSObject {
    enum Content {
        case folder(BrushPresetGroup), preset(BrushPreset), empty
    }

    let content: Content
    var children: [BrushLibraryItem] = []

    init(_ content: Content) { self.content = content }

    var group: BrushPresetGroup? {
        if case let .folder(group) = content { return group }
        return nil
    }

    var preset: BrushPreset? {
        if case let .preset(preset) = content { return preset }
        return nil
    }
}

private final class BrushPresetOutlineView: NSOutlineView {
    var didFinishClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        didFinishClick?()
    }
}

final class BrushLibraryView: Plane, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    unowned let studio: Studio
    private let searchControl = InlineSearchControl(label: "搜索笔刷", placeholder: "搜索所有笔刷", expandedWidth: 158)
    var search: NSSearchField { searchControl.field }
    let table: NSOutlineView
    private let scroll = NSScrollView()
    private let empty = Theme.label("", 12, .regular, color: .secondaryLabelColor)
    private let footerLine = Plane(Theme.line)
    private var saveButton: ActionButton!
    private var manage: ActionButton!
    private let queue = DispatchQueue(label: "com.inkstone.library-previews", qos: .userInitiated)
    private let importQueue = DispatchQueue(label: "com.inkstone.brush-import", qos: .userInitiated)
    private var isImporting = false
    private var previews: [String: (BrushPreviewKey, NSImage?)] = [:]
    private var inFlight: [String: BrushPreviewKey] = [:]
    private let folders = BrushPresetGroup.allCases.map { BrushLibraryItem(.folder($0)) }
    private var rootItems: [BrushLibraryItem] = []
    private var presetItems: [String: BrushLibraryItem] = [:]
    private var updating = false
    private var displayedSelection = ""
    private var displayedQuery = ""
    private let listTop: CGFloat = 4
    private let footerHeight: CGFloat = 38
    private let folderHeight: CGFloat = 30
    private var presets: [BrushPreset] { BrushCatalog.factory + studio.presetStore.presets }
    private var expandedFolders: Set<BrushPresetGroup> {
        studio.workspaceState.expandedBrushGroups ?? [studio.workspaceState.brushGroup]
    }

    var preferredFloatingHeight: CGFloat {
        let contentHeight = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        return listTop + clamp(contentHeight, 130, 370) + footerHeight
    }

    init(_ studio: Studio) {
        self.studio = studio
        let outline = BrushPresetOutlineView()
        table = outline
        super.init(.clear)

        searchControl.outsideClickTrackingView = outline
        outline.didFinishClick = { [weak self] in self?.dismissSearch(focusButton: false) }
        searchControl.onOpen = { [weak self] in self?.focusSearch() }
        searchControl.onCancel = { [weak self] in self?.dismissSearch(focusButton: true) }
        searchControl.onClickOutside = { [weak self] in self?.dismissSearch(focusButton: false) }
        searchControl.openButton.controlSize = .small
        search.controlSize = .small
        search.delegate = self
        search.sendsWholeSearchString = false
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("preset"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.outlineTableColumn = column
        table.indentationPerLevel = 13
        table.autoresizesOutlineColumn = false
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .inset
        table.selectionHighlightStyle = .regular
        table.rowHeight = 38
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsEmptySelection = true
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("笔刷库")
        table.target = self
        table.action = #selector(clicked)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        empty.alignment = .center
        saveButton = ActionButton("plus", "存为新笔刷", tip: "保存当前画笔及其参数") { [weak self] in self?.namePreset() }
        manage = ActionButton("ellipsis", tip: "管理自定笔刷") { [weak self] in self?.showManageMenu() }
        for view in [scroll, empty, footerLine, saveButton!, manage!, searchControl] as [NSView] { addSubview(view) }
        searchControl.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            searchControl.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        scroll.frame = CGRect(x: 8, y: listTop, width: max(60, w - 16), height: max(1, h - listTop - footerHeight))
        empty.frame = CGRect(x: 8, y: listTop + 11, width: w - 16, height: 20)
        footerLine.frame = CGRect(x: 0, y: h - 36, width: w, height: 1)
        let compactActions = !search.isHidden && w < 320
        let imagePosition: NSControl.ImagePosition = compactActions ? .imageOnly : .imageLeading
        if saveButton.imagePosition != imagePosition { saveButton.imagePosition = imagePosition }
        saveButton.frame = CGRect(x: 8, y: h - 32, width: compactActions ? 26 : 105, height: 27)
        manage.frame = CGRect(x: saveButton.frame.maxX + 2, y: h - 32, width: 26, height: 27)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if !isHiddenOrHasHiddenAncestor, window?.isKeyWindow == true, modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            focusSearch()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func focusSearch() {
        searchControl.beginSearch()
        needsLayout = true
    }

    private func dismissSearch(focusButton: Bool) {
        guard searchControl.isExpanded else { return }
        searchControl.endSearch(focusButton: focusButton, animated: true)
        let wasFiltering = !search.stringValue.isEmpty
        search.stringValue = ""
        if wasFiltering { reload() }
        needsLayout = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText(),
              command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        dismissSearch(focusButton: true)
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if searchControl.isExpanded { dismissSearch(focusButton: true) } else { super.cancelOperation(sender) }
    }

    @objc private func searchChanged() {
        if search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != displayedQuery { reload() }
    }

    func reload() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        displayedQuery = query
        let all = presets
        let valid = Set(all.map(\.id))
        previews = previews.filter { valid.contains($0.key) }
        let expanded = expandedFolders
        if studio.workspaceState.expandedBrushGroups == nil {
            studio.workspaceState.expandedBrushGroups = expanded
        }

        let matching = query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let brushItems = matching.map { BrushLibraryItem(.preset($0)) }
        presetItems = Dictionary(uniqueKeysWithValues: zip(matching.map(\.id), brushItems))
        if query.isEmpty {
            let brushesByGroup = Dictionary(grouping: zip(matching, brushItems), by: { $0.0.group })
            for folder in folders {
                let children = folder.group.flatMap { brushesByGroup[$0] }?.map { $0.1 } ?? []
                folder.children = children.isEmpty ? [BrushLibraryItem(.empty)] : children
            }
            rootItems = folders
        } else {
            rootItems = brushItems
        }

        updating = true
        table.reloadData()
        if query.isEmpty {
            for folder in folders {
                if let group = folder.group, expanded.contains(group) {
                    table.expandItem(folder)
                } else {
                    table.collapseItem(folder)
                }
            }
        }
        syncSelection(force: true)
        updating = false
        empty.stringValue = "没有匹配的笔刷"
        empty.isHidden = query.isEmpty || !matching.isEmpty
        needsLayout = true
    }

    func isFolderExpanded(_ group: BrushPresetGroup) -> Bool { expandedFolders.contains(group) }

    func toggleFolder(_ group: BrushPresetGroup) {
        guard let folder = folders.first(where: { $0.group == group }) else { return }
        if table.row(forItem: folder) >= 0 {
            if table.isItemExpanded(folder) {
                table.collapseItem(folder)
            } else {
                table.expandItem(folder)
            }
        } else {
            var expanded = expandedFolders
            if !expanded.insert(group).inserted { expanded.remove(group) }
            studio.workspaceState.expandedBrushGroups = expanded
        }
    }

    private func item(at row: Int) -> BrushLibraryItem? {
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.item(atRow: row) as? BrushLibraryItem
    }

    func row(forPresetID id: String) -> Int? {
        guard let item = presetItems[id] else { return nil }
        let row = table.row(forItem: item)
        return row >= 0 ? row : nil
    }

    func syncSelection(force: Bool = false) {
        let id = studio.workspaceState.currentBrush
        guard force || displayedSelection != id else { return }
        displayedSelection = id
        let wasUpdating = updating
        updating = true
        let selection = row(forPresetID: id).map { IndexSet(integer: $0) } ?? IndexSet()
        table.selectRowIndexes(selection, byExtendingSelection: false)
        let visible = table.rows(in: table.visibleRect)
        if visible.length > 0 {
            for row in visible.location..<NSMaxRange(visible) {
                guard let preset = item(at: row)?.preset,
                      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PresetCell else { continue }
                cell.mark.isHidden = preset.id != id
            }
        }
        updateManageButton()
        updating = wasUpdating
    }

    private func updateManageButton() {
        manage.isEnabled = !isImporting
    }

    private func children(of item: Any?) -> [BrushLibraryItem] {
        if let node = item as? BrushLibraryItem { return node.children }
        return rootItems
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? BrushLibraryItem)?.group != nil
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? BrushLibraryItem else { return false }
        if case .empty = node.content { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? BrushLibraryItem)?.preset == nil ? folderHeight : table.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? BrushLibraryItem else { return nil }
        switch node.content {
        case let .folder(group):
            let identifier = NSUserInterfaceItemIdentifier("brushFolder")
            let cell = table.makeView(withIdentifier: identifier, owner: self) as? BrushFolderCell
                ?? BrushFolderCell(frame: .zero)
            cell.identifier = identifier
            cell.nameLabel.stringValue = group.title
            cell.separator.isHidden = group == BrushPresetGroup.allCases.first
            return cell
        case let .preset(preset):
            return presetCell(preset)
        case .empty:
            return Theme.label("尚未保存笔刷", 12, .regular, color: .secondaryLabelColor)
        }
    }

    private func presetCell(_ preset: BrushPreset) -> PresetCell {
        let identifier = NSUserInterfaceItemIdentifier("brushCell")
        let cell = table.makeView(withIdentifier: identifier, owner: self) as? PresetCell ?? PresetCell(frame: .zero)
        cell.identifier = identifier
        cell.nameLabel.stringValue = preset.title
        cell.mark.isHidden = preset.id != studio.workspaceState.currentBrush
        cell.toolTip = preset.title + " · " + String(Int(preset.recipe.size)) + " px"
        cell.sample.image = nil
        var settings = BrushSettings()
        preset.recipe.apply(to: &settings)
        let key = BrushPreviewKey(settings, height: 52)
        if let cached = previews[preset.id], cached.0 == key {
            cell.sample.image = cached.1
        } else if inFlight[preset.id] != key {
            inFlight[preset.id] = key
            let gpu = studio.engine.gpu
            queue.async { [weak self, settings] in
                let cg = Engine.brushPreviewImage(settings: settings, gpu: gpu, width: 244, height: 52)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.inFlight.removeValue(forKey: preset.id) == key else { return }
                    let image = cg.map { NSImage(cgImage: $0, size: CGSize(width: 122, height: 26)) }
                    image?.isTemplate = true
                    self.previews[preset.id] = (key, image)
                    if let row = self.row(forPresetID: preset.id),
                       let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PresetCell {
                        cell.sample.image = image
                    }
                }
            }
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !updating, let preset = item(at: table.selectedRow)?.preset else { return }
        let byKeyboard = NSApp.currentEvent?.type == .keyDown
        studio.selectPreset(preset, focusCanvas: !byKeyboard)
        if byKeyboard { window?.makeFirstResponder(table) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) { updateFolderExpansion() }

    func outlineViewItemDidCollapse(_ notification: Notification) { updateFolderExpansion() }

    private func updateFolderExpansion() {
        guard !updating else { return }
        studio.workspaceState.expandedBrushGroups = Set(
            folders.compactMap { table.isItemExpanded($0) ? $0.group : nil })
        updateManageButton()
    }

    @objc private func clicked() {
        let row = table.clickedRow
        guard let item = item(at: row) else { return }
        if let group = item.group {
            if let event = NSApp.currentEvent, event.window === window,
               [.leftMouseDown, .leftMouseUp].contains(event.type),
               table.frameOfOutlineCell(atRow: row).contains(table.convert(event.locationInWindow, from: nil)) {
                return
            }
            toggleFolder(group)
        } else if studio.tool != .brush, let preset = item.preset {
            studio.selectPreset(preset)
        }
    }

    private func namePreset(renaming preset: BrushPreset? = nil) {
        let recipe = studio.currentBrushRecipe
        let alert = NSAlert()
        alert.messageText = preset == nil ? "存为新笔刷" : "重命名笔刷"
        let field = NSTextField(string: preset?.title ?? studio.selectedPreset.title + " 副本")
        field.frame.size = CGSize(width: 244, height: 24)
        field.setAccessibilityLabel("笔刷名称")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard let host = window else { return }
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self else { return }
            do {
                let saved: BrushPreset
                if let preset {
                    saved = try self.studio.presetStore.rename(id: preset.id, title: field.stringValue)
                } else {
                    saved = try self.studio.presetStore.add(title: field.stringValue, recipe: recipe)
                }
                self.studio.workspaceState.expandedBrushGroups = self.expandedFolders.union([.custom])
                self.search.stringValue = ""
                self.studio.selectPreset(saved)
                self.reload()
                if let row = self.row(forPresetID: saved.id) { self.table.scrollRowToVisible(row) }
            } catch { self.studio.alert(error) }
        }
        field.selectText(nil)
    }

    private func showManageMenu() {
        let menu = NSMenu()
        studio.item(menu, "导入外部笔刷…") { [weak self] in self?.importExternalBrushes() }
        let preset = studio.selectedPreset
        if preset.group == .custom && row(forPresetID: preset.id) != nil {
            menu.addItem(.separator())
            studio.item(menu, "重命名…") { [weak self] in self?.namePreset(renaming: preset) }
            studio.item(menu, "删除笔刷…") { [weak self] in self?.confirmDelete(preset) }
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: manage.bounds.height), in: manage)
    }

    func importExternalBrushes() {
        guard !isImporting else {
            studio.note("正在导入笔刷，请稍候")
            return
        }
        if let healthError = studio.presetStore.storeHealthError() {
            studio.alert(healthError)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导入外部笔刷"
        panel.message = "可多选 .abr、.sut、.brush 或 .brushset 笔刷文件。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let types = ["abr", "sut", "brush", "brushset"].compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty { panel.allowedContentTypes = types }
        let host = window ?? studio.window
        let beginImport: ([URL]) -> Void = { [weak self] urls in
            guard let self, !urls.isEmpty else { return }
            self.runBrushImport(urls: urls)
        }
        if let host {
            panel.beginSheetModal(for: host) { response in
                guard response == .OK else { return }
                beginImport(panel.urls)
            }
        } else if panel.runModal() == .OK {
            beginImport(panel.urls)
        }
    }

    private func runBrushImport(urls: [URL]) {
        isImporting = true
        updateManageButton()
        let store = studio.presetStore
        importQueue.async { [weak self] in
            let result = Result { () throws -> BrushImportBatch in
                let batch = try BrushImporter.readBrushFiles(urls)
                if !batch.presets.isEmpty {
                    try store.append(batch.presets)
                }
                return batch
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isImporting = false
                self.updateManageButton()
                switch result {
                case let .failure(error):
                    self.studio.alert(error)
                case let .success(batch):
                    if batch.report.imported > 0 {
                        self.studio.workspaceState.expandedBrushGroups = self.expandedFolders.union([.custom])
                        self.search.stringValue = ""
                        if let firstID = batch.report.firstID, let firstPreset = self.studio.presetStore.preset(id: firstID) {
                            self.studio.selectPreset(firstPreset)
                        }
                        self.reload()
                        if let firstID = batch.report.firstID, let row = self.row(forPresetID: firstID) {
                            self.table.scrollRowToVisible(row)
                        }
                    }
                    self.presentImportReport(batch.report)
                }
            }
        }
    }

    private func presentImportReport(_ report: BrushImportReport) {
        let alert = NSAlert()
        if report.imported > 0 && report.failedFiles == 0 && report.skippedPresets == 0 {
            alert.alertStyle = .informational
            alert.messageText = "已导入 \(report.imported) 支笔刷"
        } else if report.imported > 0 {
            alert.alertStyle = .informational
            alert.messageText = "笔刷导入完成（成功 \(report.imported) 支）"
        } else {
            alert.alertStyle = .warning
            alert.messageText = "未能导入任何笔刷"
        }
        var lines: [String] = []
        var summaryParts = ["已导入 \(report.imported) 支"]
        if report.skippedPresets > 0 { summaryParts.append("跳过 \(report.skippedPresets) 项") }
        if report.failedFiles > 0 { summaryParts.append("失败 \(report.failedFiles) 个文件") }
        lines.append(summaryParts.joined(separator: "，") + "。")
        if report.hasApproximationNote {
            lines.append(BrushImportReport.approximationNote)
        }
        if !report.details.isEmpty {
            lines.append("")
            lines.append(contentsOf: report.details)
        }
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "好")
        if let host = window ?? studio.window {
            alert.beginSheetModal(for: host)
        } else {
            alert.runModal()
        }
    }

    private func confirmDelete(_ preset: BrushPreset) {
        guard let host = window else { return }
        let alert = NSAlert()
        alert.messageText = "删除“" + preset.title + "”？"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除").hasDestructiveAction = true
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self else { return }
            do {
                try self.studio.presetStore.remove(id: preset.id)
                if self.studio.workspaceState.currentBrush == preset.id {
                    self.studio.selectPreset(BrushCatalog.factoryPreset(for: preset.recipe.brush))
                }
                self.studio.workspaceState.edits.removeValue(forKey: preset.id)
                self.reload()
            } catch { self.studio.alert(error) }
        }
    }
}
