import AppKit
import CoreText
import UniformTypeIdentifiers

let galleryProjectPasteboardType = NSPasteboard.PasteboardType("studio.inkstone.gallery-project")

enum GalleryFilter: Equatable {
    case all
    case locked
}

/// What the Gallery sidebar currently has selected.
enum GallerySelection: Equatable {
    case all
    case templates
    case locked
    case stack(UUID)
}

/// Borderless Gallery canvas tones (#1C1C1E dark / #F5F5F7 light) with high-contrast variants.
/// `Theme.secondary` on these: light 6.7:1, dark 8.9:1, HC light 11.7:1, HC dark 14.9:1.
enum GalleryPalette {
    static let canvas = NSColor(name: "InkstoneGalleryCanvas") { appearance in
        switch appearance.bestMatch(from: [
            .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua,
        ]) {
        case .accessibilityHighContrastDarkAqua: return InkColor(hex: 0x111113).ns
        case .accessibilityHighContrastAqua: return InkColor(hex: 0xFFFFFF).ns
        case .darkAqua: return InkColor(hex: 0x1C1C1E).ns
        default: return InkColor(hex: 0xF5F5F7).ns
        }
    }
}

// MARK: - Unified Export Dialog

enum InkstoneExportDialog {
    private final class AccessoryView: Plane {
        let formatControl = NSSegmentedControl(
            labels: ExportFormat.allCases.map(\.title),
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        let qualityLabel = Theme.label("JPEG 品质", 11.5, .medium, color: Theme.secondary)
        let qualitySlider = NSSlider(value: 92, minValue: 60, maxValue: 100, target: nil, action: nil)
        let qualityValue = Theme.label("92%", 11.5, .medium, color: Theme.text)
        let formatNote = Theme.label("无损压缩 · 保留透明通道与色彩配置文件", 11, .regular, color: Theme.secondary)

        weak var savePanel: NSSavePanel?
        var selectedFormat: ExportFormat = .png
        var jpegQuality: Double = 0.92
        private var isUpdatingName = false

        init(savePanel: NSSavePanel) {
            self.savePanel = savePanel
            super.init(.clear)
            frame = CGRect(x: 0, y: 0, width: 372, height: 80)

            let formatLabel = Theme.label("导出格式", 11.5, .medium, color: Theme.secondary)
            formatLabel.frame = CGRect(x: 12, y: 15, width: 62, height: 16)
            addSubview(formatLabel)

            formatControl.selectedSegment = 0
            formatControl.controlSize = .small
            formatControl.segmentDistribution = .fillEqually
            formatControl.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
            if #available(macOS 26.0, *) {
                formatControl.borderShape = .capsule
            }
            formatControl.frame = CGRect(x: 80, y: 12, width: 280, height: 22)
            formatControl.target = self
            formatControl.action = #selector(formatChanged)
            formatControl.setAccessibilityLabel("导出格式")
            addSubview(formatControl)

            qualityLabel.frame = CGRect(x: 12, y: 48, width: 62, height: 16)
            addSubview(qualityLabel)

            qualitySlider.controlSize = .small
            qualitySlider.isContinuous = true
            qualitySlider.numberOfTickMarks = 0
            qualitySlider.target = self
            qualitySlider.action = #selector(qualityChanged)
            qualitySlider.setAccessibilityLabel("JPEG 品质")
            qualitySlider.frame = CGRect(x: 80, y: 47, width: 230, height: 18)
            addSubview(qualitySlider)

            qualityValue.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            qualityValue.alignment = .right
            qualityValue.frame = CGRect(x: 314, y: 48, width: 46, height: 16)
            addSubview(qualityValue)

            formatNote.frame = CGRect(x: 80, y: 48, width: 280, height: 16)
            addSubview(formatNote)

            syncFormatUI()
        }

        required init?(coder: NSCoder) { fatalError() }

        @objc private func formatChanged() {
            let idx = clamp(formatControl.selectedSegment, 0, ExportFormat.allCases.count - 1)
            selectedFormat = ExportFormat.allCases[idx]
            syncFormatUI()
            updatePanelTypeAndFilename()
        }

        @objc private func qualityChanged() {
            let pct = Int(qualitySlider.doubleValue.rounded())
            jpegQuality = clamp(Double(pct) / 100.0, 0.6, 1.0)
            qualityValue.stringValue = "\(pct)%"
        }

        private func syncFormatUI() {
            let isJPEG = selectedFormat == .jpeg
            qualityLabel.isHidden = !isJPEG
            qualitySlider.isHidden = !isJPEG
            qualitySlider.isEnabled = isJPEG
            qualityValue.isHidden = !isJPEG
            formatNote.isHidden = isJPEG
            switch selectedFormat {
            case .png:
                formatNote.stringValue = "无损压缩 · 保留透明通道与色彩配置文件"
            case .jpeg:
                break
            case .inkstone:
                formatNote.stringValue = "完整图层、透明通道与绘画工程格式"
            }
        }

        private func updatePanelTypeAndFilename() {
            guard let panel = savePanel, !isUpdatingName else { return }
            isUpdatingName = true
            defer { isUpdatingName = false }

            switch selectedFormat {
            case .png:
                panel.allowedContentTypes = [.png]
            case .jpeg:
                panel.allowedContentTypes = [.jpeg]
            case .inkstone:
                panel.allowedContentTypes = [UTType(filenameExtension: "inkstone") ?? .data]
            }

            let raw = panel.nameFieldStringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let base: String
            let lower = raw.lowercased()
            if lower.hasSuffix(".inkstone") {
                base = String(raw.dropLast(".inkstone".count))
            } else if lower.hasSuffix(".jpeg") {
                base = String(raw.dropLast(".jpeg".count))
            } else if lower.hasSuffix(".png") || lower.hasSuffix(".jpg") {
                base = String(raw.dropLast(4))
            } else {
                base = raw.isEmpty ? "未命名作品" : raw
            }
            panel.nameFieldStringValue = "\(base).\(selectedFormat.fileExtension)"
        }
    }

    static func present(
        defaultName: String,
        over window: NSWindow?,
        onConfirm: @escaping (URL, ExportFormat, Double) -> Void
    ) {
        let panel = NSSavePanel()
        panel.title = "导出作品"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.png]
        let cleanBase = defaultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名作品" : defaultName
        panel.nameFieldStringValue = "\(cleanBase).png"

        let accessory = AccessoryView(savePanel: panel)
        panel.accessoryView = accessory

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, var url = panel.url else { return }
            let fmt = accessory.selectedFormat
            let expectedExt = fmt.fileExtension
            if url.pathExtension.lowercased() != expectedExt {
                url = url.deletingPathExtension().appendingPathExtension(expectedExt)
            }
            onConfirm(url, fmt, accessory.jpegQuality)
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            let response = panel.runModal()
            finish(response)
        }
    }
}

// MARK: - Sidebar

private final class SidebarNavRow: NSControl {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 10, dy: 1) }

    var iconName: String
    var titleText: String
    var showsCount = true { didSet { needsDisplay = true } }
    var count: Int = 0 {
        didSet {
            updateAccessibilityValue()
            needsDisplay = true
        }
    }
    var isSelected = false {
        didSet {
            updateAccessibilityValue()
            needsDisplay = true
        }
    }
    var stackID: UUID?
    var acceptsDropRemoveFromStack = false
    var isDropTarget = false { didSet { needsDisplay = true } }

    var onClick: (() -> Void)?
    var contextMenuBuilder: (() -> NSMenu?)?
    var onDropProject: ((UUID) -> Void)?

    private var hover = false
    private var tracking: NSTrackingArea?

    init(icon: String, title: String, stackID: UUID? = nil) {
        self.iconName = icon
        self.titleText = title
        self.stackID = stackID
        super.init(frame: .zero)
        focusRingType = .default
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        registerForDraggedTypes([galleryProjectPasteboardType])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateAccessibilityValue() {
        let countText = showsCount ? "\(count) 项" : ""
        let value = isSelected ? (countText.isEmpty ? "已选择" : "已选择，\(countText)") : countText
        setAccessibilityValue(value.isEmpty ? nil : value)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 8, yRadius: 8).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hover = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onClick?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49 {
            onClick?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuBuilder?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard stackID != nil || acceptsDropRemoveFromStack,
              let str = sender.draggingPasteboard.string(forType: galleryProjectPasteboardType),
              UUID(uuidString: str) != nil
        else { return [] }
        isDropTarget = true
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropTarget = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        guard let str = sender.draggingPasteboard.string(forType: galleryProjectPasteboardType),
              let pid = UUID(uuidString: str)
        else { return false }
        onDropProject?(pid)
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = CanvasArtboardRenderer.isDark(effectiveAppearance)
        let pill = bounds.insetBy(dx: 10, dy: 1)
        let path = NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8)

        if isDropTarget {
            NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        } else if isSelected {
            NSColor.labelColor.withAlphaComponent(isDark ? 0.13 : 0.085).setFill()
            path.fill()
        } else if hover {
            NSColor.labelColor.withAlphaComponent(isDark ? 0.06 : 0.045).setFill()
            path.fill()
        }

        if let img = symbol(iconName, 13, weight: .medium)?.tinted(Theme.accent) {
            let sz = img.size
            let aspect = sz.height > 0 ? (sz.width / sz.height) : 1
            let drawH = min(15, sz.height > 0 ? sz.height : 15)
            let drawW = min(18, drawH * aspect)
            img.draw(
                in: CGRect(x: pill.minX + 9 + (18 - drawW) * 0.5, y: round(pill.midY - drawH * 0.5), width: drawW, height: drawH),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }

        var titleRight = pill.maxX - 8
        if showsCount && count > 0 {
            let badge = "\(count)" as NSString
            let attr: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: Theme.secondary,
            ]
            let sz = badge.size(withAttributes: attr)
            let bx = pill.maxX - 10 - sz.width
            badge.draw(at: CGPoint(x: bx, y: round(pill.midY - sz.height * 0.5)), withAttributes: attr)
            titleRight = bx - 6
        }

        let titleX = pill.minX + 34
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: isSelected ? .semibold : .regular),
            .foregroundColor: Theme.text,
            .paragraphStyle: para,
        ]
        let titleSize = (titleText as NSString).size(withAttributes: titleAttr)
        (titleText as NSString).draw(
            in: CGRect(x: titleX, y: round(pill.midY - titleSize.height * 0.5), width: max(20, titleRight - titleX), height: titleSize.height),
            withAttributes: titleAttr
        )
    }
}

/// The whole row is one keyboard and pointer target. AppKit draws the disclosure indicator.
private final class SidebarSectionHeader: NSButton {
    private let indicator = NSButton()
    var onToggle: (() -> Void)?
    var isCollapsed = false {
        didSet {
            indicator.state = isCollapsed ? .off : .on
            setAccessibilityExpanded(!isCollapsed)
        }
    }

    init(title: String) {
        super.init(frame: .zero)
        self.title = title
        font = .systemFont(ofSize: 11, weight: .semibold)
        contentTintColor = Theme.secondary
        alignment = .left
        bezelStyle = .flexiblePush
        isBordered = false
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleSection)
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityLabel(title + "分组")
        toolTip = "折叠或展开" + title

        indicator.title = ""
        indicator.setButtonType(.onOff)
        indicator.bezelStyle = .disclosure
        indicator.controlSize = .small
        indicator.imagePosition = .imageOnly
        indicator.refusesFirstResponder = true
        indicator.setAccessibilityElement(false)
        indicator.sizeToFit()
        addSubview(indicator)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        indicator.frame.origin = CGPoint(x: bounds.width - indicator.frame.width,
                                         y: floor((bounds.height - indicator.frame.height) / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123 where !isCollapsed, 124 where isCollapsed, 36, 76: performClick(nil)
        default: super.keyDown(with: event)
        }
    }

    @objc private func toggleSection() { onToggle?() }
}

final class GallerySidebar: NSView {
    override var isFlipped: Bool { true }
    static let defaultWidth: CGFloat = 210
    /// Rows start below the traffic lights / unified toolbar band.
    static let topSafeArea: CGFloat = 52

    private static let collapsedDefaultsKey = "InkstoneGallery.stacksCollapsed"

    private let surface = VisualSurface(material: .sidebar, blendingMode: .behindWindow)
    private let trailingDivider = Plane(Theme.line)

    private let wordmark: NSTextField = {
        let label = NSTextField(labelWithString: "InkStone")
        let size: CGFloat = 34
        let system = NSFont.systemFont(ofSize: size, weight: .medium)
        let font = NSFont(name: "STIXTwoTextRoman-Medium", size: size)
            ?? NSFont(name: "STIXTwoText", size: size)
            ?? system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) }
            ?? system
        label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [
            .font: font, .kern: -0.75, .foregroundColor: NSColor.labelColor,
        ])
        if #available(macOS 26.0, *) { label.setAccessibilityRole(.headingRole) }
        return label
    }()
    var toolbarInset = GallerySidebar.topSafeArea {
        didSet { if toolbarInset != oldValue { needsLayout = true } }
    }

    private let libraryHeader = Theme.label("作品库", 11, .semibold, color: Theme.secondary)
    private lazy var titleInk = glyphBounds(in: wordmark)
    private lazy var sectionInk = glyphBounds(in: libraryHeader)
    private let allRow = SidebarNavRow(icon: "photo.on.rectangle.angled", title: "全部作品")
    private let templatesRow = SidebarNavRow(icon: "plus.rectangle.on.rectangle", title: "新建与模板")
    private let lockedRow = SidebarNavRow(icon: "lock.shield", title: "已锁定")

    private let stacksHeader = SidebarSectionHeader(title: "堆叠")
    private let stacksEmptyLabel = Theme.label("将一幅作品拖到另一幅上\n即可创建堆叠", 11, .regular, color: Theme.secondary)
    private let stacksContent = Plane(.clear)
    private let stacksScroll = NSScrollView()
    private let stacksDoc = Plane(.clear)
    private var stackRows: [SidebarNavRow] = []
    private let defaults: UserDefaults
    private var stacksCollapsed: Bool

    var onSelect: ((GallerySelection) -> Void)?
    var onRenameStack: ((LibraryStack) -> Void)?
    var onUngroupStack: ((LibraryStack) -> Void)?
    var onDeleteStack: ((LibraryStack) -> Void)?
    var onDropProjectToStack: ((UUID, UUID) -> Void)?
    var onDropProjectToAll: ((UUID) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        stacksCollapsed = defaults.bool(forKey: Self.collapsedDefaultsKey)
        super.init(frame: .zero)
        addSubview(surface)
        addSubview(trailingDivider)

        surface.addSubview(wordmark)
        libraryHeader.setAccessibilityElement(false)
        surface.addSubview(libraryHeader)

        allRow.acceptsDropRemoveFromStack = true
        allRow.onClick = { [weak self] in self?.onSelect?(.all) }
        allRow.onDropProject = { [weak self] pid in self?.onDropProjectToAll?(pid) }
        surface.addSubview(allRow)

        templatesRow.showsCount = false
        templatesRow.toolTip = "从模板新建画布 ⌘N"
        templatesRow.onClick = { [weak self] in self?.onSelect?(.templates) }
        surface.addSubview(templatesRow)

        lockedRow.onClick = { [weak self] in self?.onSelect?(.locked) }
        surface.addSubview(lockedRow)

        stacksHeader.isCollapsed = stacksCollapsed
        stacksHeader.onToggle = { [weak self] in self?.toggleStacks() }
        surface.addSubview(stacksHeader)

        stacksEmptyLabel.maximumNumberOfLines = 2
        stacksEmptyLabel.lineBreakMode = .byWordWrapping
        surface.addSubview(stacksContent)
        stacksContent.isHidden = stacksCollapsed
        stacksContent.alphaValue = stacksCollapsed ? 0 : 1
        stacksContent.addSubview(stacksEmptyLabel)

        stacksScroll.drawsBackground = false
        stacksScroll.borderType = .noBorder
        stacksScroll.hasVerticalScroller = true
        stacksScroll.autohidesScrollers = true
        stacksScroll.scrollerStyle = .overlay
        stacksScroll.documentView = stacksDoc
        stacksContent.addSubview(stacksScroll, positioned: .below, relativeTo: stacksEmptyLabel)

        allRow.nextKeyView = templatesRow
        templatesRow.nextKeyView = lockedRow
        lockedRow.nextKeyView = stacksHeader
    }

    required init?(coder: NSCoder) { fatalError() }

    private func glyphBounds(in label: NSTextField) -> CGRect {
        label.sizeToFit()
        let line = CTLineCreateWithAttributedString(label.attributedStringValue)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return CGRect(x: ink.minX, y: label.firstBaselineOffsetFromTop - ink.maxY,
                      width: ink.width, height: ink.height)
    }

    private func toggleStacks() {
        stacksCollapsed.toggle()
        defaults.set(stacksCollapsed, forKey: Self.collapsedDefaultsKey)
        stacksHeader.isCollapsed = stacksCollapsed
        let collapsed = stacksCollapsed
        stacksContent.isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stacksContent.alphaValue = collapsed ? 0 : 1
            stacksContent.isHidden = collapsed
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            stacksContent.animator().alphaValue = collapsed ? 0 : 1
        } completionHandler: { [weak self] in
            guard let self, self.stacksCollapsed == collapsed else { return }
            self.stacksContent.isHidden = collapsed
        }
    }

    func reload(library: ProjectLibrary, selection: GallerySelection) {
        allRow.count = library.projects.count
        lockedRow.count = library.projects.filter(\.isLocked).count

        allRow.isSelected = selection == .all
        templatesRow.isSelected = selection == .templates
        lockedRow.isSelected = selection == .locked

        stackRows.forEach { $0.removeFromSuperview() }
        stackRows.removeAll()

        let sortedStacks = library.stacks.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }

        for stack in sortedStacks {
            let row = SidebarNavRow(icon: "square.stack.3d.up", title: stack.title, stackID: stack.id)
            row.count = library.projects.filter { $0.stackID == stack.id }.count
            row.isSelected = selection == .stack(stack.id)
            row.onClick = { [weak self] in self?.onSelect?(.stack(stack.id)) }
            row.onDropProject = { [weak self] pid in self?.onDropProjectToStack?(pid, stack.id) }
            row.contextMenuBuilder = { [weak self] in self?.makeStackMenu(for: stack) }
            stacksDoc.addSubview(row)
            stackRows.append(row)
        }
        stacksHeader.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func makeStackMenu(for stack: LibraryStack) -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开堆叠", action: #selector(handleStackOpen(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = stack
        menu.addItem(openItem)

        let renameItem = NSMenuItem(title: "重命名堆叠…", action: #selector(handleStackRename(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = stack
        menu.addItem(renameItem)

        let ungroupItem = NSMenuItem(title: "取消堆叠", action: #selector(handleStackUngroup(_:)), keyEquivalent: "")
        ungroupItem.target = self
        ungroupItem.representedObject = stack
        menu.addItem(ungroupItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "删除堆叠…", action: #selector(handleStackDelete(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = stack
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func handleStackOpen(_ sender: NSMenuItem) {
        if let stack = sender.representedObject as? LibraryStack { onSelect?(.stack(stack.id)) }
    }

    @objc private func handleStackRename(_ sender: NSMenuItem) {
        if let stack = sender.representedObject as? LibraryStack { onRenameStack?(stack) }
    }

    @objc private func handleStackUngroup(_ sender: NSMenuItem) {
        if let stack = sender.representedObject as? LibraryStack { onUngroupStack?(stack) }
    }

    @objc private func handleStackDelete(_ sender: NSMenuItem) {
        if let stack = sender.representedObject as? LibraryStack { onDeleteStack?(stack) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let contentW = max(1, w - 1)

        // Sidebar material runs edge-to-edge behind the traffic lights.
        surface.frame = CGRect(x: 0, y: 0, width: contentW, height: h)
        trailingDivider.frame = CGRect(x: contentW, y: 0, width: 1, height: h)

        let rowH: CGFloat = 28
        let rowGap: CGFloat = 2
        let lightsBottom = window?.standardWindowButton(.closeButton).map { convert($0.bounds, from: $0).maxY }
        let chromeBottom = max(0, lightsBottom ?? toolbarInset)
        let titleY = round(chromeBottom + titleInk.height - titleInk.minY)
        wordmark.frame = CGRect(x: 19, y: titleY, width: contentW - 38, height: ceil(wordmark.intrinsicContentSize.height))
        var y = round(titleY + titleInk.maxY + titleInk.height - sectionInk.minY)
        libraryHeader.frame = CGRect(x: 20, y: y, width: max(20, contentW - 40), height: ceil(libraryHeader.intrinsicContentSize.height))
        y += 20
        allRow.frame = CGRect(x: 0, y: y, width: contentW, height: rowH)
        y += rowH + rowGap
        templatesRow.frame = CGRect(x: 0, y: y, width: contentW, height: rowH)
        y += rowH + rowGap
        lockedRow.frame = CGRect(x: 0, y: y, width: contentW, height: rowH)
        y += rowH + 16

        stacksHeader.frame = CGRect(x: 18, y: y, width: contentW - 36, height: 22)
        y += 24

        let scrollH = max(20, h - y - 12)
        stacksContent.frame = CGRect(x: 0, y: y, width: contentW, height: scrollH)
        stacksScroll.frame = stacksContent.bounds
        stacksScroll.isHidden = stackRows.isEmpty
        stacksEmptyLabel.frame = CGRect(x: 20, y: 4, width: max(20, contentW - 40), height: 32)
        stacksEmptyLabel.isHidden = !stackRows.isEmpty

        let docH = max(scrollH, CGFloat(stackRows.count) * (rowH + rowGap) + 6)
        stacksDoc.frame = CGRect(x: 0, y: 0, width: contentW, height: docH)
        for (idx, row) in stackRows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(idx) * (rowH + rowGap), width: contentW, height: rowH)
        }
    }
}

// MARK: - Gallery Card View

enum GalleryCardContent {
    case project(LibraryProject)
    case stack(LibraryStack, [LibraryProject])

    var id: UUID {
        switch self {
        case .project(let p): return p.id
        case .stack(let s, _): return s.id
        }
    }
}

/// Frameless-bleed rounded artwork card (radius 14, dual ambient shadow, hover lift + glow).
final class GalleryCardView: NSView, NSDraggingSource {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    static let sideMargin: CGFloat = 12
    static let topMargin: CGFloat = 10
    static let metadataHeight: CGFloat = 50
    static let cornerRadius: CGFloat = 14

    let content: GalleryCardContent
    unowned let library: ProjectLibrary

    var isSelected = false {
        didSet {
            guard oldValue != isSelected else { return }
            setAccessibilitySelected(isSelected)
            needsDisplay = true
        }
    }
    var isDropTarget = false {
        didSet {
            guard oldValue != isDropTarget else { return }
            dropPill.isHidden = !isDropTarget
            needsLayout = true
            needsDisplay = true
        }
    }

    var onSelect: ((UUID) -> Void)?
    var onOpen: ((UUID) -> Void)?
    var contextMenuBuilder: (() -> NSMenu?)?

    private var hover = false
    private var hoverProgress: CGFloat = 0
    private var hoverTimer: Timer?
    private var tracking: NSTrackingArea?
    private var dragStartPoint: CGPoint?
    private var didBeginDrag = false

    private let lockBadgePill = FloatingGlassPill()
    private let lockBadgeIcon = NSImageView()
    private let dropPill = FloatingGlassPill()
    private let dropLabel = Theme.label("移入堆叠", 11, .semibold, color: Theme.text)

    init(content: GalleryCardContent, library: ProjectLibrary) {
        self.content = content
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        lockBadgeIcon.image = symbol("lock.fill", 17, weight: .semibold)
        lockBadgeIcon.imageScaling = .scaleProportionallyDown
        lockBadgeIcon.contentTintColor = Theme.text
        lockBadgeIcon.setAccessibilityElement(false)
        lockBadgePill.addSubview(lockBadgeIcon)
        lockBadgePill.isHidden = true
        addSubview(lockBadgePill)

        dropPill.isHidden = true
        dropLabel.alignment = .center
        dropPill.addSubview(dropLabel)
        addSubview(dropPill)

        configureAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        hoverTimer?.invalidate()
    }

    private func configureAccessibility() {
        setAccessibilityRole(.group)
        switch content {
        case .project(let p):
            let lockText = p.isLocked ? "，已锁定" : ""
            setAccessibilityLabel("\(p.title)，\(p.width) 乘 \(p.height) 像素，\(p.colorSpace.title)\(lockText)")
            toolTip = "\(p.title) · \(p.width)×\(p.height) px · \(p.colorSpace.title)"
        case .stack(let s, let children):
            setAccessibilityLabel("\(s.title) 堆叠，包含 \(children.count) 幅作品")
            toolTip = "\(s.title) · \(children.count) 幅作品"
        }
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hover = true
        animateHover(to: 1)
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        animateHover(to: 0)
    }

    private func animateHover(to target: CGFloat) {
        hoverTimer?.invalidate()
        hoverTimer = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hoverProgress = target
            needsLayout = true
            needsDisplay = true
            return
        }
        let start = hoverProgress
        let t0 = CACurrentMediaTime()
        let duration = 0.16
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] t in
            guard let self else {
                t.invalidate()
                return
            }
            let p = min(1, (CACurrentMediaTime() - t0) / duration)
            let eased = 1 - pow(1 - p, 3)
            self.hoverProgress = start + (target - start) * CGFloat(eased)
            self.needsLayout = true
            self.needsDisplay = true
            if p >= 1 {
                t.invalidate()
                self.hoverTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    // MARK: Mouse & Drag

    override func mouseDown(with event: NSEvent) {
        onSelect?(content.id)
        dragStartPoint = convert(event.locationInWindow, from: nil)
        didBeginDrag = false
        if event.clickCount == 2 {
            onOpen?(content.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard case .project(let project) = content,
              !didBeginDrag,
              let start = dragStartPoint
        else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) >= 4 else { return }
        didBeginDrag = true

        let pbItem = NSPasteboardItem()
        pbItem.setString(project.id.uuidString, forType: galleryProjectPasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: pbItem)
        let art = baseArtRect()
        draggingItem.setDraggingFrame(art, contents: makeDragPreviewImage(size: art.size))
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartPoint = nil
        didBeginDrag = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onSelect?(content.id)
        return contextMenuBuilder?()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    // MARK: Geometry

    private func baseArtRect() -> CGRect {
        CGRect(
            x: Self.sideMargin,
            y: Self.topMargin,
            width: max(40, bounds.width - Self.sideMargin * 2),
            height: max(60, bounds.height - Self.topMargin - Self.metadataHeight)
        )
    }

    /// Art rect with the subtle hover lift (≈1.5% scale), disabled while a drop is targeted.
    private func artRect() -> CGRect {
        let base = baseArtRect()
        let grow = isDropTarget ? 0 : hoverProgress
        return base.insetBy(dx: -base.width * 0.014 * grow, dy: -base.height * 0.014 * grow)
    }

    override func layout() {
        super.layout()
        let art = artRect()
        let showCenterLock: Bool
        switch content {
        case .project(let p):
            showCenterLock = p.isLocked
            dropLabel.stringValue = "创建堆叠"
        case .stack(_, let children):
            showCenterLock = children.first?.isLocked == true
            dropLabel.stringValue = "移入堆叠"
        }

        lockBadgePill.isHidden = !showCenterLock
        if showCenterLock {
            let pillSize: CGFloat = 46
            lockBadgePill.frame = CGRect(
                x: round(art.midX - pillSize * 0.5),
                y: round(art.midY - pillSize * 0.5),
                width: pillSize,
                height: pillSize
            )
            lockBadgeIcon.frame = CGRect(x: 12, y: 12, width: 22, height: 22)
        }

        let pillW: CGFloat = 88
        let pillH: CGFloat = 26
        dropPill.frame = CGRect(
            x: round(art.midX - pillW * 0.5),
            y: round(art.maxY - pillH - 12),
            width: pillW,
            height: pillH
        )
        dropLabel.frame = CGRect(x: 8, y: 5, width: pillW - 16, height: 16)
    }

    // MARK: Drawing

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = CanvasArtboardRenderer.isDark(effectiveAppearance)
        switch content {
        case .project(let project):
            drawProjectCard(project, isDark: isDark)
        case .stack(let stack, let children):
            drawStackCard(stack, children: children, isDark: isDark)
        }
    }

    private func thumbnail(for project: LibraryProject?) -> NSImage? {
        guard let project else { return nil }
        return project.isLocked ? library.lockedThumbnail(for: project.id) : library.thumbnail(for: project.id)
    }

    private func drawProjectCard(_ project: LibraryProject, isDark: Bool) {
        let art = artRect()
        drawArtworkSurface(
            rect: art,
            radius: Self.cornerRadius,
            image: thumbnail(for: project),
            locked: project.isLocked,
            isDark: isDark,
            emphasis: true
        )
        drawRings(around: art, radius: Self.cornerRadius)
        drawProjectMetadata(project, at: baseArtRect().maxY + 10)
    }

    private func drawStackCard(_ stack: LibraryStack, children: [LibraryProject], isDark: Bool) {
        let art = artRect()
        let front = CGRect(x: art.minX + 6, y: art.minY + 12, width: art.width - 12, height: art.height - 12)
        let backSize = CGSize(width: front.width * 0.88, height: front.height * 0.88)

        let child2 = children.count >= 3 ? children[2] : nil
        let child1 = children.count >= 2 ? children[1] : nil
        let child0 = children.first

        drawFannedCard(
            center: CGPoint(x: front.midX - 8, y: front.midY - 7),
            size: backSize, angleDegrees: -6, project: child2, isDark: isDark
        )
        drawFannedCard(
            center: CGPoint(x: front.midX + 8, y: front.midY - 5),
            size: backSize, angleDegrees: 5, project: child1, isDark: isDark
        )

        drawArtworkSurface(
            rect: front,
            radius: Self.cornerRadius - 1,
            image: thumbnail(for: child0),
            locked: child0?.isLocked == true,
            isDark: isDark,
            emphasis: true
        )
        if child0 == nil, let placeholder = symbol("square.stack.3d.up", 28, weight: .regular)?.tinted(Theme.secondary) {
            let sz = placeholder.size
            placeholder.draw(
                in: CGRect(x: front.midX - sz.width * 0.5, y: front.midY - sz.height * 0.5, width: sz.width, height: sz.height),
                from: .zero, operation: .sourceOver, fraction: 0.8, respectFlipped: true, hints: nil
            )
        }
        drawRings(around: front, radius: Self.cornerRadius - 1)
        drawStackMetadata(stack, count: children.count, at: baseArtRect().maxY + 10)
    }

    private func drawFannedCard(center: CGPoint, size: CGSize, angleDegrees: CGFloat, project: LibraryProject?, isDark: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angleDegrees * .pi / 180.0)
        let local = CGRect(x: -size.width * 0.5, y: -size.height * 0.5, width: size.width, height: size.height)
        drawArtworkSurface(
            rect: local,
            radius: Self.cornerRadius - 3,
            image: thumbnail(for: project),
            locked: project?.isLocked == true,
            isDark: isDark,
            emphasis: false
        )
        // Dim the back cards slightly so the front card reads first.
        NSColor.black.withAlphaComponent(isDark ? 0.22 : 0.06).setFill()
        NSBezierPath(roundedRect: local, xRadius: Self.cornerRadius - 3, yRadius: Self.cornerRadius - 3).fill()
        ctx.restoreGState()
    }

    private func drawArtworkSurface(rect: CGRect, radius: CGFloat, image: NSImage?, locked: Bool, isDark: Bool, emphasis: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let lift = emphasis ? hoverProgress : 0

        // Ambient shadow (soft, wide) + key shadow (tight, crisp).
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: emphasis ? -(5 + 3 * lift) : -3),
            blur: emphasis ? (13 + 5 * lift) : 8,
            color: NSColor.black.withAlphaComponent(isDark ? (emphasis ? 0.50 : 0.36) : (emphasis ? 0.15 + 0.04 * lift : 0.10)).cgColor
        )
        GalleryPalette.canvas.setFill()
        path.fill()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1),
            blur: 2.5,
            color: NSColor.black.withAlphaComponent(isDark ? 0.40 : 0.12).cgColor
        )
        GalleryPalette.canvas.setFill()
        path.fill()
        ctx.restoreGState()

        // Bleed artwork (aspect-fill) clipped to the rounded rect.
        ctx.saveGState()
        path.addClip()
        drawCheckerboard(in: rect, isDark: isDark)
        if let image {
            drawAspectFill(image, in: rect)
        }
        if locked {
            NSColor.black.withAlphaComponent(isDark ? 0.24 : 0.12).setFill()
            rect.fill()
        }
        if isDropTarget && emphasis {
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            rect.fill()
        }
        ctx.restoreGState()

        // Crisp inner hairline.
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        edge.lineWidth = 1
        (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.07)).setStroke()
        edge.stroke()
    }

    private func drawRings(around rect: CGRect, radius: CGFloat) {
        if isSelected || isDropTarget {
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -3.5, dy: -3.5), xRadius: radius + 3.5, yRadius: radius + 3.5)
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 3
            ring.stroke()
        } else if hoverProgress > 0.01 {
            let glow = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: radius + 2, yRadius: radius + 2)
            NSColor.controlAccentColor.withAlphaComponent(0.55 * hoverProgress).setStroke()
            glow.lineWidth = 1.5
            glow.stroke()
        }
    }

    private func drawCheckerboard(in rect: CGRect, isDark: Bool) {
        let lightSq = isDark ? InkColor(hex: 0x2C2C2F).ns : NSColor.white
        let darkSq = isDark ? InkColor(hex: 0x242427).ns : InkColor(hex: 0xECECEF).ns
        lightSq.setFill()
        rect.fill()
        darkSq.setFill()
        let step: CGFloat = 8
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : step)
            while x < rect.maxX {
                CGRect(x: x, y: y, width: step, height: step).fill()
                x += step * 2
            }
            y += step
            row += 1
        }
    }

    private func drawAspectFill(_ image: NSImage, in rect: CGRect, alpha: CGFloat = 1) {
        let s = image.size
        guard s.width > 0, s.height > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = max(rect.width / s.width, rect.height / s.height)
        let srcW = rect.width / scale
        let srcH = rect.height / scale
        let src = CGRect(x: (s.width - srcW) * 0.5, y: (s.height - srcH) * 0.5, width: srcW, height: srcH)
        image.draw(
            in: rect, from: src, operation: .sourceOver, fraction: alpha, respectFlipped: true,
            hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)]
        )
    }

    private func makeDragPreviewImage(size: CGSize) -> NSImage {
        let w = max(20, size.width)
        let h = max(20, size.height)
        return NSImage(size: CGSize(width: w, height: h), flipped: true) { rect in
            let inner = rect.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: inner, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
            NSGraphicsContext.current?.cgContext.saveGState()
            path.addClip()
            Theme.panel.setFill()
            inner.fill()
            if case .project(let p) = self.content, let img = self.thumbnail(for: p) {
                self.drawAspectFill(img, in: inner, alpha: 0.88)
            }
            NSGraphicsContext.current?.cgContext.restoreGState()
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 2
            path.stroke()
            return true
        }
    }

    private func drawProjectMetadata(_ project: LibraryProject, at y: CGFloat) {
        let x = Self.sideMargin
        var titleRight = bounds.width - Self.sideMargin
        if project.isLocked, let lockImg = symbol("lock.fill", 10.5, weight: .semibold)?.tinted(Theme.secondary) {
            let sz = lockImg.size
            let ix = titleRight - sz.width
            lockImg.draw(
                in: CGRect(x: ix, y: y + 3, width: sz.width, height: sz.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
            titleRight = ix - 5
        }

        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: Theme.text,
            .paragraphStyle: para,
        ]
        (project.title as NSString).draw(
            in: CGRect(x: x, y: y, width: max(20, titleRight - x), height: 18),
            withAttributes: titleAttr
        )

        let rel = Self.relativeDateFormatter.localizedString(for: project.modifiedAt, relativeTo: Date())
        let subtitle = "\(project.width)×\(project.height) · \(project.colorSpace.title) · \(rel)"
        let subAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: Theme.secondary,
            .paragraphStyle: para,
        ]
        (subtitle as NSString).draw(
            in: CGRect(x: x, y: y + 20, width: max(20, bounds.width - x * 2), height: 15),
            withAttributes: subAttr
        )
    }

    private func drawStackMetadata(_ stack: LibraryStack, count: Int, at y: CGFloat) {
        let x = Self.sideMargin
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: Theme.text,
            .paragraphStyle: para,
        ]
        (stack.title as NSString).draw(
            in: CGRect(x: x, y: y, width: max(20, bounds.width - x * 2), height: 18),
            withAttributes: titleAttr
        )

        var textX = x
        if let glyph = symbol("square.stack.3d.up.fill", 10, weight: .semibold)?.tinted(Theme.secondary) {
            let sz = glyph.size
            glyph.draw(
                in: CGRect(x: x, y: y + 21, width: sz.width, height: sz.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
            textX = x + sz.width + 5
        }
        let subAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: Theme.secondary,
            .paragraphStyle: para,
        ]
        ("\(count) 幅作品" as NSString).draw(
            in: CGRect(x: textX, y: y + 20, width: max(20, bounds.width - textX - x), height: 15),
            withAttributes: subAttr
        )
    }

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f
    }()
}

// MARK: - Gallery Header

/// Large-title header that scrolls with the grid (back chevron when inside a stack).
private final class GalleryHeaderView: NSView {
    override var isFlipped: Bool { true }

    private let titleLabel = Theme.label("全部作品", 22, .bold, color: Theme.text)
    private let subtitleLabel = Theme.label("", 12, .regular, color: Theme.secondary)
    private var backButton: ActionButton!
    private var showsBack = false

    var onBack: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.setAccessibilityRole(.staticText)
        addSubview(titleLabel)
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        addSubview(subtitleLabel)
        backButton = ActionButton("chevron.left", tip: "返回全部作品 (Esc)", style: .subtleToggle) { [weak self] in
            self?.onBack?()
        }
        backButton.isHidden = true
        addSubview(backButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, subtitle: String, showsBack: Bool) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        self.showsBack = showsBack
        backButton.isHidden = !showsBack
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x: CGFloat = showsBack ? 36 : 0
        backButton.frame = CGRect(x: -4, y: 2, width: 30, height: 28)
        titleLabel.frame = CGRect(x: x, y: 0, width: max(40, bounds.width - x), height: 30)
        subtitleLabel.frame = CGRect(x: x, y: 31, width: max(40, bounds.width - x), height: 16)
    }
}

// MARK: - Gallery Grid View

final class GalleryGridView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    unowned let library: ProjectLibrary
    var cards: [GalleryCardView] = []
    var currentColumns: Int = 4
    var selectedID: UUID? {
        didSet {
            for card in cards {
                card.isSelected = (card.content.id == selectedID)
            }
        }
    }

    private var dropTargetID: UUID? {
        didSet {
            for card in cards {
                card.isDropTarget = (card.content.id == dropTargetID)
            }
        }
    }
    private var isExternalDropActive = false { didSet { needsDisplay = true } }

    private let header = GalleryHeaderView()

    private let emptyContainer = Plane(.clear)
    private let emptyIcon = NSImageView()
    private let emptyTitle = Theme.label("开始创作第一幅作品", 17, .semibold, color: Theme.text)
    private let emptySubtitle = Theme.label("从模板新建一块画布，或从 Finder 拖入 PSD、PNG、JPEG 作品", 12, .regular, color: Theme.secondary)
    private var emptyPrimaryBtn: NSButton!
    private var emptySecondaryBtn: NSButton!

    var onSelect: ((UUID?) -> Void)?
    var onOpen: ((UUID) -> Void)?
    var onDeleteSelected: (() -> Void)?
    var onEscape: (() -> Void)?
    var onBack: (() -> Void)?
    var onCreateStackFromDrop: ((UUID, UUID) -> Void)?
    var onAddToStackFromDrop: ((UUID, UUID) -> Void)?
    var onImportExternalURLs: (([URL]) -> Void)?
    var contextMenuForCard: ((GalleryCardContent) -> NSMenu?)?
    var onNewCanvas: (() -> Void)?
    var onImport: (() -> Void)?
    var onClearSearch: (() -> Void)?

    private var isSearchEmpty = false

    private static let pad: CGFloat = 28
    private static let headerTop: CGFloat = 14
    private static let headerHeight: CGFloat = 50
    private static let gap: CGFloat = 8
    private static let minCardWidth: CGFloat = 220

    init(library: ProjectLibrary) {
        self.library = library
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([galleryProjectPasteboardType, .fileURL])
        header.onBack = { [weak self] in self?.onBack?() }
        addSubview(header)
        setupEmptyState()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setHeader(title: String, subtitle: String, showsBack: Bool) {
        header.update(title: title, subtitle: subtitle, showsBack: showsBack)
    }

    private func setupEmptyState() {
        emptyIcon.imageScaling = .scaleProportionallyDown
        emptyIcon.contentTintColor = Theme.secondary
        emptyIcon.setAccessibilityElement(false)
        emptyContainer.addSubview(emptyIcon)

        emptyTitle.alignment = .center
        emptyContainer.addSubview(emptyTitle)

        emptySubtitle.alignment = .center
        emptySubtitle.maximumNumberOfLines = 2
        emptySubtitle.lineBreakMode = .byWordWrapping
        emptyContainer.addSubview(emptySubtitle)

        emptyPrimaryBtn = NSButton(title: "新建画布", target: self, action: #selector(emptyPrimaryAction))
        emptyPrimaryBtn.bezelStyle = .push
        emptyPrimaryBtn.bezelColor = .controlAccentColor
        emptyPrimaryBtn.controlSize = .large
        emptyContainer.addSubview(emptyPrimaryBtn)

        emptySecondaryBtn = NSButton(title: "导入 PSD 或图片…", target: self, action: #selector(emptySecondaryAction))
        emptySecondaryBtn.bezelStyle = .push
        emptySecondaryBtn.controlSize = .large
        emptyContainer.addSubview(emptySecondaryBtn)

        if #available(macOS 26.0, *) {
            emptyPrimaryBtn.borderShape = .capsule
            emptySecondaryBtn.borderShape = .capsule
        }

        emptyContainer.isHidden = true
        addSubview(emptyContainer)
    }

    @objc private func emptyPrimaryAction() {
        if isSearchEmpty {
            onClearSearch?()
        } else {
            onNewCanvas?()
        }
    }

    @objc private func emptySecondaryAction() {
        onImport?()
    }

    func setItems(
        _ contents: [GalleryCardContent],
        filter: GalleryFilter,
        inStack: Bool,
        searchQuery: String
    ) {
        cards.forEach { $0.removeFromSuperview() }
        cards.removeAll()
        dropTargetID = nil

        for content in contents {
            let card = GalleryCardView(content: content, library: library)
            card.isSelected = (content.id == selectedID)
            card.onSelect = { [weak self] id in
                guard let self else { return }
                self.window?.makeFirstResponder(self)
                self.selectedID = id
                self.onSelect?(id)
            }
            card.onOpen = { [weak self] id in
                self?.onOpen?(id)
            }
            card.contextMenuBuilder = { [weak self] in
                self?.contextMenuForCard?(content)
            }
            addSubview(card)
            cards.append(card)
        }

        if let sid = selectedID, !contents.contains(where: { $0.id == sid }) {
            selectedID = nil
            onSelect?(nil)
        }

        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearchEmpty = !trimmedSearch.isEmpty
        if contents.isEmpty {
            emptyContainer.isHidden = false
            if isSearchEmpty {
                emptyIcon.image = symbol("magnifyingglass", 40, weight: .light)
                emptyTitle.stringValue = "未找到“\(trimmedSearch)”"
                emptySubtitle.stringValue = "尝试更换关键词，或清除搜索查看全部作品"
                emptyPrimaryBtn.title = "清除搜索"
                emptySecondaryBtn.isHidden = true
            } else if filter == .locked && !inStack {
                emptyIcon.image = symbol("lock.shield", 42, weight: .light)
                emptyTitle.stringValue = "暂无已锁定作品"
                emptySubtitle.stringValue = "右键点击任意作品并选择“锁定作品”，即可用密码或触控 ID 保护"
                emptyPrimaryBtn.title = "新建画布"
                emptySecondaryBtn.isHidden = false
            } else if inStack {
                emptyIcon.image = symbol("square.stack.3d.up", 42, weight: .light)
                emptyTitle.stringValue = "此堆叠暂无作品"
                emptySubtitle.stringValue = "可以在此堆叠中新建画布，或直接拖入 PSD / 图片文件"
                emptyPrimaryBtn.title = "新建画布"
                emptySecondaryBtn.isHidden = false
            } else {
                emptyIcon.image = symbol("paintbrush.pointed", 42, weight: .light)
                emptyTitle.stringValue = "开始创作第一幅作品"
                emptySubtitle.stringValue = "从模板新建一块画布，或从 Finder 拖入 PSD、PNG、JPEG 作品"
                emptyPrimaryBtn.title = "新建画布"
                emptySecondaryBtn.isHidden = false
            }
        } else {
            emptyContainer.isHidden = true
        }

        layoutCards()
    }

    func layoutCards() {
        let scroll = enclosingScrollView
        let insetTop = scroll?.contentInsets.top ?? 0
        let viewportSize = scroll?.contentSize ?? bounds.size
        let availW = max(320, viewportSize.width)
        let availH = max(240, viewportSize.height - insetTop)

        let pad = Self.pad
        let gap = Self.gap
        header.frame = CGRect(x: pad, y: Self.headerTop, width: max(40, availW - pad * 2), height: Self.headerHeight)
        let gridTop = Self.headerTop + Self.headerHeight + 10

        let innerW = max(Self.minCardWidth, availW - pad * 2)
        let cols = clamp(Int(floor((innerW + gap) / (Self.minCardWidth + gap))), 2, 5)
        currentColumns = cols

        let rawCardW = floor((innerW - CGFloat(cols - 1) * gap) / CGFloat(cols))
        let cardW = clamp(rawCardW, 200, 320)
        let artW = cardW - GalleryCardView.sideMargin * 2
        let artH = round(artW * 0.75)
        let cardH = GalleryCardView.topMargin + artH + GalleryCardView.metadataHeight
        let gridW = CGFloat(cols) * cardW + CGFloat(cols - 1) * gap
        let startX = max(pad - GalleryCardView.sideMargin, floor((availW - gridW) * 0.5))

        for (index, card) in cards.enumerated() {
            let row = index / cols
            let col = index % cols
            card.frame = CGRect(
                x: startX + CGFloat(col) * (cardW + gap),
                y: gridTop + CGFloat(row) * (cardH + gap),
                width: cardW,
                height: cardH
            )
        }

        let rows = cards.isEmpty ? 0 : ((cards.count + cols - 1) / cols)
        let contentH = rows == 0 ? availH : (gridTop + CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap + pad)
        let targetSize = CGSize(width: availW, height: max(availH, contentH))
        if frame.size != targetSize {
            setFrameSize(targetSize)
        }

        if !emptyContainer.isHidden {
            let ew: CGFloat = min(420, max(280, availW - 48))
            let eh: CGFloat = 214
            let regionTop = gridTop
            let regionH = max(eh, availH - regionTop)
            emptyContainer.frame = CGRect(
                x: round((availW - ew) * 0.5),
                y: round(regionTop + max(0, (regionH - eh) * 0.38)),
                width: ew,
                height: eh
            )
            emptyIcon.frame = CGRect(x: round((ew - 52) * 0.5), y: 8, width: 52, height: 48)
            emptyTitle.frame = CGRect(x: 10, y: 68, width: ew - 20, height: 24)
            emptySubtitle.frame = CGRect(x: 18, y: 96, width: ew - 36, height: 34)
            if emptySecondaryBtn.isHidden {
                emptyPrimaryBtn.frame = CGRect(x: round((ew - 128) * 0.5), y: 148, width: 128, height: 34)
            } else {
                let pW: CGFloat = 116
                let sW: CGFloat = 156
                let bGap: CGFloat = 10
                let bx = round((ew - (pW + bGap + sW)) * 0.5)
                emptyPrimaryBtn.frame = CGRect(x: bx, y: 148, width: pW, height: 34)
                emptySecondaryBtn.frame = CGRect(x: bx + pW + bGap, y: 148, width: sW, height: 34)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if !cards.contains(where: { $0.frame.contains(p) }) {
            selectedID = nil
            onSelect?(nil)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: // Return, Enter, Space
            if let sid = selectedID {
                onOpen?(sid)
            }
        case 51, 117: // Backspace / Forward Delete
            if selectedID != nil {
                onDeleteSelected?()
            }
        case 53: // Escape
            onEscape?()
        case 123:
            moveSelection(delta: -1)
        case 124:
            moveSelection(delta: 1)
        case 125:
            moveSelection(delta: currentColumns)
        case 126:
            moveSelection(delta: -currentColumns)
        default:
            super.keyDown(with: event)
        }
    }

    private func moveSelection(delta: Int) {
        guard !cards.isEmpty else { return }
        let next: GalleryCardView
        if let sid = selectedID, let idx = cards.firstIndex(where: { $0.content.id == sid }) {
            next = cards[clamp(idx + delta, 0, cards.count - 1)]
        } else {
            next = cards[0]
        }
        selectedID = next.content.id
        onSelect?(next.content.id)
        next.scrollToVisible(next.bounds.insetBy(dx: -12, dy: -12))
    }

    // MARK: Drag & Drop Destination

    private static let supportedDropExtensions: Set<String> = [
        "inkstone", "psd", "png", "jpg", "jpeg", "tif", "tiff", "bmp", "webp", "heic",
    ]

    private func draggedProjectID(from info: NSDraggingInfo) -> UUID? {
        guard let raw = info.draggingPasteboard.string(forType: galleryProjectPasteboardType) else { return nil }
        return UUID(uuidString: raw)
    }

    private func draggedSupportedURLs(from info: NSDraggingInfo) -> [URL] {
        guard let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return []
        }
        return urls.filter { Self.supportedDropExtensions.contains($0.pathExtension.lowercased()) }
    }

    private func dropTargetCard(at windowPoint: CGPoint, excludingProjectID: UUID) -> GalleryCardView? {
        let local = convert(windowPoint, from: nil)
        return cards.first { card in
            guard card.frame.contains(local) else { return false }
            return card.content.id != excludingProjectID
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let srcID = draggedProjectID(from: sender) {
            isExternalDropActive = false
            if let target = dropTargetCard(at: sender.draggingLocation, excludingProjectID: srcID) {
                dropTargetID = target.content.id
                return .move
            }
            dropTargetID = nil
            return []
        }

        let urls = draggedSupportedURLs(from: sender)
        if !urls.isEmpty {
            dropTargetID = nil
            isExternalDropActive = true
            return .copy
        }
        dropTargetID = nil
        isExternalDropActive = false
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropTargetID = nil
        isExternalDropActive = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropTargetID = nil
        isExternalDropActive = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer {
            dropTargetID = nil
            isExternalDropActive = false
        }

        if let srcID = draggedProjectID(from: sender),
           let target = dropTargetCard(at: sender.draggingLocation, excludingProjectID: srcID)
        {
            switch target.content {
            case .project(let targetProject):
                onCreateStackFromDrop?(srcID, targetProject.id)
            case .stack(let stack, _):
                onAddToStackFromDrop?(srcID, stack.id)
            }
            return true
        }

        let urls = draggedSupportedURLs(from: sender)
        if !urls.isEmpty {
            onImportExternalURLs?(urls)
            return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        GalleryPalette.canvas.setFill()
        dirtyRect.fill()

        if isExternalDropActive {
            let inset = (enclosingScrollView?.documentVisibleRect ?? bounds).insetBy(dx: 10, dy: 10)
            let path = NSBezierPath(roundedRect: inset, xRadius: 16, yRadius: 16)
            NSColor.controlAccentColor.withAlphaComponent(0.06).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2.5
            path.setLineDash([8, 5], count: 2, phase: 0)
            path.stroke()
        }
    }
}

// MARK: - Template Studio (新建与模板)

/// Template catalogue with a dedicated canvas-properties inspector.
private final class GalleryTemplateStudio: NSView, NSSearchFieldDelegate {
    override var isFlipped: Bool { true }

    let panel: CanvasPropertiesPanel
    private let groups = CanvasPreset.templateGroups
    private let scroll = NSScrollView()
    private let doc = Plane(GalleryPalette.canvas)
    private let titleLabel = Theme.label("新建与模板", 22, .bold, color: Theme.text)
    private let subtitleLabel = Theme.label("选择模板，或在右侧调整画布属性", 12, .regular, color: Theme.secondary)
    private weak var toolbarSearch: InlineSearchControl?
    private let emptyTitle = Theme.label("未找到匹配的模板", 15, .semibold, color: Theme.text)
    private let emptySubtitle = Theme.label("试试模板名称、类别、尺寸或 DPI", 12, .regular, color: Theme.secondary)
    private var sectionLabels: [NSTextField] = []
    private var sectionCounts: [NSTextField] = []
    private var sectionDividers: [Plane] = []
    private var groupCards: [[CanvasTemplateCard]] = []
    private var allCards: [CanvasTemplateCard] = []
    private var visibleRows: [[CanvasTemplateCard]] = []

    var topInset: CGFloat = 52 {
        didSet { if topInset != oldValue { needsLayout = true } }
    }

    var onCreate: ((CanvasSpec) -> Void)?
    var onCancel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        panel = CanvasPropertiesPanel(
            mode: .create,
            spec: CanvasSpec(),
            presetGroups: CanvasPreset.templateGroups,
            showsPresetPicker: true,
            showsMaterial: true
        )
        super.init(frame: frameRect)

        scroll.drawsBackground = true
        scroll.backgroundColor = GalleryPalette.canvas
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = doc
        addSubview(scroll)

        addSubview(titleLabel)
        addSubview(subtitleLabel)

        emptyTitle.alignment = .center
        emptySubtitle.alignment = .center
        doc.addSubview(emptyTitle)
        doc.addSubview(emptySubtitle)

        var flatIndex = 0
        for group in groups {
            let divider = Plane(Theme.line)
            doc.addSubview(divider)
            sectionDividers.append(divider)

            let label = Theme.label(group.title, 15, .semibold, color: Theme.text)
            doc.addSubview(label)
            sectionLabels.append(label)

            let count = Theme.label("\(group.presets.count) 个模板", 11.5, .medium, color: Theme.secondary)
            count.alignment = .right
            doc.addSubview(count)
            sectionCounts.append(count)

            var cards: [CanvasTemplateCard] = []
            for preset in group.presets {
                let card = CanvasTemplateCard(preset: preset, index: flatIndex)
                card.showsDimensions = group.showsDimensions
                card.onSelect = { [weak self] i in self?.selectTemplate(at: i) }
                card.onActivate = { [weak self] i in
                    self?.selectTemplate(at: i)
                    self?.panel.confirmAction()
                }
                card.onNavigate = { [weak self] index, direction in self?.navigate(from: index, direction: direction) }
                doc.addSubview(card)
                cards.append(card)
                allCards.append(card)
                flatIndex += 1
            }
            groupCards.append(cards)
        }

        panel.topInset = 10
        panel.onSpecChange = { [weak self] spec in self?.syncSelection(spec) }
        panel.onConfirm = { [weak self] spec in self?.onCreate?(spec) }
        panel.onCancel = { [weak self] in self?.onCancel?() }
        syncSelection(panel.spec)
        filterTemplates("")
    }

    required init?(coder: NSCoder) { fatalError() }

    var initialResponder: NSView {
        preferredTemplate ?? panel.firstKeyView
    }

    private var preferredTemplate: CanvasTemplateCard? {
        let visible = allCards.filter { !$0.isHidden }
        return visible.first(where: \.isSelected) ?? visible.first
    }

    func reset() {
        panel.setSpec(CanvasSpec())
        panel.scrollToTop()
        resetSearch()
    }

    func attachSearch(_ search: InlineSearchControl) {
        toolbarSearch = search
        search.field.delegate = self
        search.onOpen = { [weak self] in self?.focusSearch() }
        search.onCancel = { [weak self] in self?.resetSearch(focusButton: true) }
        search.onClickOutside = { [weak self] in self?.resetSearch() }
    }

    func focusSearch() {
        guard let toolbarSearch, !isHiddenOrHasHiddenAncestor else { return }
        panel.setKeyEquivalentsEnabled(false)
        toolbarSearch.beginSearch()
    }

    func resetSearch(focusButton: Bool = false) {
        let visible = !isHiddenOrHasHiddenAncestor
        toolbarSearch?.endSearch(focusButton: focusButton, animated: visible)
        toolbarSearch?.field.stringValue = ""
        panel.setKeyEquivalentsEnabled(visible)
        filterTemplates("")
    }

    private func filterTemplates(_ query: String) {
        let tokens = query.folding(options: .widthInsensitive, locale: .current)
            .replacingOccurrences(of: #"(?<=\d)\s*[×xX]\s*(?=\d)"#, with: "x", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
        for (index, cards) in groupCards.enumerated() {
            var count = 0
            for card in cards {
                let preset = card.preset
                let terms = "\(preset.title) \(preset.category) \(groups[index].title) \(preset.width)x\(preset.height) \(preset.dpi) DPI \(preset.colorSpace.title)"
                let matches = tokens.allSatisfy {
                    terms.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
                }
                card.isHidden = !matches
                if matches { count += 1 }
            }
            sectionCounts[index].stringValue = "\(count) 个模板"
            sectionCounts[index].isHidden = count == 0
            sectionLabels[index].isHidden = count == 0
            sectionDividers[index].isHidden = count == 0
        }
        let showsEmpty = allCards.allSatisfy(\.isHidden)
        emptyTitle.isHidden = !showsEmpty
        emptySubtitle.isHidden = !showsEmpty
        updateKeyLoop()
        needsLayout = true
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func updateKeyLoop() {
        let visible = allCards.filter { !$0.isHidden }
        for (i, card) in visible.enumerated() {
            card.nextKeyView = i + 1 < visible.count ? visible[i + 1] : panel.firstKeyView
        }
        panel.lastKeyView.nextKeyView = visible.first ?? panel.firstKeyView
    }

    private func selectTemplate(at index: Int) {
        guard allCards.indices.contains(index) else { return }
        panel.apply(preset: allCards[index].preset)
    }

    private func navigate(from index: Int, direction: CanvasTemplateCard.Direction) {
        switch direction {
        case .left, .right:
            let visible = visibleRows.flatMap { $0 }
            guard let position = visible.firstIndex(where: { $0.index == index }) else { return }
            let next = position + (direction == .left ? -1 : 1)
            if visible.indices.contains(next) { focus(visible[next]) }
        case .up, .down:
            guard let row = visibleRows.firstIndex(where: { $0.contains { $0.index == index } }),
                let column = visibleRows[row].firstIndex(where: { $0.index == index })
            else { return }
            let next = row + (direction == .up ? -1 : 1)
            if visibleRows.indices.contains(next) {
                focus(visibleRows[next][min(column, visibleRows[next].count - 1)])
            }
        }
    }

    private func focus(_ card: CanvasTemplateCard) {
        selectTemplate(at: card.index)
        window?.makeFirstResponder(card)
        card.scrollToVisible(card.bounds.insetBy(dx: -8, dy: -12))
    }

    private func syncSelection(_ spec: CanvasSpec) {
        var matched = false
        for card in allCards {
            // Only one card shows the ring even if presets share identical specs.
            let isMatch = !matched && card.preset.matches(spec)
            card.isSelected = isMatch
            if isMatch { matched = true }
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = toolbarSearch?.field, notification.object as? NSSearchField === field else { return }
        filterTemplates(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        filterTemplates(sender.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard control === toolbarSearch?.field, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)):
            DispatchQueue.main.async { [weak self] in
                guard let self, self.toolbarSearch?.isExpanded == true else { return }
                self.resetSearch(focusButton: true)
            }
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)):
            DispatchQueue.main.async { [weak self] in
                guard let self, self.toolbarSearch?.isExpanded == true, let card = self.preferredTemplate else { return }
                self.resetSearch()
                self.focus(card)
            }
        default:
            return false
        }
        return true
    }

    override func layout() {
        super.layout()
        let centerW = bounds.width
        let h = bounds.height
        let pad = clamp(round(centerW * 0.045), 16, 28)
        let innerW = max(1, centerW - pad * 2)
        let scrollTop = topInset + 68

        scroll.frame = CGRect(x: 0, y: scrollTop, width: centerW, height: max(1, h - scrollTop))

        titleLabel.frame = CGRect(x: pad, y: topInset + 14, width: innerW, height: 30)
        subtitleLabel.frame = CGRect(x: pad, y: topInset + 45, width: innerW, height: 16)

        let gap: CGFloat = 12
        let minCard: CGFloat = 148
        let cols = clamp(Int(floor((innerW + gap) / (minCard + gap))), 1, 5)
        let cardW = min(184, floor((innerW - CGFloat(cols - 1) * gap) / CGFloat(cols)))
        let cardH = round(cardW * 0.78) + CanvasTemplateCard.textBlockHeight

        visibleRows.removeAll(keepingCapacity: true)
        var y: CGFloat = 10
        for (gi, group) in groupCards.enumerated() {
            let cards = group.filter { !$0.isHidden }
            guard !cards.isEmpty else { continue }
            sectionDividers[gi].frame = CGRect(x: pad, y: y, width: innerW, height: 1)
            y += 16
            sectionLabels[gi].frame = CGRect(x: pad, y: y, width: innerW - 100, height: 20)
            sectionCounts[gi].frame = CGRect(x: pad + innerW - 100, y: y + 2, width: 100, height: 16)
            y += 30
            for (i, card) in cards.enumerated() {
                let row = i / cols
                let col = i % cols
                if col == 0 { visibleRows.append([]) }
                visibleRows[visibleRows.count - 1].append(card)
                card.frame = CGRect(
                    x: pad + CGFloat(col) * (cardW + gap),
                    y: y + CGFloat(row) * (cardH + gap),
                    width: cardW,
                    height: cardH
                )
            }
            let rows = (cards.count + cols - 1) / cols
            y += CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap + 18
        }
        if visibleRows.isEmpty {
            emptyTitle.frame = CGRect(x: pad, y: 56, width: innerW, height: 22)
            emptySubtitle.frame = CGRect(x: pad, y: 83, width: innerW, height: 18)
            y = 112
        }
        y += 10
        doc.frame = CGRect(x: 0, y: 0, width: centerW, height: max(scroll.contentSize.height, y))
    }
}

// MARK: - Gallery Controller

final class GalleryController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSToolbarItemValidation,
    NSSearchFieldDelegate, NSMenuItemValidation
{
    private static let newCanvasItemID = NSToolbarItem.Identifier("gallery.newCanvas")
    private static let importItemID = NSToolbarItem.Identifier("gallery.import")
    private static let sortItemID = NSToolbarItem.Identifier("gallery.sort")
    private static let vaultItemID = NSToolbarItem.Identifier("gallery.vault")
    private static let searchItemID = NSToolbarItem.Identifier("gallery.search")
    private static let templateSearchItemID = NSToolbarItem.Identifier("gallery.searchTemplates")
    private static let legacyInspectorSeparatorID = NSToolbarItem.Identifier("gallery.inspectorSeparator")

    private static var inspectorSeparatorID: NSToolbarItem.Identifier {
        if #available(macOS 14.0, *) { return .inspectorTrackingSeparator }
        return legacyInspectorSeparatorID
    }

    let library: ProjectLibrary
    weak var studio: Studio?
    let gpu: GPU

    private(set) var filter: GalleryFilter = .all
    private(set) var currentStackID: UUID?
    private(set) var searchQuery: String = ""
    private(set) var isShowingTemplates = false
    private var templateTargetStackID: UUID?

    var selectedProject: LibraryProject? {
        guard let sid = gridView.selectedID else { return nil }
        return library.project(sid)
    }

    private let rootView = Plane(GalleryPalette.canvas)
    private let sidebar: GallerySidebar
    private let scrollView = NSScrollView()
    private lazy var gridView = GalleryGridView(library: library)
    private let templateStudio = GalleryTemplateStudio()
    private let splitController = NSSplitViewController()
    private lazy var inspectorItem: NSSplitViewItem = {
        let controller = NSViewController()
        controller.view = templateStudio.panel
        let item = NSSplitViewItem(inspectorWithViewController: controller)
        item.minimumThickness = CanvasPropertiesPanel.preferredWidth
        item.maximumThickness = CanvasPropertiesPanel.preferredWidth
        item.holdingPriority = .defaultHigh
        item.allowsFullHeightLayout = true
        item.titlebarSeparatorStyle = .none
        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        item.canCollapse = false
        item.canCollapseFromWindowResize = false
        item.isCollapsed = true
        return item
    }()
    private let topEdgeSurface = VisualSurface(material: .headerView, blendingMode: .withinWindow, fallbackColor: GalleryPalette.canvas)
    private let toolbar = NSToolbar(identifier: "InkstoneGalleryToolbar")

    private weak var sortMenuItem: NSMenuToolbarItem?
    private weak var vaultToolbarItem: NSToolbarItem?
    private weak var searchToolbarItem: NSSearchToolbarItem?
    private var clipObserver: NSObjectProtocol?

    init(library: ProjectLibrary, studio: Studio?, gpu: GPU, defaults: UserDefaults = .standard) {
        sidebar = GallerySidebar(defaults: defaults)
        self.library = library
        self.studio = studio
        self.gpu = gpu

        let maxFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let winSize = CGSize(width: min(1180, maxFrame.width - 40), height: min(780, maxFrame.height - 48))
        let win = NSWindow(
            contentRect: CGRect(origin: .zero, size: winSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.minSize = CGSize(width: 850, height: 650)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.toolbarStyle = .unified
        win.tabbingMode = .disallowed
        win.backgroundColor = GalleryPalette.canvas
        win.isReleasedWhenClosed = false
        win.title = "砚绘作品库"
        win.center()

        super.init(window: win)
        win.delegate = self

        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar

        setupViews(in: win)
        wireCallbacks()
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let clipObserver {
            NotificationCenter.default.removeObserver(clipObserver)
        }
    }

    private func setupViews(in win: NSWindow) {
        rootView.frame = CGRect(origin: .zero, size: win.frame.size)
        let controller = NSViewController()
        controller.view = rootView
        let contentItem = NSSplitViewItem(viewController: controller)
        contentItem.allowsFullHeightLayout = true
        contentItem.titlebarSeparatorStyle = .none
        splitController.splitView.dividerStyle = .thin
        splitController.addSplitViewItem(contentItem)
        splitController.addSplitViewItem(inspectorItem)
        win.contentViewController = splitController

        scrollView.drawsBackground = true
        scrollView.backgroundColor = GalleryPalette.canvas
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = gridView
        rootView.addSubview(scrollView)

        templateStudio.isHidden = true
        templateStudio.panel.setKeyEquivalentsEnabled(false)
        rootView.addSubview(templateStudio)

        // macOS 26+ draws its own scroll-edge effect under the unified toolbar; older systems
        // get a thin header material so scrolled artwork never collides with toolbar items.
        if #available(macOS 26.0, *) {
            topEdgeSurface.isHidden = true
        }
        rootView.addSubview(topEdgeSurface)

        sidebar.translatesAutoresizingMaskIntoConstraints = true
        rootView.addSubview(sidebar)

        scrollView.contentView.postsFrameChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.gridView.layoutCards()
        }

        layoutContent()
    }

    private func titlebarHeight() -> CGFloat {
        guard let win = window, let content = win.contentView else { return GallerySidebar.topSafeArea }
        let h = content.bounds.height - win.contentLayoutRect.height
        return h > 1 ? h : GallerySidebar.topSafeArea
    }

    private func layoutContent() {
        let bounds = rootView.bounds
        let sideW = GallerySidebar.defaultWidth
        let topInset = titlebarHeight()
        let centerW = max(1, bounds.width - sideW)

        sidebar.toolbarInset = topInset
        sidebar.frame = CGRect(x: 0, y: 0, width: sideW, height: bounds.height)

        scrollView.frame = CGRect(x: sideW, y: 0, width: centerW, height: bounds.height)
        let insets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        if scrollView.contentInsets.top != insets.top {
            scrollView.contentInsets = insets
            scrollView.scrollerInsets = insets
        }

        templateStudio.topInset = topInset
        templateStudio.frame = CGRect(x: sideW, y: 0, width: centerW, height: bounds.height)

        topEdgeSurface.frame = CGRect(x: sideW, y: 0, width: centerW, height: topInset)

        gridView.layoutCards()
    }

    private func scrollGridToTop() {
        let top = scrollView.contentInsets.top
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func windowDidResize(_ notification: Notification) {
        layoutContent()
    }

    private func wireCallbacks() {
        sidebar.onSelect = { [weak self] selection in
            guard let self else { return }
            switch selection {
            case .all:
                self.showLibrary(filter: .all)
            case .locked:
                self.showLibrary(filter: .locked)
            case .templates:
                self.enterTemplates()
            case .stack(let id):
                self.enterStack(id)
            }
        }
        sidebar.onRenameStack = { [weak self] stack in
            self?.promptRenameStack(stack)
        }
        sidebar.onUngroupStack = { [weak self] stack in
            self?.ungroupStack(stack)
        }
        sidebar.onDeleteStack = { [weak self] stack in
            self?.promptDeleteStack(stack)
        }
        sidebar.onDropProjectToStack = { [weak self] pid, sid in
            guard let self else { return }
            self.library.addToStack(projectID: pid, stackID: sid)
            self.reload()
        }
        sidebar.onDropProjectToAll = { [weak self] pid in
            guard let self else { return }
            self.library.removeFromStack(projectID: pid)
            self.reload()
        }

        gridView.onSelect = { [weak self] _ in
            self?.window?.toolbar?.validateVisibleItems()
        }
        gridView.onOpen = { [weak self] id in
            guard let self else { return }
            if let project = self.library.project(id) {
                self.openProject(project)
            } else if self.library.stack(id) != nil {
                self.enterStack(id)
            }
        }
        gridView.onDeleteSelected = { [weak self] in
            guard let self else { return }
            if let project = self.selectedProject {
                self.promptDeleteProject(project)
            } else if let sid = self.gridView.selectedID, let stack = self.library.stack(sid) {
                self.promptDeleteStack(stack)
            }
        }
        gridView.onEscape = { [weak self] in
            guard let self else { return }
            if !self.searchQuery.isEmpty {
                self.clearSearch()
            } else if self.currentStackID != nil {
                self.goBack()
            }
        }
        gridView.onBack = { [weak self] in
            self?.goBack()
        }
        gridView.onCreateStackFromDrop = { [weak self] sourceID, targetID in
            guard let self, sourceID != targetID else { return }
            let defaultTitle = self.library.project(targetID)?.title ?? "新建堆叠"
            let stack = self.library.createStack(title: "\(defaultTitle) 组", projectIDs: [targetID, sourceID])
            self.gridView.selectedID = stack.id
            self.reload()
        }
        gridView.onAddToStackFromDrop = { [weak self] projectID, stackID in
            guard let self else { return }
            self.library.addToStack(projectID: projectID, stackID: stackID)
            self.reload()
        }
        gridView.onImportExternalURLs = { [weak self] urls in
            self?.importURLs(urls)
        }
        gridView.contextMenuForCard = { [weak self] content in
            self?.makeCardContextMenu(for: content)
        }
        gridView.onNewCanvas = { [weak self] in
            self?.createNewCanvas()
        }
        gridView.onImport = { [weak self] in
            self?.importFilesPanel()
        }
        gridView.onClearSearch = { [weak self] in
            self?.clearSearch()
        }

        templateStudio.onCreate = { [weak self] spec in
            self?.createProject(from: spec)
        }
        templateStudio.onCancel = { [weak self] in
            self?.exitTemplates()
        }
    }

    // MARK: - Public API

    func show() {
        reload()
        layoutContent()
        window?.makeKeyAndOrderFront(nil)
        if isShowingTemplates {
            window?.makeFirstResponder(templateStudio.initialResponder)
        } else {
            scrollGridToTop()
            window?.makeFirstResponder(gridView)
        }
    }

    func reload() {
        if let sid = currentStackID, library.stack(sid) == nil {
            currentStackID = nil
        }

        reloadGrid()
        sidebar.reload(library: library, selection: currentSelection)
        syncVaultToolbarIcon()
        rebuildSortMenu()
    }

    private func reloadGrid() {
        let cardContents: [GalleryCardContent]
        let artworkCount: Int
        let headerTitle: String

        if let sid = currentStackID, let stack = library.stack(sid) {
            let projects = library.sortedProjects(inStack: sid, search: searchQuery)
            cardContents = projects.map { .project($0) }
            artworkCount = projects.count
            headerTitle = stack.title
        } else {
            let items = library.sortedTopLevelItems(search: searchQuery, lockedOnly: filter == .locked)
            cardContents = items.map { item in
                switch item {
                case .project(let p): return .project(p)
                case .stack(let s, let children): return .stack(s, children)
                }
            }
            artworkCount = items.reduce(0) { sum, item in
                switch item {
                case .project: return sum + 1
                case .stack(_, let children): return sum + children.count
                }
            }
            headerTitle = filter == .locked ? "已锁定" : "全部作品"
        }

        let sortText = library.sort.title
        let subtitle = "\(artworkCount) 幅作品 · 按\(sortText)排序"
        gridView.setHeader(title: headerTitle, subtitle: subtitle, showsBack: currentStackID != nil)

        if isShowingTemplates {
            window?.title = "新建与模板"
            window?.subtitle = "砚绘作品库"
        } else {
            window?.title = currentStackID != nil ? "\(headerTitle)  ‹  全部作品" : (filter == .locked ? "已锁定作品" : "砚绘作品库")
            window?.subtitle = "\(artworkCount) 幅作品"
        }

        gridView.setItems(cardContents, filter: filter, inStack: currentStackID != nil, searchQuery: searchQuery)
        window?.toolbar?.validateVisibleItems()
    }

    private var currentSelection: GallerySelection {
        if isShowingTemplates { return .templates }
        if let sid = currentStackID { return .stack(sid) }
        return filter == .locked ? .locked : .all
    }

    func openProject(_ project: LibraryProject) {
        let openInStudio: () -> Void = { [weak self] in
            guard let self else { return }
            self.studio?.openLibraryProject(project)
            self.window?.orderOut(nil)
        }

        if project.isLocked {
            library.vault.promptUnlock(title: project.title, over: window) { unlocked in
                guard unlocked else { return }
                openInStudio()
            }
        } else {
            openInStudio()
        }
    }

    func exportProject(_ project: LibraryProject) {
        let beginExport: () -> Void = { [weak self] in
            guard let self else { return }
            InkstoneExportDialog.present(defaultName: project.title, over: self.window) { [weak self] url, format, quality in
                guard let self else { return }
                self.performExport(project: project, to: url, format: format, quality: quality)
            }
        }

        if project.isLocked {
            library.vault.promptUnlock(title: "验证以导出“\(project.title)”", over: window) { unlocked in
                guard unlocked else { return }
                beginExport()
            }
        } else {
            beginExport()
        }
    }

    func exportSelectedProject() {
        if let project = selectedProject {
            exportProject(project)
        }
    }

    /// Opens the in-window 新建与模板 studio (toolbar “+ 新建画布”, empty-state button, sidebar).
    func createNewCanvas() {
        if window?.isVisible != true {
            window?.makeKeyAndOrderFront(nil)
        }
        enterTemplates()
    }

    func importFilesPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "inkstone") ?? .data,
            UTType("com.adobe.photoshop-image") ?? UTType(filenameExtension: "psd") ?? .data,
            .png,
            .jpeg,
            .tiff,
            .bmp,
            .webP,
            .heic,
        ]
        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            self?.importURLs(panel.urls)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }

    func openVaultSettings() {
        library.vault.promptManageSettings(over: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.syncVaultToolbarIcon()
        }
    }

    // MARK: - Modes & Navigation

    private func applyModeVisibility() {
        scrollView.isHidden = isShowingTemplates
        templateStudio.isHidden = !isShowingTemplates
        inspectorItem.isCollapsed = !isShowingTemplates
        templateStudio.panel.setKeyEquivalentsEnabled(isShowingTemplates)
        if !isShowingTemplates { templateStudio.resetSearch() }
        updateToolbarItems()
        window?.layoutIfNeeded()
        layoutContent()
        window?.toolbar?.validateVisibleItems()
    }

    private func enterTemplates() {
        guard !isShowingTemplates else { return }
        templateTargetStackID = currentStackID
        isShowingTemplates = true
        templateStudio.reset()
        applyModeVisibility()
        reload()
        window?.makeFirstResponder(templateStudio.initialResponder)
    }

    private func exitTemplates() {
        guard isShowingTemplates else { return }
        isShowingTemplates = false
        applyModeVisibility()
        reload()
        window?.makeFirstResponder(gridView)
    }

    private func showLibrary(filter next: GalleryFilter) {
        let wasTemplates = isShowingTemplates
        isShowingTemplates = false
        currentStackID = nil
        filter = next
        if wasTemplates { applyModeVisibility() }
        reload()
        scrollGridToTop()
        window?.makeFirstResponder(gridView)
    }

    private func enterStack(_ stackID: UUID) {
        guard library.stack(stackID) != nil else { return }
        let wasTemplates = isShowingTemplates
        isShowingTemplates = false
        currentStackID = stackID
        filter = .all
        if wasTemplates { applyModeVisibility() }
        reload()
        scrollGridToTop()
        window?.makeFirstResponder(gridView)
    }

    @objc private func goBack() {
        guard currentStackID != nil else { return }
        currentStackID = nil
        reload()
        scrollGridToTop()
    }

    private func clearSearch() {
        searchToolbarItem?.searchField.stringValue = ""
        updateLibrarySearch("")
    }

    private func createProject(from spec: CanvasSpec) {
        do {
            let painting = Painting.blank(
                spec.width, spec.height,
                paper: spec.paper,
                colorSpace: spec.colorSpace,
                dpi: spec.dpi
            )
            let targetStack = templateTargetStackID.flatMap { library.stack($0) != nil ? $0 : nil }
            let project = try library.createProject(
                title: spec.title,
                painting: painting,
                gpu: gpu,
                stackID: targetStack
            )
            isShowingTemplates = false
            currentStackID = targetStack
            filter = .all
            gridView.selectedID = project.id
            applyModeVisibility()
            reload()
            openProject(project)
        } catch {
            showErrorAlert(error)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchToolbarItem?.searchField else { return }
        updateLibrarySearch(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        guard sender === searchToolbarItem?.searchField else { return }
        updateLibrarySearch(sender.stringValue)
    }

    private func updateLibrarySearch(_ query: String) {
        guard !isShowingTemplates, query != searchQuery else { return }
        searchQuery = query
        reloadGrid()
        scrollGridToTop()
    }

    @objc func focusSearch(_ sender: Any?) {
        if isShowingTemplates {
            templateStudio.focusSearch()
        } else {
            searchToolbarItem?.beginSearchInteraction()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        window?.isKeyWindow == true && window?.attachedSheet == nil
    }

    // MARK: - Import & Export Workers

    private func importURLs(_ urls: [URL]) {
        var lastCreated: LibraryProject?
        var errors: [String] = []
        for url in urls {
            do {
                let project = try library.importFile(url, gpu: gpu, stackID: currentStackID)
                lastCreated = project
            } catch {
                errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if let lastCreated {
            gridView.selectedID = lastCreated.id
        }
        if isShowingTemplates {
            isShowingTemplates = false
            applyModeVisibility()
        }
        reload()
        if !errors.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "部分文件未能导入"
            alert.informativeText = errors.joined(separator: "\n")
            if let window {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
        }
    }

    private func performExport(project: LibraryProject, to url: URL, format: ExportFormat, quality: Double) {
        let source = library.projectURL(for: project.id)
        let gpu = self.gpu
        PaintingFile.enqueueExport(gpu: gpu, format: format, quality: quality, to: url,
                                   document: { try PaintingFile.load(source, gpu) }) { [weak self] error in
            if let error { self?.showErrorAlert(error) }
        }
    }

    // MARK: - Context Menus & Project Actions

    private func makeCardContextMenu(for content: GalleryCardContent) -> NSMenu {
        switch content {
        case .project(let project):
            return makeProjectMenu(project)
        case .stack(let stack, _):
            return makeStackMenu(stack)
        }
    }

    private func makeProjectMenu(_ project: LibraryProject) -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开", action: #selector(ctxOpenProject(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = project
        menu.addItem(openItem)

        let exportItem = NSMenuItem(title: "导出 PNG / JPEG…", action: #selector(ctxExportProject(_:)), keyEquivalent: "")
        exportItem.target = self
        exportItem.representedObject = project
        menu.addItem(exportItem)

        menu.addItem(.separator())

        let dupItem = NSMenuItem(title: "复制作品", action: #selector(ctxDuplicateProject(_:)), keyEquivalent: "")
        dupItem.target = self
        dupItem.representedObject = project
        menu.addItem(dupItem)

        let renameItem = NSMenuItem(title: "重命名…", action: #selector(ctxRenameProject(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = project
        menu.addItem(renameItem)

        let moveSub = NSMenu(title: "移入堆叠")
        let sortedStacks = library.stacks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        for stack in sortedStacks {
            let sItem = NSMenuItem(title: stack.title, action: #selector(ctxMoveProjectToStack(_:)), keyEquivalent: "")
            sItem.target = self
            sItem.representedObject = [project.id, stack.id]
            if project.stackID == stack.id { sItem.state = .on }
            moveSub.addItem(sItem)
        }
        if !sortedStacks.isEmpty {
            moveSub.addItem(.separator())
        }
        let newStackItem = NSMenuItem(title: "新建堆叠…", action: #selector(ctxCreateStackFromProject(_:)), keyEquivalent: "")
        newStackItem.target = self
        newStackItem.representedObject = project
        moveSub.addItem(newStackItem)

        let moveMenuItem = NSMenuItem(title: "移入堆叠", action: nil, keyEquivalent: "")
        moveMenuItem.submenu = moveSub
        menu.addItem(moveMenuItem)

        if project.stackID != nil {
            let removeStackItem = NSMenuItem(title: "移出堆叠", action: #selector(ctxRemoveFromStack(_:)), keyEquivalent: "")
            removeStackItem.target = self
            removeStackItem.representedObject = project
            menu.addItem(removeStackItem)
        }

        menu.addItem(.separator())

        let lockTitle = project.isLocked ? "取消锁定" : "锁定作品"
        let lockItem = NSMenuItem(title: lockTitle, action: #selector(ctxToggleLock(_:)), keyEquivalent: "")
        lockItem.target = self
        lockItem.representedObject = project
        menu.addItem(lockItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "删除作品…", action: #selector(ctxDeleteProject(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = project
        menu.addItem(deleteItem)
        return menu
    }

    private func makeStackMenu(_ stack: LibraryStack) -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开堆叠", action: #selector(ctxOpenStack(_:)), keyEquivalent: "")
        openItem.target = self
        openItem.representedObject = stack
        menu.addItem(openItem)

        let renameItem = NSMenuItem(title: "重命名堆叠…", action: #selector(ctxRenameStack(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = stack
        menu.addItem(renameItem)

        let ungroupItem = NSMenuItem(title: "取消堆叠", action: #selector(ctxUngroupStack(_:)), keyEquivalent: "")
        ungroupItem.target = self
        ungroupItem.representedObject = stack
        menu.addItem(ungroupItem)

        menu.addItem(.separator())

        let deleteItem = NSMenuItem(title: "删除堆叠…", action: #selector(ctxDeleteStack(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = stack
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func ctxOpenProject(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? LibraryProject { openProject(p) }
    }

    @objc private func ctxExportProject(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? LibraryProject { exportProject(p) }
    }

    @objc private func ctxDuplicateProject(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? LibraryProject else { return }
        do {
            let copy = try library.duplicateProject(id: p.id)
            gridView.selectedID = copy.id
            reload()
        } catch {
            showErrorAlert(error)
        }
    }

    @objc private func ctxRenameProject(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? LibraryProject else { return }
        promptTextInput(title: "重命名作品", initial: p.title) { [weak self] newTitle in
            guard let self else { return }
            do {
                try self.library.renameProject(id: p.id, title: newTitle)
                self.reload()
            } catch {
                self.showErrorAlert(error)
            }
        }
    }

    @objc private func ctxMoveProjectToStack(_ sender: NSMenuItem) {
        guard let ids = sender.representedObject as? [UUID], ids.count == 2 else { return }
        library.addToStack(projectID: ids[0], stackID: ids[1])
        reload()
    }

    @objc private func ctxCreateStackFromProject(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? LibraryProject else { return }
        promptTextInput(title: "新建堆叠", initial: "\(p.title) 组") { [weak self] stackTitle in
            guard let self else { return }
            _ = self.library.createStack(title: stackTitle, projectIDs: [p.id])
            self.reload()
        }
    }

    @objc private func ctxRemoveFromStack(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? LibraryProject else { return }
        library.removeFromStack(projectID: p.id)
        reload()
    }

    @objc private func ctxToggleLock(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? LibraryProject else { return }
        if p.isLocked {
            library.vault.promptUnlock(title: "解锁“\(p.title)”", over: window) { [weak self] unlocked in
                guard let self, unlocked else { return }
                self.library.setLocked(id: p.id, locked: false)
                self.reload()
            }
        } else {
            if !library.vault.hasPassword {
                library.vault.promptSetupPassword(over: window) { [weak self] setupOK in
                    guard let self, setupOK else { return }
                    self.library.setLocked(id: p.id, locked: true)
                    self.reload()
                }
            } else {
                library.setLocked(id: p.id, locked: true)
                reload()
            }
        }
    }

    @objc private func ctxDeleteProject(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? LibraryProject { promptDeleteProject(p) }
    }

    @objc private func ctxOpenStack(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? LibraryStack { enterStack(s.id) }
    }

    @objc private func ctxRenameStack(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? LibraryStack { promptRenameStack(s) }
    }

    @objc private func ctxUngroupStack(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? LibraryStack { ungroupStack(s) }
    }

    @objc private func ctxDeleteStack(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? LibraryStack { promptDeleteStack(s) }
    }

    private func promptDeleteProject(_ project: LibraryProject) {
        let confirmDelete: () -> Void = { [weak self] in
            guard let self else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "确定删除“\(project.title)”？"
            alert.informativeText = "作品文件与缩略图将从作品库中永久移除，此操作无法撤销。"
            let del = alert.addButton(withTitle: "删除")
            if #available(macOS 11.0, *) { del.hasDestructiveAction = true }
            _ = alert.addButton(withTitle: "取消")
            self.presentAlert(alert) { response in
                if response == .alertFirstButtonReturn {
                    self.library.deleteProject(id: project.id)
                    self.reload()
                }
            }
        }

        if project.isLocked {
            library.vault.promptUnlock(title: "验证以删除“\(project.title)”", over: window) { unlocked in
                guard unlocked else { return }
                DispatchQueue.main.async {
                    confirmDelete()
                }
            }
        } else {
            confirmDelete()
        }
    }

    private func promptRenameStack(_ stack: LibraryStack) {
        promptTextInput(title: "重命名堆叠", initial: stack.title) { [weak self] newTitle in
            self?.library.renameStack(id: stack.id, title: newTitle)
            self?.reload()
        }
    }

    private func ungroupStack(_ stack: LibraryStack) {
        if currentStackID == stack.id {
            currentStackID = nil
        }
        library.ungroupStack(id: stack.id)
        reload()
    }

    private func promptDeleteStack(_ stack: LibraryStack) {
        let children = library.projects.filter { $0.stackID == stack.id }
        let hasLocked = children.contains(where: \.isLocked)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除堆叠“\(stack.title)”"
        alert.informativeText = "你可以仅取消堆叠并保留其中的 \(children.count) 幅作品，或将堆叠与其中作品一并删除。"
        _ = alert.addButton(withTitle: "仅取消堆叠")
        let deleteAllBtn = alert.addButton(withTitle: "删除堆叠与作品")
        if #available(macOS 11.0, *) { deleteAllBtn.hasDestructiveAction = true }
        _ = alert.addButton(withTitle: "取消")

        presentAlert(alert) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.ungroupStack(stack)
            } else if response == .alertSecondButtonReturn {
                let performDeleteAll: () -> Void = {
                    if self.currentStackID == stack.id {
                        self.currentStackID = nil
                    }
                    self.library.deleteStack(id: stack.id, deleteProjects: true)
                    self.reload()
                }
                if hasLocked {
                    DispatchQueue.main.async {
                        self.library.vault.promptUnlock(title: "验证以删除堆叠中的锁定作品", over: self.window) { unlocked in
                            if unlocked { performDeleteAll() }
                        }
                    }
                } else {
                    performDeleteAll()
                }
            }
        }
    }

    private func promptTextInput(title: String, initial: String, completion: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: initial)
        field.frame = CGRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        _ = alert.addButton(withTitle: "确定")
        _ = alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        presentAlert(alert) { response in
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn, !trimmed.isEmpty {
                completion(trimmed)
            }
        }
    }

    private func presentAlert(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }

    private func showErrorAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - NSToolbarDelegate

    private func updateToolbarItems() {
        let outgoing = isShowingTemplates ? Self.searchItemID : Self.templateSearchItemID
        let incoming = isShowingTemplates ? Self.templateSearchItemID : Self.searchItemID
        if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == outgoing }) {
            toolbar.removeItem(at: index)
            toolbar.insertItem(withItemIdentifier: incoming, at: index)
        }
        let separatorIndex = toolbar.items.firstIndex(where: { $0.itemIdentifier == Self.inspectorSeparatorID })
        if isShowingTemplates && separatorIndex == nil {
            toolbar.insertItem(withItemIdentifier: Self.inspectorSeparatorID, at: toolbar.items.count)
        } else if !isShowingTemplates, let separatorIndex {
            toolbar.removeItem(at: separatorIndex)
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            Self.newCanvasItemID,
            Self.importItemID,
            Self.sortItemID,
            Self.vaultItemID,
            Self.searchItemID,
            Self.templateSearchItemID,
            Self.inspectorSeparatorID,
            .space,
            .flexibleSpace,
        ]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .flexibleSpace,
            Self.newCanvasItemID,
            Self.importItemID,
            .space,
            Self.sortItemID,
            Self.vaultItemID,
            .space,
            Self.searchItemID,
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.newCanvasItemID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "新建画布"
            item.paletteLabel = "新建画布"
            item.toolTip = "从模板新建画布"
            let btn = NSButton(
                title: "新建画布",
                image: symbol("plus", 12, weight: .semibold) ?? NSImage(),
                target: self,
                action: #selector(toolbarNewCanvas)
            )
            btn.bezelStyle = .push
            btn.bezelColor = .controlAccentColor
            btn.contentTintColor = .white
            btn.imagePosition = .imageLeading
            btn.font = .systemFont(ofSize: 12.5, weight: .semibold)
            btn.setAccessibilityLabel("新建画布")
            if #available(macOS 26.0, *) {
                btn.borderShape = .capsule
            }
            btn.sizeToFit()
            btn.frame.size.width = max(96, btn.frame.size.width + 10)
            item.view = btn
            return item

        case Self.importItemID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "导入"
            item.paletteLabel = "导入 PSD / 图片…"
            item.toolTip = "导入 PSD 或图片… ⌘O"
            item.image = symbol("square.and.arrow.down", 14, weight: .medium)
            item.target = self
            item.action = #selector(toolbarImport)
            return item

        case Self.sortItemID:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "排序"
            item.paletteLabel = "排序"
            item.toolTip = "选择作品排序方式"
            item.image = symbol("arrow.up.arrow.down", 14, weight: .medium)
            item.showsIndicator = true
            sortMenuItem = item
            rebuildSortMenu()
            return item

        case Self.vaultItemID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "隐私锁"
            item.paletteLabel = "作品锁与触控 ID"
            item.toolTip = "作品锁与触控 ID 设置"
            vaultToolbarItem = item
            syncVaultToolbarIcon()
            item.target = self
            item.action = #selector(toolbarVault)
            return item

        case Self.searchItemID:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "搜索作品"
            item.paletteLabel = "搜索作品"
            item.toolTip = "搜索作品 ⌘F"
            item.searchField.placeholderString = "搜索作品"
            item.searchField.stringValue = searchQuery
            item.searchField.delegate = self
            item.searchField.setAccessibilityLabel("搜索作品")
            item.resignsFirstResponderWithCancel = true
            if flag { searchToolbarItem = item }
            return item

        case Self.templateSearchItemID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "搜索模板"
            item.paletteLabel = "搜索模板"
            item.toolTip = "搜索模板 ⌘F"
            let search = InlineSearchControl(label: "搜索模板", placeholder: "搜索模板")
            item.view = search
            if flag { templateStudio.attachSearch(search) }
            return item

        case Self.legacyInspectorSeparatorID:
            return NSTrackingSeparatorToolbarItem(
                identifier: itemIdentifier, splitView: splitController.splitView, dividerIndex: 0)

        default:
            return nil
        }
    }

    private func syncVaultToolbarIcon() {
        let locked = library.vault.hasPassword
        vaultToolbarItem?.image = symbol(locked ? "lock.shield.fill" : "lock.shield", 14, weight: .medium)
    }

    private func rebuildSortMenu() {
        let menu = NSMenu(title: "排序方式")
        for sort in LibrarySort.allCases {
            let mi = NSMenuItem(title: sort.title, action: #selector(selectSort(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = sort
            mi.state = (sort == library.sort) ? .on : .off
            menu.addItem(mi)
        }
        sortMenuItem?.menu = menu
    }

    @objc private func toolbarNewCanvas() { createNewCanvas() }
    @objc private func toolbarImport() { importFilesPanel() }
    @objc private func toolbarVault() { openVaultSettings() }

    @objc private func selectSort(_ sender: NSMenuItem) {
        guard let sort = sender.representedObject as? LibrarySort else { return }
        library.setSort(sort)
        reload()
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.itemIdentifier == Self.sortItemID {
            return !isShowingTemplates
        }
        return true
    }
}
