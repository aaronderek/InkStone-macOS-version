import CoreGraphics
import Foundation
import Metal

/// Display-only short-horizon brush prediction.
/// Uses disposable copies of the active layer tile and accumulated coverage so
/// committed layer tiles, undo history, saves, and exports see only real input.
struct StrokePredictionState {
    struct Scratch {
        let layer: MTLTexture
        let coverage: MTLTexture
        var display: [MTLTexture] = []
    }

    var dabs: [Dab] = []
    var deadline: TimeInterval?
    var scratch: Scratch?

    var isActive: Bool { !dabs.isEmpty && deadline != nil }

    mutating func clear() {
        dabs.removeAll(keepingCapacity: true)
        deadline = nil
    }

    mutating func release() {
        clear()
        scratch = nil
    }
}

extension Engine {
    var hasActivePrediction: Bool { prediction.isActive }

    func setPrediction(
        _ dabs: [Dab], expiresIn duration: TimeInterval,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard let s = stroke, s.tool.isBrushStroke, !dabs.isEmpty, duration > 0 else {
            clearPrediction()
            return
        }
        prediction.dabs = dabs
        prediction.deadline = now + duration
        onCanvas?()
    }

    func clearPrediction() {
        guard prediction.isActive || !prediction.dabs.isEmpty || prediction.deadline != nil else { return }
        prediction.clear()
        onCanvas?()
    }

    func expirePredictionIfNeeded(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let deadline = prediction.deadline, now >= deadline else { return }
        prediction.clear()
        onCanvas?()
    }

    func renderPredictionTiles(
        _ cb: MTLCommandBuffer, in viewport: CGRect,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> [TileKey: MTLTexture] {
        guard let deadline = prediction.deadline, now < deadline else {
            if prediction.deadline != nil || !prediction.dabs.isEmpty {
                prediction.clear()
            }
            return [:]
        }
        guard let s = stroke, s.tool.isBrushStroke, !prediction.dabs.isEmpty else {
            prediction.clear()
            return [:]
        }

        // Match the next grain/bristle phase without advancing the real stroke state.
        let phasedDabs = s.previewTexturePhases(for: prediction.dabs)
        let bounds = phasedDabs.map { $0.bounds(for: s.tool) }
        let union = bounds.reduce(CGRect.null) { $0.union($1) }.intersection(doc.bounds)
        guard !union.isEmpty, !union.isNull else { return [:] }

        let visibleRegion = union.intersection(viewport)
        guard !visibleRegion.isEmpty, !visibleRegion.isNull else { return [:] }
        let affected = keys(in: visibleRegion, canvas: doc.bounds)
        guard !affected.isEmpty else { return [:] }

        let lock = s.onMask || s.before.doc.layers[s.id]!.info.alphaLock
        let grain = s.profile.grain
        let pressureOpacity = s.profile.pressureOpacityEnabled
        let flags = PaintGPU.flags(alphaLocked: lock, erasing: !s.onMask && s.isErasing, pigment: !s.isErasing && s.settings.pigment)
            | (pressureOpacity ? 8 : 0)

        var rendered: [TileKey: MTLTexture] = [:]
        var displayIndex = 0
        for key in affected {
            var local: [Dab] = []
            var box = CGRect.null
            for (d, dabBounds) in zip(phasedDabs, bounds) where dabBounds.intersects(key.rect) {
                local.append(d)
                box = box.union(dabBounds)
            }
            box = box.intersection(key.rect).intersection(doc.bounds)
            if let mask { box = box.intersection(mask.bounds) }
            guard !box.isNull, !box.isEmpty, !local.isEmpty else { continue }

            let old = s.before.doc.layers[s.id]?[s.onMask, key]
            if (lock || s.isErasing) && old == nil { continue }

            if prediction.scratch == nil {
                prediction.scratch = StrokePredictionState.Scratch(
                    layer: gpu.texture(),
                    coverage: gpu.texture(tileSide, tileSide, .r16Float))
            }
            let scratchLayer = prediction.scratch!.layer
            let scratchCoverage = prediction.scratch!.coverage

            let currentBase = doc.layers[s.id]?[s.onMask, key] ?? gpu.empty
            gpu.copy(currentBase, scratchLayer, cb)
            if let existingCoverage = s.coverage[key] {
                gpu.copy(existingCoverage, scratchCoverage, cb)
            } else {
                gpu.fill(scratchCoverage, .zero, cb)
            }

            let r = box.offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            var area = RegionGPU(r, origin: key, scratch: .zero)
            for offset in stride(from: 0, to: local.count, by: 48) {
                let chunk = Array(local[offset..<min(local.count, offset + 48)])
                var params = PaintGPU(
                    color: s.settings.color.vec,
                    controls: V4(s.settings.opacity, 0, s.profile.hardness, 0),
                    flags: SIMD4(UInt32(s.profile.tipShape.rawValue), UInt32(chunk.count), mask == nil ? 0 : 1, flags),
                    grain: V4(grain.intensity, 1 / clamp(grain.size, 1, 4), 0, 0))
                gpu.compute("paint", cb, Int(r.width), Int(r.height)) { e in
                    e.setTexture(scratchLayer, index: 0)
                    e.setTexture(old ?? gpu.empty, index: 1)
                    e.setTexture(scratchCoverage, index: 2)
                    gpu.bindSelection(mask, to: e, textureIndex: 3)
                    e.setBytes(&area, length: MemoryLayout<RegionGPU>.stride, index: 0)
                    e.setBytes(&params, length: MemoryLayout<PaintGPU>.stride, index: 1)
                    chunk.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 2) }
                }
            }

            if displayIndex == prediction.scratch!.display.count {
                prediction.scratch!.display.append(gpu.texture())
            }
            let dst = prediction.scratch!.display[displayIndex]
            displayIndex += 1
            if s.onMask && soloMask {
                gpu.copy(scratchLayer, dst, cb)
            } else {
                gpu.fill(dst, .zero, cb)
                scratchIndex = 0
                compose(doc.roots, key, cb, into: dst, replacing: (s.id, scratchLayer))
            }
            rendered[key] = dst
        }
        return rendered
    }
}
