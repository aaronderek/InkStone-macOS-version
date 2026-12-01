#if os(macOS)
import AppKit
#else
import CoreGraphics
import Foundation
#endif
import Metal

struct GradientStop: Equatable {
    var position: Float
    var color: InkColor
    var opacity: Float = 1
}

enum GradientPreset: String, CaseIterable {
    case colors = "前景到背景"
    case transparent = "前景到透明"
    case mist = "松烟"
    case tide = "潮汐"
    case dusk = "落霞"
    case jade = "青瓷"
    case violet = "暮紫"
    case amber = "琥珀"

    func stops(
        foreground: InkColor,
        background: InkColor,
        foregroundTransparent: Bool = false,
        backgroundTransparent: Bool = false
    ) -> [GradientStop] {
        let colors: [Int]
        switch self {
        case .colors:
            if foregroundTransparent && backgroundTransparent {
                return [
                    GradientStop(position: 0, color: foreground, opacity: 0),
                    GradientStop(position: 1, color: background, opacity: 0),
                ]
            }
            if foregroundTransparent {
                return [
                    GradientStop(position: 0, color: background, opacity: 0),
                    GradientStop(position: 1, color: background, opacity: 1),
                ]
            }
            if backgroundTransparent {
                return [
                    GradientStop(position: 0, color: foreground, opacity: 1),
                    GradientStop(position: 1, color: foreground, opacity: 0),
                ]
            }
            return [GradientStop(position: 0, color: foreground), GradientStop(position: 1, color: background)]
        case .transparent:
            return [GradientStop(position: 0, color: foreground), GradientStop(position: 1, color: foreground, opacity: 0)]
        case .mist: colors = [0x151E27, 0x627A80, 0xE9E4D5]
        case .tide: colors = [0x142B46, 0x2B7777, 0x81B3A3, 0xF5E7BB]
        case .dusk: colors = [0x382849, 0xA54E69, 0xFF996A, 0xFFDF9B]
        case .jade: colors = [0x173B37, 0x5A957D, 0xD9E4C8]
        case .violet: colors = [0x242143, 0x654B8A, 0xCFA7CF, 0xFAEAF1]
        case .amber: colors = [0x3D2630, 0xB36237, 0xEAB864, 0xFFF0CD]
        }
        return colors.enumerated().map {
            GradientStop(position: Float($0.offset) / Float(colors.count - 1), color: InkColor(hex: $0.element))
        }
    }
}

enum GradientShape: Int {
    case linear, radial
}

struct GradientSettings {
    var preset = GradientPreset.colors
    var customStops: [GradientStop]?
    var shape = GradientShape.linear
    var reversed = false
    var opacity: Float = 1
}

struct ColorGradient {
    static let tableSize = 1024
    let stops: [GradientStop]
    let reversed: Bool

    func color(at position: Float) -> V4 {
        let t = reversed ? 1 - position : position
        guard let end = stops.firstIndex(where: { $0.position >= t }) else { return value(stops.last!) }
        guard end > 0 else { return value(stops[0]) }
        let low = stops[end - 1], high = stops[end]
        let fraction = clamp((t - low.position) / (high.position - low.position), 0, 1)
        let a = value(low), b = value(high)
        let mixed = a * (1 - fraction) + b * fraction
        guard a.w != b.w, mixed.w > 0 else { return mixed }
        let left = SIMD3(a.x, a.y, a.z) * (a.w * (1 - fraction))
        let right = SIMD3(b.x, b.y, b.z) * (b.w * fraction)
        let rgb = (left + right) / mixed.w
        return V4(rgb.x, rgb.y, rgb.z, mixed.w)
    }

    private func value(_ stop: GradientStop) -> V4 {
        V4(stop.color.r, stop.color.g, stop.color.b, stop.opacity)
    }

    func cgImage(width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(rect)
        ctx.setFillColor(red: 0.78, green: 0.78, blue: 0.78, alpha: 1)
        let step: CGFloat = 6
        for row in 0..<Int(ceil(rect.height / step)) {
            for column in 0..<Int(ceil(rect.width / step)) where (column + row) % 2 == 0 {
                ctx.fill(CGRect(x: CGFloat(column) * step, y: CGFloat(row) * step, width: step, height: step).intersection(rect))
            }
        }
        let samples = 64
        var cgColors: [CGColor] = []
        var locations: [CGFloat] = []
        cgColors.reserveCapacity(samples + 1)
        locations.reserveCapacity(samples + 1)
        for index in 0...samples {
            let t = Float(index) / Float(samples)
            let c = color(at: t)
            cgColors.append(CGColor(colorSpace: sRGB, components: [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), CGFloat(c.w)])!)
            locations.append(CGFloat(t))
        }
        if let cgGradient = CGGradient(colorsSpace: sRGB, colors: cgColors as CFArray, locations: locations) {
            ctx.drawLinearGradient(cgGradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: CGFloat(width), y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        return ctx.makeImage()
    }

    #if os(macOS)
    func image(width: CGFloat, height: CGFloat) -> NSImage {
        let colors = (0...64).map { index in
            let c = color(at: Float(index) / 64)
            return InkColor(c.x, c.y, c.z).ns.withAlphaComponent(CGFloat(c.w))
        }
        return NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            NSColor(white: 0.78, alpha: 1).setFill()
            let step: CGFloat = 6
            for row in 0..<Int(ceil(rect.height / step)) {
                for column in 0..<Int(ceil(rect.width / step)) where (column + row) % 2 == 0 {
                    CGRect(x: rect.minX + CGFloat(column) * step, y: rect.minY + CGFloat(row) * step,
                           width: step, height: step).intersection(rect).fill()
                }
            }
            NSGradient(colors: colors)?.draw(in: rect, angle: 0)
            return true
        }
    }
    #endif
}

enum GradientOperation {
    case fill(from: CGPoint, to: CGPoint, shape: GradientShape)
    case map
}

extension Engine {
    @discardableResult
    func applyGradient(_ gradient: ColorGradient, operation: GradientOperation, opacity: Float) -> Bool {
        guard opacity > 0, gradient.stops.count >= 2, gradient.stops.contains(where: { $0.opacity > 0 }) else { return false }
        endStroke()
        if floating != nil { applyTransform() }
        let id = doc.active
        guard let layer = doc.layers[id], (layer.info.kind == .paint || doc.editingMask), doc.isVisible(id) else { return false }
        let box = mask?.bounds ?? doc.bounds
        guard !box.isEmpty && !box.isNull else { return false }

        var geometry = V4.zero
        let mode: Float
        let label: String
        switch operation {
        case let .fill(from, to, shape):
            let delta = CGPoint(x: to.x - from.x, y: to.y - from.y)
            guard hypot(delta.x, delta.y) >= 0.5 else { return false }
            geometry = V4(Float(from.x), Float(from.y), Float(delta.x), Float(delta.y))
            mode = Float(shape.rawValue)
            label = "渐变填充"
        case .map:
            mode = 2
            label = "渐变映射"
        }
        let preservesAlpha = mode == 2 || layer.info.alphaLock
        let affectedTiles = preservesAlpha && !doc.editingMask ? layer.tiles.keys.filter { $0.rect.intersects(box) } : keys(in: box, canvas: doc.bounds)
        guard !affectedTiles.isEmpty else { return false }

        let tableSize = ColorGradient.tableSize
        let samples = (0..<tableSize).map { index -> V4 in
            let c = gradient.color(at: Float(index) / Float(tableSize - 1))
            guard doc.editingMask else { return c }
            let g = InkColor(c.x, c.y, c.z).grayscale.r
            return V4(g, g, g, c.w)
        }
        let table = gpu.texture(tableSize, 1, .rgba32Float)
        samples.withUnsafeBytes {
            table.replace(region: MTLRegionMake2D(0, 0, tableSize, 1), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: $0.count)
        }
        let before = snapshot
        let command = gpu.command()
        command.label = label
        let colorSpace: Float = doc.colorSpace == .displayP3 ? 1 : doc.colorSpace == .adobeRGB ? 2 : 0
        var settings = V4(mode, clamp(opacity, 0, 1), preservesAlpha ? 1 : 0, colorSpace)
        for key in affectedTiles {
            let original = layer[doc.editingMask, key] ?? gpu.empty
            let result = gpu.texture()
            let tile = key.rect.intersection(doc.bounds)
            let rect = tile.offsetBy(dx: -key.rect.minX, dy: -key.rect.minY)
            if rect.width != CGFloat(tileSide) || rect.height != CGFloat(tileSide) {
                gpu.copy(original, result, command)
            }
            var region = RegionGPU(rect, origin: key)
            gpu.compute("applyGradient", command, Int(rect.width), Int(rect.height)) { enc in
                enc.setTexture(result, index: 0)
                enc.setTexture(original, index: 1)
                gpu.bindSelection(mask, to: enc, textureIndex: 2)
                enc.setTexture(table, index: 3)
                enc.setBytes(&region, length: MemoryLayout<RegionGPU>.stride, index: 0)
                enc.setBytes(&geometry, length: MemoryLayout<V4>.stride, index: 1)
                enc.setBytes(&settings, length: MemoryLayout<V4>.stride, index: 2)
            }
            doc.layers[id]![doc.editingMask, key] = result
            dirty.insert(key)
        }
        command.commit()
        doc.layers[id]!.contentID = UUID()
        record(before, label, cost: affectedTiles.count * tileBytes)
        onCanvas?()
        onState?()
        return true
    }
}
