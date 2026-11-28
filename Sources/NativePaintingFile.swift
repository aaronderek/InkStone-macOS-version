import Compression
import CryptoKit
import Foundation
import Metal

private enum NativeFormat {
    static let legacy = Data("INKSTONE01\n".utf8)
    static let current = Data("INKSTONE02\n".utf8)
    static let masked = Data("INKSTONE03\n".utf8)
    static let maxManifestBytes = 8 * 1024 * 1024
    // The old limit on record count now limits unique pixel payloads. Layer copies
    // can have many more positions without requiring a texture at each position.
    static let maxUniqueTiles = 32_768
    static let referenceBit = 1 << 31
}

private struct MaskDescriptor: Codable {
    let background: UInt8
    let enabled: Bool
}

private struct NativeManifest: Codable {
    let width: Int
    let height: Int
    let roots: [UUID]
    let active: UUID
    let layers: [LayerInfo]
    let colorSpace: CanvasColorSpace?
    let dpi: Int?
    let masks: [UUID: MaskDescriptor]?

    func validatedLayers() throws -> [UUID: Layer] {
        guard (1...PaintingFile.maxSize).contains(width), (1...PaintingFile.maxSize).contains(height),
              !layers.isEmpty, layers.count <= 4096 else { throw InkError("画布或图层数量超出范围。") }
        var result = [UUID: Layer]()
        for info in layers {
            guard result[info.id] == nil, info.opacity.isFinite, (0...1).contains(info.opacity),
                  info.kind == .group || info.children.isEmpty else { throw InkError("图层数据无效。") }
            result[info.id] = Layer(info: info)
        }
        if let masks {
            for id in masks.keys {
                guard let layer = result[id], layer.info.kind != .paper else { throw InkError("蒙版所属图层无效。") }
            }
        }
        var seen = Set<UUID>()
        func visit(_ id: UUID, depth: Int) throws {
            guard depth < 128, let layer = result[id], seen.insert(id).inserted else {
                throw InkError("图层组结构无效。")
            }
            for child in layer.info.children { try visit(child, depth: depth + 1) }
        }
        for root in roots { try visit(root, depth: 0) }
        guard seen.count == layers.count, seen.contains(active) else { throw InkError("缺少图层。") }
        return result
    }
}

private struct NativeInput {
    let data: Data
    var offset = 0
    var remaining: Int { data.count - offset }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw InkError("画稿数据不完整。") }
        defer { offset += count }
        return data[offset..<(offset + count)]
    }

    mutating func integer() throws -> Int {
        guard remaining >= 4 else { throw InkError("画稿数据不完整。") }
        defer { offset += 4 }
        return data.withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }
}

// V2 records contain layer, x, y, and a code. A back reference occupies only these
// four words; a solid appends one RGBA word. Raw or compressed blocks append their
// 32-byte SHA-256 and payload. IDs are assigned in first-definition order.
private func reusablePayloads(at url: URL) throws -> [Data: Data] {
    var input = try NativeInput(data: Data(contentsOf: url, options: .alwaysMapped))
    let header = try input.take(NativeFormat.current.count)
    guard header == NativeFormat.current || header == NativeFormat.masked else { return [:] }
    let manifestSize = try input.integer()
    guard manifestSize < NativeFormat.maxManifestBytes else { return [:] }
    _ = try input.take(manifestSize)
    let count = try input.integer()
    let maxTilesPerSide = (PaintingFile.maxSize + tileSide - 1) / tileSide
    guard count <= 8192 * maxTilesPerSide * maxTilesPerSide, count <= input.remaining / 16 else { return [:] }
    var payloads = [Data: Data]()
    for _ in 0..<count {
        _ = try input.take(12)
        let code = try input.integer()
        if code >= NativeFormat.referenceBit { continue }
        if code == 0 { _ = try input.take(4); continue }
        guard code <= tileBytes, payloads.count < NativeFormat.maxUniqueTiles else { return [:] }
        let digest = try input.take(32)
        payloads[digest] = try input.take(code)
    }
    return payloads
}

private struct NativeOutput {
    let handle: FileHandle
    private var buffer = Data()

    init(_ handle: FileHandle) {
        self.handle = handle
        buffer.reserveCapacity(tileBytes)
    }

    mutating func integer(_ value: Int) {
        var number = UInt32(value).littleEndian
        withUnsafeBytes(of: &number) { buffer.append(contentsOf: $0) }
    }

    mutating func append(_ data: Data) { buffer.append(data) }

    mutating func flushIfNeeded() throws {
        if buffer.count >= tileBytes { try flush() }
    }

    mutating func flush() throws {
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
    }
}

private func readPixels(_ texture: MTLTexture, into bytes: inout Data) {
    bytes.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: tileSide * 4,
                         from: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0)
    }
}

private func constantPixel(_ data: Data) -> UInt32? {
    data.withUnsafeBytes { bytes in
        let p = bytes.baseAddress!
        guard memcmp(p, p.advanced(by: 4), bytes.count - 4) == 0 else { return nil }
        return UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self))
    }
}

private func unpack(_ encoded: Data, into pixels: inout Data, workspace: inout Data) throws -> Data {
    if encoded.count == tileBytes { return encoded }
    let n = encoded.withUnsafeBytes { source in
        pixels.withUnsafeMutableBytes { target in
            workspace.withUnsafeMutableBytes { scratch in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, target.count,
                    source.bindMemory(to: UInt8.self).baseAddress!, source.count, scratch.baseAddress, COMPRESSION_LZFSE)
            }
        }
    }
    guard n == tileBytes else { throw InkError("像素块解压失败。") }
    return pixels.prefix(tileBytes)
}

private struct TileEncoder {
    var reusable: [Data: Data]
    // An absent pixel block is represented by -1 only inside these lookup tables.
    var objects = [ObjectIdentifier: Int]()
    var colors = [UInt32: Int]()
    var hashes = [SHA256.Digest: [(id: Int, texture: MTLTexture)]]()
    var definitions = 0
    var raw = Data(count: tileBytes)
    var compared = Data(count: tileBytes)
    // One extra byte detects oversized uncompressed payloads.
    var decoded = Data(count: tileBytes + 1)
    var packed = Data(count: tileBytes)
    var scratch = Data(count: max(compression_encode_scratch_buffer_size(COMPRESSION_LZFSE),
                                  compression_decode_scratch_buffer_size(COMPRESSION_LZFSE)))

    mutating func encode(_ texture: MTLTexture, layer: Int, key: TileKey, to out: inout NativeOutput) throws -> Bool {
        let object = ObjectIdentifier(texture)
        var existing = objects[object]
        var uniform: UInt32?
        var digest: SHA256.Digest?
        if existing == nil {
            readPixels(texture, into: &raw)
            uniform = constantPixel(raw)
            if let uniform {
                existing = uniform == 0 ? -1 : colors[uniform]
            } else {
                let hash = SHA256.hash(data: raw)
                digest = hash
                // A hash match selects candidates. Actual RGBA bytes establish identity.
                for other in hashes[hash] ?? [] {
                    readPixels(other.texture, into: &compared)
                    if compared == raw { existing = other.id; break }
                }
            }
        }

        if existing == -1 {
            objects[object] = -1
            return false
        }
        out.integer(layer)
        out.integer(key.x)
        out.integer(key.y)
        if let existing {
            objects[object] = existing
            out.integer(NativeFormat.referenceBit | existing)
            return true
        }
        guard definitions < NativeFormat.maxUniqueTiles else { throw InkError("画稿独立像素块数量超出范围。") }
        let id = definitions
        definitions += 1
        objects[object] = id
        if let uniform {
            colors[uniform] = id
            out.integer(0)
            out.integer(Int(uniform))
        } else if let digest {
            hashes[digest, default: []].append((id, texture))
            let checksum = Data(digest)
            let payload: Data
            if let existing = reusable[checksum],
               (try? unpack(existing, into: &decoded, workspace: &scratch)) == raw {
                payload = existing
            } else {
                let count = raw.withUnsafeBytes { source in
                    packed.withUnsafeMutableBytes { destination in
                        scratch.withUnsafeMutableBytes { workspace in
                            compression_encode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, tileBytes,
                                source.bindMemory(to: UInt8.self).baseAddress!, tileBytes, workspace.baseAddress, COMPRESSION_LZFSE)
                        }
                    }
                }
                payload = count > 0 && count < tileBytes ? packed.prefix(count) : raw
            }
            out.integer(payload.count)
            out.append(checksum)
            out.append(payload)
        }
        return true
    }
}

private struct TileDecoder {
    let gpu: GPU
    var definitions = [MTLTexture?]()
    // In v1 the same encoded pixels can occur at many positions. Keep mapped slices,
    // not copies, and compare bytes before sharing a decoded tile.
    var legacyPayloads = [SHA256.Digest: [(bytes: Data, texture: MTLTexture?)]]()
    var colors = [UInt32: MTLTexture]()
    var uniqueCount = 0
    var pixels = Data(count: tileBytes + 1)
    var scratch = Data(count: compression_decode_scratch_buffer_size(COMPRESSION_LZFSE))

    mutating func allocate(_ bytes: Data) throws -> MTLTexture {
        guard uniqueCount < NativeFormat.maxUniqueTiles else { throw InkError("画稿独立像素块数量超出范围。") }
        let texture = try gpu.documentTile()
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: tileSide * 4)
        }
        uniqueCount += 1
        return texture
    }

    mutating func solid(_ color: UInt32) throws -> MTLTexture? {
        if color == 0 { return nil }
        if let found = colors[color] { return found }
        pixels.withUnsafeMutableBytes {
            $0.bindMemory(to: UInt32.self).initialize(repeating: color.littleEndian)
        }
        let texture = try allocate(pixels.prefix(tileBytes))
        colors[color] = texture
        return texture
    }

    mutating func decode(_ packed: Data, checksum: Data? = nil) throws -> MTLTexture? {
        let raw = try unpack(packed, into: &pixels, workspace: &scratch)
        if let checksum, Data(SHA256.hash(data: raw)) != checksum {
            throw InkError("画稿像素块校验失败。")
        }
        if let color = constantPixel(raw) { return try solid(color) }
        return try allocate(raw)
    }

    mutating func read(code: Int, input: inout NativeInput, legacy: Bool) throws -> MTLTexture? {
        if !legacy && code >= NativeFormat.referenceBit {
            let index = code - NativeFormat.referenceBit
            guard index < definitions.count else { throw InkError("像素块引用无效。") }
            return definitions[index]
        }
        if !legacy && definitions.count >= NativeFormat.maxUniqueTiles {
            throw InkError("画稿独立像素块数量超出范围。")
        }
        let texture: MTLTexture?
        if !legacy && code == 0 {
            texture = try solid(UInt32(try input.integer()))
        } else {
            guard code > 0 && code <= tileBytes else { throw InkError("画稿像素块无效。") }
            let checksum = legacy ? nil : try input.take(32)
            let encoded = try input.take(code)
            if legacy {
                let digest = SHA256.hash(data: encoded)
                if let found = legacyPayloads[digest]?.first(where: { $0.bytes == encoded }) {
                    return found.texture
                }
                texture = try decode(encoded)
                if legacyPayloads.count < NativeFormat.maxUniqueTiles {
                    legacyPayloads[digest, default: []].append((encoded, texture))
                }
            } else {
                texture = try decode(encoded, checksum: checksum)
            }
        }
        if !legacy { definitions.append(texture) }
        return texture
    }
}

extension PaintingFile {
    static func save(_ doc: Painting, _ gpu: GPU, to url: URL) throws {
        let layers = doc.layers.values.sorted { $0.info.id.uuidString < $1.info.id.uuidString }
        let masks = doc.layers.compactMapValues { layer in
            layer.layerMask.map { MaskDescriptor(background: $0.background, enabled: $0.enabled) }
        }
        let meta = NativeManifest(width: doc.width, height: doc.height, roots: doc.roots, active: doc.active,
                                  layers: layers.map(\.info), colorSpace: doc.colorSpace, dpi: doc.dpi, masks: masks.isEmpty ? nil : masks)
        _ = try meta.validatedLayers()
        let json = try JSONEncoder().encode(meta)
        guard json.count < NativeFormat.maxManifestBytes else { throw InkError("画稿目录超出范围。") }

        let temp = url.deletingLastPathComponent().appendingPathComponent(".inkstone-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else { throw InkError("无法在所选目录保存。") }
        defer { try? FileManager.default.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }
        var out = NativeOutput(handle)
        out.append(masks.isEmpty ? NativeFormat.current : NativeFormat.masked)
        out.integer(json.count)
        out.append(json)
        let countOffset = NativeFormat.current.count + 4 + json.count
        out.integer(0)
        var count = 0
        var encoder = TileEncoder(reusable: (try? reusablePayloads(at: url)) ?? [:])
        let cols = (doc.width + tileSide - 1) / tileSide
        let rows = (doc.height + tileSide - 1) / tileSide
        try gpu.syncChecked()
        for (i, layer) in layers.enumerated() {
            func writeTiles(_ tiles: [TileKey: MTLTexture], plane: Int) throws {
                for (key, tile) in tiles {
                    guard (0..<cols).contains(key.x), (0..<rows).contains(key.y),
                          tile.width == tileSide, tile.height == tileSide, tile.pixelFormat == .rgba8Unorm
                    else { throw InkError("画稿像素块无效。") }
                    if try encoder.encode(tile, layer: plane, key: key, to: &out) { count += 1 }
                    try out.flushIfNeeded()
                }
            }
            guard layer.info.kind == .paint || layer.tiles.isEmpty else { throw InkError("画稿像素块无效。") }
            try writeTiles(layer.tiles, plane: i)
            if let mask = layer.layerMask { try writeTiles(mask.tiles, plane: i + layers.count) }
        }
        try out.flush()
        try handle.seek(toOffset: UInt64(countOffset))
        out.integer(count)
        try out.flush()
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temp.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func load(_ url: URL, _ gpu: GPU) throws -> Painting {
        var input = try NativeInput(data: Data(contentsOf: url, options: .alwaysMapped))
        let header = try input.take(NativeFormat.current.count)
        guard header == NativeFormat.current || header == NativeFormat.legacy || header == NativeFormat.masked else { throw InkError("无法识别这个画稿格式。") }
        let legacy = header == NativeFormat.legacy
        let length = try input.integer()
        guard length > 0, length < NativeFormat.maxManifestBytes else { throw InkError("画稿目录无效。") }
        let meta = try JSONDecoder().decode(NativeManifest.self, from: input.take(length))
        var layers = try meta.validatedLayers()
        let hasMasks = header == NativeFormat.masked
        guard hasMasks == !(meta.masks?.isEmpty ?? true) else { throw InkError("画稿蒙版目录无效。") }
        for (id, descriptor) in meta.masks ?? [:] {
            var plane = LayerMask(descriptor.background, gpu: gpu)
            plane.enabled = descriptor.enabled
            layers[id]!.layerMask = plane
        }
        let count = try input.integer()
        let cols = (meta.width + tileSide - 1) / tileSide
        let rows = (meta.height + tileSide - 1) / tileSide
        let layerArea = cols * rows
        let paintCount = meta.layers.filter { $0.kind == .paint }.count
        guard count <= layerArea * (paintCount + (meta.masks?.count ?? 0)), count <= input.remaining / 16 else { throw InkError("画稿像素块数量无效。") }
        // A bit per possible position also detects duplicates of transparent tiles omitted from RAM.
        var occupied = [UInt64](repeating: 0, count: count == 0 ? 0 : (layerArea * meta.layers.count * (hasMasks ? 2 : 1) + 63) / 64)
        var decoder = TileDecoder(gpu: gpu)
        for _ in 0..<count {
            let layer = try input.integer(), x = try input.integer(), y = try input.integer(), code = try input.integer()
            let isMask = layer >= meta.layers.count
            let index = isMask ? layer - meta.layers.count : layer
            guard index < meta.layers.count, x < cols, y < rows,
                  isMask ? meta.masks?[meta.layers[index].id] != nil : meta.layers[index].kind == .paint else {
                throw InkError("画稿像素块无效。")
            }
            let pos = layer * layerArea + y * cols + x
            let bit = UInt64(1) << (pos % 64)
            guard occupied[pos / 64] & bit == 0 else { throw InkError("像素块重复。") }
            occupied[pos / 64] |= bit
            if let texture = try decoder.read(code: code, input: &input, legacy: legacy) {
                layers[meta.layers[index].id]![isMask, TileKey(x: x, y: y)] = texture
            }
        }
        guard legacy || input.remaining == 0 else { throw InkError("画稿含有未识别的数据。") }
        let dpi = meta.dpi.flatMap { $0 > 0 ? $0 : nil } ?? 300
        return Painting(width: meta.width, height: meta.height, roots: meta.roots, layers: layers, active: meta.active,
                        colorSpace: meta.colorSpace ?? .sRGB, dpi: dpi)
    }
}
