import Compression
import CryptoKit
import Darwin
import Foundation
import Metal

// A cold entry only owns pixels that differ from the next state towards the cursor.
// Reaching the entry through undo or redo guarantees that adjacent state is available.
final class UndoArchive {
    private struct Plane: Hashable {
        let layer: UUID
        let isMask: Bool

        func tiles(in doc: Painting) -> [TileKey: MTLTexture]? {
            isMask ? doc.layers[layer]?.layerMask?.tiles : doc.layers[layer]?.tiles
        }
        func setTiles(_ tiles: [TileKey: MTLTexture], in doc: inout Painting) {
            if isMask { doc.layers[layer]!.layerMask!.tiles = tiles }
            else { doc.layers[layer]!.tiles = tiles }
        }
    }
    private struct TileSource {
        let plane: Plane
        let key: TileKey
    }
    private struct ArchivedLayer {
        let inheritsAllTiles: Bool
        let aliases: [TileKey: TileSource]
        let contentID: UUID
        let sharedKeys: Set<TileKey>
        let storedKeys: Set<TileKey>
    }

    private let files: UndoArchiveFiles
    private let fileDigest: SHA256.Digest
    private let anchorRevision: UUID
    private let revision: UUID
    private let layers: [Plane: ArchivedLayer]
    private let maskTarget: UUID?
    private let selection: ArchivedSelection?

    fileprivate init(snapshot: Snapshot, anchor: Snapshot, gpu: GPU, budget: UndoArchiveBudget) throws {
        var delta = snapshot.doc
        var layouts: [Plane: ArchivedLayer] = [:]
        var unique = Set<ObjectIdentifier>()
        var storedCount = 0
        var positions: [ObjectIdentifier: TileSource] = [:]
        func planes(_ doc: Painting) -> [Plane] {
            doc.layers.flatMap { id, layer in
                (layer.layerMask == nil ? [false] : [false, true]).map { Plane(layer: id, isMask: $0) }
            }
        }
        for plane in planes(anchor.doc) {
            for (key, tile) in plane.tiles(in: anchor.doc)! {
                positions[ObjectIdentifier(tile)] = TileSource(plane: plane, key: key)
            }
        }
        for plane in planes(snapshot.doc) {
            let original = plane.tiles(in: snapshot.doc)!
            let next = plane.tiles(in: anchor.doc)
            var shared = Set<TileKey>()
            var aliases: [TileKey: TileSource] = [:]
            var changed: [TileKey: MTLTexture] = [:]
            for (key, tile) in original {
                if let adjacent = next?[key], adjacent === tile {
                    shared.insert(key)
                } else if let source = positions[ObjectIdentifier(tile)] {
                    aliases[key] = source
                } else {
                    changed[key] = tile
                    unique.insert(ObjectIdentifier(tile))
                }
            }
            storedCount += changed.count
            let inheritsAll = next != nil && shared.count == original.count && shared.count == next?.count
            layouts[plane] = ArchivedLayer(inheritsAllTiles: inheritsAll, aliases: aliases, contentID: snapshot.doc.layers[plane.layer]!.contentID,
                                        sharedKeys: inheritsAll ? [] : shared, storedKeys: Set(changed.keys))
            plane.setTiles(changed, in: &delta)
        }
        // Reserve a lossless worst case before creating files. Release unused capacity after compression.
        let estimate = 8 * 1024 * 1024 + unique.count * (tileBytes + 32) + storedCount * 16
            + (snapshot.mask?.archivePixels.count ?? 0) + 65536
        let output = try UndoArchiveFiles(reserving: estimate, budget: budget)
        try PaintingFile.save(delta, gpu, to: output.document)
        fileDigest = try Self.checksum(of: output.document)
        selection = try snapshot.mask.map { try ArchivedSelection($0, at: output.mask) }
        try output.finish()
        files = output
        anchorRevision = anchor.doc.revision
        revision = snapshot.doc.revision
        maskTarget = snapshot.doc.maskTarget
        layers = layouts
    }

    func restore(relativeTo anchor: Snapshot, gpu: GPU) throws -> Snapshot {
        guard anchor.doc.revision == anchorRevision else { throw InkError("撤销记录与当前画稿版本不匹配。") }
        guard try Self.checksum(of: files.document) == fileDigest else { throw InkError("撤销画稿校验失败。") }
        var document = try PaintingFile.load(files.document, gpu)
        for (plane, layout) in layers {
            guard var tiles = plane.tiles(in: document) else { throw InkError("撤销记录缺少图层。") }
            document.layers[plane.layer]!.contentID = layout.contentID
            let adjacent = plane.tiles(in: anchor.doc)
            if layout.inheritsAllTiles {
                guard let adjacent else { throw InkError("撤销记录缺少引用的图层。") }
                tiles = adjacent
            }
            for (key, source) in layout.aliases {
                guard let tile = source.plane.tiles(in: anchor.doc)?[source.key] else {
                    throw InkError("撤销记录缺少共享的像素块。")
                }
                tiles[key] = tile
            }
            for key in layout.storedKeys where tiles[key] == nil { tiles[key] = gpu.empty }
            for key in layout.sharedKeys {
                guard let tile = adjacent?[key] else { throw InkError("撤销记录缺少引用的像素块。") }
                tiles[key] = tile
            }
            plane.setTiles(tiles, in: &document)
        }
        document.maskTarget = maskTarget
        document.revision = revision
        return try Snapshot(doc: document, mask: selection?.restore(from: files.mask, gpu: gpu))
    }

    private static func checksum(of url: URL) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let block = try input.read(upToCount: tileBytes), !block.isEmpty { hash.update(data: block) }
        return hash.finalize()
    }

    var diskBytes: Int { files.size }
}

private struct ArchivedSelection {
    let info: PixelMask.ArchiveInfo
    let checksum: SHA256.Digest
    // The block lengths are kept with the rest of the in-memory history metadata.
    let lengths: [Int]

    init(_ mask: PixelMask, at url: URL) throws {
        info = mask.archiveInfo
        let bytes = mask.archivePixels
        var hash = SHA256()
        var blocks: [Int] = []
        if !bytes.isEmpty {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw InkError("无法创建选区撤销缓存。") }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            var packed = [UInt8](repeating: 0, count: tileBytes)
            try bytes.withUnsafeBufferPointer { source in
                for start in stride(from: 0, to: source.count, by: tileBytes) {
                    let count = min(tileBytes, source.count - start)
                    let ptr = source.baseAddress!.advanced(by: start)
                    let raw = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: count, deallocator: .none)
                    hash.update(data: raw)
                    let n = compression_encode_buffer(&packed, count, ptr, count, nil, COMPRESSION_LZFSE)
                    if n > 0 && n < count {
                        try handle.write(contentsOf: Data(packed.prefix(n)))
                        blocks.append(n)
                    } else {
                        try handle.write(contentsOf: raw)
                        blocks.append(count)
                    }
                }
            }
            try handle.synchronize()
        }
        lengths = blocks
        checksum = hash.finalize()
    }

    func restore(from url: URL, gpu: GPU) throws -> PixelMask {
        let total = Int(info.storage.width) * Int(info.storage.height)
        var bytes = [UInt8](repeating: 0, count: total)
        var hash = SHA256()
        if total > 0 {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            try bytes.withUnsafeMutableBufferPointer { dest in
                var offset = 0
                for length in lengths {
                    let count = min(tileBytes, total - offset)
                    guard count > 0, length > 0, length <= count, let packed = try file.read(upToCount: length),
                          packed.count == length else { throw InkError("撤销选区缓存不完整。") }
                    let ptr = dest.baseAddress!.advanced(by: offset)
                    try packed.withUnsafeBytes { input in
                        let src = input.bindMemory(to: UInt8.self).baseAddress!
                        if length == count { ptr.update(from: src, count: count) }
                        else if compression_decode_buffer(ptr, count, src, length, nil, COMPRESSION_LZFSE) != count {
                            throw InkError("撤销选区解压失败。")
                        }
                    }
                    hash.update(data: Data(bytesNoCopy: ptr, count: count, deallocator: .none))
                    offset += count
                }
                guard offset == total else { throw InkError("撤销选区长度不正确。") }
            }
        }
        guard hash.finalize() == checksum else { throw InkError("撤销选区校验失败。") }
        return try PixelMask(restoring: info, pixels: bytes, gpu: gpu)
    }
}

private enum UndoScratchDirectory {
    // Detached caches are disposable after their owning process exits. A live second
    // instance keeps its own directory, even when both use the same temporary root.
    static let current: URL = {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("studio.inkstone.undo", isDirectory: true)
        let sessions = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for session in sessions {
            let parts = session.lastPathComponent.split(separator: "_", maxSplits: 1)
            if parts.count == 2, let pid = Int32(parts[0]), pid > 0, UUID(uuidString: String(parts[1])) != nil,
               kill(pid, 0) != 0, errno == ESRCH {
                try? fm.removeItem(at: session)
            }
        }
        return root.appendingPathComponent("\(getpid())_\(UUID().uuidString)", isDirectory: true)
    }()
}

fileprivate final class UndoArchiveBudget {
    let limit: Int
    let directory: URL?
    private let lock = NSLock()
    private var used = 0

    init(limit: Int, directory: URL?) { self.limit = limit; self.directory = directory }

    func reserve(_ bytes: Int) throws {
        lock.lock()
        defer { lock.unlock() }
        guard bytes >= 0, bytes <= limit - used else { throw InkError("撤销磁盘缓存已满。") }
        used += bytes
    }

    func release(_ bytes: Int) {
        lock.lock()
        used -= bytes
        lock.unlock()
    }
}

private final class UndoArchiveFiles {
    private let budget: UndoArchiveBudget
    private let directory: URL
    private(set) var size: Int
    var document: URL { directory.appendingPathComponent("delta.inkstone") }
    var mask: URL { directory.appendingPathComponent("selection") }

    init(reserving estimate: Int, budget: UndoArchiveBudget) throws {
        self.budget = budget
        size = 0
        let parent = budget.directory ?? UndoScratchDirectory.current
        directory = parent.appendingPathComponent("InkStoneUndo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try budget.reserve(estimate)
        size = estimate
    }

    func finish() throws {
        let contents = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
        var actual = 0
        for file in contents {
            let values = try file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            actual += max(values.totalFileAllocatedSize ?? 0, values.fileSize ?? 0)
        }
        if actual > size { try budget.reserve(actual - size) } else { budget.release(size - actual) }
        size = actual
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        budget.release(size)
    }
}

final class UndoArchiveStore {
    private static let sharedBudget = UndoArchiveBudget(limit: 1024 * 1024 * 1024, directory: nil)
    private let writer = DispatchQueue(label: "studio.inkstone.undo.archive", qos: .utility)
    private let budget: UndoArchiveBudget

    init() { budget = Self.sharedBudget }

    init(byteLimit: Int = 1024 * 1024 * 1024, directory: URL) {
        budget = UndoArchiveBudget(limit: byteLimit, directory: directory)
    }

    func save(_ snapshot: Snapshot, relativeTo anchor: Snapshot, gpu: GPU,
              completion: @escaping (Result<UndoArchive, Error>) -> Void) {
        writer.async { [budget] in
            let result = autoreleasepool { Result { try UndoArchive(snapshot: snapshot, anchor: anchor, gpu: gpu, budget: budget) } }
            DispatchQueue.main.async { completion(result) }
        }
    }
}

extension Engine {
    private var hotUndoCost: Int {
        past.reduce(0) { $0 + ($1.hotSnapshot == nil ? 0 : $1.cost) }
            + future.reduce(0) { $0 + ($1.hotSnapshot == nil ? 0 : $1.cost) }
    }

    // Queues one write per engine and excludes the nearest step on either side when choosing new victims.
    func trimUndoMemory(underPressure: Bool = false) {
        let limit = 192 * 1024 * 1024
        if underPressure { drainingUndoHistory = true }
        let cost = hotUndoCost
        if undoArchiveBusy {
            // Sustained editing can outrun the disk writer. Bound the backlog without blocking a stroke.
            if cost > limit * 2 { discardExcessUndo(afterArchiveFailure: limit * 2) }
            return
        }
        guard drainingUndoHistory || cost > limit else { return }
        if let failure = lastUndoArchiveFailure, ProcessInfo.processInfo.systemUptime - failure < 30 {
            discardExcessUndo(afterArchiveFailure: limit)
            return
        }

        func candidate(in stack: [HistoryEntry]) -> (HistoryEntry, Snapshot, Snapshot)? {
            for (entry, next) in zip(stack, stack.dropFirst()) {
                if let before = entry.hotSnapshot, let anchor = next.hotSnapshot { return (entry, before, anchor) }
            }
            return nil
        }
        guard let (entry, before, adjacent) = candidate(in: past) ?? candidate(in: future) else {
            drainingUndoHistory = false
            return
        }
        undoArchiveBusy = true
        undoArchiveStore.save(before, relativeTo: adjacent, gpu: gpu) { [weak self, weak entry] result in
            guard let self else { return }
            self.undoArchiveBusy = false
            if let entry, self.past.contains(where: { $0 === entry }) || self.future.contains(where: { $0 === entry }) {
                switch result {
                case let .success(archive):
                    entry.contents = .cold(archive)
                    self.lastUndoArchiveFailure = nil
                case .failure:
                    self.lastUndoArchiveFailure = ProcessInfo.processInfo.systemUptime
                    self.discardExcessUndo(afterArchiveFailure: limit)
                    return
                }
            }
            self.trimUndoMemory()
        }
    }

    private func discardExcessUndo(afterArchiveFailure limit: Int) {
        drainingUndoHistory = false
        // Truncate only the far end to preserve the adjacent-state chain when disk space is exhausted.
        while hotUndoCost > limit {
            if past.count > 1 { past.removeFirst() }
            else if future.count > 1 { future.removeFirst() }
            else { break }
        }
    }
}
