import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

private let originType = NSPasteboard.PasteboardType("studio.inkstone.pixel-origin")
extension CanvasInput {
    override func selectAll(_ sender: Any?) {
        let d = engine.doc
        engine.setSelection([UInt8](repeating: 255, count: d.width * d.height))
    }
    @objc func copy(_ sender: Any?) { _ = copyPixels(to: .general) }
    @objc func cut(_ sender: Any?) {
        guard engine.doc.editingMask || engine.doc.layers[engine.doc.active]?.info.alphaLock == false, copyPixels(to: .general) else { return }
        engine.clearPixels()
    }
    @objc func paste(_ sender: Any?) { pastePixels(from: .general) }
    @discardableResult func copyPixels(to board: NSPasteboard) -> Bool {
        endContact()
        if engine.floating != nil { engine.applyTransform() }
        let id = engine.doc.active
        let box = engine.doc.editingMask ? (engine.mask?.bounds ?? engine.doc.bounds) : engine.layerBounds(id, mask: engine.mask)
        guard !box.isNull else {
            studio.note("当前图层或选区没有可以复制的像素")
            return false
        }
        let texture: MTLTexture
        do { texture = try engine.lifted(id, box) }
        catch {
            studio.note("无法复制所选像素：" + error.localizedDescription)
            return false
        }
        engine.gpu.sync()
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height),
            mipmapLevel: 0)
        guard let img = PaintingFile.image(bytes, texture.width, texture.height),
            let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
        else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setPropertyList([Int(box.minX), Int(box.minY), engine.doc.width, engine.doc.height], forType: originType)
        board.clearContents()
        return board.writeObjects([item])
    }
    func pastePixels(from board: NSPasteboard) {
        guard let data = board.data(forType: .png) ?? board.data(forType: .tiff),
            let src = CGImageSourceCreateWithData(data as CFData, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            (1...PaintingFile.maxSize).contains(w), (1...PaintingFile.maxSize).contains(h),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            studio.note("剪贴板里没有可粘贴的图像")
            return
        }
        let d = engine.doc
        var x = (d.width - w) / 2
        var y = (d.height - h) / 2
        if let pos = board.propertyList(forType: originType) as? [Int], pos.count == 4, pos[2] == d.width,
            pos[3] == d.height
        {
            x = clamp(pos[0], 0, d.width - 1)
            y = clamp(pos[1], 0, d.height - 1)
        }
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let base = ctx.data
        else { return }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rect = CGRect(x: x, y: y, width: w, height: h)
        let cb = engine.gpu.command()
        var layer = Layer(info: LayerInfo(name: "粘贴图层", kind: .paint))
        for k in keys(in: rect, canvas: d.bounds) {
            let out = engine.gpu.texture()
            engine.gpu.fill(out, .zero, cb)
            layer.tiles[k] = out
        }
        cb.commit()
        cb.waitUntilCompleted()
        for (k, t) in layer.tiles {
            let r = k.rect.intersection(rect).intersection(d.bounds)
            let off = (Int(r.minY) - y) * w + Int(r.minX) - x
            t.replace(
                region: MTLRegionMake2D(Int(r.minX - k.rect.minX), Int(r.minY - k.rect.minY), Int(r.width), Int(r.height)),
                mipmapLevel: 0, withBytes: base.advanced(by: off * 4), bytesPerRow: w * 4)
        }
        if engine.doc.editingMask {
            engine.pasteIntoLayerMask(layer.tiles)
            return
        }
        engine.change("粘贴") { doc in
            let parent = doc.layers[doc.active]!.info.kind == .group ? doc.active : doc.parent(of: doc.active)
            var siblings = doc.children(parent)
            siblings.insert(layer.info.id, at: siblings.firstIndex(of: doc.active).map { $0 + 1 } ?? siblings.count)
            doc.setChildren(siblings, of: parent)
            doc.layers[layer.info.id] = layer
            doc.active = layer.info.id
        }
        engine.mask = nil
        engine.onCanvas?()
        engine.onState?()
    }
}
