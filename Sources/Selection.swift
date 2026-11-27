import CoreGraphics
import Foundation
import Metal

enum MaskOp { case replace, add, subtract, intersect }

struct WandOptions: Equatable {
    var tolerance: Int = 32
    var contiguous: Bool = true
    var sampleAllLayers: Bool = true
    var antiAlias: Bool = true
    var feather: Float = 0
    var expand: Int = 0

    init(
        tolerance: Int = 32,
        contiguous: Bool = true,
        sampleAllLayers: Bool = true,
        antiAlias: Bool = true,
        feather: Float = 0,
        expand: Int = 0
    ) {
        self.tolerance = tolerance
        self.contiguous = contiguous
        self.sampleAllLayers = sampleAllLayers
        self.antiAlias = antiAlias
        self.feather = feather
        self.expand = expand
    }
}

final class PixelMask {
    let width: Int, height: Int
    let bounds: CGRect
    let texture: MTLTexture
    private let defaultCoverage: UInt8
    private let storage: CGRect
    private let pixels: [UInt8]

    private static let invAlphaLUT: [Float] = (0..<256).map { $0 == 0 ? 0 : 255.0 / Float($0) }

    // Coordinates outside storage use the default, including the selected exterior of an inverted lasso.
    // A uniform selection shares the GPU's 1 × 1 placeholder and owns no pixel allocation.
    var textureMapping: SIMD4<Int32> {
        SIMD4(Int32(storage.minX), Int32(storage.minY), Int32(defaultCoverage), pixels.isEmpty ? 0 : 1)
    }
    var residentBytes: Int { pixels.count + (pixels.isEmpty ? 0 : texture.allocatedSize) }
    var coversEntireCanvas: Bool { pixels.isEmpty && defaultCoverage == 255 }

    init(_ samples: [UInt8], _ w: Int, _ h: Int, _ gpu: GPU, in sourceRect: CGRect? = nil, outside: UInt8 = 0) {
        width = w
        height = h
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        let frame = sourceRect ?? canvas
        let sw = Int(frame.width), sh = Int(frame.height)
        precondition(samples.count == sw * sh && (frame.isEmpty || canvas.contains(frame)))
        func extent(excluding value: UInt8) -> CGRect {
            guard let box = samples.withUnsafeBufferPointer({ Self.nonZeroBounds($0, sw, sh, excluding: value) })
            else { return .null }
            return CGRect(x: box.minX, y: box.minY, width: box.maxX - box.minX + 1, height: box.maxY - box.minY + 1)
        }

        let selected = extent(excluding: 0)
        var selectedBounds = selected.isNull ? .null : selected.offsetBy(dx: frame.minX, dy: frame.minY)
        if outside != 0, frame != canvas {
            // The exterior of the stored rectangle can itself be selected.
            let margins = [
                CGRect(x: 0, y: 0, width: frame.minX, height: CGFloat(h)),
                CGRect(x: frame.maxX, y: 0, width: canvas.maxX - frame.maxX, height: CGFloat(h)),
                CGRect(x: 0, y: 0, width: CGFloat(w), height: frame.minY),
                CGRect(x: 0, y: frame.maxY, width: CGFloat(w), height: canvas.maxY - frame.maxY)
            ]
            for margin in margins where !margin.isEmpty { selectedBounds = selectedBounds.union(margin) }
        }
        bounds = selectedBounds
        var background = outside
        var crop = outside == 0 ? selected : extent(excluding: outside)
        if outside == 0, frame == canvas, !crop.isNull, crop.width * crop.height > canvas.width * canvas.height / 2 {
            let holes = extent(excluding: 255)
            if holes.isNull || holes.width * holes.height < crop.width * crop.height {
                crop = holes
                background = 255
            }
        }
        defaultCoverage = background
        guard !crop.isNull else {
            storage = .zero
            pixels = []
            texture = gpu.fullMask
            return
        }

        storage = crop.offsetBy(dx: frame.minX, dy: frame.minY)
        let cw = Int(crop.width), ch = Int(crop.height)
        if cw == sw, ch == sh {
            pixels = samples
        } else {
            var cropped = [UInt8](repeating: 0, count: cw * ch)
            cropped.withUnsafeMutableBufferPointer { dst in
                samples.withUnsafeBufferPointer { src in
                    for y in 0..<ch {
                        let start = (y + Int(crop.minY)) * sw + Int(crop.minX)
                        dst.baseAddress!.advanced(by: y * cw).update(from: src.baseAddress!.advanced(by: start), count: cw)
                    }
                }
            }
            pixels = cropped
        }
        texture = gpu.texture(cw, ch, .r8Unorm)
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, cw, ch), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: cw)
        }
    }

    struct ArchiveInfo {
        let width: Int, height: Int
        let bounds: CGRect, storage: CGRect
        let defaultCoverage: UInt8
    }
    var archiveInfo: ArchiveInfo {
        ArchiveInfo(width: width, height: height, bounds: bounds, storage: storage, defaultCoverage: defaultCoverage)
    }
    var archivePixels: [UInt8] { pixels }

    init(restoring info: ArchiveInfo, pixels: [UInt8], gpu: GPU) throws {
        width = info.width
        height = info.height
        bounds = info.bounds
        storage = info.storage
        defaultCoverage = info.defaultCoverage
        self.pixels = pixels
        let w = Int(storage.width), h = Int(storage.height)
        guard pixels.count == w * h else { throw InkError("撤销选区尺寸不一致。") }
        guard !pixels.isEmpty else { texture = gpu.fullMask; return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let restored = gpu.device.makeTexture(descriptor: descriptor) else { throw InkError("恢复选区的可用内存不足。") }
        texture = restored
        pixels.withUnsafeBytes {
            restored.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w)
        }
    }

    func coverage(x: Int, y: Int) -> UInt8 {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return 0 }
        let dx = x - Int(storage.minX), dy = y - Int(storage.minY)
        let w = Int(storage.width)
        guard dx >= 0, dy >= 0, dx < w, dy < Int(storage.height) else { return defaultCoverage }
        return pixels[dy * w + dx]
    }

    func inverted(_ gpu: GPU) -> PixelMask {
        PixelMask(pixels.map { 255 - $0 }, width, height, gpu, in: storage, outside: 255 - defaultCoverage)
    }

    func bytes(in rect: CGRect) -> [UInt8] {
        let w = Int(rect.width), h = Int(rect.height)
        if rect == storage { return pixels }
        var result = [UInt8](repeating: defaultCoverage, count: w * h)
        let source = storage.intersection(rect)
        guard !source.isNull, !source.isEmpty else { return result }
        let count = Int(source.width)
        result.withUnsafeMutableBufferPointer { dst in
            pixels.withUnsafeBufferPointer { src in
                for y in Int(source.minY)..<Int(source.maxY) {
                    let at = (y - Int(rect.minY)) * w + Int(source.minX - rect.minX)
                    let from = (y - Int(storage.minY)) * Int(storage.width) + Int(source.minX - storage.minX)
                    dst.baseAddress!.advanced(by: at).update(from: src.baseAddress!.advanced(by: from), count: count)
                }
            }
        }
        return result
    }

    var bytes: [UInt8] { bytes(in: CGRect(x: 0, y: 0, width: width, height: height)) }

    static func lasso(_ points: [CGPoint], _ w: Int, _ h: Int) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: w * h)
        guard points.count >= 3 else { return mask }
        let y0 = clamp(Int(floor(points.map(\.y).min()!)), 0, h)
        let y1 = clamp(Int(ceil(points.map(\.y).max()!)), 0, h)
        guard y1 > y0 else { return mask }
        var intersections: [CGFloat] = []
        intersections.reserveCapacity(16)
        for y in y0..<y1 {
            // Two subscanlines preserve soft coverage on diagonal contours.
            for off in [0.25, 0.75] {
                let scan = CGFloat(y) + off
                intersections.removeAll(keepingCapacity: true)
                var a = points.last!
                for b in points {
                    if (a.y > scan) != (b.y > scan) { intersections.append(a.x + (scan - a.y) * (b.x - a.x) / (b.y - a.y)) }
                    a = b
                }
                intersections.sort()
                var k = 0
                while k + 1 < intersections.count {
                    let lo = clamp(intersections[k], 0, CGFloat(w))
                    let hi = clamp(intersections[k + 1], 0, CGFloat(w))
                    for x in Int(floor(lo))..<Int(ceil(hi)) {
                        let cover = max(0, min(hi, CGFloat(x + 1)) - max(lo, CGFloat(x)))
                        let i = y * w + x
                        mask[i] = UInt8(min(255, Int(mask[i]) + Int((cover * 127.5).rounded())))
                    }
                    k += 2
                }
            }
        }
        return mask
    }

    static func wand(_ pixels: [UInt8], _ w: Int, _ h: Int, _ x: Int, _ y: Int, _ tolerance: Int) -> [UInt8] {
        wand(
            pixels, w, h, x, y,
            options: WandOptions(
                tolerance: tolerance, contiguous: true, sampleAllLayers: true, antiAlias: false, feather: 0, expand: 0))
    }

    static func wand(_ pixels: [UInt8], _ w: Int, _ h: Int, _ x: Int, _ y: Int, options: WandOptions,
                     progress: Progress? = nil) -> [UInt8] {
        if progress?.isCancelled == true { return [] }
        let count = max(0, w * h)
        var result = [UInt8](repeating: 0, count: count)
        guard w > 0, h > 0, x >= 0, y >= 0, x < w, y < h, pixels.count == count * 4 else { return result }

        let t = clamp(options.tolerance, 0, 255)
        let tf = Float(t)
        let maxWeightedSq: Float = 9.0 * tf * tf

        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1

        pixels.withUnsafeBufferPointer { src in
            result.withUnsafeMutableBufferPointer { dst in
                Self.invAlphaLUT.withUnsafeBufferPointer { lut in
                    let start = (y &* w &+ x) &* 4
                    let sa = Int(src[start &+ 3])
                    let seedTransparent = sa == 0
                    let sr: Float
                    let sg: Float
                    let sb: Float
                    if seedTransparent {
                        sr = 0
                        sg = 0
                        sb = 0
                    } else {
                        let sInv = lut[sa]
                        sr = Float(src[start]) * sInv
                        sg = Float(src[start &+ 1]) * sInv
                        sb = Float(src[start &+ 2]) * sInv
                    }

                    @inline(__always)
                    func matches(_ idx: Int) -> Bool {
                        let k = idx &* 4
                        let a = Int(src[k &+ 3])
                        if seedTransparent { return a <= t }
                        if abs(a &- sa) > t { return false }
                        if a == 0 {
                            return (2.0 * sr * sr + 4.0 * sg * sg + 3.0 * sb * sb) <= maxWeightedSq
                        }
                        let inv = lut[a]
                        let dr = Float(src[k]) * inv - sr
                        let dg = Float(src[k &+ 1]) * inv - sg
                        let db = Float(src[k &+ 2]) * inv - sb
                        return (2.0 * dr * dr + 4.0 * dg * dg + 3.0 * db * db) <= maxWeightedSq
                    }

                    if options.contiguous {
                        // Span-based scanline flood fill: each pixel is color-tested at most once.
                        let seedRowBase = y &* w
                        var lx = x
                        while lx > 0 && matches(seedRowBase &+ lx &- 1) { lx &-= 1 }
                        var rx = x
                        while rx &+ 1 < w && matches(seedRowBase &+ rx &+ 1) { rx &+= 1 }
                        for cx in lx...rx { dst[seedRowBase &+ cx] = 255 }
                        minX = lx
                        maxX = rx
                        minY = y
                        maxY = y

                        var stack: [Int32] = []
                        stack.reserveCapacity(max(65536, w &* 16))
                        if y &+ 1 < h {
                            stack.append(Int32(y &+ 1))
                            stack.append(Int32(lx))
                            stack.append(Int32(rx))
                            stack.append(1)
                        }
                        if y > 0 {
                            stack.append(Int32(y &- 1))
                            stack.append(Int32(lx))
                            stack.append(Int32(rx))
                            stack.append(-1)
                        }

                        while stack.count >= 4 {
                            if progress?.isCancelled == true { return }
                            let dy = Int(stack.removeLast())
                            let x2 = Int(stack.removeLast())
                            let x1 = Int(stack.removeLast())
                            let cy = Int(stack.removeLast())
                            let rowBase = cy &* w

                            var cx = x1
                            if dst[rowBase &+ cx] == 0 && matches(rowBase &+ cx) {
                                var spanStart = cx
                                while spanStart > 0 && dst[rowBase &+ spanStart &- 1] == 0
                                    && matches(rowBase &+ spanStart &- 1)
                                {
                                    spanStart &-= 1
                                }
                                var spanEnd = cx
                                while spanEnd &+ 1 < w && dst[rowBase &+ spanEnd &+ 1] == 0
                                    && matches(rowBase &+ spanEnd &+ 1)
                                {
                                    spanEnd &+= 1
                                }
                                for fx in spanStart...spanEnd { dst[rowBase &+ fx] = 255 }
                                if spanStart < minX { minX = spanStart }
                                if spanEnd > maxX { maxX = spanEnd }
                                if cy < minY { minY = cy }
                                if cy > maxY { maxY = cy }

                                let ny = cy &+ dy
                                if ny >= 0 && ny < h {
                                    stack.append(Int32(ny))
                                    stack.append(Int32(spanStart))
                                    stack.append(Int32(spanEnd))
                                    stack.append(Int32(dy))
                                }
                                let py = cy &- dy
                                if py >= 0 && py < h {
                                    if spanStart < x1 {
                                        stack.append(Int32(py))
                                        stack.append(Int32(spanStart))
                                        stack.append(Int32(x1 &- 1))
                                        stack.append(Int32(-dy))
                                    }
                                    if spanEnd > x2 {
                                        stack.append(Int32(py))
                                        stack.append(Int32(x2 &+ 1))
                                        stack.append(Int32(spanEnd))
                                        stack.append(Int32(-dy))
                                    }
                                }
                                cx = spanEnd &+ 2
                            } else {
                                cx &+= 1
                            }

                            while cx <= x2 {
                                if dst[rowBase &+ cx] == 0 && matches(rowBase &+ cx) {
                                    let spanStart = cx
                                    var spanEnd = cx
                                    while spanEnd &+ 1 < w && dst[rowBase &+ spanEnd &+ 1] == 0
                                        && matches(rowBase &+ spanEnd &+ 1)
                                    {
                                        spanEnd &+= 1
                                    }
                                    for fx in spanStart...spanEnd { dst[rowBase &+ fx] = 255 }
                                    if spanStart < minX { minX = spanStart }
                                    if spanEnd > maxX { maxX = spanEnd }
                                    if cy < minY { minY = cy }
                                    if cy > maxY { maxY = cy }

                                    let ny = cy &+ dy
                                    if ny >= 0 && ny < h {
                                        stack.append(Int32(ny))
                                        stack.append(Int32(spanStart))
                                        stack.append(Int32(spanEnd))
                                        stack.append(Int32(dy))
                                    }
                                    if spanEnd > x2 {
                                        let py = cy &- dy
                                        if py >= 0 && py < h {
                                            stack.append(Int32(py))
                                            stack.append(Int32(x2 &+ 1))
                                            stack.append(Int32(spanEnd))
                                            stack.append(Int32(-dy))
                                        }
                                    }
                                    cx = spanEnd &+ 2
                                } else {
                                    cx &+= 1
                                }
                            }
                        }
                    } else {
                        for py in 0..<h {
                            if progress?.isCancelled == true { return }
                            let rowBase = py &* w
                            var rowMinX = w
                            var rowMaxX = -1
                            for px in 0..<w {
                                let idx = rowBase &+ px
                                if matches(idx) {
                                    dst[idx] = 255
                                    if rowMinX == w { rowMinX = px }
                                    rowMaxX = px
                                }
                            }
                            if rowMaxX >= 0 {
                                if rowMinX < minX { minX = rowMinX }
                                if rowMaxX > maxX { maxX = rowMaxX }
                                if py < minY { minY = py }
                                if py > maxY { maxY = py }
                            }
                        }
                    }

                    guard options.antiAlias, maxX >= minX, maxY >= minY else { return }

                    // Soft fringe pass in-place: fringe values stay in 1...254 so they never trigger neighbors.
                    if t < 255 {
                        let fx0 = max(0, minX &- 1)
                        let fy0 = max(0, minY &- 1)
                        let fx1 = min(w, maxX &+ 2)
                        let fy1 = min(h, maxY &+ 2)
                        let fringe: Float = min(24.0, max(8.0, tf * 0.25))
                        let maxFringeDist = tf + fringe
                        let invFringe: Float = 1.0 / fringe

                        for py in fy0..<fy1 {
                            if progress?.isCancelled == true { return }
                            let rowBase = py &* w
                            for px in fx0..<fx1 {
                                let idx = rowBase &+ px
                                guard dst[idx] == 0 else { continue }
                                let adj = (px > 0 && dst[idx &- 1] == 255)
                                    || (px &+ 1 < w && dst[idx &+ 1] == 255)
                                    || (py > 0 && dst[idx &- w] == 255)
                                    || (py &+ 1 < h && dst[idx &+ w] == 255)
                                guard adj else { continue }

                                let d: Float
                                if seedTransparent {
                                    d = Float(src[idx &* 4 &+ 3])
                                } else {
                                    let k = idx &* 4
                                    let a = Int(src[k &+ 3])
                                    let aDiff = Float(abs(a &- sa))
                                    if aDiff >= maxFringeDist { continue }
                                    let cDist: Float
                                    if a == 0 {
                                        cDist = sqrt((2.0 * sr * sr + 4.0 * sg * sg + 3.0 * sb * sb) / 9.0)
                                    } else {
                                        let inv = lut[a]
                                        let dr = Float(src[k]) * inv - sr
                                        let dg = Float(src[k &+ 1]) * inv - sg
                                        let db = Float(src[k &+ 2]) * inv - sb
                                        cDist = sqrt((2.0 * dr * dr + 4.0 * dg * dg + 3.0 * db * db) / 9.0)
                                    }
                                    d = max(aDiff, cDist)
                                }
                                if d < maxFringeDist {
                                    let u = clamp((maxFringeDist - d) * invFringe, 0.0, 1.0)
                                    let cov = u * u * (3.0 - 2.0 * u)
                                    dst[idx] = UInt8(clamp(Int((cov * 255.0).rounded()), 1, 254))
                                }
                            }
                        }
                    }

                    // Gentle 3x3 edge smoothing restricted to tight bbox + 2px using a 3-row rolling buffer.
                    let sx0 = max(0, minX &- 2)
                    let sy0 = max(0, minY &- 2)
                    let sx1 = min(w, maxX &+ 3)
                    let sy1 = min(h, maxY &+ 3)
                    let boxW = sx1 &- sx0
                    let strideW = boxW &+ 2
                    var ring = [UInt8](repeating: 0, count: strideW &* 3)
                    ring.withUnsafeMutableBufferPointer { rBuf in
                        let rPtr = rBuf.baseAddress!

                        @inline(__always)
                        func loadRow(_ ry: Int, into offset: Int) {
                            let rowOut = rPtr.advanced(by: offset)
                            let cy = clamp(ry, 0, h &- 1)
                            let rowBase = cy &* w
                            rowOut[0] = dst[rowBase &+ max(0, sx0 &- 1)]
                            (rowOut + 1).initialize(from: dst.baseAddress! + rowBase + sx0, count: boxW)
                            rowOut[boxW &+ 1] = dst[rowBase &+ min(w &- 1, sx1)]
                        }

                        var oPrev = 0
                        var oCurr = strideW
                        var oNext = strideW &* 2
                        loadRow(sy0 &- 1, into: oPrev)
                        loadRow(sy0, into: oCurr)

                        for py in sy0..<sy1 {
                            if progress?.isCancelled == true { return }
                            loadRow(py &+ 1, into: oNext)
                            let p0 = rPtr.advanced(by: oPrev)
                            let p1 = rPtr.advanced(by: oCurr)
                            let p2 = rPtr.advanced(by: oNext)
                            let outRow = dst.baseAddress!.advanced(by: py &* w &+ sx0 &- 1)

                            for i in 1...boxW {
                                let c = Int(p1[i])
                                if c == 255 {
                                    if (p0[i &- 1] & p0[i] & p0[i &+ 1] & p1[i &- 1] & p1[i &+ 1] & p2[i &- 1]
                                        & p2[i] & p2[i &+ 1]) == 255
                                    {
                                        continue
                                    }
                                } else if c == 0 {
                                    if (p0[i &- 1] | p0[i] | p0[i &+ 1] | p1[i &- 1] | p1[i &+ 1] | p2[i &- 1]
                                        | p2[i] | p2[i &+ 1]) == 0
                                    {
                                        continue
                                    }
                                }
                                let cardinals = Int(p0[i]) &+ Int(p1[i &- 1]) &+ Int(p1[i &+ 1]) &+ Int(p2[i])
                                let diagonals =
                                    Int(p0[i &- 1]) &+ Int(p0[i &+ 1]) &+ Int(p2[i &- 1]) &+ Int(p2[i &+ 1])
                                outRow[i] = UInt8((c &* 12 &+ cardinals &* 2 &+ diagonals &+ 12) / 24)
                            }
                            let tmpO = oPrev
                            oPrev = oCurr
                            oCurr = oNext
                            oNext = tmpO
                        }
                    }
                }
            }
        }

        if progress?.isCancelled == true { return [] }
        if options.expand != 0 {
            result = Self.expand(result, w, h, radius: options.expand)
        }
        if progress?.isCancelled == true { return [] }
        if options.feather > 0.01 {
            result = Self.feather(result, w, h, radius: options.feather)
        }
        return result
    }

    static func expand(_ bytes: [UInt8], _ w: Int, _ h: Int, radius: Int) -> [UInt8] {
        guard w > 0, h > 0, bytes.count == w * h, radius != 0 else { return bytes }
        let isDilation = radius > 0
        let r = min(abs(radius), max(w, h))

        let bounds = bytes.withUnsafeBufferPointer { nonZeroBounds($0, w, h) }
        guard let box = bounds else { return bytes }

        let pad = abs(radius) + 1
        let bx0 = max(0, box.minX - pad)
        let by0 = max(0, box.minY - pad)
        let bx1 = min(w, box.maxX + pad + 1)
        let by1 = min(h, box.maxY + pad + 1)
        let boxW = bx1 - bx0
        let boxH = by1 - by0

        var out = [UInt8](repeating: 0, count: w * h)
        var tmp = [UInt8](repeating: 0, count: boxW * boxH)
        var deque = [Int32](repeating: 0, count: max(boxW, boxH))
        var colIn = [UInt8](repeating: 0, count: boxH)

        bytes.withUnsafeBufferPointer { srcBuf in
            out.withUnsafeMutableBufferPointer { dstBuf in
                tmp.withUnsafeMutableBufferPointer { tmpBuf in
                    deque.withUnsafeMutableBufferPointer { dqBuf in
                        colIn.withUnsafeMutableBufferPointer { colBuf in
                            let src = srcBuf.baseAddress!
                            let dst = dstBuf.baseAddress!
                            let tPtr = tmpBuf.baseAddress!
                            let dq = dqBuf.baseAddress!
                            let cPtr = colBuf.baseAddress!

                            @inline(__always)
                            func slide1D(_ input: UnsafePointer<UInt8>, _ output: UnsafeMutablePointer<UInt8>, _ len: Int) {
                                var head = 0
                                var tail = 0
                                let total = len &+ r
                                if isDilation {
                                    for i in 0..<total {
                                        if i < len {
                                            let v = input[i]
                                            while tail > head && input[Int(dq[tail &- 1])] <= v { tail &-= 1 }
                                            dq[tail] = Int32(i)
                                            tail &+= 1
                                        }
                                        let outIdx = i &- r
                                        if outIdx >= 0 {
                                            if Int(dq[head]) < outIdx &- r { head &+= 1 }
                                            output[outIdx] = input[Int(dq[head])]
                                        }
                                    }
                                } else {
                                    for i in 0..<total {
                                        if i < len {
                                            let v = input[i]
                                            while tail > head && input[Int(dq[tail &- 1])] >= v { tail &-= 1 }
                                            dq[tail] = Int32(i)
                                            tail &+= 1
                                        }
                                        let outIdx = i &- r
                                        if outIdx >= 0 {
                                            if Int(dq[head]) < outIdx &- r { head &+= 1 }
                                            output[outIdx] = input[Int(dq[head])]
                                        }
                                    }
                                }
                            }

                            for ry in 0..<boxH {
                                let rowSrc = src.advanced(by: (by0 &+ ry) &* w &+ bx0)
                                let rowTmp = tPtr.advanced(by: ry &* boxW)
                                slide1D(rowSrc, rowTmp, boxW)
                            }

                            var colOut = [UInt8](repeating: 0, count: boxH)
                            colOut.withUnsafeMutableBufferPointer { coBuf in
                                let coPtr = coBuf.baseAddress!
                                for rx in 0..<boxW {
                                    for ry in 0..<boxH { cPtr[ry] = tPtr[ry &* boxW &+ rx] }
                                    slide1D(cPtr, coPtr, boxH)
                                    let outCol = dst.advanced(by: by0 &* w &+ bx0 &+ rx)
                                    for ry in 0..<boxH { outCol[ry &* w] = coPtr[ry] }
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    static func feather(_ bytes: [UInt8], _ w: Int, _ h: Int, radius: Float) -> [UInt8] {
        guard w > 0, h > 0, bytes.count == w * h, radius > 0.01 else { return bytes }

        let bounds = bytes.withUnsafeBufferPointer { nonZeroBounds($0, w, h) }
        guard let box = bounds else { return bytes }

        let pad = Int(ceil(radius * 2)) + 2
        let bx0 = max(0, box.minX - pad)
        let by0 = max(0, box.minY - pad)
        let bx1 = min(w, box.maxX + pad + 1)
        let by1 = min(h, box.maxY + pad + 1)
        let boxW = bx1 - bx0
        let boxH = by1 - by0

        // Kovesi 3-pass box blur radii approximating Gaussian(sigma = radius).
        let sigma = max(0.85, radius)
        let wIdeal = sqrt((12.0 * sigma * sigma / 3.0) + 1.0)
        var wl = Int(floor(wIdeal))
        if wl % 2 == 0 { wl -= 1 }
        wl = max(1, wl)
        let wu = wl + 2
        let mIdeal = (12.0 * sigma * sigma - Float(3 * wl * wl) - Float(12 * wl) - 9.0) / (-4.0 * Float(wl) - 4.0)
        let m = clamp(Int(round(mIdeal)), 0, 3)
        let r0 = ((0 < m ? wl : wu) - 1) / 2
        let r1 = ((1 < m ? wl : wu) - 1) / 2
        let r2 = ((2 < m ? wl : wu) - 1) / 2

        var out = [UInt8](repeating: 0, count: w * h)
        var tmp = [Float](repeating: 0, count: boxW * boxH)
        var rowA = [Float](repeating: 0, count: boxW)
        var rowB = [Float](repeating: 0, count: boxW)
        var colA = [Float](repeating: 0, count: boxH)
        var colB = [Float](repeating: 0, count: boxH)

        @inline(__always)
        func boxBlur1D(_ src: UnsafePointer<Float>, _ dst: UnsafeMutablePointer<Float>, _ len: Int, _ r: Int) {
            let invWin = 1.0 / Double(2 &* r &+ 1)
            var sum = Double(src[0]) * Double(r &+ 1)
            for k in 1...r { sum += Double(src[min(k, len &- 1)]) }
            dst[0] = Float(sum * invWin)
            for i in 1..<len {
                let addIdx = min(i &+ r, len &- 1)
                let subIdx = max(i &- r &- 1, 0)
                sum += Double(src[addIdx]) - Double(src[subIdx])
                dst[i] = Float(sum * invWin)
            }
        }

        bytes.withUnsafeBufferPointer { srcBuf in
            out.withUnsafeMutableBufferPointer { dstBuf in
                tmp.withUnsafeMutableBufferPointer { tmpBuf in
                    rowA.withUnsafeMutableBufferPointer { rABuf in
                        rowB.withUnsafeMutableBufferPointer { rBBuf in
                            colA.withUnsafeMutableBufferPointer { cABuf in
                                colB.withUnsafeMutableBufferPointer { cBBuf in
                                    let src = srcBuf.baseAddress!
                                    let dst = dstBuf.baseAddress!
                                    let tPtr = tmpBuf.baseAddress!
                                    let ra = rABuf.baseAddress!
                                    let rb = rBBuf.baseAddress!
                                    let ca = cABuf.baseAddress!
                                    let cb = cBBuf.baseAddress!

                                    for ry in 0..<boxH {
                                        let rowSrc = src.advanced(by: (by0 &+ ry) &* w &+ bx0)
                                        for rx in 0..<boxW { ra[rx] = Float(rowSrc[rx]) }
                                        var pSrc = ra
                                        var pDst = rb
                                        if r0 > 0 {
                                            boxBlur1D(pSrc, pDst, boxW, r0)
                                            swap(&pSrc, &pDst)
                                        }
                                        if r1 > 0 {
                                            boxBlur1D(pSrc, pDst, boxW, r1)
                                            swap(&pSrc, &pDst)
                                        }
                                        if r2 > 0 {
                                            boxBlur1D(pSrc, pDst, boxW, r2)
                                            swap(&pSrc, &pDst)
                                        }
                                        tPtr.advanced(by: ry &* boxW).initialize(from: pSrc, count: boxW)
                                    }

                                    for rx in 0..<boxW {
                                        for ry in 0..<boxH { ca[ry] = tPtr[ry &* boxW &+ rx] }
                                        var pSrc = ca
                                        var pDst = cb
                                        if r0 > 0 {
                                            boxBlur1D(pSrc, pDst, boxH, r0)
                                            swap(&pSrc, &pDst)
                                        }
                                        if r1 > 0 {
                                            boxBlur1D(pSrc, pDst, boxH, r1)
                                            swap(&pSrc, &pDst)
                                        }
                                        if r2 > 0 {
                                            boxBlur1D(pSrc, pDst, boxH, r2)
                                            swap(&pSrc, &pDst)
                                        }
                                        let outCol = dst.advanced(by: by0 &* w &+ bx0 &+ rx)
                                        for ry in 0..<boxH {
                                            outCol[ry &* w] = UInt8(clamp(Int(pSrc[ry].rounded()), 0, 255))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    static func combine(_ old: PixelMask?, _ new: [UInt8], _ op: MaskOp, in sourceRect: CGRect? = nil) -> [UInt8] {
        guard let old, op != .replace else { return new }
        let rect = sourceRect ?? CGRect(x: 0, y: 0, width: old.width, height: old.height)
        let w = Int(rect.width), h = Int(rect.height)
        let original = op == .intersect ? old.bytes(in: rect) : []
        var out = op == .intersect ? [UInt8](repeating: 0, count: old.width * old.height) : old.bytes
        for row in 0..<h {
            let offset = (row + Int(rect.minY)) * old.width + Int(rect.minX)
            for col in 0..<w {
                let i = row * w + col
                switch op {
                case .replace: break
                case .add: out[offset + col] = max(out[offset + col], new[i])
                case .subtract: out[offset + col] = UInt8((Int(out[offset + col]) * (255 - Int(new[i])) + 127) / 255)
                case .intersect: out[offset + col] = UInt8((Int(original[i]) * Int(new[i]) + 127) / 255)
                }
            }
        }
        return out
    }

    private static func nonZeroBounds(
        _ p: UnsafeBufferPointer<UInt8>, _ w: Int, _ h: Int, excluding background: UInt8 = 0
    ) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
        guard w > 0, h > 0, p.count == w * h else { return nil }
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for y in 0..<h {
            let off = y &* w
            var x = 0
            while x < w && p[off &+ x] == background { x &+= 1 }
            if x == w { continue }
            if x < minX { minX = x }
            if y < minY { minY = y }
            maxY = y
            var rx = w &- 1
            while rx > x && p[off &+ rx] == background { rx &-= 1 }
            if rx > maxX { maxX = rx }
        }
        return maxX >= minX ? (minX, minY, maxX, maxY) : nil
    }
}

extension Engine {
    func activeLayerPixels() -> [UInt8] {
        do { return try readActiveLayerPixels() }
        catch { onMessage?(error.localizedDescription); return [] }
    }

    func readActiveLayerPixels() throws -> [UInt8] {
        let count = doc.width * doc.height * 4
        guard count > 0, let layer = doc.layers[doc.active] else {
            return [UInt8](repeating: 0, count: max(0, count))
        }
        switch layer.info.kind {
        case .paper:
            return [UInt8](repeating: 255, count: count)
        case .paint:
            return try readTilePixels(layer.tiles)
        case .group:
            return try wandSourceReader(sampleAllLayers: false)()
        }
    }

    func readTilePixels(_ tiles: [TileKey: MTLTexture], background: UInt32 = 0) throws -> [UInt8] {
        let count = doc.width * doc.height * 4
        let fence = gpu.command()
        fence.commit()
        fence.waitUntilCompleted()
        if let error = fence.error { throw error }
        var bytes = [UInt8](repeating: 0, count: count)
        bytes.withUnsafeMutableBytes { raw in
            if background != 0 { raw.bindMemory(to: UInt32.self).initialize(repeating: background) }
            let base = raw.baseAddress!
            for (k, t) in tiles {
                let r = k.rect.intersection(doc.bounds)
                guard !r.isNull, r.width > 0, r.height > 0 else { continue }
                t.getBytes(
                    base.advanced(by: (Int(r.minY) * doc.width + Int(r.minX)) * 4),
                    bytesPerRow: doc.width * 4,
                    from: MTLRegionMake2D(0, 0, Int(r.width), Int(r.height)),
                    mipmapLevel: 0)
            }
        }
        return bytes
    }

    func wandSourcePixels(sampleAllLayers: Bool) -> [UInt8] {
        sampleAllLayers ? mergedPixels() : activeLayerPixels()
    }

    func refineSelection(expand: Int, feather: Float) {
        guard let current = mask, expand != 0 || feather > 0.01 else { return }
        guard !current.bounds.isNull else { return }
        let halo = CGFloat(abs(expand) + 1 + Int(ceil(max(0, feather) * 2)) + 2)
        let region = current.bounds.insetBy(dx: -halo, dy: -halo).intersection(doc.bounds)
        let w = Int(region.width), h = Int(region.height)
        var bytes = current.bytes(in: region)
        if expand != 0 { bytes = PixelMask.expand(bytes, w, h, radius: expand) }
        if feather > 0.01 { bytes = PixelMask.feather(bytes, w, h, radius: feather) }
        setSelection(bytes, .replace, in: region)
    }
}
