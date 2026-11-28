import CoreGraphics
import Foundation
import Metal

enum WillowMode: Int {
    case fill, erase
}

/// Geometry is in document pixels. The final segment always joins the live tip to the first point.
final class WillowStroke {
    let layer: UUID
    let revision: UUID
    let selection: PixelMask?
    let mode: WillowMode
    private let color: InkColor
    private let opacity: Float
    let onMask: Bool
    private let alphaLocked: Bool
    private let paintFlags: UInt32
    private let limits: CGRect
    private let anchor: CGPoint
    private let cornerRadius: CGFloat
    private let outline = CGMutablePath()
    private var previous: CGPoint?
    private var tip: CGPoint
    private var pending = Set<TileKey>()
    private(set) var tiles: [TileKey: MTLTexture] = [:]
    private(set) var displayTiles: [TileKey: MTLTexture] = [:]
    private let bitmap: CGContext
    private static let emptyMask = [UInt8](repeating: 0, count: tileSide * tileSide)

    init?(engine: Engine, start: CGPoint, zoom: CGFloat, color: InkColor, opacity: Float, mode: WillowMode, pigment: Bool) {
        guard let bitmap = CGContext(data: nil, width: tileSide, height: tileSide, bitsPerComponent: 8,
                                     bytesPerRow: tileSide, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        self.bitmap = bitmap
        layer = engine.doc.active
        revision = engine.doc.revision
        selection = engine.mask
        onMask = engine.doc.editingMask
        alphaLocked = onMask || engine.doc.layers[layer]!.info.alphaLock
        paintFlags = PaintGPU.flags(alphaLocked: alphaLocked, erasing: mode == .erase && !onMask, pigment: pigment && !onMask)
        limits = engine.doc.bounds.intersection(selection?.bounds ?? engine.doc.bounds)
        anchor = start
        tip = start
        cornerRadius = min(0.7, 0.45 / zoom)
        self.color = onMask ? (mode == .erase ? InkColor(hex: 0) : color.grayscale) : color
        self.opacity = clamp(opacity, 0, 1)
        self.mode = mode
        outline.move(to: start)
        bitmap.setShouldAntialias(true)
        bitmap.setAllowsAntialiasing(true)
    }

    func isCurrent(in engine: Engine) -> Bool {
        engine.doc.editingMask == onMask && engine.doc.active == layer && engine.doc.revision == revision && engine.mask === selection
    }

    func append(_ point: CGPoint) {
        let length = tip.distance(point)
        guard length > 0.00001 else { return }
        if let previous {
            let incoming = previous.distance(tip)
            let dx = (point.x - tip.x) / length, dy = (point.y - tip.y) / length
            let ix = (tip.x - previous.x) / incoming, iy = (tip.y - previous.y) / incoming
            // Round only gentle bends, within a fraction of a pixel. A reversal retains its exact apex.
            if ix * dx + iy * dy > 0.65 {
                let r = min(cornerRadius, min(length, incoming) * 0.3)
                outline.addLine(to: CGPoint(x: tip.x - ix * r, y: tip.y - iy * r))
                outline.addQuadCurve(to: CGPoint(x: tip.x + dx * r, y: tip.y + dy * r), control: tip)
            } else {
                outline.addLine(to: tip)
            }
            markChangedTriangle(from: tip, to: point)
        }
        previous = tip
        tip = point
    }

    // In an even-odd fill, moving the closing edge only changes this triangle. Limit work to
    // its span in each tile row, with a halo for antialiasing and the smoothed join at the tip.
    private func markChangedTriangle(from a: CGPoint, to b: CGPoint) {
        let halo: CGFloat = 2
        let vertices = [anchor, a, b]
        let span = CGRect(x: min(anchor.x, a.x, b.x), y: min(anchor.y, a.y, b.y),
                          width: max(anchor.x, a.x, b.x) - min(anchor.x, a.x, b.x),
                          height: max(anchor.y, a.y, b.y) - min(anchor.y, a.y, b.y))
            .insetBy(dx: -halo, dy: -halo).integral.intersection(limits)
        guard !span.isEmpty else { return }
        for row in Int(span.minY) / tileSide...(Int(ceil(span.maxY)) - 1) / tileSide {
            let y = CGFloat(row * tileSide)
            let low = y - halo, high = y + CGFloat(tileSide) + halo
            var left = CGFloat.infinity, right = -CGFloat.infinity
            for i in vertices.indices {
                let p = vertices[i], q = vertices[(i + 1) % 3]
                if p.y >= low, p.y <= high { left = min(left, p.x); right = max(right, p.x) }
                for edge in [low, high] where min(p.y, q.y) < edge && edge < max(p.y, q.y) {
                    let x = p.x + (q.x - p.x) * ((edge - p.y) / (q.y - p.y))
                    left = min(left, x)
                    right = max(right, x)
                }
            }
            guard left <= right else { continue }
            let strip = CGRect(x: left - halo, y: y, width: right - left + 2 * halo, height: CGFloat(tileSide))
            pending.formUnion(keys(in: strip, canvas: limits))
        }
    }

    private func coverage(_ path: CGPath, for key: TileKey, gpu: GPU) -> MTLTexture? {
        let data = bitmap.data!
        let count = tileSide * tileSide
        memset(data, 0, count)
        bitmap.saveGState()
        bitmap.translateBy(x: -key.rect.minX, y: key.rect.maxY)
        bitmap.scaleBy(x: 1, y: -1)
        bitmap.clip(to: limits)
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.addPath(path)
        bitmap.drawPath(using: .eoFill)
        bitmap.restoreGState()
        if let selection {
            let coverage = selection.bytes(in: key.rect)
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            for i in 0..<count {
                bytes[i] = UInt8((Int(bytes[i]) * Int(coverage[i]) + 127) / 255)
            }
        }
        guard Self.emptyMask.withUnsafeBytes({ memcmp(data, $0.baseAddress!, count) != 0 }) else { return nil }
        let mask = gpu.texture(tileSide, tileSide, .r8Unorm)
        mask.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                     withBytes: data, bytesPerRow: tileSide)
        return mask
    }

    func render(in engine: Engine, command: MTLCommandBuffer, viewport: CGRect?) {
        let updating = viewport.map { view in pending.filter { view.intersects($0.rect) } } ?? pending
        guard !updating.isEmpty, let source = engine.doc.layers[layer] else { return }
        let path = outline.mutableCopy()!
        path.addLine(to: tip)
        path.closeSubpath()
        let gpu = engine.gpu
        for key in updating {
            let original = source[onMask, key]
            guard original != nil || (mode == .fill && !alphaLocked),
                  let mask = coverage(path, for: key, gpu: gpu) else {
                tiles.removeValue(forKey: key)
                displayTiles.removeValue(forKey: key)
                continue
            }
            let result = tiles[key] ?? gpu.texture()
            var ink = color.vec
            ink.w = opacity
            var flags = paintFlags
            gpu.compute("paintWillow", command, tileSide, tileSide) { encoder in
                encoder.setTexture(result, index: 0)
                encoder.setTexture(original ?? gpu.empty, index: 1)
                encoder.setTexture(mask, index: 2)
                encoder.setBytes(&ink, length: MemoryLayout<V4>.stride, index: 0)
                encoder.setBytes(&flags, length: MemoryLayout<UInt32>.stride, index: 1)
            }
            tiles[key] = result
            if viewport != nil && !(onMask && engine.soloMask) {
                let merged = displayTiles[key] ?? gpu.texture()
                gpu.fill(merged, .zero, command)
                engine.scratchIndex = 0
                engine.compose(engine.doc.roots, key, command, into: merged, replacing: (layer, result))
                displayTiles[key] = merged
            }
        }
        pending.subtract(updating)
    }
}

extension Engine {
    func displayTiles(
        _ command: MTLCommandBuffer, in viewport: CGRect,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> [TileKey: MTLTexture] {
        updateCache(command, in: viewport)
        if let willow, willow.isCurrent(in: self) {
            willow.render(in: self, command: command, viewport: viewport)
            return cache.merging(willow.displayTiles) { _, preview in preview }
        }
        let predicted = renderPredictionTiles(command, in: viewport, now: now)
        return predicted.isEmpty ? cache : cache.merging(predicted) { _, preview in preview }
    }

    @discardableResult
    func beginWillow(at point: CGPoint, zoom: CGFloat, color: InkColor, opacity: Float, mode: WillowMode, pigment: Bool) -> Bool {
        endStroke()
        guard floating == nil, let layer = doc.layers[doc.active], (layer.info.kind == .paint || doc.editingMask),
              doc.isVisible(doc.active) else { onMessage?("请选择可见的绘画图层"); return false }
        guard !(!doc.editingMask && layer.info.alphaLock && mode == .erase) else { onMessage?("图层已锁定透明像素"); return false }
        guard opacity > 0 else { return false }
        endOpacityAdjustment()
        willow = WillowStroke(engine: self, start: point, zoom: zoom, color: color, opacity: opacity, mode: mode, pigment: pigment)
        return willow != nil
    }

    func cancelWillow() {
        guard willow != nil else { return }
        willow = nil
        onCanvas?()
    }

    func finishWillow() {
        guard let stroke = willow, stroke.isCurrent(in: self) else { cancelWillow(); return }
        let command = gpu.command()
        stroke.render(in: self, command: command, viewport: nil)
        command.commit()
        willow = nil
        guard !stroke.tiles.isEmpty else { onCanvas?(); return }
        let before = snapshot
        for (key, tile) in stroke.tiles { doc.layers[stroke.layer]![stroke.onMask, key] = tile }
        doc.layers[stroke.layer]!.contentID = UUID()
        dirty.formUnion(stroke.tiles.keys)
        record(before, stroke.mode == .erase ? "柳叶擦除" : "柳叶铺色", cost: stroke.tiles.count * tileBytes)
        onCanvas?()
        onState?()
    }
}
