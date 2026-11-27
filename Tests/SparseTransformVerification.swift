import CoreGraphics
import Foundation
import Metal

func runSparseTransformVerification(_ gpu: GPU) throws -> Int {
    var checks = 0
    func check(_ result: Bool, _ message: String) throws {
        guard result else { throw InkError(message) }
        checks += 1
    }
    let empty = Data(count: tileBytes)
    func document(_ width: Int, _ height: Int) -> Painting {
        var doc = Painting.blank(width, height, paper: false)
        let farX = width - 46, farY = height - 56
        let islands = [CGRect(x: 239, y: 95, width: 43, height: 28), CGRect(x: farX, y: farY, width: 16, height: 21)]
        for island in islands {
            for key in keys(in: island, canvas: doc.bounds) {
                var raw = empty
                let r = key.rect.intersection(island)
                for y in Int(r.minY)..<Int(r.maxY) {
                    for x in Int(r.minX)..<Int(r.maxX) {
                        let i = ((y % tileSide) * tileSide + x % tileSide) * 4
                        let alpha = UInt8(60 + (x + 7 * y) % 190)
                        raw[i] = alpha
                        raw[i + 1] = alpha / 3
                        raw[i + 2] = alpha / 5
                        raw[i + 3] = alpha
                    }
                }
                let tile = gpu.texture()
                raw.withUnsafeBytes {
                    tile.replace(region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                                 withBytes: $0.baseAddress!, bytesPerRow: tileSide * 4)
                }
                doc.layers[doc.active]!.tiles[key] = tile
            }
        }
        return doc
    }
    func samePixels(_ lhs: Painting, _ rhs: Painting) -> Bool {
        guard let left = lhs.layers[lhs.active]?.tiles, let right = rhs.layers[rhs.active]?.tiles else { return false }
        gpu.sync()
        for key in Set(left.keys).union(right.keys) {
            if left[key].map(gpu.tileData) ?? empty != right[key].map(gpu.tileData) ?? empty { return false }
        }
        return true
    }

    let big = document(8192, 8192)
    let wide = Engine(gpu, width: 1, height: 1)
    wide.replace(big)
    try check(wide.startTransform(), "建立双像素岛自由变换")
    let floating = wide.floating!
    let sourceBytes = floating.source.reduce(0) { $0 + $1.texture.allocatedSize }
    try check(floating.source.count == 3 && sourceBytes < 1024 * 1024,
              "8192² 远距离像素岛的源工作纹理应小于 1 MiB")
    wide.setTransform(CGAffineTransform(translationX: -18.5, y: 11.25))
    try check(floating.affectedKeys.count <= 8, "只处理原始和投影像素岛涉及的块")
    wide.applyTransform()
    let edited = wide.doc
    try check(edited.layers[edited.active]!.tiles.count <= 8, "变换不能为像素岛间的大片空白生成图块")
    wide.undo()
    try check(samePixels(wide.doc, big), "稀疏变换可以完整撤销")
    wide.redo()
    try check(samePixels(wide.doc, edited), "稀疏变换可以完整重做")

    let doc = document(1600, 1100)
    var coverage = [UInt8](repeating: 0, count: doc.width * doc.height)
    for (key, tile) in doc.layers[doc.active]!.tiles {
        let raw = gpu.tileData(tile)
        let area = key.rect.intersection(doc.bounds)
        for y in Int(area.minY)..<Int(area.maxY) {
            for x in Int(area.minX)..<Int(area.maxX) where raw[((y % tileSide) * tileSide + x % tileSide) * 4 + 3] > 0 {
                coverage[y * doc.width + x] = UInt8(24 + (x + y) % 221)
            }
        }
    }
    let diagonal = CGAffineTransform(translationX: -256, y: -102)
        .concatenating(CGAffineTransform(scaleX: 1.08, y: 0.91))
        .concatenating(CGAffineTransform(rotationAngle: 0.16))
        .concatenating(CGAffineTransform(translationX: 261.45, y: 120.75))
    let mirror = CGAffineTransform(a: -0.95, b: 0.042, c: 0.02, d: 1.05, tx: 1491.72, ty: -16.53)
    let shifts = [CGAffineTransform(translationX: 13.5, y: -7.25), diagonal, mirror,
                  CGAffineTransform(translationX: -265.35, y: -112.65)]
    for (i, matrix) in shifts.enumerated() {
        let actual = Engine(gpu, width: 1, height: 1)
        let reference = Engine(gpu, width: 1, height: 1)
        actual.replace(doc)
        reference.replace(doc)
        if i != 0 {
            actual.setSelection(coverage)
            reference.mask = actual.mask
        }
        try check(actual.startTransform(), "稀疏跨块变换可开启")
        let box = actual.floating!.bounds
        let source = try reference.lifted(doc.active, box)
        let dense = LiftedPatch(core: box, sampleBounds: box, texture: source)
        reference.floating = Floating(doc.active, box, [dense], originalKeys: Set(keys(in: box, canvas: doc.bounds)),
                                      canvas: doc.bounds)
        actual.setTransform(matrix)
        reference.setTransform(matrix)
        // Reuse a subset of transformed preview tiles on commit, as an onscreen drag does.
        let cb = gpu.command()
        actual.updateCache(cb, in: CGRect(x: 0, y: 0, width: 600, height: 220))
        cb.commit()
        actual.applyTransform()
        reference.applyTransform()
        try check(samePixels(actual.doc, reference.doc), "稀疏变换与完整纹理逐字节一致，测试 \(i)")
        try check(actual.mask?.bytes == reference.mask?.bytes, "裁剪与羽化选区在变换后逐像素一致，测试 \(i)")
    }
    return checks
}
