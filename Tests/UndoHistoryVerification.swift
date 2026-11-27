import CryptoKit
import Foundation
import Metal

private struct UndoProof: Equatable {
    let revision: UUID, active: UUID
    let roots: [UUID], content: [UUID: UUID]
    let colorSpace: CanvasColorSpace, dpi: Int
    let metadata: Data
    let tiles: [UUID: [TileKey: SHA256.Digest]]
    struct MaskProof: Equatable {
        let enabled: Bool, background: UInt8
        let tiles: [TileKey: SHA256.Digest]
    }
    let layerMasks: [UUID: MaskProof]
    let maskTarget: UUID?
    let coverage: [UInt8]?

    init(_ engine: Engine) throws {
        engine.gpu.sync()
        let doc = engine.doc
        revision = doc.revision
        active = doc.active
        roots = doc.roots
        content = doc.layers.mapValues(\.contentID)
        dpi = doc.dpi
        colorSpace = doc.colorSpace
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        metadata = try encoder.encode(doc.layers.values.map(\.info).sorted { $0.id.uuidString < $1.id.uuidString })
        tiles = doc.layers.mapValues { $0.tiles.mapValues { SHA256.hash(data: engine.gpu.tileData($0)) } }
        layerMasks = doc.layers.compactMapValues { layer in
            layer.layerMask.map { MaskProof(enabled: $0.enabled, background: $0.background,
                tiles: $0.tiles.mapValues { SHA256.hash(data: engine.gpu.tileData($0)) }) }
        }
        maskTarget = doc.maskTarget
        coverage = engine.mask?.bytes
    }
}

func verifyColdUndoHistory(_ gpu: GPU) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-undo-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = Engine(gpu, width: 320, height: 300)
    engine.undoArchiveStore = UndoArchiveStore(directory: directory)
    engine.doc.dpi = 321
    engine.doc.colorSpace = .displayP3
    // An allocated transparent tile still participates in layer operations and must survive a cold restore.
    engine.doc.layers[engine.doc.active]!.tiles[TileKey(x: 1, y: 1)] = gpu.empty
    var states = [try UndoProof(engine)]
    func edit(_ action: () -> Void) throws {
        let before = engine.past.count
        autoreleasepool { action() }
        guard engine.past.count == before + 1 else { throw InkError("测试操作未产生撤销步骤") }
        states.append(try UndoProof(engine))
    }
    func drain() throws {
        engine.trimUndoMemory(underPressure: true)
        let deadline = Date(timeIntervalSinceNow: 20)
        while engine.undoArchiveBusy, Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard !engine.undoArchiveBusy else { throw InkError("冷撤销后台缓存超时") }
    }
    try edit { engine.editPixels(fill: InkColor(hex: 0x355683)) }
    weak let originalTile = engine.doc.layers[engine.doc.active]?.tiles[TileKey(x: 0, y: 0)]
    let local = (0..<(21 * 13)).map { UInt8(1 + ($0 % 254)) }
    try edit { engine.setSelection(local, in: CGRect(x: 31, y: 47, width: 21, height: 13)) }
    try edit { engine.editPixels(fill: InkColor(hex: 0xe67738)) }
    try edit { engine.applySelection(engine.mask!.inverted(gpu)) }
    try edit { engine.groupActive() }
    try edit { engine.duplicate() }
    try edit { engine.applySelection(nil) }
    try edit { engine.editPixels(fill: InkColor(hex: 0xacdbcf)) }
    try edit { engine.setSelection([31, 63, 127, 191, 255], in: CGRect(x: 254, y: 17, width: 5, height: 1)) }
    try edit { engine.createLayerMask(.revealSelection) }
    try edit { engine.invertLayerMask() }
    try edit { engine.toggleLayerMask() }
    try edit { engine.removeLayerMask(applying: false) }
    try drain()
    guard engine.past.dropLast().allSatisfy({ $0.hotSnapshot == nil }),
          engine.past.last?.hotSnapshot != nil, originalTile == nil else {
        throw InkError("冷缓存未释放独占旧纹理或未保留最近热撤销")
    }
    let coldBytes = engine.past.reduce(0) { n, entry in
        if case let .cold(archive) = entry.contents { return n + archive.diskBytes }
        return n
    }
    engine.undo()
    guard try UndoProof(engine) == states[states.count - 2] else { throw InkError("热撤销改变像素或文档身份") }

    // Simulate corrupted temporary storage at the next cold step. The editable canvas and both stacks survive.
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .map { $0.appendingPathComponent("delta.inkstone") }
    let preserved = try files.map { try Data(contentsOf: $0) }
    for file in files { try Data([0]).write(to: file, options: .atomic) }
    let beforeFailure = (engine.past.count, engine.future.count)
    var failure: String?
    engine.onMessage = { failure = $0 }
    engine.undo()
    guard failure != nil, (engine.past.count, engine.future.count) == beforeFailure,
          try UndoProof(engine) == states[states.count - 2] else { throw InkError("损坏缓存破坏当前画稿或撤销栈") }
    for (file, bytes) in zip(files, preserved) { try bytes.write(to: file, options: .atomic) }

    for state in states.dropLast(2).reversed() {
        engine.undo()
        guard try UndoProof(engine) == state else { throw InkError("冷撤销像素、选区、版本或图层不一致") }
    }
    try drain()
    for state in states.dropFirst() {
        engine.redo()
        guard try UndoProof(engine) == state else { throw InkError("冷重做未完整恢复原画稿") }
    }
    engine.replace(.blank(320, 300))
    guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty else {
        throw InkError("替换文档后未释放撤销缓存文件")
    }

    let limited = Engine(gpu, width: 32, height: 32)
    limited.undoArchiveStore = UndoArchiveStore(byteLimit: 1, directory: directory)
    limited.editPixels(fill: InkColor(hex: 0x123456))
    let beforeSecond = try UndoProof(limited)
    limited.editPixels(fill: InkColor(hex: 0xe2df1a))
    limited.trimUndoMemory(underPressure: true)
    let timeout = Date(timeIntervalSinceNow: 8)
    while limited.undoArchiveBusy, Date() < timeout { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    limited.undo()
    guard !limited.undoArchiveBusy, try UndoProof(limited) == beforeSecond else {
        throw InkError("撤销缓存磁盘不足时最近步骤不可用")
    }
    print("Cold undo/redo round trips", states.count - 1, "states; cache", coldBytes, "bytes")
}
