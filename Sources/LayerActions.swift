import CoreGraphics
import Foundation
import Metal

extension Engine {
    func change(_ label: String, cost: Int = 0, _ edit: (inout Painting) -> Void) {
        endStroke()
        if floating != nil { applyTransform() }
        let before = snapshot
        edit(&doc)
        if doc.active != before.doc.active { doc.maskTarget = nil }
        record(before, label, cost: cost)
        invalidate()
        onState?()
    }
    func active(_ id: UUID, mask: Bool = false) {
        guard let layer = doc.layers[id] else { return }
        let target = mask && layer.layerMask != nil ? id : nil
        guard doc.active != id || doc.maskTarget != target else { return }
        cancelWillow()
        previewBlend(nil)
        if floating != nil { applyTransform() }
        endStroke()
        doc.active = id
        doc.maskTarget = target
        soloMask = false
        onCanvas?()
        onState?()
    }
    func add(_ kind: LayerKind) {
        change(kind == .group ? "新建组" : "新建图层") { d in
            let current = d.active
            let count = d.layers.values.filter { $0.info.kind == kind }.count + 1
            let l = Layer(info: LayerInfo(name: (kind == .group ? "组 " : "图层 ") + String(count), kind: kind))
            let parent = d.layers[current]?.info.kind == .group ? current : d.parent(of: current)
            var children = d.children(parent)
            let whereTo = children.firstIndex(of: current).map { $0 + 1 } ?? children.count
            children.insert(l.info.id, at: whereTo)
            d.setChildren(children, of: parent)
            d.layers[l.info.id] = l
            d.active = l.info.id
        }
    }
    func groupActive() {
        change("从图层建立组") { d in
            let id = d.active
            let parent = d.parent(of: id)
            var siblings = d.children(parent)
            guard let index = siblings.firstIndex(of: id) else { return }
            let group = Layer(info: LayerInfo(name: "图层组", kind: .group, children: [id]))
            siblings[index] = group.info.id
            d.layers[group.info.id] = group
            d.setChildren(siblings, of: parent)
        }
    }
    func duplicate() {
        change("复制图层") { d in
            func clone(_ id: UUID, _ d: inout Painting) -> UUID {
                var l = d.layers[id]!
                l.info.id = UUID()
                l.info.children = l.info.children.map { clone($0, &d) }
                d.layers[l.info.id] = l
                return l.info.id
            }
            let id = d.active
            let p = d.parent(of: id)
            let n = clone(id, &d)
            d.layers[n]!.info.name += " 副本"
            var list = d.children(p)
            list.insert(n, at: (list.firstIndex(of: id) ?? 0) + 1)
            d.setChildren(list, of: p)
            d.active = n
        }
    }
    func removeLayer() {
        change("删除图层") { d in
            let id = d.active
            let p = d.parent(of: id)
            var list = d.children(p)
            let i = list.firstIndex(of: id) ?? 0
            list.removeAll { $0 == id }
            d.setChildren(list, of: p)
            for deleted in d.descendants(id) { d.layers.removeValue(forKey: deleted) }
            if d.roots.isEmpty {
                let l = Layer(info: LayerInfo(name: "图层 1", kind: .paint))
                d.layers[l.info.id] = l
                d.roots = [l.info.id]
            }
            d.active = list.isEmpty ? (p ?? d.roots.last!) : list[min(i, list.count - 1)]
        }
    }
    func moveLayer(_ id: UUID, into parent: UUID?, at index: Int) {
        guard doc.layers[id] != nil,
            parent.map({ doc.layers[$0]?.info.kind == .group && !doc.descendants(id).contains($0) }) ?? true
        else { return }
        let current = doc.parent(of: id)
        let old = doc.children(current).firstIndex(of: id) ?? 0
        change("调整图层顺序") { d in
            d.setChildren(d.children(current).filter { $0 != id }, of: current)
            var list = d.children(parent)
            let adjusted = index - (current == parent && old < index ? 1 : 0)
            list.insert(id, at: clamp(adjusted, 0, list.count))
            d.setChildren(list, of: parent)
            d.active = id
        }
    }
    func shiftLayer(_ delta: Int) {
        let id = doc.active
        let p = doc.parent(of: id)
        let list = doc.children(p)
        guard let i = list.firstIndex(of: id), list.indices.contains(i + delta) else { return }
        moveLayer(id, into: p, at: i + delta + (delta > 0 ? 1 : 0))
    }
    func attribute(_ id: UUID, _ label: String, _ edit: (inout LayerInfo) -> Void) {
        guard let previous = doc.layers[id]?.info else { return }
        endStroke()
        if floating != nil { applyTransform() }
        let before = snapshot
        edit(&doc.layers[id]!.info)
        let current = doc.layers[id]!.info
        record(before, label)
        if current.visible != previous.visible || current.clipped != previous.clipped || current.children != previous.children
            || current.kind != previous.kind {
            invalidate()
        } else if current.opacity != previous.opacity || current.blend != previous.blend {
            invalidateAppearance(of: id)
        }
        onState?()
    }
    func toggleClip() {
        let id = doc.active
        if doc.layers[id]?.info.clipped == false, doc.children(doc.parent(of: id)).first == id {
            onMessage?("剪切蒙版需要下方有一个基底图层")
            return
        }
        attribute(id, "剪切蒙版") { $0.clipped.toggle() }
    }
    func toggleLock() {
        let id = doc.active
        guard doc.layers[id]?.info.kind == .paint else { return }
        attribute(id, "锁定透明像素") { $0.alphaLock.toggle() }
    }
    private func transformRegions(_ id: UUID, mask: PixelMask?) -> (bounds: CGRect, tiles: [TileKey: CGRect]) {
        guard let layer = doc.layers[id] else { return (.null, [:]) }
        let plane = doc.editingMask && id == doc.active ? layer.layerMask : nil
        let entries = (plane?.tiles ?? layer.tiles).compactMap { entry in
            (mask?.bounds.intersects(entry.key.rect) ?? true) ? entry : nil
        }
        guard !entries.isEmpty else { return (.null, [:]) }
        let stride = MemoryLayout<SIMD4<UInt32>>.stride
        guard let buffer = gpu.device.makeBuffer(length: entries.count * 2 * stride, options: .storageModeShared) else {
            return (.null, [:])
        }
        let values = buffer.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: entries.count * 2)
        values.initialize(repeating: SIMD4(UInt32.max, UInt32.max, 0, 0), count: entries.count * 2)
        let cb = gpu.command()
        // The same reduction gives exact handles and the extent of the selected pixels in each tile.
        for (index, entry) in entries.enumerated() {
            gpu.compute("boundsK", cb, tileSide, tileSide) { e in
                var origin = SIMD4<Int32>(Int32(entry.key.rect.minX), Int32(entry.key.rect.minY), Int32(doc.width), Int32(doc.height))
                e.setTexture(entry.value, index: 0)
                gpu.bindSelection(mask, to: e, textureIndex: 1)
                e.setBytes(&origin, length: 16, index: 0)
                e.setBuffer(buffer, offset: index * 2 * stride, index: 1)
                var background = plane.map { Float($0.background) / 255 } ?? -1
                e.setBytes(&background, length: 4, index: 2)
            }
        }
        cb.commit()
        cb.waitUntilCompleted()
        func rect(_ value: SIMD4<UInt32>) -> CGRect {
            guard value.z > value.x, value.w > value.y else { return .null }
            return CGRect(x: Int(value.x), y: Int(value.y), width: Int(value.z - value.x), height: Int(value.w - value.y))
        }
        var bounds = CGRect.null
        var tiles: [TileKey: CGRect] = [:]
        for (index, entry) in entries.enumerated() {
            bounds = bounds.union(rect(values[2 * index]))
            let area = rect(values[2 * index + 1])
            if !area.isNull { tiles[entry.key] = area }
        }
        return (bounds, tiles.compactMapValues { area in
            let clipped = area.intersection(bounds)
            return clipped.isEmpty ? nil : clipped
        })
    }
    func layerBounds(_ id: UUID, mask: PixelMask?) -> CGRect { transformRegions(id, mask: mask).bounds }

    func startTransform() -> Bool {
        if floating != nil { return true }
        endStroke()
        let id = doc.active
        guard doc.editingMask || doc.layers[id]?.info.kind == .paint, doc.isVisible(id) else {
            onMessage?("请选择可见的绘画图层")
            return false
        }
        let regions = transformRegions(id, mask: mask)
        let box = regions.bounds
        guard !box.isNull else {
            onMessage?("当前图层或选区没有可变换的像素")
            return false
        }
        var patches: [LiftedPatch] = []
        let coreRects = Array(regions.tiles.values)
        // Include one pixel of neighbouring source on every side so hardware linear
        // filtering produces the same result on either side of a tile boundary.
        let padded = coreRects.map { $0.insetBy(dx: -1, dy: -1).intersection(box) }
        let sparseCost = padded.reduce(CGFloat.zero) { $0 + $1.width * $1.height + 4096 }
        let cb = gpu.command()
        do {
            if box.width * box.height > sparseCost * 2 {
                for (core, sampling) in zip(coreRects, padded) {
                    patches.append(LiftedPatch(core: core, sampleBounds: sampling, texture: try lifted(id, sampling, cb)))
                }
            } else {
                patches.append(LiftedPatch(core: box, sampleBounds: box, texture: try lifted(id, box, cb)))
            }
        } catch {
            onMessage?("无法开始自由变换：" + error.localizedDescription)
            return false
        }
        cb.commit()
        floating = Floating(id, box, patches, originalKeys: Set(regions.tiles.keys), canvas: doc.bounds)
        onCanvas?()
        onState?()
        return true
    }
    func lifted(_ id: UUID, _ box: CGRect) throws -> MTLTexture {
        let cb = gpu.command()
        let src = try lifted(id, box, cb)
        cb.commit()
        return src
    }
    private func lifted(_ id: UUID, _ box: CGRect, _ cb: MTLCommandBuffer) throws -> MTLTexture {
        let src = try gpu.checkedTexture(Int(box.width), Int(box.height), .rgba8Unorm)
        gpu.fill(src, .zero, cb)
        for k in keys(in: box, canvas: doc.bounds) {
            guard let t = doc.layers[id]?[doc.editingMask && id == doc.active, k] else { continue }
            let r = box.intersection(k.rect)
            var reg = RegionGPU(r, origin: k, scratch: box.origin)
            gpu.compute("lift", cb, Int(r.width), Int(r.height)) { e in
                e.setTexture(src, index: 0)
                e.setTexture(t, index: 1)
                gpu.bindSelection(mask, to: e, textureIndex: 2)
                e.setBytes(&reg, length: MemoryLayout<RegionGPU>.stride, index: 0)
            }
        }
        return src
    }
    func setTransform(_ transform: CGAffineTransform) {
        guard let f = floating, [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].allSatisfy(\.isFinite),
              abs(transform.a * transform.d - transform.b * transform.c) > 0.00001 else { return }
        let previous = f.affectedKeys
        f.move(to: transform)
        dirty.formUnion(previous)
        dirty.formUnion(f.affectedKeys)
        for key in previous.subtracting(f.affectedKeys) where !doc.layers.values.contains(where: { $0.tiles[key] != nil || $0.layerMask?.tiles[key] != nil }) {
            cache.removeValue(forKey: key)
            dirty.remove(key)
        }
        stalePreview = f.affectedKeys
        transformPreview = transformPreview.filter { f.affectedKeys.contains($0.key) }
        onCanvas?()
    }
    func warp(_ key: TileKey, _ f: Floating, _ cb: MTLCommandBuffer, into dst: MTLTexture) {
        let v = f.transform.inverted()
        func edges(_ r: CGRect) -> SIMD4<Int32> { SIMD4(Int32(r.minX), Int32(r.minY), Int32(r.maxX), Int32(r.maxY)) }
        var w = WarpGPU(invX: V4(Float(v.a), Float(v.c), Float(v.tx), 0),
                        invY: V4(Float(v.b), Float(v.d), Float(v.ty), 0),
                        source: edges(f.bounds), core: .zero, sampleOriginAndPass: .zero)
        var origin = SIMD4<Int32>(Int32(key.rect.minX), Int32(key.rect.minY), Int32(doc.width), Int32(doc.height))
        let plane = doc.editingMask ? doc.layers[f.id]?.layerMask : nil
        func encode(_ patch: LiftedPatch?, pass: Int32) {
            w.sampleOriginAndPass.w = plane.map { Int32($0.background) + 1 } ?? 0
            if let patch {
                w.core = edges(patch.core)
                w.sampleOriginAndPass = SIMD4(Int32(patch.sampleBounds.minX), Int32(patch.sampleBounds.minY), pass, w.sampleOriginAndPass.w)
            }
            gpu.compute("warp", cb, tileSide, tileSide) { e in
                e.setTexture(dst, index: 0)
                e.setTexture(doc.layers[f.id]?[doc.editingMask, key] ?? gpu.empty, index: 1)
                e.setTexture(patch?.texture ?? gpu.empty, index: 2)
                gpu.bindSelection(mask, to: e, textureIndex: 3)
                e.setBytes(&origin, length: 16, index: 0)
                e.setBytes(&w, length: MemoryLayout<WarpGPU>.stride, index: 1)
            }
        }
        if f.source.count == 1 {
            encode(f.source[0], pass: 1)
        } else {
            encode(nil, pass: 0)
            for index in f.projected[key] ?? [] { encode(f.source[index], pass: 2) }
        }
    }
    func cancelTransform() {
        guard floating != nil else { return }
        floating = nil
        invalidate()
        onState?()
    }
    func applyTransform() {
        guard let f = floating else { return }
        if f.transform.isIdentity {
            cancelTransform()
            return
        }
        let before = snapshot
        let cb = gpu.command()
        let touched = f.affectedKeys
        var replaced: [TileKey: MTLTexture] = [:]
        for key in touched {
            let t = transformPreview[key] ?? gpu.texture()
            if transformPreview[key] == nil || stalePreview.contains(key) { warp(key, f, cb, into: t) }
            replaced[key] = t
        }
        cb.commit()
        for (key, tile) in replaced { doc.layers[f.id]![doc.editingMask, key] = tile }
        doc.layers[f.id]!.contentID = UUID()
        if let old = mask {
            let inv = f.transform.inverted()
            let r = old.bounds.applying(f.transform).integral.intersection(doc.bounds)
            let width = Int(r.width), height = Int(r.height)
            var bytes = [UInt8](repeating: 0, count: width * height)
            if !r.isNull {
                for y in Int(r.minY)..<Int(r.maxY) {
                    for x in Int(r.minX)..<Int(r.maxX) {
                        let p = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(inv)
                        if doc.bounds.contains(p) {
                            bytes[(y - Int(r.minY)) * width + x - Int(r.minX)] = old.coverage(x: Int(p.x), y: Int(p.y))
                        }
                    }
                }
            }
            mask = PixelMask(bytes, doc.width, doc.height, gpu, in: r.isNull ? .zero : r)
        }
        floating = nil
        record(before, "自由变换", cost: touched.count * tileBytes + (before.mask?.residentBytes ?? 0))
        invalidate()
        onState?()
    }
    func relativeTransform(scaleX: CGFloat = 1, scaleY: CGFloat = 1, angle: CGFloat = 0) {
        guard startTransform(), let f = floating else { return }
        let c = f.bounds.center.applying(f.transform)
        let t = CGAffineTransform(translationX: -c.x, y: -c.y).concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))
            .concatenating(CGAffineTransform(rotationAngle: angle)).concatenating(
                CGAffineTransform(translationX: c.x, y: c.y))
        setTransform(f.transform.concatenating(t))
    }
    func clearPixels() { editPixels(fill: nil) }
    func editPixels(fill color: InkColor?) {
        endStroke()
        if floating != nil { applyTransform() }
        editPixels(fill: color, coverage: mask, label: color == nil ? "清除像素" : "填充")
    }

    func fillBucket(_ bytes: [UInt8], color: InkColor) {
        guard bytes.count == doc.width * doc.height else { return }
        let coverage = PixelMask(bytes, doc.width, doc.height, gpu)
        editPixels(fill: color, coverage: coverage, label: "油漆桶填充")
    }

    func clearBucket(_ bytes: [UInt8]) {
        guard bytes.count == doc.width * doc.height else { return }
        let coverage = PixelMask(bytes, doc.width, doc.height, gpu)
        editPixels(fill: nil, coverage: coverage, label: "油漆桶擦除")
    }

    private func editPixels(fill color: InkColor?, coverage: PixelMask?, label: String) {
        let id = doc.active
        guard let layer = doc.layers[id], doc.isVisible(id) else { return }
        if doc.editingMask {
            fillLayerMask(color ?? InkColor(hex: 0), coverage: coverage, label: label)
            return
        }
        guard layer.info.kind == .paint else { return }
        if layer.info.alphaLock && color == nil {
            onMessage?("图层已锁定透明像素")
            return
        }
        let before = snapshot
        if let color, !layer.info.alphaLock, coverage?.coversEntireCanvas ?? true {
            fillSolidLayer(layer, with: color, before: before, label: label)
            return
        }
        if coverage == nil && color == nil {
            doc.layers[id]!.tiles.removeAll()
            doc.layers[id]!.contentID = UUID()
            record(before, label, cost: layer.tiles.count * tileBytes)
            invalidate()
            onState?()
            return
        }
        let box = coverage?.bounds ?? doc.bounds
        guard !box.isNull else { return }
        let cb = gpu.command()
        var count = 0
        for key in keys(in: box, canvas: doc.bounds) {
            let old = layer.tiles[key]
            if old == nil && (color == nil || layer.info.alphaLock) { continue }
            let out = gpu.texture()
            gpu.copy(old ?? gpu.empty, out, cb)
            let rect = key.rect.intersection(box).offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            var reg = RegionGPU(rect, origin: key)
            var ink = color?.vec ?? .zero
            var mode: UInt32 = color == nil ? 0 : (layer.info.alphaLock ? 2 : 1)
            gpu.compute("editSelection", cb, Int(rect.width), Int(rect.height)) { enc in
                enc.setTexture(out, index: 0)
                enc.setTexture(old ?? gpu.empty, index: 1)
                gpu.bindSelection(coverage, to: enc, textureIndex: 2)
                enc.setBytes(&reg, length: MemoryLayout<RegionGPU>.stride, index: 0)
                enc.setBytes(&ink, length: 16, index: 1)
                enc.setBytes(&mode, length: 4, index: 2)
            }
            count += 1
            doc.layers[id]!.tiles[key] = out
            dirty.insert(key)
        }
        cb.commit()
        guard count > 0 else { return }
        doc.layers[id]!.contentID = UUID()
        record(before, label, cost: count * tileBytes)
        onCanvas?()
        onState?()
    }

    private func fillSolidLayer(_ layer: Layer, with color: InkColor, before: Snapshot, label: String) {
        // A complete tile is identical everywhere. At the canvas edges retain the original padding
        // so expanding the canvas later exposes exactly the same pixels as before.
        struct Footprint: Hashable {
            let width: Int, height: Int
            let paddingSource: ObjectIdentifier?
        }
        let id = layer.info.id
        var fills: [Footprint: MTLTexture] = [:]
        let cb = gpu.command()
        for key in keys(in: doc.bounds, canvas: doc.bounds) {
            let area = key.rect.intersection(doc.bounds)
            let full = area.width == CGFloat(tileSide) && area.height == CGFloat(tileSide)
            let source = layer.tiles[key]
            let footprint = Footprint(width: Int(area.width), height: Int(area.height),
                                      paddingSource: full ? nil : source.map(ObjectIdentifier.init))
            let tile: MTLTexture
            if let existing = fills[footprint] {
                tile = existing
            } else {
                tile = gpu.texture()
                if full {
                    gpu.fill(tile, color.vec, cb)
                } else {
                    gpu.copy(source ?? gpu.empty, tile, cb)
                    var region = RegionGPU(CGRect(origin: .zero, size: area.size), origin: key)
                    var ink = color.vec
                    var mode: UInt32 = 1
                    gpu.compute("editSelection", cb, footprint.width, footprint.height) { encoder in
                        encoder.setTexture(tile, index: 0)
                        encoder.setTexture(source ?? gpu.empty, index: 1)
                        gpu.bindSelection(nil, to: encoder, textureIndex: 2)
                        encoder.setBytes(&region, length: MemoryLayout<RegionGPU>.stride, index: 0)
                        encoder.setBytes(&ink, length: MemoryLayout<V4>.stride, index: 1)
                        encoder.setBytes(&mode, length: MemoryLayout<UInt32>.stride, index: 2)
                    }
                }
                fills[footprint] = tile
            }
            doc.layers[id]!.tiles[key] = tile
            dirty.insert(key)
        }
        cb.commit()
        doc.layers[id]!.contentID = UUID()
        let originalCount = Set(layer.tiles.values.map(ObjectIdentifier.init)).count
        record(before, label, cost: max(originalCount, fills.count) * tileBytes)
        onCanvas?()
        onState?()
    }
}
