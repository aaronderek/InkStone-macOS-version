import CoreGraphics
import Foundation
import Metal

extension Engine {
    func thumbnailCGImage(_ id: UUID, mask: Bool = false, deliver: @escaping (CGImage) -> Void) {
        guard let l = doc.layers[id] else { return }
        let w = 64
        let h = 64
        let scale = min(Double(w) / Double(doc.width), Double(h) / Double(doc.height))
        let area = CGRect(
            x: (Double(w) - Double(doc.width) * scale) / 2,
            y: (Double(h) - Double(doc.height) * scale) / 2,
            width: Double(doc.width) * scale,
            height: Double(doc.height) * scale
        )
        let cb = gpu.command()
        let target = gpu.texture(w, h, .rgba8Unorm, render: true)
        var list: [TileKey: MTLTexture] = [:]
        var base: MTLTexture?
        if l.info.kind == .paper { base = gpu.paper }
        if l.info.kind == .paint { list = l.tiles }
        if !mask && l.info.kind == .group {
            let bg = gpu.texture()
            gpu.fill(bg, .zero, cb)
            scratchIndex = 0
            compose(l.info.children, TileKey(x: -1, y: -1), cb, into: bg)
            base = bg
            let set = l.info.children.flatMap { doc.descendants($0) }.reduce(into: Set<TileKey>()) {
                $0.formUnion(doc.layers[$1]!.occupiedKeys)
            }
            for key in set {
                let t = gpu.texture()
                gpu.fill(t, .zero, cb)
                scratchIndex = 0
                compose(l.info.children, key, cb, into: t)
                list[key] = t
            }
        }
        if mask, let plane = l.layerMask {
            base = plane.base
            list = plane.tiles
        }
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target
        desc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        desc.colorAttachments[0].loadAction = .clear
        desc.colorAttachments[0].storeAction = .store
        let e = cb.makeRenderCommandEncoder(descriptor: desc)!
        e.setRenderPipelineState(gpu.thumbnailPipeline)
        let size = CGSize(width: w, height: h)
        let opt = V4(0, 1, 0, 0)
        if let base { gpu.drawQuad(e, base, area, size, options: opt) }
        for (key, t) in list {
            let r = key.rect.intersection(doc.bounds)
            let box = CGRect(
                x: area.minX + r.minX * scale, y: area.minY + r.minY * scale, width: r.width * scale,
                height: r.height * scale)
            gpu.drawQuad(e, t, box, size, uv: V4(0, 0, Float(r.width) / 256, Float(r.height) / 256), options: opt)
        }
        e.endEncoding()
        let colorSpace = doc.colorSpace
        cb.addCompletedHandler { _ in
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            target.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            guard let img = PaintingFile.image(bytes, w, h, colorSpace: colorSpace) else { return }
            DispatchQueue.main.async { deliver(img) }
        }
        cb.commit()
    }
}
