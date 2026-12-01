import AppKit
import UniformTypeIdentifiers

final class BrushPresetCellView: NSTableCellView {
    let nameLabel = Theme.label("", 12, .medium)
    let sample = NSImageView()
    let mark = NSImageView()
    var representedPresetID: String?
    var representedPreviewKey: BrushPreviewKey?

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

    override func prepareForReuse() {
        super.prepareForReuse()
        representedPresetID = nil
        representedPreviewKey = nil
        nameLabel.stringValue = ""
        sample.image = nil
        mark.isHidden = true
        toolTip = nil
    }

    override func layout() {
        super.layout()
        let sampleWidth = min(136, bounds.width * 0.47)
        nameLabel.frame = CGRect(x: 6, y: 0, width: max(30, bounds.width - sampleWidth - 28), height: bounds.height)
        nameLabel.sizeToFit()
        nameLabel.frame.size.width = max(30, bounds.width - sampleWidth - 28)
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

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.image = symbol("folder", 13, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        textField = nameLabel
        for view in [separator, icon, nameLabel] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        nameLabel.stringValue = ""
        separator.isHidden = true
        icon.image = symbol("folder", 13, weight: .medium)
        toolTip = nil
    }

    override func layout() {
        super.layout()
        separator.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 3), height: 1)
        // Leave generous breathing room between the outline disclosure chevron and folder icon.
        icon.frame = CGRect(x: 8, y: bounds.midY - 8, width: 16, height: 16)
        let height = nameLabel.intrinsicContentSize.height
        nameLabel.frame = CGRect(x: 30, y: floor((bounds.height - height) / 2),
                                 width: max(0, bounds.width - 34), height: height)
    }
}

private final class BrushLibraryItem: NSObject {
    enum Content {
        case group(BrushPresetGroup)
        case customFolder(path: String, title: String)
        case preset(BrushPreset)
        case empty(String)
    }

    let content: Content
    var children: [BrushLibraryItem] = []

    init(_ content: Content) { self.content = content }

    var group: BrushPresetGroup? {
        if case let .group(group) = content { return group }
        return nil
    }

    var customFolderPath: String? {
        if case let .customFolder(path, _) = content { return path }
        return nil
    }

    var customFolderTitle: String? {
        if case let .customFolder(_, title) = content { return title }
        return nil
    }

    var preset: BrushPreset? {
        if case let .preset(preset) = content { return preset }
        return nil
    }

    var isFolder: Bool {
        switch content {
        case .group, .customFolder: return true
        case .preset, .empty: return false
        }
    }
}

private final class BrushPresetOutlineView: NSOutlineView {
    var didFinishClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        didFinishClick?()
    }
}

final class BrushLibraryView: Plane, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private static let maxPreviewCacheEntries = 512

    unowned let studio: Studio
    private let searchControl = InlineSearchControl(label: "搜索笔刷", placeholder: "搜索笔刷或文件夹路径", expandedWidth: 164)
    var search: NSSearchField { searchControl.field }
    let table: NSOutlineView
    private let scroll = NSScrollView()
    private let empty = Theme.label("", 12, .regular, color: .secondaryLabelColor)
    private let eraserBanner = Plane()
    private let eraserBannerIcon = NSImageView()
    private let eraserBannerLabel = Theme.label("为橡皮擦选择笔刷", 11, .medium, color: Theme.secondary)
    private var eraserSyncButton: ActionButton!
    private let eraserBannerLine = Plane(Theme.line)
    private let footerLine = Plane(Theme.line)
    private var saveButton: ActionButton!
    private var manage: ActionButton!
    private let queue = DispatchQueue(label: "com.inkstone.library-previews", qos: .userInitiated)
    private let importQueue = DispatchQueue(label: "com.inkstone.brush-import", qos: .userInitiated)
    private var isImporting = false
    private var previewsByKey: [BrushPreviewKey: NSImage] = [:]
    private var previewLRU: [BrushPreviewKey] = []
    private var inFlightKeys: Set<BrushPreviewKey> = []
    private let groupItems = BrushPresetGroup.allCases.map { BrushLibraryItem(.group($0)) }
    private var customFolderItems: [String: BrushLibraryItem] = [:]
    private var rootItems: [BrushLibraryItem] = []
    private var presetItems: [String: BrushLibraryItem] = [:]
    private var updating = false
    private var displayedSelection = ""
    private var displayedQuery = ""
    private let listTop: CGFloat = 4
    private let eraserBannerHeight: CGFloat = 28
    private let footerHeight: CGFloat = 38
    private let folderHeight: CGFloat = 30

    private var effectiveListTop: CGFloat {
        studio.tool == .eraser ? (eraserBannerHeight + 4) : listTop
    }

    private var presets: [BrushPreset] { BrushCatalog.factory + studio.presetStore.presets }

    private var expandedGroups: Set<BrushPresetGroup> {
        studio.workspaceState.expandedBrushGroups ?? [studio.workspaceState.brushGroup]
    }

    private var expandedCustomFolders: Set<String> {
        studio.workspaceState.expandedBrushFolders ?? []
    }

    var preferredFloatingHeight: CGFloat {
        let contentHeight = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        return effectiveListTop + clamp(contentHeight, 130, 370) + footerHeight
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
        table.indentationPerLevel = 16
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

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        table.menu = contextMenu

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        empty.alignment = .center
        eraserBannerIcon.image = symbol("eraser.fill", 11, weight: .semibold)
        eraserBannerIcon.contentTintColor = Theme.accent
        eraserBannerIcon.setAccessibilityElement(false)
        eraserBannerLabel.usesSingleLineMode = true
        eraserSyncButton = ActionButton("arrow.triangle.2.circlepath", "同步画笔", tip: "将当前画笔预设和参数同步为橡皮擦") { [weak self] in
            self?.studio.syncEraserToCurrentBrush()
        }
        eraserBanner.addSubview(eraserBannerIcon)
        eraserBanner.addSubview(eraserBannerLabel)
        eraserBanner.addSubview(eraserSyncButton)
        eraserBanner.addSubview(eraserBannerLine)
        eraserBanner.isHidden = studio.tool != .eraser

        saveButton = ActionButton("plus", "存为新笔刷", tip: "保存当前画笔及其参数") { [weak self] in self?.namePreset() }
        manage = ActionButton("ellipsis", tip: "管理自定笔刷") { [weak self] in self?.showManageMenu() }
        for view in [eraserBanner, scroll, empty, footerLine, saveButton!, manage!, searchControl] as [NSView] { addSubview(view) }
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
        let showBanner = studio.tool == .eraser
        eraserBanner.isHidden = !showBanner
        if showBanner {
            eraserBanner.frame = CGRect(x: 0, y: 0, width: w, height: eraserBannerHeight)
            eraserBannerIcon.frame = CGRect(x: 12, y: 7, width: 14, height: 14)
            let syncW: CGFloat = 78
            eraserSyncButton.frame = CGRect(x: max(28, w - syncW - 8), y: 2, width: syncW, height: 23)
            eraserBannerLabel.frame = CGRect(x: 30, y: 6, width: max(20, eraserSyncButton.frame.minX - 34), height: 16)
            eraserBannerLine.frame = CGRect(x: 0, y: eraserBannerHeight - 1, width: w, height: 1)
        }
        let top = effectiveListTop
        scroll.frame = CGRect(x: 8, y: top, width: max(60, w - 16), height: max(1, h - top - footerHeight))
        empty.frame = CGRect(x: 8, y: top + 11, width: w - 16, height: 20)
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

    func clearSearch() {
        let wasFiltering = !search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !displayedQuery.isEmpty
        if searchControl.isExpanded {
            searchControl.endSearch(focusButton: false, animated: false)
        }
        search.stringValue = ""
        if wasFiltering {
            reload()
        }
        needsLayout = true
    }

    private func dismissSearch(focusButton: Bool) {
        guard searchControl.isExpanded else { return }
        searchControl.endSearch(focusButton: focusButton, animated: true)
        let wasFiltering = !search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !displayedQuery.isEmpty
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

    func revealAncestors(of preset: BrushPreset) {
        var groups = expandedGroups
        groups.insert(preset.group)
        studio.workspaceState.expandedBrushGroups = groups
        let ancestors = BrushPreset.ancestorFolders(of: preset.folderPath)
        if !ancestors.isEmpty {
            var folders = expandedCustomFolders
            folders.formUnion(ancestors)
            studio.workspaceState.expandedBrushFolders = folders
        }
    }

    func reload() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let clearingSearch = !displayedQuery.isEmpty && query.isEmpty
        displayedQuery = query

        let all = presets
        let customFoldersList = studio.presetStore.customFolders
        if studio.workspaceState.expandedBrushGroups == nil {
            studio.workspaceState.expandedBrushGroups = expandedGroups
        }

        if clearingSearch {
            revealAncestors(of: studio.activeBrushPreset)
        }

        let groupsExpanded = expandedGroups
        let foldersExpanded = expandedCustomFolders

        let matching: [BrushPreset]
        if query.isEmpty {
            matching = all
        } else {
            matching = all.filter { preset in
                preset.title.localizedCaseInsensitiveContains(query)
                    || preset.group.title.localizedCaseInsensitiveContains(query)
                    || (preset.folderPath?.localizedCaseInsensitiveContains(query) == true)
            }
        }

        let brushItems = matching.map { BrushLibraryItem(.preset($0)) }
        presetItems = Dictionary(uniqueKeysWithValues: zip(matching.map(\.id), brushItems))

        if query.isEmpty {
            let brushesByGroup = Dictionary(grouping: zip(matching, brushItems), by: { $0.0.group })
            var nextCustomFolderItems: [String: BrushLibraryItem] = [:]

            for groupItem in groupItems {
                guard let group = groupItem.group else { continue }
                let members = brushesByGroup[group] ?? []
                if group == .custom {
                    let children = buildCustomTree(
                        prefix: "",
                        members: members,
                        explicitFolders: customFoldersList,
                        registry: &nextCustomFolderItems
                    )
                    groupItem.children = children.isEmpty ? [BrushLibraryItem(.empty("尚未保存笔刷"))] : children
                } else {
                    let items = members.map(\.1)
                    groupItem.children = items.isEmpty ? [BrushLibraryItem(.empty("尚未保存笔刷"))] : items
                }
            }
            customFolderItems = nextCustomFolderItems
            rootItems = groupItems
        } else {
            rootItems = brushItems
        }

        updating = true
        table.reloadData()
        if query.isEmpty {
            for groupItem in groupItems {
                guard let group = groupItem.group else { continue }
                if groupsExpanded.contains(group) {
                    table.expandItem(groupItem)
                    if group == .custom {
                        applyExpansionTopDown(items: groupItem.children, expandedPaths: foldersExpanded)
                    }
                } else {
                    table.collapseItem(groupItem)
                }
            }
        }
        syncSelection(force: true)
        if clearingSearch, let targetRow = row(forPresetID: studio.activeBrushPreset.id) {
            table.scrollRowToVisible(targetRow)
        }
        updating = false

        empty.stringValue = "没有匹配的笔刷"
        empty.isHidden = query.isEmpty || !matching.isEmpty
        needsLayout = true
    }

    private func buildCustomTree(
        prefix: String,
        members: [(BrushPreset, BrushLibraryItem)],
        explicitFolders: [String],
        registry: inout [String: BrushLibraryItem]
    ) -> [BrushLibraryItem] {
        var directItems: [BrushLibraryItem] = []
        var groupedByChildName: [String: [(BrushPreset, BrushLibraryItem)]] = [:]

        for pair in members {
            let folder = BrushPreset.cleanedFolderPath(pair.0.folderPath) ?? ""
            if folder == prefix {
                directItems.append(pair.1)
                continue
            }
            let remainder: Substring
            if prefix.isEmpty {
                remainder = folder[...]
            } else if folder.hasPrefix(prefix + "/") {
                remainder = folder.dropFirst(prefix.count + 1)
            } else {
                continue
            }
            let childName = String(remainder.split(separator: "/", maxSplits: 1).first ?? remainder)
            groupedByChildName[childName, default: []].append(pair)
        }

        // Include explicitly persisted empty folders at this depth.
        for path in explicitFolders {
            let remainder: Substring
            if prefix.isEmpty {
                remainder = path[...]
            } else if path.hasPrefix(prefix + "/") {
                remainder = path.dropFirst(prefix.count + 1)
            } else {
                continue
            }
            guard !remainder.isEmpty else { continue }
            let childName = String(remainder.split(separator: "/", maxSplits: 1).first ?? remainder)
            if groupedByChildName[childName] == nil {
                groupedByChildName[childName] = []
            }
        }

        let sortedNames = groupedByChildName.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var folderNodes: [BrushLibraryItem] = []
        for name in sortedNames {
            let fullPath = prefix.isEmpty ? name : "\(prefix)/\(name)"
            let node = customFolderItems[fullPath] ?? BrushLibraryItem(.customFolder(path: fullPath, title: name))
            registry[fullPath] = node
            let subChildren = buildCustomTree(
                prefix: fullPath,
                members: groupedByChildName[name] ?? [],
                explicitFolders: explicitFolders,
                registry: &registry
            )
            node.children = subChildren.isEmpty ? [BrushLibraryItem(.empty("空文件夹"))] : subChildren
            folderNodes.append(node)
        }

        return directItems + folderNodes
    }

    private func applyExpansionTopDown(items: [BrushLibraryItem], expandedPaths: Set<String>) {
        for item in items {
            guard let path = item.customFolderPath else { continue }
            if expandedPaths.contains(path) {
                table.expandItem(item)
                applyExpansionTopDown(items: item.children, expandedPaths: expandedPaths)
            } else {
                table.collapseItem(item)
            }
        }
    }

    func isFolderExpanded(_ group: BrushPresetGroup) -> Bool { expandedGroups.contains(group) }

    func isCustomFolderExpanded(_ path: String) -> Bool {
        guard let cleaned = BrushPreset.cleanedFolderPath(path) else { return false }
        return expandedCustomFolders.contains(cleaned)
    }

    func toggleFolder(_ group: BrushPresetGroup) {
        guard let folder = groupItems.first(where: { $0.group == group }) else { return }
        if table.row(forItem: folder) >= 0 {
            if table.isItemExpanded(folder) {
                table.collapseItem(folder)
            } else {
                table.expandItem(folder)
                if group == .custom {
                    updating = true
                    applyExpansionTopDown(items: folder.children, expandedPaths: expandedCustomFolders)
                    updating = false
                }
            }
        } else {
            var expanded = expandedGroups
            if !expanded.insert(group).inserted { expanded.remove(group) }
            studio.workspaceState.expandedBrushGroups = expanded
        }
    }

    func toggleCustomFolder(_ path: String) {
        guard let cleaned = BrushPreset.cleanedFolderPath(path) else { return }
        if let node = customFolderItems[cleaned], table.row(forItem: node) >= 0 {
            if table.isItemExpanded(node) {
                table.collapseItem(node)
            } else {
                table.expandItem(node)
                updating = true
                applyExpansionTopDown(items: node.children, expandedPaths: expandedCustomFolders)
                updating = false
            }
        } else {
            var expanded = expandedCustomFolders
            if !expanded.insert(cleaned).inserted { expanded.remove(cleaned) }
            studio.workspaceState.expandedBrushFolders = expanded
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

    func row(forCustomFolder path: String) -> Int? {
        guard let cleaned = BrushPreset.cleanedFolderPath(path), let item = customFolderItems[cleaned] else { return nil }
        let row = table.row(forItem: item)
        return row >= 0 ? row : nil
    }

    func syncSelection(force: Bool = false) {
        let shouldShowBanner = studio.tool == .eraser
        if eraserBanner.isHidden == shouldShowBanner {
            eraserBanner.isHidden = !shouldShowBanner
            needsLayout = true
        }
        let id = studio.activeBrushPreset.id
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
                      let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? BrushPresetCellView else { continue }
                cell.mark.isHidden = preset.id != id
            }
        }
        updateManageButton()
        updating = wasUpdating
    }

    private func updateManageButton() {
        manage.isEnabled = !isImporting
    }

    // MARK: - Preview Cache (LRU, keyed by BrushPreviewKey)

    private func cachedPreview(for key: BrushPreviewKey) -> NSImage? {
        guard let image = previewsByKey[key] else { return nil }
        if let idx = previewLRU.firstIndex(of: key) {
            previewLRU.remove(at: idx)
            previewLRU.append(key)
        }
        return image
    }

    private func storePreview(_ image: NSImage, for key: BrushPreviewKey) {
        previewsByKey[key] = image
        if let idx = previewLRU.firstIndex(of: key) {
            previewLRU.remove(at: idx)
        }
        previewLRU.append(key)
        while previewLRU.count > Self.maxPreviewCacheEntries {
            let evicted = previewLRU.removeFirst()
            previewsByKey.removeValue(forKey: evicted)
        }
    }

    func cachedPreviewCount() -> Int { previewsByKey.count }

    // MARK: - NSOutlineViewDataSource & NSOutlineViewDelegate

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
        (item as? BrushLibraryItem)?.isFolder == true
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
        case let .group(group):
            let identifier = NSUserInterfaceItemIdentifier("brushFolder")
            let cell = table.makeView(withIdentifier: identifier, owner: self) as? BrushFolderCell
                ?? BrushFolderCell(frame: .zero)
            cell.identifier = identifier
            cell.nameLabel.stringValue = group.title
            cell.separator.isHidden = group == BrushPresetGroup.allCases.first
            cell.toolTip = group.title
            return cell
        case let .customFolder(path, title):
            let identifier = NSUserInterfaceItemIdentifier("brushFolder")
            let cell = table.makeView(withIdentifier: identifier, owner: self) as? BrushFolderCell
                ?? BrushFolderCell(frame: .zero)
            cell.identifier = identifier
            cell.nameLabel.stringValue = title
            cell.separator.isHidden = true
            cell.toolTip = path
            return cell
        case let .preset(preset):
            return presetCell(preset)
        case let .empty(message):
            let label = Theme.label(message, 12, .regular, color: .secondaryLabelColor)
            return label
        }
    }

    private func presetCell(_ preset: BrushPreset) -> BrushPresetCellView {
        let identifier = NSUserInterfaceItemIdentifier("brushCell")
        let cell = table.makeView(withIdentifier: identifier, owner: self) as? BrushPresetCellView
            ?? BrushPresetCellView(frame: .zero)
        cell.identifier = identifier

        var settings = BrushSettings()
        preset.recipe.apply(to: &settings)
        let key = BrushPreviewKey(settings, height: 52)

        cell.representedPresetID = preset.id
        cell.representedPreviewKey = key
        cell.nameLabel.stringValue = preset.title
        cell.mark.isHidden = preset.id != studio.activeBrushPreset.id
        if let folder = preset.folderPath, !displayedQuery.isEmpty {
            cell.toolTip = "\(preset.title) · \(folder) · \(Int(preset.recipe.size)) px"
        } else {
            cell.toolTip = "\(preset.title) · \(Int(preset.recipe.size)) px"
        }

        if let cached = cachedPreview(for: key) {
            cell.sample.image = cached
        } else {
            cell.sample.image = nil
            if !inFlightKeys.contains(key) {
                inFlightKeys.insert(key)
                let gpu = studio.engine.gpu
                queue.async { [weak self, settings] in
                    let cg = Engine.brushPreviewImage(settings: settings, gpu: gpu, width: 244, height: 52)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.inFlightKeys.remove(key)
                        guard let cg else { return }
                        let image = NSImage(cgImage: cg, size: CGSize(width: 122, height: 26))
                        image.isTemplate = true
                        self.storePreview(image, for: key)

                        // Update only visible cells whose current preset & preview key still match.
                        let visible = self.table.rows(in: self.table.visibleRect)
                        guard visible.length > 0 else { return }
                        for row in visible.location..<NSMaxRange(visible) {
                            guard let rowPreset = self.item(at: row)?.preset,
                                  let visibleCell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? BrushPresetCellView,
                                  visibleCell.representedPresetID == rowPreset.id,
                                  visibleCell.representedPreviewKey == key
                            else { continue }
                            visibleCell.sample.image = image
                        }
                    }
                }
            }
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        if let preset = item(at: table.selectedRow)?.preset {
            let byKeyboard = NSApp.currentEvent?.type == .keyDown
            studio.selectPreset(preset, focusCanvas: !byKeyboard)
            if byKeyboard { window?.makeFirstResponder(table) }
        }
        updateManageButton()
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        handleFolderExpansionChange(notification, expanded: true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        handleFolderExpansionChange(notification, expanded: false)
    }

    private func handleFolderExpansionChange(_ notification: Notification, expanded: Bool) {
        guard !updating, let node = notification.userInfo?["NSObject"] as? BrushLibraryItem else { return }
        switch node.content {
        case let .group(group):
            var set = expandedGroups
            if expanded { set.insert(group) } else { set.remove(group) }
            studio.workspaceState.expandedBrushGroups = set
            if expanded && group == .custom {
                updating = true
                applyExpansionTopDown(items: node.children, expandedPaths: expandedCustomFolders)
                updating = false
            }
        case let .customFolder(path, _):
            var set = expandedCustomFolders
            if expanded { set.insert(path) } else { set.remove(path) }
            studio.workspaceState.expandedBrushFolders = set
            if expanded {
                updating = true
                applyExpansionTopDown(items: node.children, expandedPaths: set)
                updating = false
            }
        case .preset, .empty:
            break
        }
        updateManageButton()
    }

    @objc private func clicked() {
        let row = table.clickedRow
        guard let item = item(at: row) else { return }
        if let event = NSApp.currentEvent, event.window === window,
           [.leftMouseDown, .leftMouseUp].contains(event.type),
           item.isFolder,
           table.frameOfOutlineCell(atRow: row).contains(table.convert(event.locationInWindow, from: nil)) {
            return
        }
        switch item.content {
        case let .group(group):
            toggleFolder(group)
        case let .customFolder(path, _):
            toggleCustomFolder(path)
        case let .preset(preset):
            if !studio.tool.isBrushStroke {
                studio.selectPreset(preset)
            }
        case .empty:
            break
        }
    }

    // MARK: - Context Menu & Manage Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clickedItem = item(at: table.clickedRow)
        if let preset = clickedItem?.preset, preset.group == .custom {
            studio.item(menu, "重命名…") { [weak self] in self?.namePreset(renaming: preset) }
            studio.item(menu, "移动到文件夹…") { [weak self] in self?.promptMovePreset(preset) }
            menu.addItem(.separator())
            studio.item(menu, "删除笔刷…") { [weak self] in self?.confirmDelete(preset) }
        } else if let folderPath = clickedItem?.customFolderPath {
            studio.item(menu, "新建子文件夹…") { [weak self] in self?.promptCreateFolder(parentPath: folderPath) }
            studio.item(menu, "重命名文件夹…") { [weak self] in self?.promptRenameFolder(folderPath) }
            menu.addItem(.separator())
            studio.item(menu, "删除文件夹…") { [weak self] in self?.confirmDeleteFolder(folderPath) }
        } else {
            studio.item(menu, "导入外部笔刷…") { [weak self] in self?.importExternalBrushes() }
            studio.item(menu, "新建文件夹…") { [weak self] in self?.promptCreateFolder(parentPath: nil) }
        }
    }

    private func showManageMenu() {
        let menu = NSMenu()
        studio.item(menu, "导入外部笔刷…") { [weak self] in self?.importExternalBrushes() }
        studio.item(menu, "新建文件夹…") { [weak self] in self?.promptCreateFolder(parentPath: nil) }

        if let folderPath = item(at: table.selectedRow)?.customFolderPath {
            menu.addItem(.separator())
            studio.item(menu, "新建子文件夹…") { [weak self] in self?.promptCreateFolder(parentPath: folderPath) }
            studio.item(menu, "重命名文件夹…") { [weak self] in self?.promptRenameFolder(folderPath) }
            studio.item(menu, "删除文件夹…") { [weak self] in self?.confirmDeleteFolder(folderPath) }
        } else {
            let preset = studio.activeBrushPreset
            if preset.group == .custom {
                menu.addItem(.separator())
                studio.item(menu, "重命名…") { [weak self] in self?.namePreset(renaming: preset) }
                studio.item(menu, "移动到文件夹…") { [weak self] in self?.promptMovePreset(preset) }
                studio.item(menu, "删除笔刷…") { [weak self] in self?.confirmDelete(preset) }
            }
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: manage.bounds.height), in: manage)
    }

    // MARK: - Preset & Folder CRUD Sheets

    private func namePreset(renaming preset: BrushPreset? = nil) {
        let recipe = studio.activeBrushRecipe
        let alert = NSAlert()
        alert.messageText = preset == nil ? "存为新笔刷" : "重命名笔刷"
        let field = NSTextField(string: preset?.title ?? studio.activeBrushPreset.title + " 副本")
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
                    let targetFolder = self.item(at: self.table.selectedRow)?.customFolderPath
                    saved = try self.studio.presetStore.add(title: field.stringValue, recipe: recipe, folderPath: targetFolder)
                }
                self.revealAncestors(of: saved)
                self.search.stringValue = ""
                self.studio.selectPreset(saved)
                self.reload()
                if let row = self.row(forPresetID: saved.id) { self.table.scrollRowToVisible(row) }
            } catch { self.studio.alert(error) }
        }
        field.selectText(nil)
    }

    private func promptMovePreset(_ preset: BrushPreset) {
        guard let host = window else { return }
        let alert = NSAlert()
        alert.messageText = "移动“\(preset.title)”"
        alert.informativeText = "输入或选择文件夹路径（使用“/”嵌套子文件夹，留空移至自定义根目录）。"
        let combo = NSComboBox(frame: CGRect(x: 0, y: 0, width: 260, height: 26))
        combo.usesDataSource = false
        combo.completes = true
        combo.addItems(withObjectValues: studio.presetStore.customFolders)
        combo.stringValue = preset.folderPath ?? ""
        combo.placeholderString = "例如：人物/线稿"
        combo.setAccessibilityLabel("目标文件夹路径")
        alert.accessoryView = combo
        alert.window.initialFirstResponder = combo
        alert.addButton(withTitle: "移动")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self else { return }
            do {
                let moved = try self.studio.presetStore.move(id: preset.id, toFolder: combo.stringValue)
                self.revealAncestors(of: moved)
                self.reload()
                if let row = self.row(forPresetID: moved.id) { self.table.scrollRowToVisible(row) }
            } catch { self.studio.alert(error) }
        }
        combo.selectText(nil)
    }

    private func promptCreateFolder(parentPath: String?) {
        guard let host = window else { return }
        let alert = NSAlert()
        alert.messageText = parentPath == nil ? "新建文件夹" : "新建子文件夹"
        alert.informativeText = parentPath == nil
            ? "输入文件夹名称或嵌套路径（例如：人物/线稿）。"
            : "将在“\(parentPath!)”下创建子文件夹。"
        let field = NSTextField(string: "")
        field.placeholderString = parentPath == nil ? "例如：人物/线稿" : "子文件夹名称"
        field.frame.size = CGSize(width: 244, height: 24)
        field.setAccessibilityLabel("文件夹名称")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "创建")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self else { return }
            let raw = parentPath.map { "\($0)/\(field.stringValue)" } ?? field.stringValue
            do {
                let created = try self.studio.presetStore.createFolder(raw)
                self.studio.workspaceState.expandedBrushGroups = self.expandedGroups.union([.custom])
                var folders = self.expandedCustomFolders
                folders.formUnion(BrushPreset.ancestorFolders(of: created))
                self.studio.workspaceState.expandedBrushFolders = folders
                self.reload()
                if let row = self.row(forCustomFolder: created) { self.table.scrollRowToVisible(row) }
            } catch { self.studio.alert(error) }
        }
    }

    private func promptRenameFolder(_ oldPath: String) {
        guard let host = window else { return }
        let alert = NSAlert()
        alert.messageText = "重命名文件夹"
        alert.informativeText = "可修改名称或完整嵌套路径，子文件夹及笔刷归属会一并更新。"
        let field = NSTextField(string: oldPath)
        field.frame.size = CGSize(width: 260, height: 24)
        field.setAccessibilityLabel("文件夹路径")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self else { return }
            do {
                let renamed = try self.studio.presetStore.renameFolder(oldPath, to: field.stringValue)
                var folders = self.expandedCustomFolders
                let oldPrefix = oldPath + "/"
                let updated = Set(folders.map { path -> String in
                    if path == oldPath { return renamed }
                    if path.hasPrefix(oldPrefix) { return renamed + "/" + path.dropFirst(oldPrefix.count) }
                    return path
                })
                folders = updated.union(BrushPreset.ancestorFolders(of: renamed))
                self.studio.workspaceState.expandedBrushFolders = folders
                self.reload()
                if let row = self.row(forCustomFolder: renamed) { self.table.scrollRowToVisible(row) }
            } catch { self.studio.alert(error) }
        }
        field.selectText(nil)
    }

    private func confirmDeleteFolder(_ folderPath: String) {
        guard let host = window else { return }
        let alert = NSAlert()
        alert.messageText = "删除文件夹“\(folderPath)”？"
        alert.informativeText = "文件夹内的自定义笔刷将移至上级目录（不会丢失笔刷）。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除文件夹").hasDestructiveAction = true
        alert.beginSheetModal(for: host) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self else { return }
            do {
                try self.studio.presetStore.deleteFolder(folderPath, removePresets: false)
                let prefix = folderPath + "/"
                self.studio.workspaceState.expandedBrushFolders = self.expandedCustomFolders.filter {
                    $0 != folderPath && !$0.hasPrefix(prefix)
                }
                self.reload()
            } catch { self.studio.alert(error) }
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
                let fallback = BrushCatalog.factoryPreset(for: preset.recipe.brush)
                let wasBrush = self.studio.workspaceState.currentBrush == preset.id
                let wasEraser = self.studio.workspaceState.currentEraserBrush == preset.id
                self.studio.workspaceState.edits.removeValue(forKey: preset.id)
                self.studio.workspaceState.eraserEdits?.removeValue(forKey: preset.id)
                if wasBrush {
                    if self.studio.tool == .brush {
                        self.studio.selectPreset(fallback)
                    } else {
                        self.studio.workspaceState.currentBrush = fallback.id
                    }
                }
                if wasEraser {
                    if self.studio.tool == .eraser {
                        self.studio.selectPreset(BrushCatalog.factoryPreset(for: .hard))
                    } else {
                        self.studio.workspaceState.currentEraserBrush = BrushCatalog.factoryPreset(for: .hard).id
                    }
                }
                self.reload()
            } catch { self.studio.alert(error) }
        }
    }

    // MARK: - External Brush Import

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
                        if let firstID = batch.report.firstID,
                           let firstPreset = self.studio.presetStore.preset(id: firstID) {
                            self.revealAncestors(of: firstPreset)
                            self.studio.selectPreset(firstPreset)
                        } else {
                            self.studio.workspaceState.expandedBrushGroups = self.expandedGroups.union([.custom])
                        }
                        self.search.stringValue = ""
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
}
