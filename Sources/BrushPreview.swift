#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import CoreGraphics
import Foundation
import Metal

struct BrushPreviewKey: Equatable, Hashable {
    let brush: Brush
    let profile: BrushProfile
    let size: CGFloat
    let opacity: Float

    init(_ settings: BrushSettings, height: Int) {
        brush = settings.brush
        profile = settings.profile
        size = clamp(settings.size, 8, CGFloat(height) * 0.72)
        opacity = max(0.25, settings.opacity)
    }
}

extension Engine {
    #if os(macOS)
    static func brushPreview(
        settings: BrushSettings, gpu: GPU, width: Int = 248, height: Int = 54,
        strokeColor: InkColor = InkColor(hex: 0xf8e6d5)
    ) -> NSImage? {
        brushPreviewImage(settings: settings, gpu: gpu, width: width, height: height, strokeColor: strokeColor).map {
            NSImage(cgImage: $0, size: CGSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2))
        }
    }
    #elseif canImport(UIKit)
    static func brushPreview(
        settings: BrushSettings, gpu: GPU, width: Int = 248, height: Int = 54,
        strokeColor: InkColor = InkColor(hex: 0xf8e6d5)
    ) -> UIImage? {
        brushPreviewImage(settings: settings, gpu: gpu, width: width, height: height, strokeColor: strokeColor).map {
            UIImage(cgImage: $0, scale: 2, orientation: .up)
        }
    }
    #endif

    static func brushPreviewImage(
        settings: BrushSettings, gpu: GPU, width: Int, height: Int,
        strokeColor: InkColor = InkColor(hex: 0xf8e6d5)
    ) -> CGImage? {
        guard width >= 24, height >= 12 else { return nil }
        let e = Engine(gpu, width: width, height: height)
        e.doc = Painting.blank(width, height, paper: false)
        let key = BrushPreviewKey(settings, height: height)
        var set = settings
        set.size = key.size
        set.color = strokeColor
        set.pigment = false
        set.opacity = key.opacity
        var input = StrokeSampler(set, .brush)
        var ds = [Dab]()
        _ = e.beginStroke(set, .brush, grainSeed: 0xb4394d17)
        let w = Double(width)
        let h = Double(height)
        let tiltVal: V2 = set.profile.tiltEnabled && set.profile.tipShape != .bristle ? V2(0.45, 0.25) : .zero
        let duration = set.brush == .air ? 3.7 : 0.6
        for i in 0...90 {
            let t = Double(i) / 90
            let amp = sin(t * Double.pi)
            let s = Sample(
                point: CGPoint(x: 10 + t * (w - 20), y: h * 0.52 - (h * 0.16) * sin(t * Double.pi * 2 - 0.25) * amp),
                pressure: Float(0.10 + 0.9 * pow(amp, 0.62)),
                tilt: tiltVal,
                time: t * duration)
            ds.append(contentsOf: input.input(s))
        }
        ds.append(contentsOf: input.finish())
        e.paint(ds)
        e.endStroke()
        if width <= tileSide, height <= tileSide,
            let tile = e.doc.layers[e.doc.active]?.tiles[TileKey(x: 0, y: 0)]
        {
            // The preview is a single transparent paint layer; read it directly without a compositing pass.
            gpu.sync()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            tile.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return PaintingFile.image(pixels, width, height)
        }
        return PaintingFile.image(e.mergedPixels(), width, height)
    }
}
