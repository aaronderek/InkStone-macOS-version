import CoreGraphics
import Foundation
import Metal

struct Snapshot {
    let doc: Painting
    let mask: PixelMask?
}
final class HistoryEntry {
    enum Contents {
        case hot(Snapshot)
        case cold(UndoArchive)
    }
    var contents: Contents
    let cost: Int
    let label: String

    init(value: Snapshot, cost: Int, label: String) {
        contents = .hot(value)
        self.cost = cost
        self.label = label
    }
    var hotSnapshot: Snapshot? {
        if case let .hot(snapshot) = contents { return snapshot }
        return nil
    }
    func restored(relativeTo anchor: Snapshot, gpu: GPU) throws -> Snapshot {
        switch contents {
        case let .hot(snapshot): return snapshot
        case let .cold(archive): return try archive.restore(relativeTo: anchor, gpu: gpu)
        }
    }
}
final class Stroke {
    let before: Snapshot, settings: BrushSettings, tool: Tool, isErasing: Bool, id: UUID
    var onMask: Bool { before.doc.editingMask }
    let profile: BrushProfile
    let grainSeed: UInt32?
    private var dabIndex: UInt32 = 0
    private var previousBristleDab: V4?
    private var bristleTravel: Float = 0
    var liquify: LiquifyStroke?
    var coverage: [TileKey: MTLTexture] = [:]
    var smudgeTiles: [TileKey: MTLTexture] = [:]
    var touched = Set<TileKey>()
    init(_ doc: Painting, _ mask: PixelMask?, _ s: BrushSettings, _ t: Tool, erasing: Bool? = nil, grainSeed: UInt32?) {
        before = Snapshot(doc: doc, mask: mask)
        settings = s
        tool = t
        isErasing = erasing ?? (t == .eraser)
        id = doc.active
        profile = s.strokeProfile(for: t)
        let usesTexture = (t.isBrushStroke && (profile.tipShape == .grain || profile.tipShape == .bristle))
            || (t == .smudge && s.smudgeDither)
        self.grainSeed = usesTexture ? (grainSeed ?? .random(in: .min ... .max)) : nil
    }
    func applyTexturePhases(to dabs: inout [Dab]) {
        guard tool.isBrushStroke, let grainSeed else { return }
        // Advance before tile culling so both textures stay coherent across tile and input batches.
        if profile.tipShape == .bristle {
            for index in dabs.indices {
                let shape = dabs[index].shape
                if let previous = previousBristleDab {
                    // Continue the field in dab radii so brush size controls its scale.
                    bristleTravel += hypot(shape.x - previous.x, shape.y - previous.y) / ((shape.z + previous.z) * 0.5)
                }
                previousBristleDab = shape
                dabs[index].bristleTravel = bristleTravel
                dabs[index].grainPhase = grainSeed
            }
            return
        }
        for index in dabs.indices {
            var phase = grainSeed ^ (dabIndex &* 0x9e3779b9)
            phase = (phase ^ (phase >> 16)) &* 0x7feb352d
            phase = (phase ^ (phase >> 15)) &* 0x846ca68b
            dabs[index].grainPhase = phase ^ (phase >> 16)
            dabIndex &+= 1
        }
    }
    func previewTexturePhases(for dabs: [Dab]) -> [Dab] {
        guard tool.isBrushStroke, let grainSeed else { return dabs }
        var preview = dabs
        if profile.tipShape == .bristle {
            var previous = previousBristleDab
            var travel = bristleTravel
            for index in preview.indices {
                let shape = preview[index].shape
                if let prev = previous {
                    travel += hypot(shape.x - prev.x, shape.y - prev.y) / ((shape.z + prev.z) * 0.5)
                }
                previous = shape
                preview[index].bristleTravel = travel
                preview[index].grainPhase = grainSeed
            }
            return preview
        }
        var nextIndex = dabIndex
        for index in preview.indices {
            var phase = grainSeed ^ (nextIndex &* 0x9e3779b9)
            phase = (phase ^ (phase >> 16)) &* 0x7feb352d
            phase = (phase ^ (phase >> 15)) &* 0x846ca68b
            preview[index].grainPhase = phase ^ (phase >> 16)
            nextIndex &+= 1
        }
        return preview
    }
}
struct LiftedPatch {
    let core: CGRect
    let sampleBounds: CGRect
    let texture: MTLTexture
}

final class Floating {
    let id: UUID
    let bounds: CGRect
    let source: [LiftedPatch]
    let originalKeys: Set<TileKey>
    private let canvas: CGRect
    private(set) var transform = CGAffineTransform.identity
    private(set) var affectedKeys: Set<TileKey>
    private(set) var projected: [TileKey: [Int]] = [:]

    init(_ id: UUID, _ bounds: CGRect, _ source: [LiftedPatch], originalKeys: Set<TileKey>, canvas: CGRect) {
        self.id = id
        self.bounds = bounds
        self.source = source
        self.originalKeys = originalKeys
        self.canvas = canvas
        affectedKeys = originalKeys
    }

    func move(to matrix: CGAffineTransform) {
        transform = matrix
        projected.removeAll(keepingCapacity: true)
        affectedKeys = originalKeys
        for (i, patch) in source.enumerated() {
            // A linear sample can reach half a source pixel past the last pixel centre.
            let footprint = patch.core.insetBy(dx: -0.5, dy: -0.5).applying(matrix).integral
            for key in keys(in: footprint, canvas: canvas) {
                projected[key, default: []].append(i)
                affectedKeys.insert(key)
            }
        }
    }

    func snapshot() -> Floating {
        let copy = Floating(id, bounds, source, originalKeys: originalKeys, canvas: canvas)
        copy.transform = transform
        copy.affectedKeys = affectedKeys
        copy.projected = projected
        return copy
    }

    var corners: [CGPoint] {
        [
            CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY),
        ].map { $0.applying(transform) }
    }
}
final class Engine {
    private struct OpacityBackdrop {
        let layer: UUID
        let below: [UUID]
        let above: [UUID]
        var tiles: [TileKey: MTLTexture] = [:]
    }
    let gpu: GPU
    var doc: Painting
    var mask: PixelMask?
    var soloMask = false
    var stroke: Stroke?
    var willow: WillowStroke?
    var floating: Floating?
    var savedRevision: UUID
    var onCanvas: (() -> Void)?
    var onState: (() -> Void)?
    var onMessage: ((String) -> Void)?
    var onGPUError: ((GPUCommandFailure) -> Void)?
    private(set) var lastGPUError: GPUCommandFailure?
    private var gpuErrorObserverID: UUID?
    private var lastGPUErrorNotice: (message: String, time: TimeInterval)?
    var past: [HistoryEntry] = [], future: [HistoryEntry] = []
    lazy var undoArchiveStore = UndoArchiveStore()
    var undoArchiveBusy = false
    var drainingUndoHistory = false
    var lastUndoArchiveFailure: TimeInterval?
    private var blendPreview: (layer: UUID, mode: Blend)?
    private var opacityBackdrop: OpacityBackdrop?
    var dirty = Set<TileKey>()
    var cache: [TileKey: MTLTexture] = [:]
    private var sharedCacheKeys = Set<TileKey>()
    var ground: MTLTexture?
    var scratchTiles: [MTLTexture] = []
    var scratchIndex = 0
    private var lastCacheViewport: CGRect?
    var smudgeScratch: MTLTexture?
    private var smudgeFilterTextures: [MTLTexture] = []
    var transformPreview: [TileKey: MTLTexture] = [:]
    var stalePreview = Set<TileKey>()
    var prediction = StrokePredictionState()
    init(_ gpu: GPU, width: Int = 3000, height: Int = 4000) {
        self.gpu = gpu
        doc = Painting.blank(width, height)
        savedRevision = doc.revision
        gpuErrorObserverID = gpu.addCommandErrorObserver { [weak self] failure in
            self?.handleGPUCommandFailure(failure)
        }
    }
    deinit {
        if let id = gpuErrorObserverID {
            gpu.removeCommandErrorObserver(id)
        }
    }
    func clearGPUErrorState() {
        lastGPUError = nil
        lastGPUErrorNotice = nil
    }
    private func handleGPUCommandFailure(_ failure: GPUCommandFailure) {
        if let owner = failure.strokeOwner, owner != stroke?.liquify?.id { return }
        lastGPUError = failure
        var rolledBack = false
        if let activeStroke = stroke {
            doc = activeStroke.before.doc
            mask = activeStroke.before.mask
            stroke = nil
            rolledBack = true
        }
        if willow != nil {
            willow = nil
            rolledBack = true
        }
        blendPreview = nil
        releaseRenderCaches()
        invalidate()
        if rolledBack { onState?() }
        onGPUError?(failure)
        let message = failure.localizedDescription
        let now = ProcessInfo.processInfo.systemUptime
        if lastGPUErrorNotice?.message != message || now - (lastGPUErrorNotice?.time ?? 0) >= 0.3 {
            lastGPUErrorNotice = (message, now)
            onMessage?(message)
        }
    }
    var snapshot: Snapshot { Snapshot(doc: doc, mask: mask) }
    var edited: Bool { savedRevision != doc.revision || stroke != nil }
    func invalidate() {
        opacityBackdrop = nil
        dirty = doc.visiblePaintedKeys
        cache = cache.filter { dirty.contains($0.key) }
        sharedCacheKeys.formIntersection(cache.keys)
        ground = nil
        transformPreview.removeAll()
        stalePreview.removeAll()
        if let f = floating { dirty.formUnion(f.affectedKeys) }
        onCanvas?()
    }
    func invalidateAppearance(of id: UUID) {
        if opacityBackdrop?.layer != id { opacityBackdrop = nil }
        let subtree = doc.descendants(id)
        if subtree.contains(where: { doc.layers[$0]?.info.kind == .paper }) {
            invalidate()
            return
        }
        for layerID in subtree {
            if let layer = doc.layers[layerID] { dirty.formUnion(layer.occupiedKeys) }
        }
        if let f = floating, subtree.contains(f.id) { dirty.formUnion(f.affectedKeys) }
        onCanvas?()
    }
    func releaseRenderCaches() {
        opacityBackdrop = nil
        dirty.formUnion(cache.keys)
        cache.removeAll()
        sharedCacheKeys.removeAll()
        ground = nil
        scratchTiles.removeAll()
        scratchIndex = 0
        smudgeScratch = nil
        smudgeFilterTextures.removeAll()
        transformPreview.removeAll()
        lastCacheViewport = nil
        prediction.release()
    }
    func replace(_ p: Painting, saved: Bool = true) {
        willow = nil
        soloMask = false
        releaseRenderCaches()
        doc = p
        stroke = nil
        floating = nil
        mask = nil
        blendPreview = nil
        past = []
        future = []
        drainingUndoHistory = false
        lastUndoArchiveFailure = nil
        savedRevision = saved ? p.revision : UUID()
        invalidate()
        onState?()
    }
    func record(_ before: Snapshot, _ label: String, cost: Int = 0, changesPixels: Bool = true) {
        cancelWillow()
        if changesPixels { doc.revision = UUID() }
        let removedBytes = before.doc.layers.reduce(0) {
            $0 + (doc.layers[$1.key] == nil ? ($1.value.tiles.count + ($1.value.layerMask?.tiles.count ?? 0)) * tileBytes : 0)
        }
        // The hot-path estimate uses the driver's real RGBA8 tile allocation. The archive worker
        // compares texture identities before it reads or writes any pixels.
        let tileEstimate = (cost + removedBytes) / tileBytes
        let remainder = (cost + removedBytes) % tileBytes
        past.append(HistoryEntry(value: before, cost: tileEstimate * gpu.empty.allocatedSize + remainder, label: label))
        future.removeAll()
        if past.count > 72 { past.removeFirst(past.count - 72) }
        trimUndoMemory()
    }
    func restore(_ s: Snapshot) {
        willow = nil
        soloMask = false
        prediction.clear()
        doc = s.doc
        mask = s.mask
        stroke = nil
        floating = nil
        blendPreview = nil
        invalidate()
        onState?()
    }
    func undo() {
        if stroke?.liquify != nil { cancelLiquify(); return }
        if willow != nil { cancelWillow(); return }
        if floating != nil {
            cancelTransform()
            return
        }
        endStroke()
        guard let last = past.last else { return }
        let anchor = snapshot
        do {
            let target = try last.restored(relativeTo: anchor, gpu: gpu)
            past.removeLast()
            future.append(HistoryEntry(value: anchor, cost: last.cost, label: last.label))
            restore(target)
            trimUndoMemory()
        } catch {
            onMessage?("无法恢复撤销记录：" + error.localizedDescription)
        }
    }
    func redo() {
        guard floating == nil, let last = future.last else { return }
        if stroke?.liquify != nil { cancelLiquify() }
        let anchor = snapshot
        do {
            let target = try last.restored(relativeTo: anchor, gpu: gpu)
            future.removeLast()
            past.append(HistoryEntry(value: anchor, cost: last.cost, label: last.label))
            restore(target)
            trimUndoMemory()
        } catch {
            onMessage?("无法恢复重做记录：" + error.localizedDescription)
        }
    }
    @discardableResult func beginStroke(_ settings: BrushSettings, _ tool: Tool, erasing: Bool? = nil, grainSeed: UInt32? = nil) -> Bool {
        opacityBackdrop = nil
        guard floating == nil, let layer = doc.layers[doc.active], (layer.info.kind == .paint || doc.editingMask), doc.isVisible(doc.active)
        else {
            onMessage?("请选择可见的绘画图层")
            return false
        }
        let isErasing = (tool == .eraser) || (erasing ?? false)
        if !doc.editingMask && layer.info.alphaLock && isErasing {
            onMessage?("图层已锁定透明像素")
            return false
        }
        var ink = settings
        if doc.editingMask {
            ink.color = isErasing ? InkColor(hex: 0) : ink.color.grayscale
            ink.pigment = false
            ink.smudgeDither = false
        }
        stroke = Stroke(doc, mask, ink, tool, erasing: isErasing, grainSeed: grainSeed)
        return true
    }
    func endStroke() {
        let hadPrediction = prediction.isActive
        prediction.clear()
        guard let s = stroke else {
            if hadPrediction { onCanvas?() }
            return
        }
        if let liquify = s.liquify { finishLiquifyTiles(s, liquify) }
        stroke = nil
        if !s.touched.isEmpty {
            doc.layers[s.id]!.contentID = UUID()
            let action = (s.isErasing && s.tool == .brush) ? "透明色擦除" : s.tool.title
            record(s.before, (s.onMask ? "蒙版" : "") + action, cost: s.touched.count * tileBytes)
            onState?()
        }
        if hadPrediction { onCanvas?() }
    }
    func prepare(_ s: Stroke, _ key: TileKey, _ cb: MTLCommandBuffer) -> MTLTexture {
        prepare(s, key, cb, allocating: { gpu.texture() })
    }
    func prepare(_ s: Stroke, _ key: TileKey, _ cb: MTLCommandBuffer, allocating allocate: () throws -> MTLTexture) rethrows -> MTLTexture {
        if s.touched.contains(key) { return doc.layers[s.id]![s.onMask, key]! }
        let fresh = try allocate()
        s.touched.insert(key)
        let old = s.before.doc.layers[s.id]?[s.onMask, key]
        gpu.copy(old ?? gpu.empty, fresh, cb)
        doc.layers[s.id]![s.onMask, key] = fresh
        return fresh
    }
    func paint(_ dabs: [Dab]) {
        guard let s = stroke, !dabs.isEmpty else { return }
        let cb = gpu.command()
        cb.label = s.tool.title
        let limit = s.tool == .smudge ? 1 : 48
        var smudgeRegions = [TileKey: CGRect]()
        for offset in stride(from: 0, to: dabs.count, by: limit) {
            var batch = Array(dabs[offset..<min(dabs.count, offset + limit)])
            s.applyTexturePhases(to: &batch)
            encode(batch, s, cb, smudgeRegions: &smudgeRegions)
        }
        if !smudgeRegions.isEmpty { resolveSmudge(smudgeRegions, s, cb) }
        gpu.commit(cb, label: s.tool.title)
        onCanvas?()
    }
    private func smudgeTile(_ key: TileKey, _ s: Stroke, _ cb: MTLCommandBuffer, writable: Bool) -> MTLTexture {
        if let tile = s.smudgeTiles[key] { return tile }
        let original = s.before.doc.layers[s.id]?[s.onMask, key]
        if original == nil && !writable { return gpu.emptySmudge }
        let tile = gpu.texture(tileSide, tileSide, .rgba16Float)
        if let original {
            gpu.compute("loadSmudgeTile", cb, tileSide, tileSide) { e in
                e.setTexture(original, index: 0)
                e.setTexture(tile, index: 1)
            }
        } else {
            gpu.copy(gpu.emptySmudge, tile, cb)
        }
        s.smudgeTiles[key] = tile
        return tile
    }

    private func resolveSmudge(_ regions: [TileKey: CGRect], _ s: Stroke, _ cb: MTLCommandBuffer) {
        let lock = s.onMask || s.before.doc.layers[s.id]!.info.alphaLock
        let preserveCoverage = s.settings.axisLock || s.settings.drag <= 0
        var params = SIMD4<UInt32>(s.grainSeed ?? 0, s.settings.smudgeDither ? 1 : 0, mask == nil ? 0 : 1,
                                   lock ? 2 : (preserveCoverage ? 1 : 0))
        for (key, rect) in regions {
            var area = RegionGPU(rect, origin: key)
            gpu.compute("resolveSmudgeTile", cb, Int(rect.width), Int(rect.height)) { e in
                e.setTexture(s.smudgeTiles[key]!, index: 0)
                e.setTexture(s.before.doc.layers[s.id]?[s.onMask, key] ?? gpu.empty, index: 1)
                e.setTexture(doc.layers[s.id]?[s.onMask, key], index: 2)
                gpu.bindSelection(mask, to: e, textureIndex: 3)
                e.setBytes(&area, length: MemoryLayout<RegionGPU>.stride, index: 0)
                e.setBytes(&params, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 1)
            }
        }
    }

    private func filterSmudgeColor(_ source: MTLTexture, _ extent: V4, sigma: Float, scale: Int, _ cb: MTLCommandBuffer)
        -> (texture: MTLTexture, width: Float, height: Float)
    {
        let w = (Int(extent.x) + scale - 1) / scale, h = (Int(extent.y) + scale - 1) / scale
        if smudgeFilterTextures.isEmpty || smudgeFilterTextures[0].width < w || smudgeFilterTextures[0].height < h {
            smudgeFilterTextures = (0..<2).map { _ in gpu.texture(((w + 15) / 16) * 16, ((h + 15) / 16) * 16, .rgba16Float) }
        }
        let reduced = smudgeFilterTextures[0], horizontal = smudgeFilterTextures[1]
        var sourceArea = SIMD4(UInt32(extent.x), UInt32(extent.y), UInt32(scale), 0)
        gpu.compute("reduceSmudgeColor", cb, w, h) { e in
            e.setTexture(source, index: 0)
            e.setTexture(reduced, index: 1)
            e.setBytes(&sourceArea, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
        }

        let deviation = sigma / Float(scale)
        let reach = Int(ceil(2.5 * deviation))
        var weights = [SIMD2<Float>(0, 1)]
        var total: Float = 1
        // Pair consecutive Gaussian coefficients for one interpolated read per pair.
        for i in stride(from: 1, through: reach, by: 2) {
            let x = Float(i), y = Float(i + 1)
            let a = exp(-0.5 * (x / deviation) * (x / deviation))
            let b: Float = i < reach ? exp(-0.5 * (y / deviation) * (y / deviation)) : 0
            weights.append(SIMD2((x * a + y * b) / (a + b), a + b))
            total += 2 * (a + b)
        }
        for i in weights.indices { weights[i].y /= total }
        for axis in 0..<2 {
            var area = SIMD4(UInt32(w), UInt32(h), UInt32(weights.count), UInt32(axis))
            gpu.compute("filterSmudgeColor", cb, w, h) { e in
                e.setTexture(axis == 0 ? reduced : horizontal, index: 0)
                e.setTexture(axis == 0 ? horizontal : reduced, index: 1)
                e.setBytes(&area, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                weights.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            }
        }
        return (reduced, Float(w), Float(h))
    }

    private func encode(_ dabs: [Dab], _ s: Stroke, _ cb: MTLCommandBuffer, smudgeRegions: inout [TileKey: CGRect]) {
        let isSmudge = s.tool == .smudge
        let bounds = dabs.map { $0.bounds(for: s.tool) }
        let union = bounds.reduce(CGRect.null) { $0.union($1) }.intersection(doc.bounds)
        guard !union.isEmpty, !union.isNull else { return }
        let affected = keys(in: union, canvas: doc.bounds)
        let lock = s.onMask || s.before.doc.layers[s.id]!.info.alphaLock
        var source: MTLTexture?
        var scratchOrigin = CGPoint.zero
        var scratchExtent = V4(0, 0, 0, 0)
        var smudgeMargin: CGFloat = 0
        var filteredColor: MTLTexture?
        var filterStrength: Float = 0
        var filterScale = 1
        if isSmudge {
            // The outer ring in Engine.metal reaches 0.72 radii, or 0.74 with maximum drag.
            let radius = dabs[0].shape.z
            let fade = clamp((radius - 8) / 16, 0, 1)
            filterStrength = fade * fade * (3 - 2 * fade)
            let sigma = radius * 0.13
            // Cover each ring tap with a footprint wide enough to resolve thin lines.
            filterScale = sigma >= 8 ? 8 : (sigma >= 4 ? 4 : 2)
            let padding = filterStrength > 0 ? CGFloat(sigma * 2.5) + CGFloat(filterScale * 2) : 0
            smudgeMargin = CGFloat(radius) * 0.75 + 3 + padding
            var aligned = union.insetBy(dx: -smudgeMargin, dy: -smudgeMargin).integral
            if filterStrength > 0 {
                // Keep reduced texels on a stable document grid as the scratch bounds move.
                let scale = CGFloat(filterScale)
                let x = floor(aligned.minX / scale) * scale, y = floor(aligned.minY / scale) * scale
                aligned = CGRect(x: x, y: y, width: ceil(aligned.maxX / scale) * scale - x,
                                 height: ceil(aligned.maxY / scale) * scale - y)
            }
            let box = aligned.intersection(doc.bounds)
            let w = Int(box.width)
            let h = Int(box.height)
            scratchExtent = V4(Float(w), Float(h), 0, 0)
            if smudgeScratch == nil || smudgeScratch!.width < w || smudgeScratch!.height < h {
                smudgeScratch = gpu.texture(((w + 31) / 32) * 32, ((h + 31) / 32) * 32, .rgba16Float)
            }
            let scratch = smudgeScratch!
            // Read the working tiles, including fractional color and alpha from earlier dabs.
            let sources = keys(in: box, canvas: doc.bounds).map { ($0, smudgeTile($0, s, cb, writable: false)) }
            guard let blit = cb.makeBlitCommandEncoder() else { return }
            // Every pixel in the active scratch extent is overwritten, including missing tiles.
            for (key, source) in sources {
                let rect = box.intersection(key.rect)
                gpu.copy(
                    source, scratch, using: blit, from: CGPoint(x: rect.minX - key.rect.minX, y: rect.minY - key.rect.minY),
                    to: CGPoint(x: rect.minX - box.minX, y: rect.minY - box.minY), size: rect.size)
            }
            blit.endEncoding()
            source = scratch
            scratchOrigin = box.origin
            if filterStrength > 0 {
                let result = filterSmudgeColor(scratch, scratchExtent, sigma: sigma, scale: filterScale, cb)
                filteredColor = result.texture
                scratchExtent.z = result.width
                scratchExtent.w = result.height
            }
        }
        for key in affected {
            var local: [Dab] = []
            var box = CGRect.null
            for (d, dabBounds) in zip(dabs, bounds) where dabBounds.intersects(key.rect) {
                local.append(d)
                box = box.union(dabBounds)
            }
            box = box.intersection(key.rect).intersection(doc.bounds)
            if let mask { box = box.intersection(mask.bounds) }
            guard !box.isNull, !box.isEmpty else { continue }
            let old = s.before.doc.layers[s.id]?[s.onMask, key]
            if isSmudge {
                // Unlocked smudge carries paint (color + alpha) into bare tiles, so allocate an empty tile
                // whenever painted pixels lie within reach of this tile's dab area.
                if doc.layers[s.id]?[s.onMask, key] == nil {
                    if lock { continue }
                    let reach = keys(in: box.insetBy(dx: -smudgeMargin, dy: -smudgeMargin), canvas: doc.bounds)
                    if !reach.contains(where: { doc.layers[s.id]?.tiles[$0] != nil }) { continue }
                }
            } else if (lock || s.isErasing) && old == nil {
                continue
            }
            let layerTile = prepare(s, key, cb)
            let dst = isSmudge ? smudgeTile(key, s, cb, writable: true) : layerTile
            if !isSmudge && s.coverage[key] == nil {
                let t = gpu.texture(tileSide, tileSide, .r16Float)
                gpu.fill(t, .zero, cb)
                s.coverage[key] = t
            }
            let r = box.offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            if isSmudge { smudgeRegions[key] = smudgeRegions[key, default: .null].union(r) }
            var area = RegionGPU(r, origin: key, scratch: scratchOrigin)
            let grain = s.profile.grain
            let pressureOpacity = s.tool.isBrushStroke && s.profile.pressureOpacityEnabled
            let flags = PaintGPU.flags(alphaLocked: lock, erasing: !s.onMask && s.isErasing, pigment: !s.isErasing && s.settings.pigment)
                | (pressureOpacity ? 8 : 0)
            var params = PaintGPU(
                color: isSmudge ? scratchExtent : s.settings.color.vec,
                controls: V4(s.settings.opacity, s.settings.axisLock ? 0 : s.settings.drag * 0.32,
                             isSmudge ? Float(filterScale) : s.profile.hardness, filterStrength),
                flags: SIMD4(UInt32(s.profile.tipShape.rawValue), UInt32(local.count), mask == nil ? 0 : 1, flags),
                grain: V4(grain.intensity, 1 / clamp(grain.size, 1, 4), 0, 0))
            gpu.compute(isSmudge ? "smudge" : "paint", cb, Int(r.width), Int(r.height)) { e in
                e.setTexture(dst, index: 0)
                e.setTexture(isSmudge ? source : (old ?? gpu.empty), index: 1)
                if isSmudge {
                    gpu.bindSelection(mask, to: e, textureIndex: 2)
                    e.setTexture(filteredColor ?? source, index: 3)
                } else {
                    e.setTexture(s.coverage[key], index: 2)
                    gpu.bindSelection(mask, to: e, textureIndex: 3)
                }
                e.setBytes(&area, length: MemoryLayout<RegionGPU>.stride, index: 0)
                e.setBytes(&params, length: MemoryLayout<PaintGPU>.stride, index: 1)
                local.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 2) }
            }
            dirty.insert(key)
        }
    }
    func temp() -> MTLTexture {
        if scratchIndex == scratchTiles.count { scratchTiles.append(gpu.texture()) }
        defer { scratchIndex += 1 }
        return scratchTiles[scratchIndex]
    }
    func composite(_ dst: MTLTexture, _ src: MTLTexture, _ info: LayerInfo, _ cb: MTLCommandBuffer, atop: Bool = false) {
        let mode = blendPreview?.layer == info.id ? blendPreview?.mode ?? info.blend : info.blend
        gpu.compute("composite", cb, tileSide, tileSide) { e in
            var p = V4(info.opacity, Float(mode.rawValue), atop ? 1 : 0, 0)
            e.setTexture(dst, index: 0)
            e.setTexture(src, index: 1)
            e.setBytes(&p, length: 16, index: 0)
        }
    }
    @discardableResult func previewBlend(_ mode: Blend?, on id: UUID? = nil) -> Bool {
        let previous = blendPreview
        if let id, let mode, let info = doc.layers[id]?.info, mode != info.blend {
            blendPreview = (id, mode)
        } else {
            blendPreview = nil
        }
        guard previous?.layer != blendPreview?.layer || previous?.mode != blendPreview?.mode else { return false }
        for id in Set([previous?.layer, blendPreview?.layer].compactMap { $0 }) { invalidateAppearance(of: id) }
        return true
    }
    func content(_ id: UUID, _ key: TileKey, _ cb: MTLCommandBuffer,
                 replacing preview: (layer: UUID, tile: MTLTexture)? = nil) -> MTLTexture? {
        guard let layer = doc.layers[id], layer.info.visible else { return nil }
        let mask = layer.layerMask
        let previewIsMask = preview?.layer == id && doc.editingMask && doc.active == id
        guard let source = rawContent(layer, key, cb, previewIsMask ? nil : preview) else { return nil }
        if let mask, mask.enabled {
            let movedMask: MTLTexture? = doc.editingMask ? transformedTile(id, key, cb) : nil
            let coverage: MTLTexture? = previewIsMask ? preview?.tile : movedMask ?? mask.tiles[key]
            if coverage == nil && mask.background == 255 { return source }
            if coverage == nil && mask.background == 0 { return nil }
            let result = temp()
            gpu.maskPixels(source, by: coverage ?? mask.base, into: result, cb)
            return result
        }
        return source
    }

    private func rawContent(_ layer: Layer, _ key: TileKey, _ cb: MTLCommandBuffer,
                            _ preview: (layer: UUID, tile: MTLTexture)?) -> MTLTexture? {
        let id = layer.info.id
        switch layer.info.kind {
        case .paper: return gpu.paper
        case .paint:
            if let preview, preview.layer == id { return preview.tile }
            if !doc.editingMask, let tile = transformedTile(id, key, cb) { return tile }
            return layer.tiles[key]
        case .group:
            let dest = temp()
            gpu.fill(dest, .zero, cb)
            compose(layer.info.children, key, cb, into: dest, replacing: preview)
            return dest
        }
    }
    func transformedTile(_ id: UUID, _ key: TileKey, _ cb: MTLCommandBuffer) -> MTLTexture? {
        guard let f = floating, f.id == id, !f.transform.isIdentity, key.x >= 0, f.affectedKeys.contains(key)
        else { return nil }
        if let tile = transformPreview[key], !stalePreview.contains(key) { return tile }
        let tile = transformPreview[key] ?? gpu.texture()
        warp(key, f, cb, into: tile)
        transformPreview[key] = tile
        stalePreview.remove(key)
        return tile
    }
    func compose(_ ids: [UUID], _ key: TileKey, _ cb: MTLCommandBuffer, into dst: MTLTexture,
                 replacing preview: (layer: UUID, tile: MTLTexture)? = nil) {
        var i = 0
        while i < ids.count {
            let baseID = ids[i]
            let base = doc.layers[baseID]!.info
            var end = i + 1
            while end < ids.count && doc.layers[ids[end]]!.info.clipped { end += 1 }
            let mark = scratchIndex
            if !base.clipped, let src = content(baseID, key, cb, replacing: preview) {
                if end == i + 1 {
                    composite(dst, src, base, cb)
                } else {
                    let combined = temp()
                    gpu.copy(src, combined, cb)
                    composeClips(ids[(i + 1)..<end], key, cb, into: combined, replacing: preview)
                    composite(dst, combined, base, cb)
                }
            }
            scratchIndex = mark
            i = end
        }
    }
    func composeClips(_ ids: ArraySlice<UUID>, _ key: TileKey, _ cb: MTLCommandBuffer, into dst: MTLTexture,
                      replacing preview: (layer: UUID, tile: MTLTexture)? = nil) {
        for id in ids {
            let mark = scratchIndex
            if let source = content(id, key, cb, replacing: preview) {
                composite(dst, source, doc.layers[id]!.info, cb, atop: true)
            }
            scratchIndex = mark
        }
    }
    func updateGround(_ cb: MTLCommandBuffer) {
        if ground == nil {
            let g = gpu.texture()
            gpu.fill(g, .zero, cb)
            scratchIndex = 0
            compose(doc.roots, TileKey(x: -1, y: -1), cb, into: g)
            ground = g
        }
    }
    func beginOpacityAdjustment(_ id: UUID) {
        opacityBackdrop = nil
        guard var index = doc.roots.firstIndex(of: id), floating == nil, blendPreview == nil else { return }
        // Keep a clipping chain together so its base and its clipped children still composite as one.
        while index > 0, doc.layers[doc.roots[index]]?.info.clipped == true { index -= 1 }
        guard index >= 3 else { return }
        opacityBackdrop = OpacityBackdrop(layer: id, below: Array(doc.roots[..<index]), above: Array(doc.roots[index...]))
    }
    func endOpacityAdjustment() { opacityBackdrop = nil }

    func composeTile(_ key: TileKey, into dst: MTLTexture, _ cb: MTLCommandBuffer) {
        if let above = opacityBackdrop?.above {
            var base = opacityBackdrop?.tiles[key]
            if base == nil, let below = opacityBackdrop?.below,
               opacityBackdrop!.tiles.count < gpu.opacityBackdropBudgetBytes / gpu.empty.allocatedSize {
                let texture = gpu.texture()
                gpu.fill(texture, .zero, cb)
                scratchIndex = 0
                compose(below, key, cb, into: texture)
                opacityBackdrop?.tiles[key] = texture
                base = texture
            }
            if let base {
                gpu.copy(base, dst, cb)
                scratchIndex = 0
                compose(above, key, cb, into: dst)
                return
            }
        }
        gpu.fill(dst, .zero, cb)
        scratchIndex = 0
        compose(doc.roots, key, cb, into: dst)
    }
    func updateCache(_ cb: MTLCommandBuffer, in viewport: CGRect? = nil) {
        updateGround(cb)
        if let viewport, viewport != lastCacheViewport, cache.count > 256 {
            let nearby = viewport.insetBy(dx: -CGFloat(tileSide), dy: -CGFloat(tileSide))
            for key in cache.keys where !nearby.intersects(key.rect) {
                cache.removeValue(forKey: key)
                sharedCacheKeys.remove(key)
                dirty.insert(key)
            }
        }
        lastCacheViewport = viewport
        let needed = viewport.map { region in dirty.filter { region.intersects($0.rect) } } ?? dirty
        // Within a single frame the layer tree and its blend settings are fixed. Identical
        // source textures therefore produce identical output. Keep signature work bounded.
        let compareTiles = needed.count >= 8 && doc.layers.count * needed.count <= 65_536 && floating == nil
        let layers = compareTiles ? doc.layers.values.filter { $0.info.kind == .paint } : []
        let masks = compareTiles ? doc.layers.values.compactMap(\.layerMask).filter(\.enabled) : []
        var representative: [[ObjectIdentifier?]: TileKey] = [:]
        for key in needed {
            if compareTiles {
                var sources = layers.map { $0.tiles[key].map(ObjectIdentifier.init) }
                sources.append(contentsOf: masks.map { $0.tiles[key].map(ObjectIdentifier.init) })
                if let first = representative[sources], let tile = cache[first] {
                    cache[key] = tile
                    sharedCacheKeys.insert(first)
                    sharedCacheKeys.insert(key)
                    continue
                }
                representative[sources] = key
            }
            let dst = writableCachedTile(key)
            composeTile(key, into: dst, cb)
        }
        dirty.subtract(needed)
    }
    private func writableCachedTile(_ key: TileKey) -> MTLTexture {
        if sharedCacheKeys.remove(key) == nil, let existing = cache[key] { return existing }
        let tile = gpu.texture()
        cache[key] = tile
        return tile
    }
    private func readMergedBackground() throws -> UInt32 {
        let fence = gpu.command()
        updateGround(fence)
        try gpu.commitAndWait(fence, label: "读取画布背景")
        var pixel: UInt32 = 0
        ground!.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        return pixel
    }

    // The caller supplies either the full image or one band. Only eight uncached tiles are in flight.
    private func readMergedRow(_ tileY: Int, into band: UnsafeMutableRawBufferPointer,
                               background: UInt32, workTiles: inout [MTLTexture]) throws {
        band.bindMemory(to: UInt32.self).initialize(repeating: background)
        let columns = (doc.width + tileSide - 1) / tileSide
        func read(_ tile: MTLTexture, at x: Int) {
            let w = min(tileSide, doc.width - x * tileSide)
            let h = min(tileSide, doc.height - tileY * tileSide)
            tile.getBytes(band.baseAddress!.advanced(by: x * tileSide * 4), bytesPerRow: doc.width * 4,
                          from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        for start in stride(from: 0, to: columns, by: 8) {
            try autoreleasepool {
                var command: MTLCommandBuffer?
                var pending: [(x: Int, tile: MTLTexture)] = []
                var workIndex = 0
                for x in start..<min(start + 8, columns) {
                    let key = TileKey(x: x, y: tileY)
                    guard dirty.contains(key) else {
                        if let cached = cache[key] { read(cached, at: x) }
                        continue
                    }
                    let tile: MTLTexture
                    if cache[key] != nil {
                        tile = writableCachedTile(key)
                    } else {
                        if workIndex == workTiles.count { workTiles.append(try gpu.documentTile()) }
                        tile = workTiles[workIndex]
                        workIndex += 1
                    }
                    let cb = command ?? gpu.command()
                    command = cb
                    composeTile(key, into: tile, cb)
                    pending.append((x, tile))
                }
                guard let command else { return }
                try gpu.commitAndWait(command, label: "合成画布像素")
                for (x, tile) in pending {
                    read(tile, at: x)
                    let key = TileKey(x: x, y: tileY)
                    if cache[key] != nil { dirty.remove(key) }
                }
            }
        }
    }

    func readMergedPixels() throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: doc.width * doc.height * 4)
        let background = try readMergedBackground()
        var workTiles: [MTLTexture] = []
        try bytes.withUnsafeMutableBytes { full in
            for y in stride(from: 0, to: doc.height, by: tileSide) {
                let range = (y * doc.width * 4)..<(min(y + tileSide, doc.height) * doc.width * 4)
                try readMergedRow(y / tileSide, into: UnsafeMutableRawBufferPointer(rebasing: full[range]),
                                  background: background, workTiles: &workTiles)
            }
        }
        return bytes
    }

    func mergedPixels() -> [UInt8] {
        do { return try readMergedPixels() }
        catch {
            onMessage?(error.localizedDescription)
            return []
        }
    }

    func forEachMergedBand(progress: Progress?, _ consume: (inout Data, Int) throws -> Void) throws {
        let background = try readMergedBackground()
        var workTiles: [MTLTexture] = []
        let rowBytes = doc.width * 4
        var band = Data(count: rowBytes * min(tileSide, doc.height))
        for y in stride(from: 0, to: doc.height, by: tileSide) {
            if progress?.isCancelled == true { throw CocoaError(.userCancelled) }
            let rows = min(tileSide, doc.height - y)
            let count = rows * rowBytes
            try band.withUnsafeMutableBytes { raw in
                try readMergedRow(y / tileSide, into: UnsafeMutableRawBufferPointer(rebasing: raw[..<count]),
                                  background: background, workTiles: &workTiles)
            }
            try consume(&band, count)
            progress?.completedUnitCount = Int64(y + rows)
        }
    }
    func sample(_ point: CGPoint, source: EyedropperSampleSource = .allLayers) -> InkColor? {
        guard doc.bounds.contains(point) else { return nil }
        switch source {
        case .allLayers:
            return sampleAllLayers(point)
        case .currentLayer:
            return sampleCurrentLayer(point)
        }
    }
    private func sampleAllLayers(_ point: CGPoint) -> InkColor? {
        let x = Int(point.x), y = Int(point.y)
        let key = TileKey(x: x / tileSide, y: y / tileSide)
        let cb = gpu.command()
        updateGround(cb)
        let tile: MTLTexture
        if dirty.remove(key) != nil {
            tile = writableCachedTile(key)
            composeTile(key, into: tile, cb)
        } else {
            tile = cache[key] ?? ground!
        }
        do {
            try gpu.commitAndWait(cb, label: "吸管取色")
        } catch {
            dirty.insert(key)
            return nil
        }
        return unpremultipliedColor(from: tile, x: x % tileSide, y: y % tileSide)
    }
    private func sampleCurrentLayer(_ point: CGPoint) -> InkColor? {
        let id = doc.active
        guard let layer = doc.layers[id], doc.isVisible(id), layer.info.opacity > 0 else { return nil }
        let x = Int(point.x), y = Int(point.y)
        let key = TileKey(x: x / tileSide, y: y / tileSide)
        let lx = x % tileSide, ly = y % tileSide

        var syncedGPU = false
        if let layerMask = layer.layerMask, layerMask.enabled {
            let maskValue: UInt8
            let movedMaskTile: MTLTexture?
            if doc.editingMask, let f = floating, f.id == id, !f.transform.isIdentity, f.affectedKeys.contains(key) {
                let cb = gpu.command()
                movedMaskTile = transformedTile(id, key, cb)
                if movedMaskTile != nil {
                    do {
                        try gpu.commitAndWait(cb, label: "当前图层蒙版吸管取色")
                        syncedGPU = true
                    } catch {
                        return nil
                    }
                }
            } else {
                movedMaskTile = nil
            }
            if let maskTile = movedMaskTile ?? layerMask.tiles[key] {
                if !syncedGPU {
                    do {
                        try gpu.syncChecked()
                        syncedGPU = true
                    } catch {
                        return nil
                    }
                }
                var rgba: UInt32 = 0
                maskTile.getBytes(&rgba, bytesPerRow: 4, from: MTLRegionMake2D(lx, ly, 1, 1), mipmapLevel: 0)
                maskValue = UInt8(truncatingIfNeeded: rgba)
            } else {
                maskValue = layerMask.background
            }
            guard maskValue > 0 else { return nil }
        }

        switch layer.info.kind {
        case .paper:
            return InkColor(1, 1, 1)
        case .paint:
            if !doc.editingMask, let f = floating, f.id == id, !f.transform.isIdentity, f.affectedKeys.contains(key) {
                let cb = gpu.command()
                guard let tile = transformedTile(id, key, cb) else { return nil }
                do {
                    try gpu.commitAndWait(cb, label: "当前图层吸管取色")
                } catch {
                    return nil
                }
                return unpremultipliedColor(from: tile, x: lx, y: ly)
            }
            guard let tile = layer.tiles[key] else { return nil }
            if !syncedGPU {
                do {
                    try gpu.syncChecked()
                } catch {
                    return nil
                }
            }
            return unpremultipliedColor(from: tile, x: lx, y: ly)
        case .group:
            let cb = gpu.command()
            let dst = gpu.texture()
            gpu.fill(dst, .zero, cb)
            scratchIndex = 0
            compose(layer.info.children, key, cb, into: dst)
            do {
                try gpu.commitAndWait(cb, label: "当前图层组吸管取色")
            } catch {
                return nil
            }
            return unpremultipliedColor(from: dst, x: lx, y: ly)
        }
    }
    private func unpremultipliedColor(from tile: MTLTexture, x: Int, y: Int) -> InkColor? {
        var c = (UInt8(0), UInt8(0), UInt8(0), UInt8(0))
        tile.getBytes(&c, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        guard c.3 > 0 else { return nil }
        let a = Float(c.3)
        return InkColor(clamp(Float(c.0) / a, 0, 1), clamp(Float(c.1) / a, 0, 1), clamp(Float(c.2) / a, 0, 1))
    }
    func wandSourceReader(sampleAllLayers: Bool) -> () throws -> [UInt8] {
        // A selection worker only reads frozen layer versions. Its scratch and composite targets
        // are private so interactive painting can keep using the original engine.
        let reader = Engine(gpu, width: 1, height: 1)
        reader.doc = doc
        reader.blendPreview = blendPreview
        if let current = floating {
            reader.floating = current.snapshot()
            reader.mask = mask
        }
        return {
            if reader.doc.editingMask && !sampleAllLayers, let plane = reader.doc.layers[reader.doc.active]?.layerMask {
                return try reader.readTilePixels(plane.tiles, background: UInt32(plane.background) * 0x010101 | 0xff000000)
            }
            if !sampleAllLayers {
                guard let group = reader.doc.layers[reader.doc.active], group.info.kind == .group else {
                    return try reader.readActiveLayerPixels()
                }
                reader.doc.roots = group.info.children
            }
            reader.dirty = reader.doc.visiblePaintedKeys
            if let copy = reader.floating { reader.dirty.formUnion(copy.affectedKeys) }
            return try reader.readMergedPixels()
        }
    }
    func setSelection(_ new: [UInt8]?, _ op: MaskOp = .replace, in region: CGRect? = nil) {
        let selection = new.map { bytes -> PixelMask in
            if op == .replace || mask == nil { return PixelMask(bytes, doc.width, doc.height, gpu, in: region) }
            let combined = PixelMask.combine(mask, bytes, op, in: region)
            return PixelMask(combined, doc.width, doc.height, gpu)
        }
        applySelection(selection)
    }
    func applySelection(_ selection: PixelMask?) {
        if stroke?.liquify != nil { endStroke() }
        let before = snapshot
        mask = selection
        record(before, "选区", cost: (before.mask?.residentBytes ?? 0), changesPixels: false)
        onCanvas?()
        onState?()
    }
    func selectAlpha(_ id: UUID, _ op: MaskOp = .replace) {
        guard let layer = doc.layers[id] else { return }
        var bytes = [UInt8](repeating: layer.info.kind == .paper ? 255 : 0, count: doc.width * doc.height)
        let cb = gpu.command()
        var list: [TileKey: MTLTexture] = [:]
        var defaultGroup: MTLTexture?
        if layer.info.kind == .group {
            let defaultTile = gpu.texture()
            gpu.fill(defaultTile, .zero, cb)
            scratchIndex = 0
            compose(layer.info.children, TileKey(x: -1, y: -1), cb, into: defaultTile)
            defaultGroup = defaultTile
            for key in doc.paintedKeys {
                let dst = gpu.texture()
                gpu.fill(dst, .zero, cb)
                scratchIndex = 0
                compose(layer.info.children, key, cb, into: dst)
                list[key] = dst
            }
        } else {
            list = layer.tiles
        }
        do {
            try gpu.commitAndWait(cb, label: "载入图层透明度")
        } catch {
            return
        }
        if let defaultGroup {
            var pixel: UInt32 = 0
            defaultGroup.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
            bytes = [UInt8](repeating: UInt8(pixel >> 24), count: doc.width * doc.height)
        }
        for (k, t) in list {
            let data = gpu.tileData(t)
            let rect = k.rect.intersection(doc.bounds)
            data.withUnsafeBytes { p in
                let v = p.bindMemory(to: UInt8.self)
                for y in 0..<Int(rect.height) {
                    for x in 0..<Int(rect.width) {
                        bytes[(y + Int(rect.minY)) * doc.width + x + Int(rect.minX)] = v[(y * tileSide + x) * 4 + 3]
                    }
                }
            }
        }
        setSelection(bytes, op)
    }
}
