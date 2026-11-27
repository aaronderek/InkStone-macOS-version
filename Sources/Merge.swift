import CoreGraphics
import Foundation
import Metal

extension Engine {
    /// Composite into independent tiles. Untouched opaque paper shares a single immutable tile.
    func rasterized(
        _ ids: [UUID], named name: String, keepingClipBase: Bool = false, blendingAgainst lower: [UUID] = []
    ) -> Layer {
        previewBlend(nil)
        var result = Layer(info: LayerInfo(name: name, kind: .paint))
        let cb = gpu.command()
        func draw(_ key: TileKey, into tile: MTLTexture) {
            gpu.fill(tile, .zero, cb)
            scratchIndex = 0
            if keepingClipBase {
                if let base = ids.first, let source = content(base, key, cb) {
                    gpu.copy(source, tile, cb)
                    composeClips(ids.dropFirst(), key, cb, into: tile)
                }
            } else {
                compose(ids, key, cb, into: tile)
                if !lower.isEmpty {
                    let backdrop = temp(), appearance = temp()
                    gpu.fill(backdrop, .zero, cb)
                    compose(lower, key, cb, into: backdrop)
                    gpu.copy(backdrop, appearance, cb)
                    compose(ids, key, cb, into: appearance)
                    gpu.compute("bakeMergeBackdrop", cb, tileSide, tileSide) { encoder in
                        encoder.setTexture(tile, index: 0)
                        encoder.setTexture(backdrop, index: 1)
                        encoder.setTexture(appearance, index: 2)
                    }
                }
            }
        }
        let background = gpu.texture()
        draw(TileKey(x: -1, y: -1), into: background)
        let footprint = keepingClipBase ? ids.prefix(1) : ids[...]
        let occupied = footprint.flatMap { doc.descendants($0) }.reduce(into: Set<TileKey>()) {
            $0.formUnion(doc.layers[$1]!.occupiedKeys)
        }
        for key in occupied {
            let tile = gpu.texture()
            draw(key, into: tile)
            result.tiles[key] = tile
        }
        cb.commit()
        cb.waitUntilCompleted()
        var pixel: UInt32 = 0
        background.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        if pixel >> 24 > 0 {
            for key in keys(in: doc.bounds, canvas: doc.bounds) where result.tiles[key] == nil {
                result.tiles[key] = background
            }
        }
        return result
    }

    func mergeDown() {
        endStroke()
        let active = doc.active
        let parent = doc.parent(of: active)
        let siblings = doc.children(parent)
        guard let index = siblings.firstIndex(of: active), doc.isVisible(active),
              let info = doc.layers[active]?.info, info.kind != .paper
        else { onMessage?("请选择可见的绘画图层或图层组"); return }
        let below = siblings[..<index].lastIndex { doc.layers[$0]?.info.clipped == false }
        var end = index + 1
        if !info.clipped {
            while end < siblings.count && doc.layers[siblings[end]]?.info.clipped == true { end += 1 }
        }
        let lowerLayer = below.flatMap { doc.layers[siblings[$0]]?.info }
        // With paper below, an active base can still absorb its attached masks in place.
        let hasLowerLayer = lowerLayer.map { $0.kind != .paper && $0.visible } ?? false
        let clippingOnly = info.clipped || (!hasLowerLayer && end > index + 1)
        guard let start = (clippingOnly && !info.clipped ? index : below),
              let base = doc.layers[siblings[start]]?.info, base.kind != .paper, base.visible
        else { onMessage?("当前图层下方没有可合并的可见图层"); return }

        if floating != nil { applyTransform() }
        let ids = siblings[start..<end].filter { doc.layers[$0]?.info.visible == true }
        let usesBackdrop = !clippingOnly && ids.contains { id in
            guard let info = doc.layers[id]?.info else { return false }
            return !info.clipped && info.blend != .normal
        }
        let backdrop = usesBackdrop ? Array(siblings[..<start]) : []
        var merged = rasterized(ids, named: base.name, keepingClipBase: clippingOnly, blendingAgainst: backdrop)
        merged.info = base
        merged.info.kind = .paint
        merged.info.children = []
        if !clippingOnly {
            merged.info.opacity = 1
            merged.info.blend = .normal
        }
        let removed = Set(ids.dropFirst())
        let baked = ids.flatMap { doc.descendants($0) }.filter { $0 != base.id }
        let replacedBytes = (doc.layers[base.id]?.tiles.count ?? 0) * tileBytes
        change("向下合并", cost: replacedBytes) { painting in
            for id in baked { painting.layers.removeValue(forKey: id) }
            painting.layers[base.id] = merged
            painting.setChildren(siblings.filter { !removed.contains($0) }, of: parent)
            painting.active = base.id
        }
    }

    func mergeGroup() {
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active
        guard let info = doc.layers[id]?.info, info.kind == .group else {
            onMessage?("请选择要合并的图层组")
            return
        }
        var merged = rasterized(info.children, named: info.name)
        merged.info = info
        merged.layerMask = doc.layers[id]?.layerMask
        merged.info.kind = .paint
        merged.info.children = []
        let removed = info.children.flatMap { doc.descendants($0) }
        change("合并组") { painting in
            for child in removed { painting.layers.removeValue(forKey: child) }
            painting.layers[id] = merged
        }
    }

    func mergeVisible() {
        endStroke()
        if floating != nil { applyTransform() }
        let visibleRoots = doc.roots.filter { doc.layers[$0]!.info.visible }
        guard let highest = visibleRoots.last else { return }
        let merged = rasterized(doc.roots, named: "合并图层")
        change("合并可见图层") { painting in
            // Keep hidden branches available at their former root position.
            func keepHidden(_ id: UUID, in painting: inout Painting) -> Bool {
                let info = painting.layers[id]!.info
                if !info.visible { return true }
                let hidden = info.children.filter { keepHidden($0, in: &painting) }
                if hidden.isEmpty {
                    painting.layers.removeValue(forKey: id)
                    return false
                }
                painting.layers[id]!.info.children = hidden
                return true
            }
            var roots = [UUID]()
            for root in painting.roots {
                if keepHidden(root, in: &painting) { roots.append(root) }
                if root == highest { roots.append(merged.info.id) }
            }
            painting.layers[merged.info.id] = merged
            painting.roots = roots
            painting.active = merged.info.id
        }
    }
}
