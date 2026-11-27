import CoreGraphics
import Foundation
import Metal

/// Untouched tiles share one opaque gray value. Tile writes use copy-on-write just like layer pixels.
struct LayerMask {
    let background: UInt8
    let base: MTLTexture
    var enabled = true
    var tiles: [TileKey: MTLTexture] = [:]

    init(_ background: UInt8, gpu: GPU) {
        self.background = background
        switch background {
        case 0: base = gpu.black
        case 255: base = gpu.paper
        default:
            base = gpu.texture()
            let value = Float(background) / 255
            let cb = gpu.command()
            gpu.fill(base, V4(value, value, value, 1), cb)
            cb.commit()
        }
    }

    func tile(_ key: TileKey) -> MTLTexture { tiles[key] ?? base }

    mutating func store(_ samples: [UInt8], at key: TileKey, gpu: GPU) throws {
        guard samples.contains(where: { $0 != background }) else { return }
        let texture = try gpu.documentTile()
        let pixels = samples.map { UInt32($0) * 0x010101 | 0xff000000 }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: tileSide * 4)
        }
        tiles[key] = texture
    }

    func selection(in doc: Painting, gpu: GPU) -> PixelMask {
        let region = tiles.keys.reduce(CGRect.null) { $0.union($1.rect) }.intersection(doc.bounds)
        guard !region.isNull else { return PixelMask([], doc.width, doc.height, gpu, in: .zero, outside: background) }
        let width = Int(region.width)
        var coverage = [UInt8](repeating: background, count: width * Int(region.height))
        gpu.sync()
        for (key, tile) in tiles {
            let rect = key.rect.intersection(region)
            guard !rect.isNull else { continue }
            let bytes = gpu.tileData(tile)
            bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for y in 0..<Int(rect.height) {
                    let offset = (Int(rect.minY - region.minY) + y) * width + Int(rect.minX - region.minX)
                    for x in 0..<Int(rect.width) { coverage[offset + x] = raw[(y * tileSide + x) * 4] }
                }
            }
        }
        return PixelMask(coverage, doc.width, doc.height, gpu, in: region, outside: background)
    }
}

extension GPU {
    func maskPixels(_ source: MTLTexture, by mask: MTLTexture, into result: MTLTexture, _ cb: MTLCommandBuffer) {
        compute("applyLayerMask", cb, tileSide, tileSide) { encoder in
            encoder.setTexture(result, index: 0)
            encoder.setTexture(source, index: 1)
            encoder.setTexture(mask, index: 2)
        }
    }
}

enum LayerMaskSource { case white, black, revealSelection, hideSelection }

extension Engine {
    func createLayerMask(_ source: LayerMaskSource) {
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active
        guard let layer = doc.layers[id], layer.info.kind != .paper, layer.layerMask == nil else { return }
        let before = snapshot
        let result: LayerMask
        switch source {
        case .white, .black:
            result = LayerMask(source == .white ? 255 : 0, gpu: gpu)
        case .revealSelection, .hideSelection:
            guard let mask else { return }
            let info = mask.archiveInfo
            let invert = source == .hideSelection
            var plane = LayerMask(invert ? 255 - info.defaultCoverage : info.defaultCoverage, gpu: gpu)
            do {
                for key in keys(in: info.storage, canvas: doc.bounds) {
                    let bytes = mask.bytes(in: key.rect)
                    try plane.store(invert ? bytes.map { 255 - $0 } : bytes, at: key, gpu: gpu)
                }
            } catch { onMessage?(error.localizedDescription); return }
            result = plane
            self.mask = nil
        }
        doc.layers[id]!.layerMask = result
        doc.maskTarget = id
        soloMask = false
        finishMaskChange(before, "创建图层蒙版", tiles: result.tiles.count)
    }

    private func finishMaskChange(_ before: Snapshot, _ label: String, tiles: Int = 0) {
        doc.layers[doc.active]!.contentID = UUID()
        record(before, label, cost: tiles * tileBytes)
        invalidate()
        onState?()
    }

    func selectLayerMask(_ id: UUID, op: MaskOp = .replace) {
        endStroke()
        if floating != nil { applyTransform() }
        guard let plane = doc.layers[id]?.layerMask else { return }
        let selection = plane.selection(in: doc, gpu: gpu)
        if op == .replace || mask == nil { applySelection(selection) }
        else { setSelection(selection.bytes, op) }
    }

    func sampleLayerMask(_ point: CGPoint) -> InkColor? {
        guard doc.bounds.contains(point), let plane = doc.layers[doc.active]?.layerMask else { return nil }
        let x = Int(point.x), y = Int(point.y)
        var value = plane.background
        if let tile = plane.tiles[TileKey(x: x / tileSide, y: y / tileSide)] {
            gpu.sync()
            var rgba: UInt32 = 0
            tile.getBytes(&rgba, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
            value = UInt8(truncatingIfNeeded: rgba)
        }
        let gray = Float(value) / 255
        return InkColor(gray, gray, gray)
    }

    func toggleMaskPreview() {
        guard doc.layers[doc.active]?.layerMask != nil else { return }
        if !doc.editingMask { active(doc.active, mask: true) }
        soloMask.toggle()
        onCanvas?()
        onState?()
    }

    func toggleLayerMask() {
        guard doc.layers[doc.active]?.layerMask != nil else { return }
        change("启用或停用图层蒙版") { $0.layers[$0.active]!.layerMask!.enabled.toggle() }
    }

    func invertLayerMask() {
        guard doc.layers[doc.active]?.layerMask != nil else { return }
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active, before = snapshot
        let old = doc.layers[id]!.layerMask!
        var plane = LayerMask(255 - old.background, gpu: gpu)
        plane.enabled = old.enabled
        let cb = gpu.command()
        for (key, tile) in old.tiles {
            let result = gpu.texture()
            gpu.compute("invertLayerMask", cb, tileSide, tileSide) { encoder in
                encoder.setTexture(result, index: 0)
                encoder.setTexture(tile, index: 1)
            }
            plane.tiles[key] = result
        }
        cb.commit()
        doc.layers[id]!.layerMask = plane
        finishMaskChange(before, "反相图层蒙版", tiles: plane.tiles.count)
    }

    func removeLayerMask(applying: Bool) {
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active
        guard var layer = doc.layers[id], let plane = layer.layerMask else { return }
        let before = snapshot
        var cost = plane.tiles.count
        if applying {
            if layer.info.kind == .group {
                layer.tiles = rasterized(layer.info.children, named: layer.info.name).tiles
                for child in doc.descendants(id).dropFirst() { doc.layers.removeValue(forKey: child) }
                layer.info.children = []
                layer.info.kind = .paint
            }
            struct MaskedTile: Hashable {
                let source: ObjectIdentifier
                let coverage: ObjectIdentifier
            }
            let cb = gpu.command()
            var baked: [MaskedTile: MTLTexture] = [:]
            for (key, tile) in layer.tiles {
                if plane.tiles[key] == nil {
                    if plane.background == 255 { continue }
                    if plane.background == 0 { layer.tiles.removeValue(forKey: key); cost += 1; continue }
                }
                let coverage = plane.tile(key)
                let pair = MaskedTile(source: ObjectIdentifier(tile), coverage: ObjectIdentifier(coverage))
                if let existing = baked[pair] { layer.tiles[key] = existing }
                else {
                    let result = gpu.texture()
                    gpu.maskPixels(tile, by: coverage, into: result, cb)
                    baked[pair] = result
                    layer.tiles[key] = result
                    cost += 1
                }
            }
            cb.commit()
        }
        layer.layerMask = nil
        doc.layers[id] = layer
        doc.maskTarget = nil
        soloMask = false
        finishMaskChange(before, applying ? "应用图层蒙版" : "移除图层蒙版", tiles: cost)
    }

    func pasteIntoLayerMask(_ tiles: [TileKey: MTLTexture]) {
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active, before = snapshot
        guard doc.editingMask, doc.isVisible(id), let plane = doc.layers[id]?.layerMask else { return }
        let cb = gpu.command()
        var changed = 0
        for (key, paste) in tiles where mask?.bounds.intersects(key.rect) ?? true {
            let result = gpu.texture()
            var origin = SIMD2<Int32>(Int32(key.rect.minX), Int32(key.rect.minY))
            gpu.compute("pasteLayerMask", cb, tileSide, tileSide) { e in
                e.setTexture(result, index: 0)
                e.setTexture(plane.tile(key), index: 1)
                e.setTexture(paste, index: 2)
                gpu.bindSelection(mask, to: e, textureIndex: 3)
                e.setBytes(&origin, length: 8, index: 0)
            }
            doc.layers[id]!.layerMask!.tiles[key] = result
            changed += 1
        }
        cb.commit()
        if changed > 0 { finishMaskChange(before, "粘贴到蒙版", tiles: changed) }
    }

    func fillLayerMask(_ tone: InkColor, coverage: PixelMask?, label: String) {
        let id = doc.active, before = snapshot
        guard let plane = doc.layers[id]?.layerMask else { return }
        let gray = tone.grayscale
        if coverage?.coversEntireCanvas ?? true {
            var filled = LayerMask(UInt8((gray.r * 255).rounded()), gpu: gpu)
            filled.enabled = plane.enabled
            doc.layers[id]!.layerMask = filled
            finishMaskChange(before, label + "蒙版", tiles: plane.tiles.count)
            return
        }
        guard let coverage, !coverage.bounds.isNull else { return }
        let cb = gpu.command()
        let affected = keys(in: coverage.bounds, canvas: doc.bounds)
        for key in affected {
            let old = plane.tile(key), result = gpu.texture()
            let rect = key.rect.intersection(coverage.bounds).offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            gpu.copy(old, result, cb)
            var area = RegionGPU(rect, origin: key), ink = gray.vec
            var mode: UInt32 = 1
            gpu.compute("editSelection", cb, Int(rect.width), Int(rect.height)) { e in
                e.setTexture(result, index: 0)
                e.setTexture(old, index: 1)
                gpu.bindSelection(coverage, to: e, textureIndex: 2)
                e.setBytes(&area, length: MemoryLayout<RegionGPU>.stride, index: 0)
                e.setBytes(&ink, length: 16, index: 1)
                e.setBytes(&mode, length: 4, index: 2)
            }
            doc.layers[id]!.layerMask!.tiles[key] = result
        }
        cb.commit()
        finishMaskChange(before, label + "蒙版", tiles: affected.count)
    }
}
