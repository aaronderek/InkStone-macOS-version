import Foundation
import Metal

func verifySelectionStorage(_ gpu: GPU) throws {
    let engine = Engine(gpu, width: 3000, height: 4000)
    let width = engine.doc.width, height = engine.doc.height
    var source = [UInt8](repeating: 0, count: width * height)
    for y in 235..<297 {
        for x in 235..<297 { source[y * width + x] = UInt8(1 + (x + y) % 255) }
    }
    engine.setSelection(source)
    guard let selected = engine.mask, selected.texture.width == 62, selected.texture.height == 62,
          selected.residentBytes < 1_048_576, selected.bytes == source,
          selected.bounds == CGRect(x: 235, y: 235, width: 62, height: 62)
    else { throw InkError("小选区的裁剪尺寸、像素或内存预算不正确") }

    func alpha(_ x: Int, _ y: Int) -> UInt8 {
        let key = TileKey(x: x / tileSide, y: y / tileSide)
        guard let tile = engine.doc.layers[engine.doc.active]?.tiles[key] else { return 0 }
        var pixel: UInt32 = 0
        tile.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x % tileSide, y % tileSide, 1, 1), mipmapLevel: 0)
        return UInt8(truncatingIfNeeded: pixel >> 24)
    }
    engine.editPixels(fill: InkColor(hex: 0x583ac1))
    gpu.sync()
    for y in 234..<298 {
        for x in 234..<298 where alpha(x, y) != source[y * width + x] {
            throw InkError("跨块选区边界或软覆盖值发生变化")
        }
    }
    engine.undo()
    let inverted = source.map { 255 - $0 }
    engine.applySelection(selected.inverted(gpu))
    guard let inverse = engine.mask, inverse.residentBytes < 1_048_576,
          inverse.bounds == engine.doc.bounds, inverse.bytes == inverted
    else { throw InkError("反选的小孔应继续紧致存储并保持画布范围") }
    engine.undo()
    guard engine.mask === selected else { throw InkError("恢复选区未复用原覆盖数据") }
    engine.redo()
    guard engine.mask === inverse else { throw InkError("重做反选失败") }

    let small = Engine(gpu, width: 9, height: 7)
    var single = [UInt8](repeating: 255, count: 9 * 7)
    single[3 * 9 + 2] = 76
    small.setSelection(single)
    small.editPixels(fill: InkColor(hex: 0xffaa30))
    let painted = small.activeLayerPixels()
    guard single.indices.allSatisfy({ painted[4 * $0 + 3] == single[$0] }) else {
        throw InkError("单像素反选的默认值及部分覆盖未正确传给 GPU")
    }
    small.setSelection([UInt8](repeating: 0, count: single.count))
    guard small.mask?.bounds.isNull == true, small.mask?.residentBytes == 0 else {
        throw InkError("空选区应是有效的全零覆盖")
    }
    small.setSelection([UInt8](repeating: 255, count: single.count))
    guard small.mask?.bounds == small.doc.bounds, small.mask?.residentBytes == 0 else {
        throw InkError("全选应使用默认覆盖值")
    }
    let reader = small.wandSourceReader(sampleAllLayers: true)
    let expectedSnapshot = small.mergedPixels()
    small.applySelection(nil)
    small.clearPixels()
    guard try reader() == expectedSnapshot else { throw InkError("后台魔棒取样未隔离后续画稿编辑") }

    let refined = Engine(gpu, width: 640, height: 513)
    let rect = CGRect(x: 240, y: 243, width: 32, height: 29)
    let local = (0..<(32 * 29)).map { UInt8(1 + $0 % 254) }
    refined.setSelection(local, in: rect)
    let expanded = PixelMask.expand(refined.mask!.bytes, 640, 513, radius: 3)
    let feathered = PixelMask.feather(expanded, 640, 513, radius: 4)
    refined.refineSelection(expand: 3, feather: 4)
    guard refined.mask?.bytes == feathered else { throw InkError("裁剪后的扩展和羽化覆盖须与整幅算法一致") }
    print("62 × 62 selection", selected.residentBytes, "bytes; inverted", inverse.residentBytes, "bytes")
}
