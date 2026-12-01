import AppKit
import UniformTypeIdentifiers

enum ShortcutSidebarFilter: Equatable {
    case all
    case customized
    case conflicts
    case category(ShortcutCategory)

    var storageKey: String {
        switch self {
        case .all: return "all"
        case .customized: return "customized"
        case .conflicts: return "conflicts"
        case .category(let cat): return "cat:\(cat.rawValue)"
        }
    }

    init(storageKey: String?) {
        guard let storageKey else { self = .all; return }
        switch storageKey {
        case "all": self = .all
        case "customized": self = .customized
        case "conflicts": self = .conflicts
        default:
            if storageKey.hasPrefix("cat:"),
               let cat = ShortcutCategory(rawValue: String(storageKey.dropFirst(4)))
            {
                self = .category(cat)
            } else {
                self = .all
            }
        }
    }

    var title: String {
        switch self {
        case .all: return "全部快捷键"
        case .customized: return "已自定义"
        case .conflicts: return "存在冲突"
        case .category(let cat): return cat.title
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .customized: return "slider.horizontal.3"
        case .conflicts: return "exclamationmark.triangle.fill"
        case .category(let cat): return cat.icon
        }
    }
}

private enum RowFeedback: Equatable {
    case rejected(String)
    case conflict(binding: ShortcutBinding, partners: [ShortcutAction])
}

private final class ShortcutSettingsWindow: NSWindow {
    weak var ownerController: ShortcutSettingsWindowController?

    override func cancelOperation(_ sender: Any?) {
        if ownerController?.isRecording == true {
            ownerController?.stopRecording()
            return
        }
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ownerController?.isRecording == true {
            return false
        }
        let mods = ShortcutModifiers(nsFlags: event.modifierFlags)
        if mods == .command, KeyCodeMap.resolvedKeyCode(from: event) == KeyCodeMap.f {
            ownerController?.focusSearch()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class ShortcutCardView: Plane {
    override init(_ color: NSColor = Theme.card) {
        super.init(color)
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = Theme.cardBorder.cgColor
        }
    }
}

private final class SidebarFilterRow: NSControl {
    let filter: ShortcutSidebarFilter
    var isSelectedRow = false { didSet { if oldValue != isSelectedRow { needsDisplay = true; updateAccessibility() } } }
    var countText = "" { didSet { if oldValue != countText { needsDisplay = true } } }
    var isWarningTint = false { didSet { if oldValue != isWarningTint { needsDisplay = true } } }
    var onSelect: (() -> Void)?
    private var hovered = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 8, dy: 1) }

    init(filter: ShortcutSidebarFilter) {
        self.filter = filter
        super.init(frame: .zero)
        focusRingType = .default
        setAccessibilityRole(.button)
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateAccessibility() {
        setAccessibilityLabel(filter.title)
        setAccessibilityValue(isSelectedRow ? "已选择，\(countText) 项" : "\(countText) 项")
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCodeMap.space || event.keyCode == KeyCodeMap.returnKey {
            onSelect?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: 8, dy: 1)
        if isSelectedRow {
            Theme.selected.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.05).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
        }

        let iconColor: NSColor
        if isWarningTint {
            iconColor = .systemOrange
        } else if isSelectedRow {
            iconColor = Theme.accent
        } else {
            iconColor = Theme.secondary
        }
        if let img = symbol(filter.icon, 13, weight: isSelectedRow ? .semibold : .regular)?.tinted(iconColor) {
            let sz = img.size
            let drawRect = CGRect(x: pill.minX + 10 + (16 - sz.width) * 0.5, y: bounds.midY - sz.height * 0.5,
                                  width: sz.width, height: sz.height)
            img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        var badgeWidth: CGFloat = 0
        if !countText.isEmpty {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            let textSize = (countText as NSString).size(withAttributes: [.font: font])
            let bw = max(20, ceil(textSize.width) + 10)
            let bh: CGFloat = 17
            let badgeRect = CGRect(x: pill.maxX - bw - 8, y: round(bounds.midY - bh * 0.5), width: bw, height: bh)
            if isWarningTint {
                NSColor.systemOrange.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: bh * 0.5, yRadius: bh * 0.5).fill()
            } else if isSelectedRow {
                Theme.accent.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: bh * 0.5, yRadius: bh * 0.5).fill()
            }
            let badgeColor: NSColor = isWarningTint ? .systemOrange : (isSelectedRow ? Theme.accent : Theme.secondary)
            let tx = round(badgeRect.midX - textSize.width * 0.5)
            let ty = round(badgeRect.midY - textSize.height * 0.5)
            (countText as NSString).draw(at: CGPoint(x: tx, y: ty), withAttributes: [.font: font, .foregroundColor: badgeColor])
            badgeWidth = bw + 14
        }

        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: isSelectedRow ? .semibold : .regular)
        let titleColor: NSColor = isSelectedRow ? Theme.text : Theme.text.withAlphaComponent(0.92)
        let titleX = pill.minX + 32
        let titleW = max(20, pill.maxX - titleX - badgeWidth - 6)
        let titleH = ceil(titleFont.ascender - titleFont.descender) + 2
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (filter.title as NSString).draw(
            in: CGRect(x: titleX, y: round(bounds.midY - titleH * 0.5), width: titleW, height: titleH),
            withAttributes: [.font: titleFont, .foregroundColor: titleColor, .paragraphStyle: style]
        )
    }
}

/// Interactive keycap pill supporting both Key Command capture (via scoped local event monitor so ⌘-chords work)
/// and Peak-Modifier + Key Canvas Gesture capture (e.g. ⌃⌥ release -> ⌃⌥+拖动, ⌥+Space -> ⌥+空格+拖动, R -> R+拖动).
final class ShortcutRecorderCapsule: NSControl {
    let actionItem: ShortcutAction
    private(set) var isRecording = false
    var binding: ShortcutBinding? { didSet { if oldValue != binding { updateAccessibility(); needsDisplay = true } } }
    var hasConflict = false { didSet { if oldValue != hasConflict { needsDisplay = true } } }

    var onBeginRecording: ((ShortcutRecorderCapsule) -> Void)?
    var onEndRecording: ((ShortcutRecorderCapsule) -> Void)?
    var onRecord: ((ShortcutBinding?) -> Void)?

    private var hovered = false
    private var clearHovered = false
    private var tracking: NSTrackingArea?
    private var monitor: Any?
    private var liveModifiers: ShortcutModifiers = []
    private var peakModifiers: ShortcutModifiers = []
    private var gestureSawKey = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }

    init(action: ShortcutAction, binding: ShortcutBinding?) {
        actionItem = action
        self.binding = binding
        super.init(frame: .zero)
        focusRingType = .default
        setAccessibilityRole(.button)
        updateAccessibility()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopRecording(notify: false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopRecording(notify: false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func updateAccessibility() {
        setAccessibilityLabel("\(actionItem.title) 快捷键")
        if isRecording {
            setAccessibilityValue(actionItem.kind == .canvasGesture ? "正在录制手势" : "正在录制快捷键")
        } else {
            setAccessibilityValue(binding?.accessibilityDescription(for: actionItem) ?? "未设置")
        }
        setAccessibilityHelp("点击或按空格重新录制，按 Esc 取消，按退格键清除")
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    private var clearButtonRect: CGRect {
        CGRect(x: bounds.maxX - 22, y: round((bounds.height - 18) * 0.5), width: 18, height: 18)
    }

    private var showsClearButton: Bool {
        !isRecording && hovered && binding != nil
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateClearHover(event)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateClearHover(event)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        clearHovered = false
        needsDisplay = true
    }

    private func updateClearHover(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let next = showsClearButton && clearButtonRect.insetBy(dx: -2, dy: -2).contains(p)
        if next != clearHovered {
            clearHovered = next
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if showsClearButton && clearButtonRect.insetBy(dx: -2, dy: -2).contains(p) {
            stopRecording(notify: true)
            onRecord?(nil)
            return
        }
        if isRecording {
            stopRecording(notify: true)
        } else {
            beginRecording()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if isRecording { stopRecording(notify: true) }
        let menu = NSMenu()
        let recordItem = NSMenuItem(title: "重新录制", action: #selector(contextRecord), keyEquivalent: "")
        recordItem.target = self
        menu.addItem(recordItem)
        if binding != nil {
            let clearItem = NSMenuItem(title: "清除快捷键", action: #selector(contextClear), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func contextRecord() { beginRecording() }
    @objc private func contextClear() {
        stopRecording(notify: true)
        onRecord?(nil)
    }

    override func keyDown(with event: NSEvent) {
        if !isRecording && (event.keyCode == KeyCodeMap.space || event.keyCode == KeyCodeMap.returnKey) {
            beginRecording()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        if isRecording { stopRecording(notify: true) } else { beginRecording() }
        return true
    }

    func beginRecording() {
        guard !isRecording else { return }
        onBeginRecording?(self)
        isRecording = true
        liveModifiers = []
        peakModifiers = []
        gestureSawKey = false
        window?.makeFirstResponder(self)
        updateAccessibility()
        needsDisplay = true

        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isRecording else { return event }
            return self.handleMonitorEvent(event)
        }
    }

    func stopRecording(notify: Bool = true) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard isRecording else { return }
        isRecording = false
        liveModifiers = []
        peakModifiers = []
        gestureSawKey = false
        updateAccessibility()
        needsDisplay = true
        if notify { onEndRecording?(self) }
    }

    private func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            if event.window === window {
                let p = convert(event.locationInWindow, from: nil)
                if bounds.contains(p) { return event }
            }
            stopRecording(notify: true)
            return event

        case .flagsChanged:
            let mods = ShortcutModifiers(nsFlags: event.modifierFlags)
            liveModifiers = mods
            if actionItem.kind == .canvasGesture {
                peakModifiers.formUnion(mods)
                needsDisplay = true
                // Peak-modifier commit: holding ⌃⌥ (or ⌥⌘ / ⌥) and releasing with no key pressed auto-commits!
                if mods.isEmpty && !peakModifiers.isEmpty && !gestureSawKey {
                    let trigger = CanvasGestureTrigger(keyCode: nil, modifiers: peakModifiers)
                    stopRecording(notify: true)
                    onRecord?(.gesture(trigger))
                }
            } else {
                needsDisplay = true
            }
            return nil

        case .keyDown:
            if event.isARepeat { return nil }
            let mods = ShortcutModifiers(nsFlags: event.modifierFlags)
            guard let keyCode = KeyCodeMap.resolvedKeyCode(from: event) else { return nil }

            // Bare Escape always cancels recording without changing the binding.
            if keyCode == KeyCodeMap.escape && mods.isEmpty {
                stopRecording(notify: true)
                return nil
            }
            // Bare Delete / Forward Delete clears the binding.
            if (keyCode == KeyCodeMap.delete || keyCode == KeyCodeMap.forwardDelete) && mods.isEmpty {
                stopRecording(notify: true)
                onRecord?(nil)
                return nil
            }

            if actionItem.kind == .canvasGesture {
                gestureSawKey = true
                let trigger = CanvasGestureTrigger(keyCode: keyCode, modifiers: mods)
                stopRecording(notify: true)
                onRecord?(.gesture(trigger))
            } else {
                let stroke = KeyStroke(keyCode: keyCode, modifiers: mods)
                stopRecording(notify: true)
                onRecord?(.key(stroke))
            }
            return nil

        default:
            return event
        }
    }

    var idealWidth: CGFloat {
        let text = displayedText
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let textW = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return clamp(textW + 36, 114, 210)
    }

    private var displayedText: String {
        if isRecording {
            if actionItem.kind == .canvasGesture {
                let shownMods = liveModifiers.isEmpty ? peakModifiers : liveModifiers
                if !shownMods.isEmpty {
                    return "\(shownMods.displayString) + \(actionItem.gestureVerb)"
                }
                return "按修饰键或按键…"
            } else {
                if !liveModifiers.isEmpty {
                    return "\(liveModifiers.displayString) …"
                }
                return "按下快捷键…"
            }
        }
        return binding?.displayString(for: actionItem) ?? "点击设置"
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)

        if isRecording {
            Theme.accent.withAlphaComponent(isDark ? 0.22 : 0.12).setFill()
            path.fill()
            Theme.accent.setStroke()
            path.lineWidth = 1.75
            path.stroke()
        } else if binding != nil {
            let fill: NSColor
            if hasConflict {
                fill = NSColor.systemOrange.withAlphaComponent(isDark ? 0.16 : 0.11)
            } else if hovered {
                fill = NSColor.labelColor.withAlphaComponent(isDark ? 0.12 : 0.08)
            } else {
                fill = NSColor.labelColor.withAlphaComponent(isDark ? 0.08 : 0.05)
            }
            fill.setFill()
            path.fill()

            let stroke: NSColor
            if hasConflict {
                stroke = .systemOrange
            } else if highContrast {
                stroke = Theme.cardBorder
            } else if hovered {
                stroke = NSColor.labelColor.withAlphaComponent(isDark ? 0.28 : 0.24)
            } else {
                stroke = NSColor.labelColor.withAlphaComponent(isDark ? 0.16 : 0.13)
            }
            stroke.setStroke()
            path.lineWidth = hasConflict ? 1.25 : 1
            path.stroke()
        } else {
            if hovered {
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                path.fill()
            }
            NSColor.labelColor.withAlphaComponent(hovered ? 0.24 : 0.14).setStroke()
            path.lineWidth = 1
            path.setLineDash([3.5, 3], count: 2, phase: 0)
            path.stroke()
        }

        let text = displayedText
        let font: NSFont = (isRecording || binding == nil)
            ? NSFont.systemFont(ofSize: 11.5, weight: isRecording ? .medium : .regular)
            : NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let color: NSColor
        if isRecording {
            color = Theme.accent
        } else if binding != nil {
            color = Theme.text
        } else {
            color = Theme.secondary
        }

        let rightReserve: CGFloat = showsClearButton ? 22 : 8
        let leftInset: CGFloat = 8
        let availW = max(20, bounds.width - leftInset - rightReserve)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let drawX = showsClearButton
            ? leftInset + max(0, (availW - textSize.width) * 0.5)
            : round((bounds.width - min(textSize.width, availW)) * 0.5)
        let drawY = round((bounds.height - textSize.height) * 0.5)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(
            in: CGRect(x: drawX, y: drawY, width: availW, height: ceil(textSize.height) + 1),
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: para]
        )

        if showsClearButton {
            let tint: NSColor = clearHovered ? Theme.text : Theme.secondary
            if let img = symbol("xmark.circle.fill", 12, weight: .regular)?.tinted(tint) {
                let r = clearButtonRect
                let sz = img.size
                img.draw(
                    in: CGRect(x: r.midX - sz.width * 0.5, y: r.midY - sz.height * 0.5, width: sz.width, height: sz.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
                )
            }
        }
    }
}

private final class ShortcutActionRowView: Plane {
    let action: ShortcutAction
    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField?
    private let modifiedDot = Plane(Theme.accent)
    private let conflictIcon = NSImageView()
    private let resetButton: ActionButton
    let recorder: ShortcutRecorderCapsule

    private let feedbackBanner = Plane()
    private let feedbackIcon = NSImageView()
    private let feedbackLabel = Theme.label("", 11.5, .medium, color: Theme.text)
    private let primaryActionBtn = NSButton(title: "替换", target: nil, action: nil)
    private let swapActionBtn = NSButton(title: "交换", target: nil, action: nil)
    private let cancelActionBtn = NSButton(title: "取消", target: nil, action: nil)

    private var feedback: RowFeedback?
    private var hovered = false
    private var tracking: NSTrackingArea?

    var onReset: (() -> Void)?
    var onReplaceConflict: ((ShortcutBinding) -> Void)?
    var onSwapConflict: ((ShortcutBinding, ShortcutAction) -> Void)?
    var onDismissFeedback: (() -> Void)?

    var isCustomized = false { didSet { syncCustomizedState() } }
    var conflictNames: [String] = [] { didSet { syncConflictState() } }

    var preferredHeight: CGFloat {
        let base: CGFloat = subtitleLabel == nil ? 42 : 54
        return feedback == nil ? base : base + 42
    }

    init(action: ShortcutAction, binding: ShortcutBinding?) {
        self.action = action
        titleLabel = Theme.label(action.title, 13, .regular, color: Theme.text)
        subtitleLabel = action.subtitle.map { Theme.label($0, 11, .regular, color: Theme.secondary) }
        recorder = ShortcutRecorderCapsule(action: action, binding: binding)
        resetButton = ActionButton("arrow.uturn.backward", tip: "恢复此项默认快捷键", style: .subtleToggle) {}
        super.init(.clear)

        iconView.image = symbol(action.icon, 13.5, weight: .regular)
        iconView.contentTintColor = Theme.secondary
        iconView.imageScaling = .scaleProportionallyDown
        iconView.setAccessibilityElement(false)
        addSubview(iconView)

        titleLabel.usesSingleLineMode = true
        addSubview(titleLabel)

        if let subtitleLabel {
            subtitleLabel.usesSingleLineMode = true
            addSubview(subtitleLabel)
        }

        modifiedDot.layer?.cornerRadius = 2.5
        modifiedDot.isHidden = true
        modifiedDot.toolTip = "已偏离当前预设默认值"
        modifiedDot.setAccessibilityElement(false)
        addSubview(modifiedDot)

        conflictIcon.image = symbol("exclamationmark.triangle.fill", 13.5, weight: .medium)
        conflictIcon.contentTintColor = .systemOrange
        conflictIcon.isHidden = true
        addSubview(conflictIcon)

        resetButton.target = self
        resetButton.action = #selector(resetPressed)
        resetButton.isHidden = true
        addSubview(resetButton)

        addSubview(recorder)

        feedbackBanner.layer?.cornerRadius = 7
        feedbackBanner.isHidden = true
        addSubview(feedbackBanner)

        feedbackIcon.imageScaling = .scaleProportionallyDown
        feedbackIcon.setAccessibilityElement(false)
        feedbackBanner.addSubview(feedbackIcon)

        feedbackLabel.usesSingleLineMode = true
        feedbackBanner.addSubview(feedbackLabel)

        for (btn, sel) in [
            (primaryActionBtn, #selector(primaryPressed)),
            (swapActionBtn, #selector(swapPressed)),
            (cancelActionBtn, #selector(cancelPressed)),
        ] {
            btn.bezelStyle = .push
            btn.controlSize = .small
            btn.font = .systemFont(ofSize: 11.5, weight: .medium)
            btn.target = self
            btn.action = sel
            feedbackBanner.addSubview(btn)
        }
        primaryActionBtn.bezelColor = Theme.accent
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func resetPressed() { onReset?() }

    @objc private func primaryPressed() {
        guard case .conflict(let binding, _) = feedback else {
            onDismissFeedback?()
            return
        }
        onReplaceConflict?(binding)
    }

    @objc private func swapPressed() {
        guard case .conflict(let binding, let partners) = feedback, let partner = partners.first else { return }
        onSwapConflict?(binding, partner)
    }

    @objc private func cancelPressed() { onDismissFeedback?() }

    func setFeedback(_ newFeedback: RowFeedback?, canSwap: Bool = false) {
        feedback = newFeedback
        feedbackBanner.isHidden = newFeedback == nil
        switch newFeedback {
        case .none:
            break
        case .rejected(let reason):
            feedbackIcon.image = symbol("xmark.circle.fill", 13, weight: .medium)
            feedbackIcon.contentTintColor = .systemRed
            feedbackLabel.stringValue = reason
            feedbackLabel.toolTip = reason
            primaryActionBtn.isHidden = true
            swapActionBtn.isHidden = true
            cancelActionBtn.title = "知道了"
            cancelActionBtn.isHidden = false
            updateFeedbackColors(isError: true)
        case .conflict(let binding, let partners):
            let names = partners.map(\.title).joined(separator: "、")
            feedbackIcon.image = symbol("exclamationmark.triangle.fill", 13, weight: .medium)
            feedbackIcon.contentTintColor = .systemOrange
            let message = "「\(binding.displayString(for: action))」已被「\(names)」占用"
            feedbackLabel.stringValue = message
            feedbackLabel.toolTip = message
            primaryActionBtn.title = "替换"
            primaryActionBtn.isHidden = false
            swapActionBtn.title = "交换"
            swapActionBtn.isHidden = !canSwap
            cancelActionBtn.title = "取消"
            cancelActionBtn.isHidden = false
            updateFeedbackColors(isError: false)
        }
        needsLayout = true
    }

    private func updateFeedbackColors(isError: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let tint: NSColor = isError ? .systemRed : .systemOrange
            feedbackBanner.layer?.backgroundColor = tint.withAlphaComponent(isDark ? 0.16 : 0.10).cgColor
            feedbackBanner.layer?.borderWidth = 0.75
            feedbackBanner.layer?.borderColor = tint.withAlphaComponent(isDark ? 0.36 : 0.28).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if case .rejected = feedback { updateFeedbackColors(isError: true) }
        else if case .conflict = feedback { updateFeedbackColors(isError: false) }
    }

    private func syncCustomizedState() {
        modifiedDot.isHidden = !isCustomized
        resetButton.isHidden = !isCustomized
        iconView.contentTintColor = isCustomized ? Theme.accent : Theme.secondary
        needsLayout = true
    }

    private func syncConflictState() {
        let hasConflict = !conflictNames.isEmpty
        conflictIcon.isHidden = !hasConflict
        recorder.hasConflict = hasConflict
        conflictIcon.toolTip = hasConflict ? "与「\(conflictNames.joined(separator: "、"))」存在键位冲突" : nil
        needsLayout = true
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if hovered {
            NSColor.labelColor.withAlphaComponent(0.032).setFill()
            bounds.fill()
        }
    }

    override func layout() {
        super.layout()
        let mainH: CGFloat = subtitleLabel == nil ? 42 : 54
        let w = bounds.width

        iconView.frame = CGRect(x: 14, y: round((mainH - 18) * 0.5), width: 18, height: 18)

        let capsuleW = min(recorder.idealWidth, max(114, w * 0.38))
        var rightCursor = w - 12 - capsuleW
        recorder.frame = CGRect(x: rightCursor, y: round((mainH - 26) * 0.5), width: capsuleW, height: 26)

        if !resetButton.isHidden {
            rightCursor -= 30
            resetButton.frame = CGRect(x: rightCursor, y: round((mainH - 24) * 0.5), width: 24, height: 24)
        }
        if !conflictIcon.isHidden {
            rightCursor -= 22
            conflictIcon.frame = CGRect(x: rightCursor, y: round((mainH - 16) * 0.5), width: 16, height: 16)
        }

        let textX: CGFloat = 42
        let textMaxW = max(60, rightCursor - textX - 12)
        let titleFitW = min(ceil(titleLabel.fittingSize.width), textMaxW - (isCustomized ? 12 : 0))
        if let subtitleLabel {
            titleLabel.frame = CGRect(x: textX, y: 9, width: titleFitW, height: 18)
            subtitleLabel.frame = CGRect(x: textX, y: 29, width: textMaxW, height: 15)
        } else {
            titleLabel.frame = CGRect(x: textX, y: round((mainH - 18) * 0.5), width: titleFitW, height: 18)
        }
        modifiedDot.frame = CGRect(x: titleLabel.frame.maxX + 6, y: round(titleLabel.frame.midY - 2.5), width: 5, height: 5)

        if !feedbackBanner.isHidden {
            let bannerFrame = CGRect(x: 42, y: mainH + 2, width: max(120, w - 54), height: 32)
            feedbackBanner.frame = bannerFrame
            let bw = bannerFrame.width
            feedbackIcon.frame = CGRect(x: 9, y: 8, width: 16, height: 16)

            var btnRight = bw - 8
            for btn in [cancelActionBtn, swapActionBtn, primaryActionBtn] where !btn.isHidden {
                let btnW = max(46, ceil(btn.fittingSize.width) + 12)
                btnRight -= btnW
                btn.frame = CGRect(x: btnRight, y: 5, width: btnW, height: 22)
                btnRight -= 6
            }
            feedbackLabel.frame = CGRect(x: 30, y: 8, width: max(40, btnRight - 32), height: 16)
        }
    }
}

private final class LinkedZoomInfoRowView: Plane {
    private let iconView = NSImageView()
    private let titleLabel = Theme.label("临时缩放画布", 13, .regular, color: Theme.text)
    private let subtitleLabel = Theme.label("跟随「缩放工具」快捷键（按住拖动平滑缩放）", 11, .regular, color: Theme.secondary)
    private let keyPillLabel = Theme.label("", 11.5, .medium, color: Theme.secondary)
    private let jumpButton = NSButton(title: "前往修改 →", target: nil, action: nil)
    var onJump: (() -> Void)?

    init(zoomBindingText: String) {
        super.init(.clear)
        iconView.image = symbol("magnifyingglass", 13.5, weight: .regular)
        iconView.contentTintColor = Theme.secondary
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)

        keyPillLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        keyPillLabel.stringValue = zoomBindingText
        keyPillLabel.alignment = .right
        addSubview(keyPillLabel)

        jumpButton.bezelStyle = .inline
        jumpButton.isBordered = false
        jumpButton.font = .systemFont(ofSize: 11.5, weight: .medium)
        jumpButton.contentTintColor = .linkColor
        jumpButton.attributedTitle = NSAttributedString(
            string: "前往修改 →",
            attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.linkColor]
        )
        jumpButton.target = self
        jumpButton.action = #selector(jumpPressed)
        addSubview(jumpButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func jumpPressed() { onJump?() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        iconView.frame = CGRect(x: 14, y: round((h - 18) * 0.5), width: 18, height: 18)
        let jumpW: CGFloat = 72
        jumpButton.frame = CGRect(x: w - 12 - jumpW, y: round((h - 22) * 0.5), width: jumpW, height: 22)
        let pillW: CGFloat = 104
        keyPillLabel.frame = CGRect(x: jumpButton.frame.minX - pillW - 8, y: round((h - 16) * 0.5), width: pillW, height: 16)
        let textW = max(60, keyPillLabel.frame.minX - 50)
        titleLabel.frame = CGRect(x: 42, y: 9, width: textW, height: 18)
        subtitleLabel.frame = CGRect(x: 42, y: 29, width: textW, height: 15)
    }
}

private final class ShortcutDetailDocumentView: Plane {
    var onLayoutSubviews: (() -> Void)?
    override func layout() {
        super.layout()
        onLayoutSubviews?()
    }
}

private final class ShortcutSplitViewController: NSSplitViewController {
    var onLayout: (() -> Void)?
    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onLayout?()
    }
}

/// Standalone, native macOS Shortcut Manager window initialized purely from `ShortcutStore`.
final class ShortcutSettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    private static let lastFilterKey = "Inkstone.Shortcuts.LastFilter"
    private static let sidebarSeparatorID = NSToolbarItem.Identifier("shortcutSidebarSeparator")
    private static let presetItemID = NSToolbarItem.Identifier("shortcutPreset")
    private static let searchItemID = NSToolbarItem.Identifier("shortcutSearch")
    private static let moreItemID = NSToolbarItem.Identifier("shortcutMore")

    let store: ShortcutStore
    private var storeObserver: UUID?

    private let splitController = ShortcutSplitViewController()
    private let sidebarSurface = VisualSurface(material: .sidebar, blendingMode: .withinWindow)
    let sidebarTitleLabel: NSTextField = {
        let label = Theme.label("键盘快捷键", 17, .semibold, color: Theme.text)
        if #available(macOS 26.0, *) { label.setAccessibilityRole(.headingRole) }
        return label
    }()
    private let sidebarScroll = NSScrollView()
    private let sidebarContent = Plane()
    private let sidebarDivider = Plane(Theme.line)
    private var sidebarRows: [SidebarFilterRow] = []

    private let detailHost = ShortcutDetailDocumentView(Theme.ink)
    private let detailScroll = NSScrollView()
    private let detailDoc = ShortcutDetailDocumentView(.clear)

    let presetPopUp = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 208, height: 26), pullsDown: false)
    let searchField = NSSearchField(frame: CGRect(x: 0, y: 0, width: 214, height: 26))
    private weak var searchToolbarItem: NSSearchToolbarItem?
    private(set) weak var moreToolbarItem: NSMenuToolbarItem?

    private(set) var selectedFilter: ShortcutSidebarFilter = .all
    private(set) var searchQuery: String = ""
    private(set) var visibleActions: [ShortcutAction] = []
    private weak var activeRecorder: ShortcutRecorderCapsule?
    private var activeFeedback: (action: ShortcutAction, feedback: RowFeedback)?
    private var rowViews: [ShortcutAction: ShortcutActionRowView] = [:]
    private var detailCards: [NSView] = []
    private var hasPositioned = false

    var isRecording: Bool { activeRecorder?.isRecording == true }

    init(store: ShortcutStore) {
        self.store = store
        selectedFilter = ShortcutSidebarFilter(storageKey: store.defaults.string(forKey: Self.lastFilterKey))

        let window = ShortcutSettingsWindow(
            contentRect: CGRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.minSize = CGSize(width: 680, height: 460)
        window.title = "键盘快捷键"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false

        super.init(window: window)
        window.ownerController = self
        window.delegate = self

        configureSplitLayout(for: window)
        configureToolbar(for: window)

        storeObserver = store.addObserver { [weak self] in
            self?.syncAll()
        }
        syncAll()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let storeObserver { store.removeObserver(storeObserver) }
        stopRecording()
    }

    // MARK: - Public Presentation & Programmatic Controls

    func show(anchorWindow: NSWindow? = nil) {
        guard let window else { return }
        syncAll()
        if !hasPositioned {
            if let anchor = anchorWindow ?? NSApp.mainWindow ?? NSApp.keyWindow {
                let af = anchor.frame
                let sz = window.frame.size
                window.setFrameOrigin(CGPoint(x: round(af.midX - sz.width * 0.5), y: round(af.midY - sz.height * 0.5)))
            } else {
                window.center()
            }
            hasPositioned = true
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.layoutIfNeeded()
        layoutSidebar()
        layoutDetailCards()
    }

    func recorder(for action: ShortcutAction) -> ShortcutRecorderCapsule? {
        rowViews[action]?.recorder
    }

    func simulateRecord(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        handleRecorded(binding, for: action)
    }

    func focusSearch() {
        searchToolbarItem?.beginSearchInteraction()
        window?.makeFirstResponder(searchField)
    }

    func selectFilter(_ filter: ShortcutSidebarFilter) {
        stopRecording()
        activeFeedback = nil
        selectedFilter = filter
        store.defaults.set(filter.storageKey, forKey: Self.lastFilterKey)
        rebuildDetail()
        updateSidebarSelection()
        detailScroll.contentView.scroll(to: .zero)
        detailScroll.reflectScrolledClipView(detailScroll.contentView)
    }

    func applySearch(_ query: String) {
        stopRecording()
        searchQuery = query
        if searchField.stringValue != query {
            searchField.stringValue = query
        }
        updateSidebarSelection()
        rebuildDetail()
    }

    func selectPreset(_ preset: ShortcutPresetID, skipConfirmation: Bool = false) {
        stopRecording()
        activeFeedback = nil
        if !skipConfirmation && store.hasCustomOverrides && preset != store.activePreset, let window, window.isVisible {
            let alert = NSAlert()
            alert.messageText = "切换至「\(preset.title)」？"
            alert.informativeText = "当前方案包含 \(store.customOverrideCount) 项自定义快捷键，切换预设将清除这些自定义修改。"
            alert.addButton(withTitle: "切换方案")
            alert.addButton(withTitle: "取消")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                if response == .alertFirstButtonReturn {
                    self.store.applyPreset(preset, clearOverrides: true)
                } else {
                    self.syncPresetPopUp()
                }
            }
            return
        }
        store.applyPreset(preset, clearOverrides: true)
    }

    func stopRecording() {
        activeRecorder?.stopRecording(notify: false)
        activeRecorder = nil
    }

    // MARK: - Toolbar Setup

    private func configureToolbar(for window: NSWindow) {
        presetPopUp.controlSize = .regular
        presetPopUp.font = .systemFont(ofSize: 12.5, weight: .medium)
        presetPopUp.target = self
        presetPopUp.action = #selector(presetPopUpChanged(_:))
        presetPopUp.setAccessibilityLabel("快捷键预设方案")

        searchField.placeholderString = "搜索命令、英文或按键…"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel("搜索快捷键")

        let toolbar = NSToolbar(identifier: "InkstoneShortcutSettingsToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
    }

    private func makeMoreMenu() -> NSMenu {
        let moreMenu = NSMenu(title: "更多快捷键操作")
        let exportItem = NSMenuItem(title: "导出快捷键方案…", action: #selector(exportScheme), keyEquivalent: "")
        exportItem.target = self
        moreMenu.addItem(exportItem)
        let importItem = NSMenuItem(title: "导入快捷键方案…", action: #selector(importScheme), keyEquivalent: "")
        importItem.target = self
        moreMenu.addItem(importItem)
        moreMenu.addItem(.separator())
        let resetItem = NSMenuItem(title: "恢复当前方案默认设置…", action: #selector(resetAllScheme), keyEquivalent: "")
        resetItem.target = self
        moreMenu.addItem(resetItem)
        return moreMenu
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarSeparatorID, Self.presetItemID, .flexibleSpace, Self.searchItemID, Self.moreItemID]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarSeparatorID, Self.presetItemID, .flexibleSpace, Self.searchItemID, Self.moreItemID]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch id {
        case Self.sidebarSeparatorID:
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: splitController.splitView, dividerIndex: 0)
        case Self.presetItemID:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "预设方案"
            item.paletteLabel = "预设方案"
            item.view = presetPopUp
            return item
        case Self.searchItemID:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = "搜索"
            item.paletteLabel = "搜索"
            item.toolTip = "搜索快捷键 ⌘F"
            item.searchField = searchField
            item.preferredWidthForSearchField = 224
            item.resignsFirstResponderWithCancel = true
            if flag { searchToolbarItem = item }
            return item
        case Self.moreItemID:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "更多操作"
            item.paletteLabel = "更多操作"
            item.toolTip = "导入、导出或恢复默认快捷键"
            item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多快捷键操作")
            item.isBordered = true
            item.showsIndicator = false
            item.menu = makeMoreMenu()
            if flag { moreToolbarItem = item }
            return item
        default:
            return nil
        }
    }

    // MARK: - Split Layout

    private func configureSplitLayout(for window: NSWindow) {
        let contentBounds = window.contentRect(forFrameRect: window.frame)
        sidebarSurface.frame = CGRect(x: 0, y: 0, width: 196, height: contentBounds.height)
        detailHost.frame = CGRect(x: 0, y: 0, width: max(320, contentBounds.width - 196), height: contentBounds.height)

        sidebarSurface.addSubview(sidebarTitleLabel)
        sidebarScroll.drawsBackground = false
        sidebarScroll.borderType = .noBorder
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.scrollerStyle = .overlay
        sidebarScroll.documentView = sidebarContent
        sidebarSurface.addSubview(sidebarScroll)

        detailScroll.drawsBackground = false
        detailScroll.borderType = .noBorder
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.scrollerStyle = .overlay
        detailScroll.documentView = detailDoc
        detailHost.addSubview(detailScroll)

        let sidebarVC = NSViewController()
        sidebarVC.view = sidebarSurface
        let sidebarItem = NSSplitViewItem(viewController: sidebarVC)
        sidebarItem.minimumThickness = 176
        sidebarItem.maximumThickness = 236
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        sidebarItem.canCollapse = false
        sidebarItem.canCollapseFromWindowResize = false

        let detailVC = NSViewController()
        detailVC.view = detailHost
        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.holdingPriority = .defaultLow
        detailItem.allowsFullHeightLayout = true
        detailItem.titlebarSeparatorStyle = .none
        detailItem.canCollapse = false
        detailItem.canCollapseFromWindowResize = false

        splitController.splitView.isVertical = true
        splitController.splitView.dividerStyle = .thin
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(detailItem)
        splitController.onLayout = { [weak self] in
            self?.layoutSidebar()
            self?.layoutDetailCards()
        }
        window.contentViewController = splitController
        splitController.splitView.setPosition(196, ofDividerAt: 0)

        buildSidebarRows()
        detailHost.onLayoutSubviews = { [weak self] in
            self?.layoutDetailCards()
        }
        detailDoc.onLayoutSubviews = { [weak self] in
            self?.layoutDetailCards()
        }
    }

    private func buildSidebarRows() {
        sidebarContent.subviews.forEach { $0.removeFromSuperview() }
        sidebarRows.removeAll()

        let filters: [ShortcutSidebarFilter] = [
            .all, .customized, .conflicts,
        ] + ShortcutCategory.allCases.map { .category($0) }

        for filter in filters {
            let row = SidebarFilterRow(filter: filter)
            row.onSelect = { [weak self] in self?.selectFilter(filter) }
            sidebarContent.addSubview(row)
            sidebarRows.append(row)
        }
        sidebarContent.addSubview(sidebarDivider)
    }

    private func layoutSidebar() {
        let topInset = max(52, window.map { max(0, sidebarSurface.convert($0.contentLayoutRect, from: nil).minY) } ?? 52)
        let lightsBottom = window?.standardWindowButton(.closeButton).map {
            sidebarSurface.convert($0.bounds, from: $0).maxY
        }
        let w = sidebarSurface.bounds.width
        let h = sidebarSurface.bounds.height
        let titleH: CGFloat = 22
        let titleY = round(max(lightsBottom.map { $0 + 18 } ?? 52, topInset + 14))
        sidebarTitleLabel.frame = CGRect(x: 18, y: titleY, width: max(40, w - 32), height: titleH)

        let scrollTop = titleY + titleH + 10
        sidebarScroll.frame = CGRect(x: 0, y: scrollTop, width: w, height: max(40, h - scrollTop))

        var y: CGFloat = 4
        for (idx, row) in sidebarRows.enumerated() {
            if idx == 3 {
                sidebarDivider.frame = CGRect(x: 16, y: y + 5, width: max(10, w - 32), height: 1)
                y += 12
            }
            if row.isHidden { continue }
            row.frame = CGRect(x: 0, y: y, width: w, height: 30)
            y += 32
        }
        sidebarContent.frame = CGRect(x: 0, y: 0, width: w, height: max(sidebarScroll.bounds.height, y + 12))
    }

    // MARK: - Sync & Detail Building

    private func syncAll() {
        syncPresetPopUp()
        updateSidebarSelection()
        rebuildDetail()
    }

    private func syncPresetPopUp() {
        presetPopUp.removeAllItems()
        for preset in ShortcutPresetID.allCases {
            let suffix = (preset == store.activePreset && store.hasCustomOverrides) ? " · 已自定义" : ""
            presetPopUp.addItem(withTitle: "方案：\(preset.title)\(suffix)")
            presetPopUp.lastItem?.representedObject = preset.rawValue
        }
        if let idx = ShortcutPresetID.allCases.firstIndex(of: store.activePreset) {
            presetPopUp.selectItem(at: idx)
        }
        presetPopUp.toolTip = store.activePreset.summary
    }

    private func updateSidebarSelection() {
        let conflictSet = store.conflictingActionsSet()
        let customCount = store.customOverrideCount
        if selectedFilter == .conflicts && conflictSet.isEmpty {
            selectedFilter = .all
            store.defaults.set(selectedFilter.storageKey, forKey: Self.lastFilterKey)
        }

        for row in sidebarRows {
            row.isSelectedRow = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && row.filter == selectedFilter
            switch row.filter {
            case .all:
                row.countText = "\(ShortcutAction.allCases.count)"
                row.isHidden = false
            case .customized:
                row.countText = "\(customCount)"
                row.isHidden = false
            case .conflicts:
                row.countText = "\(conflictSet.count)"
                row.isWarningTint = true
                row.isHidden = conflictSet.isEmpty
            case .category(let cat):
                let count = ShortcutAction.allCases.filter { $0.category == cat }.count
                row.countText = "\(count)"
                row.isHidden = false
            }
        }
        layoutSidebar()
    }

    private func rebuildDetail() {
        stopRecording()
        detailDoc.subviews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        detailCards.removeAll()

        let isSearching = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let actions: [ShortcutAction]
        if isSearching {
            actions = store.actions(matching: searchQuery)
        } else {
            switch selectedFilter {
            case .all:
                actions = ShortcutAction.allCases
            case .customized:
                actions = store.actions(matching: "", customizedOnly: true)
            case .conflicts:
                actions = store.actions(matching: "", conflictsOnly: true)
            case .category(let cat):
                actions = store.actions(matching: "", category: cat)
            }
        }
        visibleActions = actions

        // Header block
        let header = Plane(.clear)
        let titleText = isSearching ? "搜索结果" : selectedFilter.title
        let titleLbl = Theme.label(titleText, 17, .semibold, color: Theme.text)
        let subtitleText: String
        if isSearching {
            subtitleText = "搜索「\(searchQuery)」· 找到 \(actions.count) 项匹配命令"
        } else {
            switch selectedFilter {
            case .all: subtitleText = "\(store.activePreset.title)：\(store.activePreset.summary)"
            case .customized: subtitleText = "当前方案下已修改的快捷键与画布手势"
            case .conflicts: subtitleText = "以下快捷键存在重复分配，点击任意胶囊重新录制或替换"
            case .category(let cat): subtitleText = cat.subtitle
            }
        }
        let subLbl = Theme.label(subtitleText, 11.5, .regular, color: Theme.secondary)
        subLbl.maximumNumberOfLines = 2
        subLbl.lineBreakMode = .byWordWrapping
        subLbl.cell?.wraps = true
        header.addSubview(titleLbl)
        header.addSubview(subLbl)
        header.identifier = NSUserInterfaceItemIdentifier("header")
        detailDoc.addSubview(header)
        detailCards.append(header)

        // Gesture & digit behavior toggles card
        if !isSearching && (selectedFilter == .category(.canvasGestures) || selectedFilter == .all) {
            let optionsCard = buildBehaviorTogglesCard()
            detailDoc.addSubview(optionsCard)
            detailCards.append(optionsCard)
        }

        if actions.isEmpty {
            let emptyCard = buildEmptyStateCard(isSearching: isSearching)
            detailDoc.addSubview(emptyCard)
            detailCards.append(emptyCard)
            layoutDetailCards()
            return
        }

        // Group actions by category in canonical order
        let showSectionHeaders: Bool
        if isSearching {
            showSectionHeaders = true
        } else if case .category = selectedFilter {
            showSectionHeaders = false
        } else {
            showSectionHeaders = true
        }

        for cat in ShortcutCategory.allCases {
            let group = actions.filter { $0.category == cat }
            guard !group.isEmpty else { continue }
            if showSectionHeaders {
                let secHeader = Theme.label(cat.title, 11.5, .semibold, color: Theme.secondary)
                secHeader.identifier = NSUserInterfaceItemIdentifier("sectionHeader")
                detailDoc.addSubview(secHeader)
                detailCards.append(secHeader)
            }

            let card = ShortcutCardView(Theme.card)
            card.identifier = NSUserInterfaceItemIdentifier("actionCard")
            for (idx, action) in group.enumerated() {
                if idx > 0 {
                    let sep = Plane(Theme.line)
                    sep.identifier = NSUserInterfaceItemIdentifier("separator")
                    card.addSubview(sep)
                }
                let row = makeActionRow(for: action)
                rowViews[action] = row
                card.addSubview(row)
            }

            if !isSearching && cat == .canvasGestures {
                let sep = Plane(Theme.line)
                sep.identifier = NSUserInterfaceItemIdentifier("separator")
                card.addSubview(sep)
                let zoomKey = store.displayString(for: .toolZoom) ?? "未设置"
                let linked = LinkedZoomInfoRowView(zoomBindingText: zoomKey == "未设置" ? "未设置" : "\(zoomKey) + 拖动")
                linked.onJump = { [weak self] in
                    self?.selectFilter(.category(.tools))
                    self?.scrollToAction(.toolZoom)
                }
                card.addSubview(linked)
            }

            detailDoc.addSubview(card)
            detailCards.append(card)
        }

        layoutDetailCards()
    }

    private func buildBehaviorTogglesCard() -> NSView {
        let card = ShortcutCardView(Theme.card)
        card.identifier = NSUserInterfaceItemIdentifier("behaviorCard")

        let hardnessToggle = NSButton(
            checkboxWithTitle: "拖动调整笔尖时，上下拖动同时调节笔刷硬度（自动锁定方向，防误触）",
            target: self, action: #selector(toggleHardnessDrag(_:))
        )
        hardnessToggle.state = store.resizeGestureAdjustsHardness ? .on : .off
        hardnessToggle.font = .systemFont(ofSize: 12.5, weight: .regular)
        card.addSubview(hardnessToggle)

        let sep = Plane(Theme.line)
        sep.identifier = NSUserInterfaceItemIdentifier("separator")
        card.addSubview(sep)

        let digitToggle = NSButton(
            checkboxWithTitle: "数字键 0–9 快速设置当前工具不透明度（10%–100%）",
            target: self, action: #selector(toggleDigitOpacity(_:))
        )
        digitToggle.state = store.digitKeysSetOpacity ? .on : .off
        digitToggle.font = .systemFont(ofSize: 12.5, weight: .regular)
        card.addSubview(digitToggle)

        return card
    }

    private func buildEmptyStateCard(isSearching: Bool) -> NSView {
        let card = ShortcutCardView(Theme.card)
        card.identifier = NSUserInterfaceItemIdentifier("emptyCard")

        let icon = NSImageView()
        icon.image = symbol(isSearching ? "magnifyingglass" : "checkmark.circle", 24, weight: .regular)
        icon.contentTintColor = Theme.secondary
        card.addSubview(icon)

        let title = Theme.label(isSearching ? "未找到匹配的快捷键" : "当前方案没有自定义修改", 13.5, .semibold, color: Theme.text)
        title.alignment = .center
        card.addSubview(title)

        let sub = Theme.label(
            isSearching ? "试试搜索工具名称、英文关键词或按键（如「画笔」「eraser」「⌃⌥」）" : "点击任意快捷键胶囊即可开始自定义",
            11.5, .regular, color: Theme.secondary
        )
        sub.alignment = .center
        card.addSubview(sub)

        if isSearching {
            let clearBtn = NSButton(title: "清除搜索", target: self, action: #selector(clearSearchPressed))
            clearBtn.bezelStyle = .push
            clearBtn.controlSize = .small
            card.addSubview(clearBtn)
        }
        return card
    }

    private func makeActionRow(for action: ShortcutAction) -> ShortcutActionRowView {
        let row = ShortcutActionRowView(action: action, binding: store.binding(for: action))
        row.isCustomized = store.isCustomized(action)
        row.conflictNames = store.conflictingPartners(for: action).map(\.title)
        if let active = activeFeedback, active.action == action {
            let swappable: Bool
            if case .conflict(let b, let partners) = active.feedback, partners.count == 1 {
                swappable = store.canSwap(assigning: b, to: action, with: partners[0])
            } else {
                swappable = false
            }
            row.setFeedback(active.feedback, canSwap: swappable)
        }

        row.recorder.onBeginRecording = { [weak self, weak row] capsule in
            guard let self else { return }
            if self.activeRecorder !== capsule {
                self.activeRecorder?.stopRecording(notify: false)
            }
            self.activeRecorder = capsule
            if self.activeFeedback?.action == action {
                self.activeFeedback = nil
                row?.setFeedback(nil)
                self.layoutDetailCards()
            }
        }
        row.recorder.onEndRecording = { [weak self] capsule in
            if self?.activeRecorder === capsule { self?.activeRecorder = nil }
        }
        row.recorder.onRecord = { [weak self] recorded in
            self?.handleRecorded(recorded, for: action)
        }
        row.onReset = { [weak self] in
            self?.activeFeedback = nil
            self?.store.reset(action)
        }
        row.onReplaceConflict = { [weak self] binding in
            self?.activeFeedback = nil
            self?.store.replaceConflicts(assigning: binding, to: action)
        }
        row.onSwapConflict = { [weak self] binding, partner in
            self?.activeFeedback = nil
            _ = self?.store.swapBinding(assigning: binding, to: action, with: partner)
        }
        row.onDismissFeedback = { [weak self, weak row] in
            self?.activeFeedback = nil
            row?.setFeedback(nil)
            self?.layoutDetailCards()
        }
        return row
    }

    private func handleRecorded(_ binding: ShortcutBinding?, for action: ShortcutAction) {
        let result = store.assign(binding, to: action)
        switch result {
        case .assigned:
            activeFeedback = nil
        case .rejected(let reason):
            activeFeedback = (action, .rejected(reason))
            if let row = rowViews[action] {
                row.setFeedback(.rejected(reason))
                layoutDetailCards()
            }
        case .conflict(let partners):
            guard let binding else { return }
            let fb: RowFeedback = .conflict(binding: binding, partners: partners)
            activeFeedback = (action, fb)
            if let row = rowViews[action] {
                let swappable = partners.count == 1 && store.canSwap(assigning: binding, to: action, with: partners[0])
                row.setFeedback(fb, canSwap: swappable)
                layoutDetailCards()
            }
        }
    }

    private func scrollToAction(_ action: ShortcutAction) {
        guard let row = rowViews[action] else { return }
        let target = detailDoc.convert(row.bounds, from: row)
        detailDoc.scrollToVisible(target.insetBy(dx: 0, dy: -20))
    }

    private func layoutDetailCards() {
        let topInset = max(52, window.map { max(0, detailHost.convert($0.contentLayoutRect, from: nil).minY) } ?? 52)
        let hostW = detailHost.bounds.width
        let hostH = detailHost.bounds.height
        detailScroll.frame = CGRect(x: 0, y: topInset, width: hostW, height: max(60, hostH - topInset))

        let pad: CGFloat = 20
        let contentW = max(320, hostW - pad * 2)
        var y: CGFloat = 14

        for view in detailCards {
            let id = view.identifier?.rawValue ?? ""
            switch id {
            case "header":
                let subviews = view.subviews
                let titleH: CGFloat = 22
                let subH: CGFloat
                if subviews.count >= 2, let sub = subviews[1] as? NSTextField {
                    subviews[0].frame = CGRect(x: 0, y: 0, width: contentW, height: titleH)
                    let fit = sub.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: contentW, height: 80)).height ?? 16
                    subH = ceil(max(16, fit))
                    sub.frame = CGRect(x: 0, y: titleH + 4, width: contentW, height: subH)
                } else {
                    subH = 0
                }
                let totalH = titleH + 4 + subH
                view.frame = CGRect(x: pad, y: y, width: contentW, height: totalH)
                y += totalH + 14

            case "sectionHeader":
                view.frame = CGRect(x: pad + 4, y: y + 4, width: contentW - 8, height: 16)
                y += 24

            case "behaviorCard":
                let subviews = view.subviews
                let rowH: CGFloat = 34
                var cy: CGFloat = 4
                for sub in subviews {
                    if sub.identifier?.rawValue == "separator" {
                        sub.frame = CGRect(x: 14, y: cy, width: contentW - 28, height: 1)
                        cy += 1
                    } else {
                        sub.frame = CGRect(x: 14, y: cy, width: contentW - 28, height: rowH)
                        cy += rowH
                    }
                }
                cy += 4
                view.frame = CGRect(x: pad, y: y, width: contentW, height: cy)
                y += cy + 16

            case "emptyCard":
                let cardH: CGFloat = 136
                view.frame = CGRect(x: pad, y: y, width: contentW, height: cardH)
                let subs = view.subviews
                if subs.count >= 3 {
                    subs[0].frame = CGRect(x: round((contentW - 28) * 0.5), y: 22, width: 28, height: 28)
                    subs[1].frame = CGRect(x: 16, y: 56, width: contentW - 32, height: 20)
                    subs[2].frame = CGRect(x: 16, y: 78, width: contentW - 32, height: 18)
                }
                if subs.count >= 4 {
                    let bw: CGFloat = 88
                    subs[3].frame = CGRect(x: round((contentW - bw) * 0.5), y: 102, width: bw, height: 22)
                }
                y += cardH + 16

            case "actionCard":
                var cy: CGFloat = 0
                for sub in view.subviews {
                    if sub.identifier?.rawValue == "separator" {
                        sub.frame = CGRect(x: 42, y: cy, width: contentW - 54, height: 1)
                        cy += 1
                    } else if let row = sub as? ShortcutActionRowView {
                        let rh = row.preferredHeight
                        row.frame = CGRect(x: 0, y: cy, width: contentW, height: rh)
                        cy += rh
                    } else if sub is LinkedZoomInfoRowView {
                        let rh: CGFloat = 54
                        sub.frame = CGRect(x: 0, y: cy, width: contentW, height: rh)
                        cy += rh
                    }
                }
                view.frame = CGRect(x: pad, y: y, width: contentW, height: cy)
                y += cy + 16

            default:
                break
            }
        }

        let minH = detailScroll.bounds.height
        let targetSize = CGSize(width: hostW, height: max(minH, y + 16))
        if detailDoc.frame.size != targetSize {
            detailDoc.frame = CGRect(origin: .zero, size: targetSize)
        }
    }

    // MARK: - Actions & Delegates

    @objc private func presetPopUpChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let preset = ShortcutPresetID(rawValue: raw)
        else { return }
        selectPreset(preset)
    }

    @objc private func toggleHardnessDrag(_ sender: NSButton) {
        store.resizeGestureAdjustsHardness = sender.state == .on
    }

    @objc private func toggleDigitOpacity(_ sender: NSButton) {
        store.digitKeysSetOpacity = sender.state == .on
    }

    @objc private func clearSearchPressed() {
        applySearch("")
    }

    @objc private func exportScheme() {
        stopRecording()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "InkStone-Shortcuts.json"
        panel.title = "导出快捷键方案"
        let runSave: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let data = try self.store.exportJSON()
                try data.write(to: url, options: .atomic)
            } catch {
                self.presentErrorAlert(error)
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: runSave)
        } else {
            runSave(panel.runModal())
        }
    }

    @objc private func importScheme() {
        stopRecording()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = "导入快捷键方案"
        let runOpen: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                try self.store.importJSON(data)
            } catch {
                self.presentErrorAlert(error)
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: runOpen)
        } else {
            runOpen(panel.runModal())
        }
    }

    @objc private func resetAllScheme() {
        stopRecording()
        guard let window else {
            store.resetAllToActivePreset()
            return
        }
        let alert = NSAlert()
        alert.messageText = "恢复「\(store.activePreset.title)」默认设置？"
        alert.informativeText = "这将清除你对当前方案的所有快捷键与手势自定义修改。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn {
                self?.activeFeedback = nil
                self?.store.resetAllToActivePreset()
            }
        }
    }

    private func presentErrorAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        searchQuery = searchField.stringValue
        rebuildDetail()
        updateSidebarSelection()
    }

    func windowDidResize(_ notification: Notification) {
        layoutSidebar()
        layoutDetailCards()
    }

    func windowDidResignKey(_ notification: Notification) {
        stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
    }
}
