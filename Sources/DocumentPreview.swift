import CoreGraphics
import Foundation
import Metal

extension Engine {
    func documentPreview(maxSide: Int = 512) throws -> CGImage {
        let scale = min(1, Double(maxSide) / Double(max(doc.width, doc.height)))
        let width = max(1, Int((Double(doc.width) * scale).rounded()))
        let height = max(1, Int((Double(doc.height) * scale).rounded()))
        let sums = try gpu.checkedTexture(width, height, .rgba32Float)
        let result = try gpu.checkedTexture(width, height, .rgba8Unorm)
        let cb = gpu.command()
        updateGround(cb)
        gpu.compute("thumbnailGround", cb, width, height) { encoder in
            encoder.setTexture(sums, index: 0)
            encoder.setTexture(ground, index: 1)
        }
        var scratch: MTLTexture?
        var pixelScale = V2(Float(doc.width) / Float(width), Float(doc.height) / Float(height))
        for key in dirty.union(cache.keys) {
            let tile: MTLTexture
            if let cached = cache[key], !dirty.contains(key) {
                tile = cached
            } else {
                if scratch == nil { scratch = try gpu.documentTile() }
                tile = scratch!
                composeTile(key, into: tile, cb)
            }
            let x = key.x * tileSide, y = key.y * tileSide
            let left = x * width / doc.width, top = y * height / doc.height
            let right = min(width, ((x + tileSide) * width + doc.width - 1) / doc.width)
            let bottom = min(height, ((y + tileSide) * height + doc.height - 1) / doc.height)
            var region = SIMD4(UInt32(x), UInt32(y), UInt32(left), UInt32(top))
            gpu.compute("thumbnailTile", cb, right - left, bottom - top) { encoder in
                encoder.setTexture(sums, index: 0)
                encoder.setTexture(tile, index: 1)
                encoder.setTexture(ground, index: 2)
                encoder.setBytes(&region, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                encoder.setBytes(&pixelScale, length: MemoryLayout<V2>.stride, index: 1)
            }
        }
        gpu.compute("thumbnailResolve", cb, width, height) { encoder in
            encoder.setTexture(result, index: 0)
            encoder.setTexture(sums, index: 1)
        }
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        result.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let image = PaintingFile.image(bytes, width, height, colorSpace: doc.colorSpace) else {
            throw InkError("无法生成作品缩略图。")
        }
        return image
    }
}
