import AppKit

/// A native search field that expands in place from a compact button.
final class InlineSearchControl: NSView {
    private static let compactWidth: CGFloat = 34
    private static let controlHeight: CGFloat = 28

    let field = NSSearchField()
    let openButton = NSButton()
    var onOpen: (() -> Void)?
    var onCancel: (() -> Void)?
    var onClickOutside: (() -> Void)?
    /// An AppKit control that finishes its own mouse tracking before dismissing the search.
    weak var outsideClickTrackingView: NSView?
    private(set) var isExpanded = false
    private let expandedWidth: CGFloat
    private let placeholder: String
    private var widthTimer: Timer?
    private var interaction = 0
    private var clickMonitor: Any?
    private var keyObserver: NSObjectProtocol?
    private lazy var widthConstraint = widthAnchor.constraint(equalToConstant: Self.compactWidth)

    init(label: String, placeholder: String, expandedWidth: CGFloat = 184) {
        self.expandedWidth = max(Self.compactWidth, expandedWidth)
        self.placeholder = placeholder
        super.init(frame: CGRect(x: 0, y: 0, width: Self.compactWidth, height: Self.controlHeight))
        NSLayoutConstraint.activate([widthConstraint, heightAnchor.constraint(equalToConstant: Self.controlHeight)])

        openButton.image = symbol("magnifyingglass", 14, weight: .medium)
        openButton.imagePosition = .imageOnly
        openButton.bezelStyle = .push
        openButton.target = self
        openButton.action = #selector(openPressed)
        openButton.toolTip = "\(label) ⌘F"
        openButton.setAccessibilityLabel(label)

        field.placeholderString = placeholder
        field.setAccessibilityLabel(label)
        field.isHidden = true

        if #available(macOS 26.0, *) { openButton.borderShape = .circle }
        if #available(macOS 26.1, *) { field.borderShape = .capsule }

        addSubview(openButton)
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit {
        widthTimer?.invalidate()
        stopWatchingOutsideClicks()
    }

    override func layout() {
        super.layout()
        openButton.frame = CGRect(x: bounds.maxX - Self.compactWidth, y: bounds.minY,
                                  width: Self.compactWidth, height: bounds.height)
        field.frame = bounds
    }

    func beginSearch() {
        interaction += 1
        setExpanded(true, animated: true)
        watchOutsideClicks()
        if field.currentEditor() == nil { window?.makeFirstResponder(field) }
    }

    func endSearch(focusButton: Bool, animated: Bool) {
        guard isExpanded else { return }
        if window?.firstResponder === field.currentEditor(), field.currentEditor() != nil {
            window?.makeFirstResponder(nil)
        }
        stopWatchingOutsideClicks()
        let owner = window, responder = window?.firstResponder
        setExpanded(false, animated: animated) { [weak self, weak owner, weak responder] in
            guard focusButton, let self, let owner, self.window === owner,
                  owner.isKeyWindow, owner.firstResponder === responder else { return }
            owner.makeFirstResponder(self.openButton)
        }
    }

    private func setExpanded(_ expanded: Bool, animated: Bool, completion: (() -> Void)? = nil) {
        guard isExpanded != expanded else { return }
        widthTimer?.invalidate()
        widthTimer = nil
        let startWidth = widthConstraint.constant
        let width = expanded ? expandedWidth : Self.compactWidth
        isExpanded = expanded

        let finish = { [weak self] in
            guard let self else { return }
            self.setToolbarWidth(width)
            self.openButton.isHidden = expanded
            self.field.isHidden = !expanded
            self.field.placeholderString = self.placeholder
            self.superview?.needsLayout = true
            completion?()
        }
        guard animated, window != nil, startWidth != width,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finish()
            return
        }

        openButton.isHidden = true
        field.isHidden = false
        field.placeholderString = " "
        let start = CACurrentMediaTime(), duration = 0.18
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let progress = min(1, (CACurrentMediaTime() - start) / duration)
            if progress >= 1 {
                timer.invalidate()
                self.widthTimer = nil
                finish()
            } else {
                let eased = CGFloat(progress * progress * (3 - 2 * progress))
                self.setToolbarWidth(startWidth + (width - startWidth) * eased)
            }
        }
        widthTimer = timer
        // Pointer tracking completes before the next layout pass in the default run-loop mode.
        RunLoop.main.add(timer, forMode: .default)
    }

    private func setToolbarWidth(_ width: CGFloat) {
        guard widthConstraint.constant != width else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            widthConstraint.constant = width
            needsLayout = true
            window?.layoutIfNeeded()
            layoutSubtreeIfNeeded()
        }
    }

    private func watchOutsideClicks() {
        guard clickMonitor == nil, let window else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown, let tracking = self.outsideClickTrackingView,
               let window = event.window, window === tracking.window,
               let content = window.contentView,
               let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
               hit === tracking || hit.isDescendant(of: tracking) {
                return event
            }
            if event.window !== self.window || !self.field.bounds.contains(self.field.convert(event.locationInWindow, from: nil)) {
                self.dismissAfterOutsideInteraction()
            }
            return event
        }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                              object: window, queue: .main) { [weak self] _ in
            self?.dismissAfterOutsideInteraction()
        }
    }

    private func stopWatchingOutsideClicks() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        clickMonitor = nil
        keyObserver = nil
    }

    private func dismissAfterOutsideInteraction() {
        let activeInteraction = interaction
        // Give clicked cards and tracking controls their original click before changing their layout.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self, self.isExpanded, self.interaction == activeInteraction else { return }
            self.onClickOutside?()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isExpanded && event.keyCode == 53 && modifiers.isEmpty && !isHiddenOrHasHiddenAncestor,
           (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func openPressed() { onOpen?() }
}
