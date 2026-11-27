import AppKit

func verifyPanelCursor(_ gpu: GPU) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let suite = "inkstone.panel-cursor." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let studio = Studio(gpu, defaults: defaults)
    studio.show()
    app.activate(ignoringOtherApps: true)
    defer {
        studio.panels.hideForGallery()
        studio.window.orderOut(nil)
        defaults.removePersistentDomain(forName: suite)
    }

    let owner = studio.window!
    let deadline = Date(timeIntervalSinceNow: 1)
    while !owner.isKeyWindow && Date() < deadline {
        if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            app.sendEvent(event)
        }
    }
    try verifyPanelCursor(in: studio)
}

func verifyPanelCursor(in studio: Studio) throws {
    let owner = studio.window!
    guard owner.isKeyWindow else { throw InkError("光标测试窗口未取得焦点") }
    owner.layoutIfNeeded()
    studio.stage.fit()
    let input = studio.stage.input
    let document = studio.engine.doc.bounds
    let canvasPoint = input.convert(
        studio.stage.viewPoint(CGPoint(x: document.width * 0.18, y: document.height * 0.52)), to: nil)
    let overlap = input.convert(
        studio.stage.viewPoint(CGPoint(x: document.width * 0.73, y: document.height * 0.49)), to: nil)
    let center = owner.convertPoint(toScreen: overlap)
    studio.panels.detach(.color, frame: CGRect(x: center.x - 90, y: center.y - 90, width: 290, height: 380))
    defer { studio.panels.dock(.color) }
    guard let panel = studio.panels.windows[.color], panel.acceptsMouseMovedEvents,
          panel.frame.contains(center), let body = panel.contentView else {
        throw InkError("浮动颜色面板未覆盖测试位置或未接收鼠标移动")
    }

    func descendant<T: NSView>(in view: NSView, where matches: (T) -> Bool) -> T? {
        if let typed = view as? T, matches(typed) { return typed }
        for child in view.subviews {
            if let found = descendant(in: child, where: matches) { return found }
        }
        return nil
    }
    guard let field = descendant(in: body, where: { (field: NSTextField) in field.isEditable }),
          let dock = descendant(in: body, where: { (button: ActionButton) in button.toolTip?.contains("收回侧边栏") == true })
    else { throw InkError("颜色浮窗缺少输入或停靠按钮") }

    func move(_ window: NSWindow, to point: CGPoint) {
        let e = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        NSApp.sendEvent(e)
    }

    NSCursor.arrow.set()
    move(owner, to: canvasPoint)
    let brushCursor = NSCursor.current
    guard brushCursor !== NSCursor.arrow && brushCursor !== NSCursor.crosshair else { throw InkError("画布未显示画笔光标") }
    move(panel, to: dock.convert(dock.bounds.center, to: nil))
    guard NSCursor.current === NSCursor.arrow else { throw InkError("进入浮窗时未释放画笔光标") }
    move(owner, to: overlap)
    guard NSCursor.current === NSCursor.arrow else { throw InkError("被浮窗覆盖的画布抢占了光标") }
    move(owner, to: canvasPoint)
    guard NSCursor.current === brushCursor else { throw InkError("离开浮窗后画笔光标未恢复") }

    panel.makeKey()
    guard panel.isKeyWindow, panel.makeFirstResponder(field), field.currentEditor() != nil else {
        throw InkError("浮窗输入框未取得文本焦点")
    }
    NSCursor.iBeam.set()
    move(panel, to: field.convert(field.bounds.center, to: nil))
    guard NSCursor.current === NSCursor.iBeam else { throw InkError("浮窗文字光标被画布覆盖") }
    move(owner, to: canvasPoint)
    guard NSCursor.current === brushCursor, panel.isKeyWindow, field.currentEditor() != nil else {
        throw InkError("返回画布未恢复画笔光标，或改变了浮窗的编辑焦点")
    }
    print("PASS: floating palette hands off the brush cursor and preserves native text focus")
}
