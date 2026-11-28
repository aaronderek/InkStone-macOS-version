import Foundation
import Metal

private func pumpMainRunLoop(timeout: TimeInterval = 5, while condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while condition(), Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
    }
    return !condition()
}

private func recoveryPixel(_ engine: Engine, _ x: Int, _ y: Int) -> [Int] {
    engine.gpu.sync()
    guard let tile = engine.doc.layers[engine.doc.active]?.tiles[TileKey(x: x / tileSide, y: y / tileSide)] else {
        return [0, 0, 0, 0]
    }
    var pixel = [UInt8](repeating: 0, count: 4)
    tile.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
    return pixel.map(Int.init)
}

private func paintTestSpot(_ engine: Engine, x: Float, y: Float, hex: Int, radius: Float = 10) {
    var settings = BrushSettings()
    settings.color = InkColor(hex: hex)
    settings.brush = .hard
    settings.opacity = 1
    settings.pigment = false
    _ = engine.beginStroke(settings, .brush)
    engine.paint([Dab(shape: V4(x, y, radius, 1), dynamics: V4(0, 1, 1, 1))])
    engine.endStroke()
}

@discardableResult
func runRecoveryVerification(_ gpu: GPU) throws -> Int {
    var checks = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw InkError(message) }
        checks += 1
    }

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-recovery-tests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        gpu.clearInjectedCommandFailures()
        gpu.clearLastCommandFailure()
        try? FileManager.default.removeItem(at: root)
    }

    // 1. Snapshot A succeeds -> snapshot B fails mid-way -> reopen recovers A without touching original file.
    do {
        let recoveryDir = root.appendingPathComponent("case1-recovery", isDirectory: true)
        let originalURL = root.appendingPathComponent("original.inkstone")

        let seedEngine = Engine(gpu, width: 128, height: 128)
        seedEngine.replace(.blank(128, 128, paper: false))
        paintTestSpot(seedEngine, x: 20, y: 20, hex: 0x22aa44)
        try PaintingFile.save(seedEngine.doc, gpu, to: originalURL)
        let originalBytes = try Data(contentsOf: originalURL)

        let defaults = UserDefaults(suiteName: "inkstone.recovery.case1." + UUID().uuidString)!
        let store = RecoveryStore(directory: recoveryDir)
        let studio = Studio(gpu, defaults: defaults, recoveryStore: store)
        var failureNotices: [String] = []
        store.onFailure = { failureNotices.append($0) }

        let loaded = try PaintingFile.load(originalURL, gpu)
        studio.libraryProjectID = nil
        studio.projectURL = originalURL
        studio.sourceName = nil
        studio.engine.replace(loaded, saved: true)
        store.activateDocument(studio.currentRecoveryDescriptor)

        // Stroke A -> Snapshot A succeeds.
        paintTestSpot(studio.engine, x: 52, y: 20, hex: 0xee3322)
        try check(studio.engine.edited, "绘制快照 A 笔迹后文档应为脏状态")
        try check(studio.captureRecoveryIfNeeded(), "脏文档应触发快照 A 写入")
        try check(pumpMainRunLoop { store.isWriting }, "快照 A 后台写入超时")
        let afterA = store.availableRecoveries()
        try check(afterA.count == 1, "快照 A 应生成 1 份有效恢复记录")
        let snapshotAFile = afterA[0].snapshotFileName

        // Stroke B -> Snapshot B fails mid-way after writing partial garbage to its temp target.
        paintTestSpot(studio.engine, x: 96, y: 20, hex: 0x2255ee)
        store.writer = { _, _, targetURL in
            try Data("PARTIAL-CORRUPT".utf8).write(to: targetURL)
            throw InkError("模拟写入快照 B 中途失败")
        }
        try check(studio.captureRecoveryIfNeeded(), "修订变化后应尝试写入快照 B")
        try check(pumpMainRunLoop { store.isWriting }, "快照 B 失败回调超时")
        try check(!failureNotices.isEmpty, "快照 B 失败应向主线程报告可操作提示")

        let originalAfterFailure = try Data(contentsOf: originalURL)
        try check(originalAfterFailure == originalBytes, "自动恢复及失败过程绝不能改动原文件")

        // Simulate relaunch with a fresh RecoveryStore + Studio.
        let relaunchStore = RecoveryStore(directory: recoveryDir)
        let pending = relaunchStore.availableRecoveries()
        try check(pending.count == 1 && pending[0].snapshotFileName == snapshotAFile,
                  "重开后应保留上一个有效快照 A，且不残留损坏的快照 B")

        let relaunchStudio = Studio(gpu, defaults: defaults, recoveryStore: relaunchStore)
        try relaunchStudio.restoreRecovery(pending[0])
        try check(relaunchStudio.engine.edited, "恢复后的画稿应保持未保存状态以避免覆盖原稿")
        try check(relaunchStudio.projectURL?.standardizedFileURL == originalURL.standardizedFileURL,
                  "恢复后应保留原文件路径关联")
        let green = recoveryPixel(relaunchStudio.engine, 20, 20)
        let red = recoveryPixel(relaunchStudio.engine, 52, 20)
        let blue = recoveryPixel(relaunchStudio.engine, 96, 20)
        try check(green[1] > 150 && red[0] > 200 && blue[3] == 0,
                  "恢复内容应为原稿+快照 A，不包含失败的快照 B，实际=(\(green), \(red), \(blue))")
        try check((try Data(contentsOf: originalURL)) == originalBytes,
                  "恢复画稿后原文件字节仍保持不变")

        relaunchStore.discard(pending[0])
        try check(relaunchStore.availableRecoveries().isEmpty, "放弃恢复应清理快照和清单")
        try check((try Data(contentsOf: originalURL)) == originalBytes, "放弃恢复不得删除或修改原文件")
    }

    // 2. Document switch drops stale async completion.
    do {
        let recoveryDir = root.appendingPathComponent("case2-recovery", isDirectory: true)
        let enteredWrite = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)

        let store = RecoveryStore(directory: recoveryDir)
        store.writer = { painting, gpu, url in
            enteredWrite.signal()
            _ = releaseWrite.wait(timeout: .now() + 5)
            try PaintingFile.save(painting, gpu, to: url)
        }

        let defaults = UserDefaults(suiteName: "inkstone.recovery.case2." + UUID().uuidString)!
        let studio = Studio(gpu, defaults: defaults, recoveryStore: store)
        let docA = RecoveryDocumentDescriptor.untitled(id: UUID(), title: "画稿 A")
        studio.engine.replace(.blank(96, 96, paper: false), saved: true)
        store.activateDocument(docA)
        paintTestSpot(studio.engine, x: 24, y: 24, hex: 0xff2244)

        try check(
            store.captureIfNeeded(painting: studio.engine.doc, descriptor: docA, gpu: gpu, isDirty: true, canCapture: true),
            "画稿 A 应启动异步快照写入"
        )
        try check(enteredWrite.wait(timeout: .now() + 5) == .success, "后台写入线程应已开始执行画稿 A 快照")

        // Switch to Document B while Document A's async snapshot is still running.
        let docB = RecoveryDocumentDescriptor.untitled(id: UUID(), title: "画稿 B")
        studio.engine.replace(.blank(96, 96, paper: false), saved: true)
        store.activateDocument(docB)

        // Let the stale Document A write finish now.
        releaseWrite.signal()
        try check(pumpMainRunLoop { store.isWriting }, "过期异步任务收尾超时")

        try check(store.activeDocumentKey == docB.documentKey, "切换后活动文档键应为画稿 B")
        try check(store.activeRecord == nil, "画稿 A 的过期任务不得成为画稿 B 的恢复记录")
        try check(store.availableRecoveries().isEmpty, "画稿 A 的过期快照文件应在完成时被清理")
        let filesInDir = (try? FileManager.default.contentsOfDirectory(atPath: recoveryDir.path)) ?? []
        try check(filesInDir.isEmpty, "恢复目录不应残留过期画稿 A 的快照文件，实际=\(filesInDir)")

        // Subsequent capture for Document B works normally.
        store.writer = { try PaintingFile.save($0, $1, to: $2) }
        paintTestSpot(studio.engine, x: 64, y: 64, hex: 0x33cc99)
        try check(
            store.captureIfNeeded(painting: studio.engine.doc, descriptor: docB, gpu: gpu, isDirty: true, canCapture: true),
            "切换到画稿 B 后应可正常写入新快照"
        )
        try check(pumpMainRunLoop { store.isWriting }, "画稿 B 快照写入超时")
        let pendingB = store.availableRecoveries()
        try check(pendingB.count == 1 && pendingB[0].documentKey == docB.documentKey,
                  "画稿 B 快照应归属画稿 B")
    }

    // 3. Clean save or undo-to-clean clears recovery snapshot.
    do {
        let recoveryDir = root.appendingPathComponent("case3-recovery", isDirectory: true)
        let libDir = root.appendingPathComponent("case3-library", isDirectory: true)
        let library = ProjectLibrary(directory: libDir)
        let project = try library.createProject(title: "托管作品", painting: .blank(96, 96, paper: false), gpu: gpu)

        let defaults = UserDefaults(suiteName: "inkstone.recovery.case3." + UUID().uuidString)!
        let store = RecoveryStore(directory: recoveryDir)
        let studio = Studio(gpu, defaults: defaults, recoveryStore: store)
        studio.library = library
        studio.engine.onState = { [weak studio] in studio?.stateChanged() }

        // Open managed project cleanly without showing a window.
        let initialPainting = try library.loadPainting(id: project.id, gpu: gpu)
        studio.libraryProjectID = project.id
        studio.projectURL = library.projectURL(for: project.id)
        studio.sourceName = project.title
        studio.engine.replace(initialPainting, saved: true)
        store.activateDocument(studio.currentRecoveryDescriptor)

        // 3a: Undo back to clean state clears recovery snapshot.
        paintTestSpot(studio.engine, x: 30, y: 30, hex: 0xdd6611)
        try check(studio.captureRecoveryIfNeeded(), "脏修改后应写入恢复快照")
        try check(pumpMainRunLoop { store.isWriting }, "撤销用例快照写入超时")
        try check(store.availableRecoveries().count == 1, "撤销前应存在 1 份恢复快照")

        studio.engine.undo()
        try check(!studio.engine.edited, "撤销回原稿后文档应为干净状态")
        try check(store.availableRecoveries().isEmpty, "撤销回干净状态后应自动清理恢复快照")

        // 3b: Clean managed project save clears recovery snapshot.
        paintTestSpot(studio.engine, x: 48, y: 48, hex: 0x1188dd)
        try check(studio.captureRecoveryIfNeeded(), "再次编辑后应写入恢复快照")
        try check(pumpMainRunLoop { store.isWriting }, "保存用例快照写入超时")
        try check(store.availableRecoveries().count == 1, "保存前应存在 1 份恢复快照")

        try check(studio.saveManagedProjectIfNeeded(), "托管作品保存应成功")
        try check(!studio.engine.edited, "保存后文档应为干净状态")
        try check(store.availableRecoveries().isEmpty, "干净保存托管作品后应清理恢复快照")

        // 3c: Clean standalone file save clears recovery snapshot.
        let standaloneURL = root.appendingPathComponent("standalone.inkstone")
        try PaintingFile.save(.blank(96, 96, paper: false), gpu, to: standaloneURL)
        studio.libraryProjectID = nil
        studio.projectURL = standaloneURL
        studio.sourceName = nil
        studio.engine.replace(try PaintingFile.load(standaloneURL, gpu), saved: true)
        store.activateDocument(studio.currentRecoveryDescriptor)

        paintTestSpot(studio.engine, x: 70, y: 30, hex: 0x9933cc)
        try check(studio.captureRecoveryIfNeeded(), "独立文件编辑后应写入恢复快照")
        try check(pumpMainRunLoop { store.isWriting }, "独立文件快照写入超时")
        try check(store.availableRecoveries().count == 1, "独立文件保存前应存在恢复快照")

        try check(studio.writeProject(forcePanel: false), "独立文件保存应成功")
        try check(!studio.engine.edited, "独立文件保存后应为干净状态")
        try check(store.availableRecoveries().isEmpty, "独立文件干净保存后应清理恢复快照")
    }

    // 4. Injected Metal command failure surfaces actionable error without wedging subsequent draw/save.
    do {
        let saveAsURL = root.appendingPathComponent("after-metal-error.inkstone")
        let engine = Engine(gpu, width: 128, height: 128)
        engine.replace(.blank(128, 128, paper: false))

        var observedErrors: [(failure: GPUCommandFailure, onMain: Bool)] = []
        var messages: [String] = []
        engine.onGPUError = { failure in
            observedErrors.append((failure, Thread.isMainThread))
        }
        engine.onMessage = { messages.append($0) }

        // Baseline stroke before failure.
        paintTestSpot(engine, x: 24, y: 64, hex: 0xee2222)
        try check(recoveryPixel(engine, 24, 64)[0] > 200, "故障前基线笔迹应正常绘制")

        // 4a: Inject async Metal command buffer failure during an active stroke.
        gpu.injectNextCommandFailure(InkError("模拟 Metal 命令执行超时"))
        var blueBrush = BrushSettings()
        blueBrush.color = InkColor(hex: 0x2244ff)
        blueBrush.brush = .hard
        blueBrush.opacity = 1
        blueBrush.pigment = false
        try check(engine.beginStroke(blueBrush, .brush), "注入故障前应可正常起笔")
        engine.paint([Dab(shape: V4(64, 64, 10, 1), dynamics: V4(0, 1, 1, 1))])
        try check(pumpMainRunLoop { observedErrors.isEmpty }, "异步 Metal 命令失败应回调到主线程")
        try check(observedErrors.count == 1 && observedErrors[0].onMain, "GPU 错误回调必须在主线程交付")
        try check(engine.stroke == nil, "Metal 命令失败后不应留下卡死的活动笔划")
        try check(messages.contains(where: { $0.contains("图形渲染出现异常") && $0.contains("另存为") }),
                  "GPU 错误提示应包含可操作信息，实际=\(messages)")

        // Subsequent drawing works cleanly after recovery.
        paintTestSpot(engine, x: 100, y: 64, hex: 0x22cc55)
        try check(recoveryPixel(engine, 100, 64)[1] > 180, "GPU 异常恢复后继续绘画应正常工作")

        // Subsequent Save As works cleanly.
        try PaintingFile.save(engine.doc, gpu, to: saveAsURL)
        let savedBytes = try Data(contentsOf: saveAsURL)
        let reloaded = try PaintingFile.load(saveAsURL, gpu)
        let verifyEngine = Engine(gpu, width: 128, height: 128)
        verifyEngine.replace(reloaded)
        try check(recoveryPixel(verifyEngine, 24, 64)[0] > 200 && recoveryPixel(verifyEngine, 100, 64)[1] > 180,
                  "GPU 异常后另存为的画稿应完整保留可恢复笔迹")

        // 4b: Injected Metal failure at sync/save boundary throws cleanly and preserves existing file.
        paintTestSpot(engine, x: 64, y: 24, hex: 0xffaa00)
        gpu.injectNextCommandFailure(InkError("模拟 GPU 同步失败"))
        var saveFailed = false
        do {
            try PaintingFile.save(engine.doc, gpu, to: saveAsURL)
        } catch is GPUCommandFailure {
            saveFailed = true
        }
        try check(saveFailed, "保存同步阶段的 Metal 故障应抛出 GPUCommandFailure")
        try check((try Data(contentsOf: saveAsURL)) == savedBytes, "同步失败的保存绝不能覆盖已有有效文件")

        // Retry Save As immediately succeeds.
        try PaintingFile.save(engine.doc, gpu, to: saveAsURL)
        let retried = Engine(gpu, width: 128, height: 128)
        retried.replace(try PaintingFile.load(saveAsURL, gpu))
        try check(recoveryPixel(retried, 64, 24)[0] > 200, "同步故障后重试保存应成功")
    }

    print("PASS: \(checks) recovery and Metal error guard checks")
    return checks
}
