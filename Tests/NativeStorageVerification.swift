import Compression
import Foundation
import Metal

func runNativeStorageVerification(_ gpu: GPU) throws -> Int {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-native-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archive = directory.appendingPathComponent("test.inkstone")
    var checks = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw InkError(message) }
        checks += 1
    }
    func uint(_ n: Int) -> Data {
        var value = UInt32(n).littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }
    func texture(_ pixels: Data) -> MTLTexture {
        let tile = gpu.texture()
        pixels.withUnsafeBytes {
            tile.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                         withBytes: $0.baseAddress!, bytesPerRow: tileSide * 4)
        }
        return tile
    }

    var random: UInt32 = 12343
    let detail = Data((0..<tileBytes).map { _ in
        random = random &* 1_664_525 &+ 1_013_904_223
        return UInt8(random >> 24)
    })
    var hidden = Data(count: tileBytes)
    hidden[0] = 17
    var small = Painting.blank(769, 513, paper: false, colorSpace: .displayP3, dpi: 321)
    let active = small.active
    let first = TileKey(x: 0, y: 0)
    let second = TileKey(x: 1, y: 0)
    let third = TileKey(x: 2, y: 0)
    small.layers[active]!.tiles[first] = texture(detail)
    small.layers[active]!.tiles[second] = texture(detail)
    small.layers[active]!.tiles[third] = small.layers[active]!.tiles[first]
    let transparent = TileKey(x: 3, y: 0)
    small.layers[active]!.tiles[transparent] = texture(Data(count: tileBytes))
    let edge = TileKey(x: 3, y: 2)
    small.layers[active]!.tiles[edge] = texture(hidden)
    try PaintingFile.save(small, gpu, to: archive)
    let saved = try Data(contentsOf: archive)
    let reopened = try PaintingFile.load(archive, gpu)
    let tiles = reopened.layers[active]!.tiles
    try check(reopened.dpi == 321 && reopened.colorSpace == .displayP3, "原生文件保留色彩空间及 DPI")
    try check(tiles.count == 4 && tiles[transparent] == nil && gpu.tileData(tiles[edge]!) == hidden, "仅全零块可省略")
    try check(tiles[first] === tiles[second] && tiles[first] === tiles[third] && gpu.tileData(tiles[first]!) == detail,
              "相同的独立纹理及同对象纹理均无损共享")
    try check(saved.count < tileBytes + 8192, "重复纹理仅保存一份像素数据")

    let headerSize = Data("INKSTONE02\n".utf8).count
    func word(_ bytes: Data, _ offset: Int) -> Int {
        bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
    let smallRecords = headerSize + 4 + word(saved, headerSize)
    var damaged = saved
    var offset = smallRecords + 4
    for _ in 0..<word(saved, smallRecords) {
        let code = word(saved, offset + 12)
        offset += 16
        if code == tileBytes {
            damaged[offset + 32] ^= 0xff
            break
        }
        if code == 0 { offset += 4 }
        else if code < 1 << 31 { offset += 32 + code }
    }
    try damaged.write(to: archive)
    var rejected = false
    do { _ = try PaintingFile.load(archive, gpu) } catch { rejected = true }
    try check(rejected, "像素载荷损坏时校验应失败")
    try PaintingFile.save(small, gpu, to: archive)
    let repaired = try PaintingFile.load(archive, gpu)
    try check(gpu.tileData(repaired.layers[active]!.tiles[first]!) == detail,
              "原文件的损坏载荷不能复用，覆盖保存从工作区恢复原像素")
    // Manifest member order need not be stable across saves.
    let beforeInvalidSave = try Data(contentsOf: archive)

    let engine = Engine(gpu)
    engine.replace(reopened)
    var brush = BrushSettings()
    brush.pigment = false
    brush.color = InkColor(hex: 0x45a7b5)
    _ = engine.beginStroke(brush, .brush)
    engine.paint([Dab(shape: V4(70, 60, 18, 1), dynamics: V4(0, 1, 1, 0))])
    engine.endStroke()
    gpu.sync()
    try check(gpu.tileData(engine.doc.layers[active]!.tiles[first]!) != detail
        && gpu.tileData(engine.doc.layers[active]!.tiles[second]!) == detail, "写入共享图块后其它位置不变")
    engine.undo()
    try check(gpu.tileData(engine.doc.layers[active]!.tiles[first]!) == detail, "共享块写时复制支持撤销")

    var invalid = small
    invalid.layers[active]!.tiles[TileKey(x: 8, y: 0)] = tiles[first]
    rejected = false
    do { try PaintingFile.save(invalid, gpu, to: archive) } catch { rejected = true }
    let survivors = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    try check(rejected && survivors.count == 1 && (try Data(contentsOf: archive)) == beforeInvalidSave,
              "无效保存保留原文件且回收临时文件")

    // Build a dense, highly shared 33-layer document without allocating 8 GiB of GPU memory.
    var large = Painting.blank(8192, 8192, paper: false)
    let shared = gpu.texture()
    let pending = gpu.command()
    gpu.fill(shared, V4(1, 1, 1, 1), pending)
    pending.commit()
    var filled = [TileKey: MTLTexture]()
    for key in keys(in: large.bounds, canvas: large.bounds) { filled[key] = shared }
    let root = large.active
    large.layers[root]!.tiles = filled
    for _ in 1..<33 {
        let info = LayerInfo(name: "副本", kind: .paint)
        large.layers[info.id] = Layer(info: info, tiles: filled)
        large.roots.append(info.id)
    }
    try PaintingFile.save(large, gpu, to: archive)
    let largeData = try Data(contentsOf: archive)
    let largeReload = try PaintingFile.load(archive, gpu)
    try check(largeReload.layers.count == 33 && largeReload.layers.values.reduce(0, { $0 + $1.tiles.count }) == 33_792,
              "超过旧块数上限的复制图层可以重新打开")
    try check(largeData.count < 700_000 && largeReload.layers[large.roots.last!]!.tiles[first] === largeReload.layers[root]!.tiles[second],
              "全幅复制层保存纯色字值及引用，共享载入")
    try check(gpu.tileData(largeReload.layers[root]!.tiles[first]!) == Data(repeating: 255, count: tileBytes),
              "保存等候 GPU 写入完成")

    // A v1 archive embeds an entire compressed payload at every layer position.
    let metadataSize = word(largeData, headerSize)
    let recordsOffset = headerSize + 4 + metadataSize
    var old = Data("INKSTONE01\n".utf8)
    old.append(largeData[headerSize..<recordsOffset])
    old.append(uint(33_792))
    let white = Data(repeating: 255, count: tileBytes)
    var buffer = Data(count: tileBytes)
    let packedSize = white.withUnsafeBytes { source in
        buffer.withUnsafeMutableBytes { dest in
            compression_encode_buffer(dest.bindMemory(to: UInt8.self).baseAddress!, tileBytes,
                                      source.bindMemory(to: UInt8.self).baseAddress!, tileBytes, nil, COMPRESSION_LZFSE)
        }
    }
    let packed = buffer.prefix(packedSize)
    for i in 0..<33 {
        for n in 0..<1024 {
            old.append(uint(i))
            old.append(uint(n % 32))
            old.append(uint(n / 32))
            old.append(uint(packed.count))
            old.append(packed)
        }
    }
    try old.write(to: archive)
    let legacy = try PaintingFile.load(archive, gpu)
    try check(legacy.roots == large.roots && legacy.layers.values.reduce(0, { $0 + $1.tiles.count }) == 33_792,
              "恢复旧版写出的 33,792 记录画稿")
    try check(legacy.layers[large.roots.last!]!.tiles[first] === legacy.layers[root]!.tiles[second]
        && gpu.tileData(legacy.layers[root]!.tiles[first]!) == white, "旧版重复载荷只需一份解码像素")

    var badReference = largeData
    let firstCode = recordsOffset + 4 + 12
    badReference.replaceSubrange(firstCode..<(firstCode + 4), with: uint(1 << 31))
    try badReference.write(to: archive)
    rejected = false
    do { _ = try PaintingFile.load(archive, gpu) } catch { rejected = true }
    try check(rejected, "应拒绝指向尚未定义像素块的引用")
    return checks
}
