import AppKit

func verifyWhatsNew() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    func settle(_ duration: TimeInterval = 0.08) {
        let until = Date(timeIntervalSinceNow: duration)
        while Date() < until {
            if let ev = app.nextEvent(
                matching: .any,
                until: Date(timeIntervalSinceNow: 0.003),
                inMode: .default,
                dequeue: true
            ) {
                app.sendEvent(ev)
            }
            app.updateWindows()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }

    func keyEvent(window: NSWindow, keyCode: UInt16, chars: String, mods: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for child in view.subviews {
            result.append(contentsOf: descendants(child, type))
        }
        return result
    }

    // 1. UserDefaults once-only gating (fresh install & upgrade) + immediate mark-seen
    let suite = "inkstone.whatsnew-test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    guard WhatsNewCatalog.currentVersion == "1.2.0",
          WhatsNewCatalog.chapters.count == 3
    else { throw InkError("WhatsNewCatalog 应为 1.2.0 且包含 3 个特性章节") }

    guard WhatsNewState.shouldPresent(defaults: defaults),
          WhatsNewState.lastSeenVersion(in: defaults) == nil
    else { throw InkError("全新安装首次启动应触发新特性窗口") }

    let controller = WhatsNewWindowController()
    controller.forceReduceMotionForTesting = true

    var shortcutSettingsOpenCount = 0
    let firstPresented = controller.presentIfNeeded(defaults: defaults) {
        shortcutSettingsOpenCount += 1
    }
    settle(0.05)

    guard firstPresented, controller.isVisible else {
        throw InkError("首次调用 presentIfNeeded 应弹出新特性窗口")
    }
    guard WhatsNewState.lastSeenVersion(in: defaults) == "1.2.0",
          !WhatsNewState.shouldPresent(defaults: defaults)
    else { throw InkError("弹出新特性窗口时应立即记录已读版本，防止重复打扰") }

    // Window geometry, version badge, and Reduce Motion instant state
    guard let window = controller.window else { throw InkError("新特性窗口未创建") }
    guard abs(window.contentLayoutRect.width - 820) < 2,
          abs(window.frame.size.width - 820) < 2,
          abs(window.frame.size.height - 540) < 2,
          window.alphaValue == 1.0,
          controller.versionBadgeText == "v1.2.0"
    else { throw InkError("新特性窗口尺寸、版本徽章或 Reduce Motion 即时显示状态不正确") }

    // 2. Subsequent launches must NOT re-present automatically
    window.close()
    settle(0.04)
    guard !controller.isVisible else { throw InkError("关闭新特性窗口后应不可见") }

    let secondPresented = controller.presentIfNeeded(defaults: defaults)
    guard !secondPresented, !controller.isVisible else {
        throw InkError("已看过 v1.2.0 新特性后不应再次自动弹出")
    }

    // Upgrade from older version (e.g. 1.1.5 -> 1.2.0) MUST trigger once
    defaults.set("1.1.5", forKey: WhatsNewState.lastSeenVersionKey)
    guard WhatsNewState.shouldPresent(defaults: defaults) else {
        throw InkError("从 1.1.5 升级到 1.2.0 应触发新特性窗口")
    }
    let upgradePresented = controller.presentIfNeeded(defaults: defaults) {
        shortcutSettingsOpenCount += 1
    }
    settle(0.05)
    guard upgradePresented, controller.isVisible,
          WhatsNewState.lastSeenVersion(in: defaults) == "1.2.0"
    else { throw InkError("升级触发新特性后应展示并更新已读版本") }

    // 3. Chapter switching: keyboard arrows, digit shortcuts 1/2/3, and clicking chapter controls
    guard controller.selectedIndex == 0,
          controller.headlineText == WhatsNewCatalog.chapters[0].stageHeadline,
          !controller.isChapterActionVisible
    else { throw InkError("初始应展示第 1 章节（透明色与笔刷橡皮）") }

    // Right arrow -> Ch. 2
    window.keyDown(with: keyEvent(window: window, keyCode: 124, chars: ""))
    settle(0.04)
    guard controller.selectedIndex == 1,
          controller.headlineText == WhatsNewCatalog.chapters[1].stageHeadline,
          controller.bodyText.contains("当前图层")
    else { throw InkError("右方向键应切换到第 2 章节（吸管单层取色）") }

    // Down arrow -> Ch. 3
    window.keyDown(with: keyEvent(window: window, keyCode: 125, chars: ""))
    settle(0.04)
    guard controller.selectedIndex == 2,
          controller.headlineText == WhatsNewCatalog.chapters[2].stageHeadline,
          controller.isChapterActionVisible
    else { throw InkError("下方向键应切换到第 3 章节并显示快捷键管理按钮") }

    // Clicking Ch. 3 CTA button invokes onOpenShortcutSettings
    guard let root = window.contentView,
          let shortcutCTA = descendants(root, NSButton.self).first(where: { $0.title == "打开快捷键管理…" })
    else { throw InkError("第 3 章节缺少「打开快捷键管理…」按钮") }
    shortcutCTA.performClick(nil)
    guard shortcutSettingsOpenCount == 1 else {
        throw InkError("点击「打开快捷键管理…」应触发快捷键设置回调")
    }

    // Digit key '1' -> Ch. 1, '3' -> Ch. 3, Up arrow -> Ch. 2
    window.keyDown(with: keyEvent(window: window, keyCode: 18, chars: "1"))
    guard controller.selectedIndex == 0 else { throw InkError("数字键 1 应跳转到第 1 章节") }
    window.keyDown(with: keyEvent(window: window, keyCode: 20, chars: "3"))
    guard controller.selectedIndex == 2 else { throw InkError("数字键 3 应跳转到第 3 章节") }
    window.keyDown(with: keyEvent(window: window, keyCode: 126, chars: ""))
    guard controller.selectedIndex == 1 else { throw InkError("上方向键应返回第 2 章节") }

    // Click chapter row 0 via accessibilityPress
    let radioButtons = descendants(root, NSControl.self).filter {
        $0.accessibilityRole() == .radioButton && ($0.accessibilityLabel() ?? "").contains("透明色与笔刷橡皮")
    }
    guard let firstRow = radioButtons.first else {
        throw InkError("左侧列表缺少带无障碍标签的第 1 章节控件")
    }
    _ = firstRow.accessibilityPerformPress()
    guard controller.selectedIndex == 0 else {
        throw InkError("点击或无障碍激活第 1 章节应切换过去")
    }

    // 4. Esc dismisses cleanly; replay mode resets to chapter 0 and re-opens
    controller.selectChapter(2, animated: false)
    guard controller.selectedIndex == 2 else { throw InkError("切换至第 3 章节失败") }
    window.keyDown(with: keyEvent(window: window, keyCode: 53, chars: "\u{1b}"))
    settle(0.04)
    guard !controller.isVisible else { throw InkError("按 Esc 应关闭新特性窗口") }

    // Replay with standard motion enabled
    controller.forceReduceMotionForTesting = false
    controller.show(replay: true) {
        shortcutSettingsOpenCount += 1
    }
    settle(0.32)
    guard controller.isVisible,
          controller.selectedIndex == 0,
          window.alphaValue > 0.9
    else { throw InkError("通过菜单重播应重置至第 1 章节并平滑显示") }

    // 5. Return dismisses via primary CTA
    window.keyDown(with: keyEvent(window: window, keyCode: 36, chars: "\r"))
    settle(0.04)
    guard !controller.isVisible else { throw InkError("按 Return 应触发「开始创作」并关闭窗口") }

    // 6. Media loader & CoreGraphics fallback integrity check (both Dark & Light appearances)
    for appearanceName in [NSAppearance.Name.darkAqua, .aqua] {
        guard let appearance = NSAppearance(named: appearanceName) else { continue }
        window.appearance = appearance
        for chapter in WhatsNewCatalog.chapters {
            controller.selectChapter(chapter.id.rawValue, animated: false)
            let loaded = WhatsNewMediaLoader.loadScreenshot(named: chapter.screenshotBaseName, appearance: appearance)
            if let loaded {
                guard loaded.size.width > 0 && loaded.size.height > 0 else {
                    throw InkError("打包的新特性截图 \(chapter.screenshotBaseName) 尺寸无效")
                }
                guard controller.currentStageUsesBundledScreenshot else {
                    throw InkError("存在打包截图时舞台应使用真实截图")
                }
            } else {
                guard !controller.currentStageUsesBundledScreenshot else {
                    throw InkError("未提供打包截图时舞台应回退至矢量工作室预览")
                }
            }
        }
    }

    // Render offscreen snapshot to verify fallback CoreGraphics drawing executes with zero errors
    controller.forceReduceMotionForTesting = true
    controller.show(replay: true)
    settle(0.04)
    if let contentView = window.contentView,
       let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds)
    {
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        guard rep.pixelsWide > 0 && rep.pixelsHigh > 0 else {
            throw InkError("新特性窗口离屏渲染失败")
        }
    }
    window.close()

    print("PASS: What's New v1.2.0 gating, navigation, Reduce Motion, CTA, and media fallback checks")
}
