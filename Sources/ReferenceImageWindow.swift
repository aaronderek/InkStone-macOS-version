import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ReferenceSnapshot {
    static let maxEdge = 4096

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("InkStone/Reference", isDirectory: true)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("last-reference.png") }

    enum SnapshotError: LocalizedError {
        case cannotRead
        case cannotEncode

        var errorDescription: String? {
            switch self {
            case .cannotRead: return "图片无法读取或格式不受支持。"
            case .cannotEncode: return "参考图快照保存失败。"
            }
        }
    }

    init(directory: URL = ReferenceSnapshot.defaultDirectory) {
        self.directory = directory
    }

    static func prepare(from sourceURL: URL) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw SnapshotError.cannotRead
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SnapshotError.cannotRead
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw SnapshotError.cannotEncode
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw SnapshotError.cannotEncode
        }
        return output as Data
    }

    static func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func commit(_ data: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    func load() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return nil
        }
    }

    func clear() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return
        }
    }
}

private final class ReferenceRevisionBox {
    private let lock = NSLock()
    private var value: UInt64 = 0

    var current: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }

    func isCurrent(_ rev: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == rev
    }
}

final class ReferencePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        let docFrame = doc.frame
        if rect.width > docFrame.width {
            rect.origin.x = floor((docFrame.width - rect.width) * 0.5)
        }
        if rect.height > docFrame.height {
            rect.origin.y = floor((docFrame.height - rect.height) * 0.5)
        }
        return rect
    }
}

private final class ReferenceImageCanvasView: NSView {
    var cgImage: CGImage? {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let cgImage, let ctx = NSGraphicsContext.current?.cgContext,
            bounds.width > 0, bounds.height > 0
        else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)
        ctx.restoreGState()
    }
}

private final class ReferenceScrollView: NSScrollView {
    var onDoubleClick: (() -> Void)?
    private var isPanning = false
    private var panStartPoint = CGPoint.zero
    private var panStartOrigin = CGPoint.zero

    private var canPan: Bool {
        guard let doc = documentView else { return false }
        let visible = contentView.bounds.size
        return doc.frame.width > visible.width + 0.5 || doc.frame.height > visible.height + 0.5
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isPanning {
            addCursorRect(bounds, cursor: .closedHand)
        } else if canPan {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        guard canPan else {
            super.mouseDown(with: event)
            return
        }
        isPanning = true
        panStartPoint = event.locationInWindow
        panStartOrigin = contentView.bounds.origin
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPanning else {
            super.mouseDragged(with: event)
            return
        }
        let scale = max(0.01, magnification)
        let dx = (event.locationInWindow.x - panStartPoint.x) / scale
        let dy = (event.locationInWindow.y - panStartPoint.y) / scale
        let target = CGPoint(x: panStartOrigin.x - dx, y: panStartOrigin.y - dy)
        let constrained = contentView.constrainBoundsRect(
            CGRect(origin: target, size: contentView.bounds.size)
        )
        contentView.scroll(to: constrained.origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            NSCursor.pop()
            window?.invalidateCursorRects(for: self)
        } else {
            super.mouseUp(with: event)
        }
    }
}

final class ReferenceTopBarButton: NSButton {
    private var hover = false
    private var tracking: NSTrackingArea?
    private var symbolName: String
    var isActiveState = false { didSet { if isActiveState != oldValue { refreshIcon() } } }

    init(symbolName: String, label: String, target: AnyObject?, action: Selector?) {
        self.symbolName = symbolName
        super.init(frame: .zero)
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        setButtonType(.momentaryPushIn)
        self.target = target
        self.action = action
        toolTip = label
        setAccessibilityLabel(label)
        focusRingType = .default
        wantsLayer = true
        refreshIcon()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = min(bounds.width, bounds.height) * 0.5
    }

    func update(symbolName: String, label: String, active: Bool = false, accessibilityValue: String? = nil) {
        self.symbolName = symbolName
        self.isActiveState = active
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityValue(accessibilityValue)
        refreshIcon()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshIcon()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hover = true
        refreshBackdrop()
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        refreshBackdrop()
    }

    override var isEnabled: Bool {
        didSet { refreshIcon() }
    }

    private func refreshBackdrop() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let bg: NSColor
            if !isEnabled {
                bg = .clear
            } else if isActiveState {
                bg = NSColor.labelColor.withAlphaComponent(isDark ? 0.22 : 0.14)
            } else if hover {
                bg = NSColor.labelColor.withAlphaComponent(0.10)
            } else {
                bg = .clear
            }
            layer?.backgroundColor = bg.cgColor
        }
    }

    private func refreshIcon() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = Theme.chromeText.withAlphaComponent(isEnabled ? 1.0 : 0.35)
            let weight: NSFont.Weight = isActiveState ? .semibold : .medium
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: weight)
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
                .withSymbolConfiguration(config)
                ?? Self.fallbackPinImage(filled: symbolName == "pin.fill")
            image = img.tinted(color)
            contentTintColor = color
            refreshBackdrop()
        }
    }

    private static func fallbackPinImage(filled: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 15, height: 15), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let head = NSBezierPath()
            head.move(to: CGPoint(x: 8.5, y: 2.0))
            head.line(to: CGPoint(x: 13.0, y: 6.5))
            head.line(to: CGPoint(x: 9.8, y: 8.2))
            head.line(to: CGPoint(x: 8.6, y: 11.2))
            head.line(to: CGPoint(x: 3.8, y: 6.4))
            head.line(to: CGPoint(x: 6.8, y: 5.2))
            head.close()
            if filled {
                head.fill()
            }
            head.stroke()
            ctx.move(to: CGPoint(x: 6.2, y: 8.8))
            ctx.addLine(to: CGPoint(x: 2.2, y: 12.8))
            ctx.strokePath()
            return true
        }
        img.isTemplate = true
        return img
    }
}

final class ReferenceTopBar: Plane {
    static let height: CGFloat = 38

    let actionPill = FloatingGlassPill()
    let importButton: ReferenceTopBarButton
    let clearButton: ReferenceTopBarButton
    let pinButton: ReferenceTopBarButton

    init(
        importButton: ReferenceTopBarButton,
        clearButton: ReferenceTopBarButton,
        pinButton: ReferenceTopBarButton
    ) {
        self.importButton = importButton
        self.clearButton = clearButton
        self.pinButton = pinButton
        super.init(.clear)
        actionPill.cornerRadiusOverride = 14
        actionPill.isInteractiveGlass = true
        actionPill.fallbackBlendingMode = .withinWindow
        addSubview(actionPill)
        actionPill.addSubview(importButton)
        actionPill.addSubview(clearButton)
        actionPill.addSubview(pinButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard !actionPill.frame.contains(local) else {
            super.mouseDown(with: event)
            return
        }
        window?.performDrag(with: event)
    }

    override func layout() {
        super.layout()
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        var leftEdge: CGFloat = 78
        var centerY = bounds.midY

        if let window {
            let visibleButtons = buttonTypes.compactMap { type -> NSButton? in
                guard let btn = window.standardWindowButton(type), !btn.isHidden else { return nil }
                return btn
            }
            if let maxX = visibleButtons.map({ convert($0.bounds, from: $0).maxX }).max(), maxX > 0 {
                leftEdge = ceil(maxX) + 10
            }
            if let close = window.standardWindowButton(.closeButton), !close.isHidden {
                let closeRect = convert(close.bounds, from: close)
                if closeRect.height > 0 {
                    centerY = closeRect.midY
                }
            }
        }

        let pillH: CGFloat = 28
        let btnW: CGFloat = 28
        let btnH: CGFloat = 24
        let padX: CGFloat = 4
        let gap: CGFloat = 2
        let pillW = padX * 2 + btnW * 3 + gap * 2
        let pillY = max(3, round(centerY - pillH * 0.5))
        actionPill.frame = CGRect(x: leftEdge, y: pillY, width: pillW, height: pillH)

        let btnY = round((pillH - btnH) * 0.5)
        var x = padX
        for btn in [importButton, clearButton, pinButton] {
            btn.frame = CGRect(x: x, y: btnY, width: btnW, height: btnH)
            x += btnW + gap
        }
    }
}

private final class ReferenceRootView: Plane {
    let backdrop = VisualSurface(material: .underWindowBackground, blendingMode: .behindWindow, fallbackColor: Theme.matte)
    let scrollView: ReferenceScrollView
    let topBar: ReferenceTopBar
    let emptyPill = FloatingGlassPill()
    let emptyLabel: NSTextField
    let errorPill = FloatingGlassPill()
    let errorLabel: NSTextField
    var onLayout: (() -> Void)?

    init(
        scrollView: ReferenceScrollView,
        topBar: ReferenceTopBar,
        emptyLabel: NSTextField,
        errorLabel: NSTextField
    ) {
        self.scrollView = scrollView
        self.topBar = topBar
        self.emptyLabel = emptyLabel
        self.errorLabel = errorLabel
        super.init(.clear)

        addSubview(backdrop)
        addSubview(scrollView)

        emptyPill.isInteractiveGlass = false
        emptyPill.cornerRadiusOverride = 16
        emptyPill.addSubview(emptyLabel)
        addSubview(emptyPill)

        errorPill.isInteractiveGlass = false
        errorPill.cornerRadiusOverride = 14
        errorPill.isHidden = true
        errorPill.addSubview(errorLabel)
        addSubview(errorPill)

        addSubview(topBar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        scrollView.frame = bounds
        topBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ReferenceTopBar.height)
        topBar.needsLayout = true

        let emptySize = emptyLabel.fittingSize
        let emptyW = min(max(120, bounds.width - 36), ceil(emptySize.width) + 28)
        let emptyH: CGFloat = 32
        emptyPill.frame = CGRect(
            x: round((bounds.width - emptyW) * 0.5),
            y: round((bounds.height - emptyH) * 0.5),
            width: emptyW,
            height: emptyH
        )
        let labelH = max(16, ceil(emptySize.height))
        emptyLabel.frame = CGRect(
            x: 12,
            y: round((emptyH - labelH) * 0.5),
            width: max(40, emptyW - 24),
            height: labelH
        )

        let maxErrW = max(100, bounds.width - 28)
        let errTextSize = errorLabel.sizeThatFits(CGSize(width: maxErrW - 24, height: 80))
        let errPillW = min(maxErrW, max(120, ceil(errTextSize.width) + 24))
        let errPillH = max(28, ceil(errTextSize.height) + 12)
        errorPill.frame = CGRect(
            x: round((bounds.width - errPillW) * 0.5),
            y: max(ReferenceTopBar.height + 8, bounds.height - errPillH - 12),
            width: errPillW,
            height: errPillH
        )
        errorLabel.frame = errorPill.bounds.insetBy(dx: 12, dy: 6)
        onLayout?()
    }
}

final class ReferenceImageWindowController: NSObject, NSWindowDelegate {
    let snapshot: ReferenceSnapshot
    let panel: ReferencePanel
    let scrollView: NSScrollView
    let importButton: ReferenceTopBarButton
    let clearButton: ReferenceTopBarButton
    let pinButton: ReferenceTopBarButton
    let topBar: ReferenceTopBar

    private let referenceScrollView: ReferenceScrollView
    private let rootView: ReferenceRootView
    private let imageView = ReferenceImageCanvasView(frame: .zero)
    private let emptyLabel: NSTextField
    private let errorLabel: NSTextField
    private let revisionBox = ReferenceRevisionBox()
    private let decodeQueue = DispatchQueue(
        label: "studio.inkstone.reference-decode", qos: .userInitiated, attributes: .concurrent
    )
    private let storeQueue = DispatchQueue(label: "studio.inkstone.reference-store", qos: .userInitiated)
    private var hasPositioned = false
    private var hasAttemptedRestore = false

    var onVisibilityChange: ((Bool) -> Void)?
    var isVisible: Bool { panel.isVisible }
    var isPinned: Bool { panel.level == .floating }
    var hasImage: Bool { imageView.cgImage != nil }
    var currentImage: CGImage? { imageView.cgImage }
    var errorMessage: String? { rootView.errorPill.isHidden ? nil : errorLabel.stringValue }
    var currentRevision: UInt64 { revisionBox.current }

    init(snapshot: ReferenceSnapshot = ReferenceSnapshot()) {
        self.snapshot = snapshot
        let initialRect = CGRect(x: 0, y: 0, width: 440, height: 400)
        panel = ReferencePanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        referenceScrollView = ReferenceScrollView(frame: initialRect)
        scrollView = referenceScrollView

        importButton = ReferenceTopBarButton(symbolName: "folder", label: "导入参考图", target: nil, action: nil)
        clearButton = ReferenceTopBarButton(symbolName: "trash", label: "清除参考图", target: nil, action: nil)
        pinButton = ReferenceTopBarButton(symbolName: "pin", label: "置顶参考图", target: nil, action: nil)
        topBar = ReferenceTopBar(importButton: importButton, clearButton: clearButton, pinButton: pinButton)

        emptyLabel = Theme.label("点按左上角导入参考图", 12, .medium, color: Theme.secondary)
        emptyLabel.alignment = .center
        errorLabel = Theme.label("", 11.5, .medium, color: .systemRed)
        errorLabel.alignment = .center
        errorLabel.maximumNumberOfLines = 2
        errorLabel.lineBreakMode = .byWordWrapping

        rootView = ReferenceRootView(
            scrollView: referenceScrollView,
            topBar: topBar,
            emptyLabel: emptyLabel,
            errorLabel: errorLabel
        )

        super.init()

        panel.title = "参考图"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.level = .normal
        panel.minSize = CGSize(width: 260, height: 220)
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.setAccessibilityLabel("参考图")
        panel.delegate = self

        // Keep native macOS close control; hide inactive minimize/zoom buttons to keep top bar uncluttered.
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let clipView = CenteringClipView()
        clipView.drawsBackground = false
        referenceScrollView.contentView = clipView
        referenceScrollView.drawsBackground = false
        referenceScrollView.borderType = .noBorder
        referenceScrollView.allowsMagnification = true
        referenceScrollView.minMagnification = 0.25
        referenceScrollView.maxMagnification = 8.0
        referenceScrollView.hasHorizontalScroller = true
        referenceScrollView.hasVerticalScroller = true
        referenceScrollView.autohidesScrollers = true
        referenceScrollView.scrollerStyle = .overlay
        referenceScrollView.documentView = imageView
        referenceScrollView.onDoubleClick = { [weak self] in self?.fitToWindow() }

        importButton.target = self
        importButton.action = #selector(importAction)
        clearButton.target = self
        clearButton.action = #selector(clearAction)
        clearButton.isEnabled = false
        pinButton.target = self
        pinButton.action = #selector(togglePinAction)

        rootView.onLayout = { [weak self] in
            self?.updateDocumentFitSize(resetMagnification: false)
        }
        panel.contentView = rootView
        syncPinUI()
    }

    func show(relativeTo owner: NSWindow?) {
        if let owner {
            panel.appearance = owner.appearance
            if !hasPositioned {
                hasPositioned = true
                position(relativeTo: owner)
            }
        }
        panel.makeKeyAndOrderFront(nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        if !hasAttemptedRestore {
            hasAttemptedRestore = true
            restoreSnapshot()
        }
        onVisibilityChange?(true)
    }

    func close() {
        panel.close()
    }

    func togglePin() {
        setPinned(!isPinned)
    }

    func setPinned(_ pinned: Bool) {
        panel.level = pinned ? .floating : .normal
        syncPinUI()
    }

    private func syncPinUI() {
        let pinned = isPinned
        let label = pinned ? "取消置顶" : "置顶参考图"
        pinButton.update(
            symbolName: pinned ? "pin.fill" : "pin",
            label: label,
            active: pinned,
            accessibilityValue: pinned ? "已置顶" : "未置顶"
        )
    }

    @objc private func importAction() {
        importPanel()
    }

    @objc private func clearAction() {
        clearImage()
    }

    @objc private func togglePinAction() {
        togglePin()
    }

    func importPanel() {
        let openPanel = NSOpenPanel()
        openPanel.title = "导入参考图"
        openPanel.prompt = "导入"
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.allowedContentTypes = ImagePlacement.allowedContentTypes

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = openPanel.url else { return }
            self?.importImage(from: url)
        }
        if panel.isVisible {
            openPanel.beginSheetModal(for: panel, completionHandler: finish)
        } else {
            finish(openPanel.runModal())
        }
    }

    func importImage(
        from sourceURL: URL,
        prepare: ((URL) throws -> Data)? = nil,
        completion: ((Bool) -> Void)? = nil
    ) {
        let rev = revisionBox.advance()
        let prepareBlock = prepare ?? ReferenceSnapshot.prepare
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let scoped = sourceURL.startAccessingSecurityScopedResource()
            defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
            do {
                let data = try prepareBlock(sourceURL)
                guard let cgImage = ReferenceSnapshot.decodeCGImage(from: data) else {
                    throw ReferenceSnapshot.SnapshotError.cannotRead
                }
                self.storeQueue.async { [weak self] in
                    guard let self else { return }
                    guard self.revisionBox.isCurrent(rev) else {
                        DispatchQueue.main.async { completion?(false) }
                        return
                    }
                    do {
                        try self.snapshot.commit(data)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.revisionBox.isCurrent(rev) else {
                                completion?(false)
                                return
                            }
                            self.applyImage(cgImage)
                            completion?(true)
                        }
                    } catch {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.revisionBox.isCurrent(rev) else {
                                completion?(false)
                                return
                            }
                            self.showError("无法保存参考图：\(error.localizedDescription)")
                            completion?(false)
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revisionBox.isCurrent(rev) else {
                        completion?(false)
                        return
                    }
                    self.showError("无法打开参考图：\(error.localizedDescription)")
                    completion?(false)
                }
            }
        }
    }

    func restoreSnapshot(completion: ((Bool) -> Void)? = nil) {
        hasAttemptedRestore = true
        let rev = revisionBox.current
        storeQueue.async { [weak self] in
            guard let self else { return }
            guard self.revisionBox.isCurrent(rev) else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            do {
                let data = try self.snapshot.load()
                let image = data.flatMap(ReferenceSnapshot.decodeCGImage(from:))
                if data != nil && image == nil {
                    throw ReferenceSnapshot.SnapshotError.cannotRead
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revisionBox.isCurrent(rev) else {
                        completion?(false)
                        return
                    }
                    self.applyImage(image)
                    completion?(image != nil)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revisionBox.isCurrent(rev) else {
                        completion?(false)
                        return
                    }
                    self.showError("无法恢复参考图：\(error.localizedDescription)")
                    completion?(false)
                }
            }
        }
    }

    func clearImage(completion: (() -> Void)? = nil) {
        revisionBox.advance()
        applyImage(nil)
        storeQueue.async { [weak self] in
            guard let self else { return }
            let clearError: Error?
            do {
                try self.snapshot.clear()
                clearError = nil
            } catch {
                clearError = error
            }
            DispatchQueue.main.async { [weak self] in
                if let clearError {
                    self?.showError("无法清除参考图：\(clearError.localizedDescription)")
                }
                completion?()
            }
        }
    }

    func fitToWindow() {
        updateDocumentFitSize(resetMagnification: true)
    }

    private func applyImage(_ image: CGImage?) {
        imageView.cgImage = image
        clearButton.isEnabled = image != nil
        rootView.emptyPill.isHidden = image != nil
        rootView.errorPill.isHidden = true
        fitToWindow()
    }

    private func showError(_ text: String) {
        errorLabel.stringValue = text
        rootView.errorPill.isHidden = false
        rootView.needsLayout = true
    }

    private func updateDocumentFitSize(resetMagnification: Bool) {
        let viewport = referenceScrollView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        guard let image = imageView.cgImage, image.width > 0, image.height > 0 else {
            imageView.frame = .zero
            if resetMagnification {
                referenceScrollView.magnification = 1.0
            }
            return
        }
        let scale = min(viewport.width / CGFloat(image.width), viewport.height / CGFloat(image.height))
        let fitted = CGSize(
            width: max(1, (CGFloat(image.width) * scale).rounded()),
            height: max(1, (CGFloat(image.height) * scale).rounded())
        )
        if imageView.frame.size != fitted {
            imageView.frame = CGRect(origin: .zero, size: fitted)
        }
        if resetMagnification {
            referenceScrollView.magnification = 1.0
            let origin = referenceScrollView.contentView.constrainBoundsRect(
                CGRect(origin: .zero, size: referenceScrollView.contentView.bounds.size)
            ).origin
            referenceScrollView.contentView.scroll(to: origin)
            referenceScrollView.reflectScrolledClipView(referenceScrollView.contentView)
        }
        panel.invalidateCursorRects(for: referenceScrollView)
    }

    private func position(relativeTo owner: NSWindow) {
        let screenFrame = (owner.screen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let width = min(screenFrame.width, CGFloat(440))
        let height = min(screenFrame.height, CGFloat(400))
        let desiredX = owner.frame.maxX - width - 24
        let desiredY = owner.frame.maxY - height - 64
        let x = clamp(desiredX, screenFrame.minX, max(screenFrame.minX, screenFrame.maxX - width))
        let y = clamp(desiredY, screenFrame.minY, max(screenFrame.minY, screenFrame.maxY - height))
        panel.setFrame(CGRect(x: x, y: y, width: width, height: height), display: false)
    }

    func windowDidResize(_ notification: Notification) {
        updateDocumentFitSize(resetMagnification: false)
    }

    func windowWillClose(_ notification: Notification) {
        onVisibilityChange?(false)
    }
}
