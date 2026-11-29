import CoreGraphics
import Foundation
import Metal

enum LiquifyMode: Int, CaseIterable, Codable {
    case push, expand, pinch, clockwise, counterclockwise

    var title: String {
        switch self {
        case .push: return "推移"
        case .expand: return "膨胀"
        case .pinch: return "收缩"
        case .clockwise: return "顺时针旋转"
        case .counterclockwise: return "逆时针旋转"
        }
    }

    func displayedWithReflection(_ reflected: Bool) -> Self {
        guard reflected else { return self }
        if self == .clockwise { return .counterclockwise }
        if self == .counterclockwise { return .clockwise }
        return self
    }

    var hint: String {
        self == .push ? "沿拖动方向推移像素" : "点按、按住或拖动以" + title
    }
}

// One inverse displacement field per contact. Only visited tiles own field storage.
// Source tiles belong to the immutable undo snapshot, including the layer mask's uniform base.
final class LiquifyStroke {
    static let sizes: ClosedRange<CGFloat> = 8...1024
    let id = UUID()
    let mode: LiquifyMode
    let radius: CGFloat
    var previous: Sample
    let originals: MTLBuffer
    let changedTiles: MTLBuffer
    let columns: Int
    var anchor: Sample
    var travel: CGFloat = 0
    var previewBounds: CGRect = .null
    private let pending = DispatchGroup()
    private let lock = NSLock()
    private var failed = false

    func submit(_ cb: MTLCommandBuffer, gpu: GPU) {
        pending.enter()
        gpu.commit(cb, label: "液化", strokeOwner: id) { [self] ok in
            if !ok {
                lock.lock()
                failed = true
                lock.unlock()
            }
            pending.leave()
        }
    }

    func completedSuccessfully() -> Bool {
        pending.wait()
        return !failed
    }

    var selectionSink: MTLTexture?
    let resources: [MTLResource]
    var field: [TileKey: MTLTexture] = [:]
    var scratch: MTLTexture?

    init?(_ stroke: Stroke, _ gpu: GPU, mode: LiquifyMode, size: CGFloat, start: Sample) {
        let doc = stroke.before.doc
        guard let layer = doc.layers[stroke.id] else { return nil }
        self.mode = mode
        radius = clamp(size, Self.sizes.lowerBound, Self.sizes.upperBound) / 2
        anchor = start
        previous = start
        let tiles = stroke.onMask ? layer.layerMask!.tiles : layer.tiles
        let base = stroke.onMask ? layer.layerMask!.base : gpu.empty
        columns = (doc.width + tileSide - 1) / tileSide
        let count = columns * ((doc.height + tileSide - 1) / tileSide)
        guard let table = gpu.device.makeBuffer(length: count * MemoryLayout<MTLResourceID>.stride, options: .storageModeShared),
              let changes = gpu.device.makeBuffer(length: count * MemoryLayout<UInt32>.stride, options: .storageModeShared)
        else { return nil }
        changedTiles = changes
        memset(changes.contents(), 0, changes.length)
        let entries = table.contents().bindMemory(to: MTLResourceID.self, capacity: count)
        entries.initialize(repeating: base.gpuResourceID, count: count)
        var unique: [ObjectIdentifier: MTLResource] = [ObjectIdentifier(base): base]
        for (key, texture) in tiles {
            entries[key.y * columns + key.x] = texture.gpuResourceID
            unique[ObjectIdentifier(texture)] = texture
        }
        originals = table
        resources = Array(unique.values)
    }
}

extension Engine {
    func beginLiquify(_ start: Sample, mode: LiquifyMode, size: CGFloat) -> Bool {
        guard stroke == nil, doc.bounds.contains(start.point), beginStroke(BrushSettings(), .liquify),
              let stroke else { return false }
        let layer = stroke.before.doc.layers[stroke.id]!
        let empty = stroke.onMask ? layer.layerMask!.tiles.isEmpty : layer.tiles.isEmpty
        guard !empty else {
            self.stroke = nil
            onMessage?(stroke.onMask ? "当前蒙版为均匀填色" : "当前图层没有可液化的像素")
            return false
        }
        guard let state = LiquifyStroke(stroke, gpu, mode: mode, size: size, start: start) else {
            self.stroke = nil
            onMessage?("内存不足，无法开始液化")
            return false
        }
        stroke.liquify = state
        if mode != .push {
            let dab = V4(Float(start.point.x), Float(start.point.y), 0.16 * clamp(start.pressure, 0, 1), 0)
            return submitLiquify(dab, stroke, state, checkpoint: true)
        }
        return true
    }

    func moveLiquify(_ sample: Sample) {
        guard let stroke, let state = stroke.liquify else { return }
        let last = state.previous, r = state.radius
        let next = sample
        guard next.point.x.isFinite, next.point.y.isFinite, next.time.isFinite, next.pressure.isFinite else { return }
        state.previous = next
        let distance = last.point.distance(next.point)
        let dt = clamp(next.time - last.time, 0, 0.1)
        guard distance > 0 || (state.mode != .push && dt > 0) else { return }

        // Fixed travel checkpoints keep geometry independent of event packet boundaries.
        // The unfinished arc is a replaceable preview against the last committed field.
        let spacing = max(1, r * 0.18)
        let length = distance + (state.mode == .push ? 0 : CGFloat(dt * 0.95 / 0.72) * r)
        guard length > 0 else { return }
        var consumed: CGFloat = 0
        func dab(to point: Sample, travel: CGFloat) -> V4 {
            let gain = 0.18 + 0.82 * clamp(point.pressure, 0, 1)
            let step = state.mode == .push ? (point.point.vec - state.anchor.point.vec) * gain
                : V2(Float(0.72 * travel / r) * gain, 0)
            return V4(Float(point.point.x), Float(point.point.y), step.x, step.y)
        }
        func interpolated(at offset: CGFloat) -> Sample {
            let f = min(1, offset / length)
            var point = next
            point.point = CGPoint(x: last.point.x + (next.point.x - last.point.x) * f,
                                  y: last.point.y + (next.point.y - last.point.y) * f)
            point.pressure = last.pressure + (next.pressure - last.pressure) * Float(f)
            return point
        }
        // Skip invisible checkpoints only after interpolation. Clamping endpoints would
        // change the slope of a diagonal drag crossing the canvas boundary.
        let visible = doc.bounds.insetBy(dx: -r - 2, dy: -r - 2)
        while state.travel + length - consumed >= spacing {
            let start = interpolated(at: consumed).point
            let end = next.point
            if state.previewBounds.isNull,
               max(start.x,end.x) < visible.minX || min(start.x,end.x) > visible.maxX
                || max(start.y,end.y) < visible.minY || min(start.y,end.y) > visible.maxY {
                let steps = floor((state.travel + length - consumed) / spacing)
                consumed += steps * spacing - state.travel
                state.anchor = interpolated(at: consumed)
                state.travel = 0
                break
            }
            consumed += spacing - state.travel
            let point = interpolated(at: consumed)
            guard submitLiquify(dab(to: point, travel: spacing), stroke, state, checkpoint: true) else { return }
            state.anchor = point
            state.travel = 0
        }
        state.travel += max(0, length - consumed)
        if state.travel > 0 {
            _ = submitLiquify(dab(to: next, travel: state.travel), stroke, state, checkpoint: false)
        }
    }

    func cancelLiquify() {
        guard let stroke, stroke.liquify != nil else { return }
        self.stroke = nil
        if !stroke.touched.isEmpty {
            doc = stroke.before.doc
            invalidate()
            onState?()
        }
    }

    // Only materialize undo and document tiles that actually changed. The final GPU fence
    // is at lift-off, so no pixel readback or CPU/GPU wait is required during dragging.
    func finishLiquifyTiles(_ stroke: Stroke, _ state: LiquifyStroke) {
        let layer = stroke.before.doc.layers[stroke.id]!
        let originals = stroke.onMask ? layer.layerMask!.tiles : layer.tiles
        if !stroke.touched.isEmpty {
            let compare = gpu.command()
            for key in stroke.touched {
                gpu.compute("compareLiquifyTile", compare, tileSide, tileSide) { e in
                    e.setTexture(layer[stroke.onMask, key] ?? gpu.empty, index: 0)
                    e.setTexture(doc.layers[stroke.id]![stroke.onMask, key], index: 1)
                    e.setBuffer(state.changedTiles, offset: (key.y * state.columns + key.x) * 4, index: 0)
                }
            }
            state.submit(compare, gpu: gpu)
        }
        let success = state.completedSuccessfully()
        let flags = state.changedTiles.contents().assumingMemoryBound(to: UInt32.self)
        for key in stroke.touched where !success || flags[key.y * state.columns + key.x] == 0 {
            doc.layers[stroke.id]![stroke.onMask, key] = originals[key]
            stroke.touched.remove(key)
        }
        if !success {
            invalidate()
            onMessage?("图形命令未完成，已还原本笔液化")
        }
    }

    private func submitLiquify(_ dab: V4, _ stroke: Stroke, _ state: LiquifyStroke, checkpoint: Bool) -> Bool {
        do {
            try renderLiquify(dab, stroke, state, checkpoint: checkpoint)
            return true
        } catch {
            cancelLiquify()
            onMessage?("可用内存不足，已还原本笔液化")
            return false
        }
    }

    private func renderLiquify(_ dab: V4, _ stroke: Stroke, _ state: LiquifyStroke, checkpoint: Bool) throws {
        let r = state.radius
        let disk = CGRect(x: CGFloat(dab.x) - r, y: CGFloat(dab.y) - r, width: 2 * r, height: 2 * r)
        let replacingPreview = !state.previewBounds.isNull
        let footprint = disk.union(state.previewBounds)
        state.previewBounds = checkpoint ? .null : disk
        let region = footprint.integral.intersection(doc.bounds)
        let selectedBounds = stroke.before.mask?.bounds ?? doc.bounds
        guard !region.isEmpty, !selectedBounds.isEmpty else { return }
        // The inverse of each step remains inside its brush disk. A two-pixel apron
        // covers field interpolation and the four-tap cubic source footprint.
        let source = footprint.insetBy(dx: -2, dy: -2).integral.intersection(doc.bounds)
        let neighbors = keys(in: source, canvas: doc.bounds)
        let layer = stroke.before.doc.layers[stroke.id]!
        let tiles = stroke.onMask ? layer.layerMask!.tiles : layer.tiles
        let hasField = neighbors.contains { state.field[$0] != nil }
        guard hasField || neighbors.contains(where: { tiles[$0] != nil }) else { return }

        let cb = gpu.command()
        let w = Int(source.width), h = Int(source.height)
        if state.scratch == nil || state.scratch!.width < w || state.scratch!.height < h {
            let width = max(state.scratch?.width ?? 0, ((w + 63) / 64) * 64)
            let height = max(state.scratch?.height ?? 0, ((h + 63) / 64) * 64)
            state.scratch = try gpu.checkedTexture(width, height, .rg32Float)
        }
        let previous = state.scratch!
        if hasField {
            gpu.fill(previous, .zero, cb)
            if let blit = cb.makeBlitCommandEncoder() {
                for key in neighbors {
                    guard let tile = state.field[key] else { continue }
                    let part = key.rect.intersection(source)
                    gpu.copy(tile, previous, using: blit,
                             from: CGPoint(x: part.minX - key.rect.minX, y: part.minY - key.rect.minY),
                             to: CGPoint(x: part.minX - source.minX, y: part.minY - source.minY), size: part.size)
                }
                blit.endEncoding()
            }
        }
        var geometry = SIMD4(UInt32(doc.width), UInt32(doc.height), UInt32(tileSide), UInt32((checkpoint ? 1 : 0) | (replacingPreview ? 2 : 0)))
        var settings = V4(Float(1 / (r * r)), Float(state.mode.rawValue),
                          !stroke.onMask && layer.info.alphaLock ? 1 : 0, hasField ? 1 : 0)
        for key in keys(in: region, canvas: doc.bounds) {
            let part = key.rect.intersection(region)
            let local = part.offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            var area = RegionGPU(local, origin: key, scratch: source.origin)
            let dst: MTLTexture
            if selectedBounds.intersects(part) {
                dst = try prepare(stroke, key, cb, allocating: gpu.documentTile)
                dirty.insert(key)
            } else {
                // Keep the geometric field continuous across selection boundaries. The shader
                // only writes color at selected pixels, even as their source moves outside.
                if state.selectionSink == nil { state.selectionSink = try gpu.checkedTexture(1, 1, .rgba8Unorm) }
                dst = state.selectionSink!
            }
            let field: MTLTexture
            if let tile = state.field[key] {
                field = tile
            } else {
                field = try gpu.checkedTexture(tileSide, tileSide, .rg32Float)
                gpu.fill(field, .zero, cb)
                state.field[key] = field
            }
            gpu.compute("liquifyPixels", cb, Int(part.width), Int(part.height)) { e in
                e.setTexture(dst, index: 0)
                e.setTexture(field, index: 1)
                e.setTexture(previous, index: 2)
                gpu.bindSelection(stroke.before.mask, to: e, textureIndex: 3)
                e.setBytes(&area, length: MemoryLayout<RegionGPU>.stride, index: 0)
                e.setBytes(&geometry, length: 16, index: 1)
                e.setBytes(&settings, length: 16, index: 2)
                e.setBuffer(state.originals, offset: 0, index: 4)
                e.useResources(state.resources, usage: .read)
                var step = dab
                e.setBytes(&step, length: MemoryLayout<V4>.stride, index: 5)
            }
        }
        state.submit(cb, gpu: gpu)
        onCanvas?()
    }
}
