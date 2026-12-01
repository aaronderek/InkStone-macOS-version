#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#else
import CoreGraphics
import Foundation
#endif
import Metal

let tileSide = 256
let tileBytes = tileSide * tileSide * 4
typealias V2 = SIMD2<Float>
typealias V4 = SIMD4<Float>
func clamp<T: Comparable>(_ n: T, _ lo: T, _ hi: T) -> T { min(hi, max(lo, n)) }

struct TileKey: Hashable, Codable {
    let x: Int
    let y: Int
    var rect: CGRect { CGRect(x: x * tileSide, y: y * tileSide, width: tileSide, height: tileSide) }
}
func keys(in box: CGRect, canvas: CGRect) -> [TileKey] {
    let r = box.integral.intersection(canvas)
    guard !r.isNull, r.width > 0, r.height > 0 else { return [] }
    let xl = Int(r.minX) / tileSide
    let xr = (Int(r.maxX) - 1) / tileSide
    let yt = Int(r.minY) / tileSide
    let yb = (Int(r.maxY) - 1) / tileSide
    return (yt...yb).flatMap { y in (xl...xr).map { TileKey(x: $0, y: y) } }
}
extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
extension CGPoint {
    var vec: V2 { V2(Float(x), Float(y)) }
    func distance(_ other: CGPoint) -> CGFloat { hypot(other.x - x, other.y - y) }
}

enum CanvasColorSpace: String, Codable, CaseIterable {
    case sRGB, displayP3, adobeRGB
    var title: String {
        switch self {
        case .sRGB: return "sRGB"
        case .displayP3: return "Display P3"
        case .adobeRGB: return "Adobe RGB (1998)"
        }
    }
    var subtitle: String {
        switch self {
        case .sRGB: return "标准网页与通用显示"
        case .displayP3: return "广色域 Apple 显示器"
        case .adobeRGB: return "印刷与专业摄影广色域"
        }
    }
    var cgColorSpace: CGColorSpace {
        switch self {
        case .sRGB: return CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: return CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: return CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        }
    }
}

enum Blend: Int, Codable, CaseIterable {
    case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten, dodge, burn, difference, exclusion, add
    var title: String { ["正常", "正片叠底", "滤色", "叠加", "柔光", "强光", "变暗", "变亮", "颜色减淡", "颜色加深", "差值", "排除", "线性减淡"][rawValue] }
}
enum LayerKind: String, Codable { case paint, group, paper }
struct LayerInfo: Codable {
    var id = UUID()
    var name: String
    var kind: LayerKind
    var visible = true
    var alphaLock = false
    var clipped = false
    var opacity: Float = 1
    var blend = Blend.normal
    var children: [UUID] = []
}
struct Layer {
    var contentID = UUID()
    var info: LayerInfo
    var tiles: [TileKey: MTLTexture] = [:]
    var layerMask: LayerMask?

    subscript(maskPlane: Bool, key: TileKey) -> MTLTexture? {
        get { maskPlane ? layerMask?.tile(key) : tiles[key] }
        set {
            if maskPlane { layerMask!.tiles[key] = newValue }
            else { tiles[key] = newValue }
        }
    }

    var occupiedKeys: Set<TileKey> {
        var result = Set(tiles.keys)
        if let layerMask, layerMask.enabled { result.formUnion(layerMask.tiles.keys) }
        return result
    }
}
struct Painting {
    var width: Int
    var height: Int
    var roots: [UUID]
    var layers: [UUID: Layer]
    var active: UUID
    var colorSpace: CanvasColorSpace = .sRGB
    var dpi: Int = 300
    var revision = UUID()
    var maskTarget: UUID?
    var editingMask: Bool { maskTarget == active && layers[active]?.layerMask != nil }
    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
    static func blank(
        _ w: Int, _ h: Int, paper: Bool = true, colorSpace: CanvasColorSpace = .sRGB, dpi: Int = 300
    ) -> Self {
        let base = Layer(info: LayerInfo(name: "纸张", kind: .paper))
        let ink = Layer(info: LayerInfo(name: "图层 1", kind: .paint))
        var layers = [ink.info.id: ink]
        var roots = [ink.info.id]
        if paper {
            layers[base.info.id] = base
            roots.insert(base.info.id, at: 0)
        }
        return Self(
            width: w, height: h, roots: roots, layers: layers, active: ink.info.id, colorSpace: colorSpace, dpi: dpi)
    }
    func parent(of id: UUID) -> UUID? { layers.first { $0.value.info.children.contains(id) }?.key }
    func children(_ parent: UUID?) -> [UUID] { parent.flatMap { layers[$0]?.info.children } ?? roots }
    mutating func setChildren(_ order: [UUID], of parent: UUID?) {
        if let parent { layers[parent]?.info.children = order } else { roots = order }
    }
    func descendants(_ id: UUID) -> [UUID] {
        [id] + (layers[id]?.info.children.flatMap { descendants($0) } ?? [])
    }
    func isVisible(_ id: UUID) -> Bool {
        guard layers[id]?.info.visible == true else { return false }
        return parent(of: id).map(isVisible) ?? true
    }
    var paintedKeys: Set<TileKey> {
        layers.values.reduce(into: Set<TileKey>()) { $0.formUnion($1.occupiedKeys) }
    }
    var visiblePaintedKeys: Set<TileKey> {
        var result = Set<TileKey>()
        func collect(_ ids: [UUID]) {
            for id in ids {
                guard let layer = layers[id], layer.info.visible else { continue }
                if layer.info.kind == .group { collect(layer.info.children) }
                result.formUnion(layer.occupiedKeys)
            }
        }
        collect(roots)
        return result
    }
}
enum Brush: Int, CaseIterable, Codable {
    case hard, air, nineteen, bristle, pencil
    var title: String { ["硬边圆", "喷枪", "19 号笔刷", "实感鬃毛", "石墨铅笔"][rawValue] }
    var defaultSize: CGFloat { [36, 128, 19, 64, 8][rawValue] }
    var spacing: CGFloat { [0.10, 0.10, 0.12, 0.10, 0.105][rawValue] }
}
enum Tool: String, CaseIterable {
    case brush, smudge, eraser, willow, bucket, gradient, picker, lasso, wand, move, liquify, transform, hand, zoom
    static var railTools: [Tool] { allCases.filter { $0 != .gradient } }
    var isFillTool: Bool { self == .bucket || self == .gradient }
    var isBrushStroke: Bool { self == .brush || self == .eraser }
    var hasSelectionCommands: Bool { self == .lasso || self == .wand }
    var title: String {
        switch self {
        case .brush: return "画笔"
        case .smudge: return "涂抹"
        case .eraser: return "橡皮擦"
        case .willow: return "柳叶笔"
        case .bucket: return "油漆桶"
        case .gradient: return "渐变"
        case .picker: return "吸管"
        case .lasso: return "套索"
        case .wand: return "魔棒"
        case .move: return "移动"
        case .liquify: return "液化"
        case .transform: return "自由变换"
        case .hand: return "抓手"
        case .zoom: return "缩放"
        }
    }
    var icon: String {
        switch self {
        case .brush: return "paintbrush.pointed"
        case .smudge: return "hand.draw"
        case .eraser: return "eraser"
        case .willow: return "leaf"
        case .bucket: return "inkstone.fillBucket"
        case .gradient: return "square.lefthalf.filled"
        case .picker: return "eyedropper"
        case .lasso: return "lasso"
        case .wand: return "wand.and.stars"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .liquify: return "tornado"
        case .transform: return "crop.rotate"
        case .hand: return "hand.raised"
        case .zoom: return "magnifyingglass"
        }
    }
    var activeIcon: String {
        switch self {
        case .brush: return "paintbrush.pointed.fill"
        case .smudge: return "hand.draw.fill"
        case .eraser: return "eraser.fill"
        case .willow: return "leaf.fill"
        case .bucket: return icon
        case .gradient: return icon
        case .picker: return "eyedropper.full"
        case .lasso: return "lasso"
        case .wand: return "wand.and.stars"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .liquify: return "tornado"
        case .transform: return "crop.rotate"
        case .hand: return "hand.raised.fill"
        case .zoom: return "magnifyingglass"
        }
    }
    var key: String {
        switch self {
        case .brush: return "B"
        case .smudge: return "S"
        case .eraser: return "E"
        case .willow: return "K"
        case .bucket: return "G"
        case .gradient: return "G"
        case .picker: return "I"
        case .lasso: return "L"
        case .wand: return "W"
        case .move: return "V"
        case .liquify: return "Q"
        case .transform: return "⌘T"
        case .hand: return "H"
        case .zoom: return "Z"
        }
    }
}
enum TransparentSlot: String, Codable, Equatable {
    case none
    case foreground
    case background
}
enum EyedropperSampleSource: String, Codable, CaseIterable, Equatable {
    case allLayers
    case currentLayer

    var title: String {
        switch self {
        case .allLayers: return "所有图层"
        case .currentLayer: return "当前图层"
        }
    }
}
struct InkColor: Equatable, Codable {
    var r: Float, g: Float, b: Float
    init(_ r: Float, _ g: Float, _ b: Float) {
        self.r = r
        self.g = g
        self.b = b
    }
    init(hex: Int) { self.init(Float(hex >> 16 & 255) / 255, Float(hex >> 8 & 255) / 255, Float(hex & 255) / 255) }
    #if os(macOS)
    init(_ c: NSColor) {
        let s = c.usingColorSpace(.sRGB) ?? .black
        self.init(Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent))
    }
    var ns: NSColor { NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1) }
    #endif
    #if canImport(UIKit)
    init(_ c: UIColor) {
        if let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = c.cgColor.converted(to: sRGB, intent: .defaultIntent, options: nil),
           let comp = converted.components, comp.count >= 3
        {
            self.init(Float(comp[0]), Float(comp[1]), Float(comp[2]))
            return
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        c.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(Float(red), Float(green), Float(blue))
    }
    var uiColor: UIColor { UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1) }
    #endif
    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [CGFloat(r), CGFloat(g), CGFloat(b), 1])!
    }
    var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
    var grayscale: InkColor {
        let tone = clamp(0.2126 * r + 0.7152 * g + 0.0722 * b, 0, 1)
        return InkColor(tone, tone, tone)
    }
    var vec: V4 { V4(r, g, b, 1) }
}
enum BrushTipShape: Int, Codable, CaseIterable {
    case round, flat, bristle, grain, obtuseTriangle
    var title: String { ["圆形", "扁平", "鬃毛", "炭笔颗粒", "钝三角"][rawValue] }

    static func obtuseTriangleCGPath(radius: CGFloat, aspect: CGFloat) -> CGPath {
        // The same vertices and corner radius define the Metal tip mask.
        let vertices = [CGPoint(x: -0.83, y: 0.55), CGPoint(x: 0.84, y: 0.39), CGPoint(x: 0.25, y: -0.71)]
        let cornerRadius: CGFloat = 0.11
        func outwardAngle(_ start: CGPoint, _ end: CGPoint) -> CGFloat {
            atan2(end.x - start.x, start.y - end.y)
        }
        let path = CGMutablePath()
        for index in vertices.indices {
            let vertex = vertices[index]
            let previous = vertices[(index + 2) % 3]
            let next = vertices[(index + 1) % 3]
            let startAngle = outwardAngle(previous, vertex)
            let endAngle = outwardAngle(vertex, next)
            if index == 0 {
                path.move(to: CGPoint(x: vertex.x + cornerRadius * cos(startAngle), y: vertex.y + cornerRadius * sin(startAngle)))
            }
            path.addArc(center: vertex, radius: cornerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
        }
        path.closeSubpath()
        var transform = CGAffineTransform(scaleX: radius, y: radius * aspect)
        return path.copy(using: &transform) ?? path
    }

    #if os(macOS)
    static func obtuseTriangleOutline(radius: CGFloat, aspect: CGFloat) -> NSBezierPath {
        // The same vertices and corner radius define the Metal tip mask.
        let vertices = [CGPoint(x: -0.83, y: 0.55), CGPoint(x: 0.84, y: 0.39), CGPoint(x: 0.25, y: -0.71)]
        let cornerRadius: CGFloat = 0.11
        func outwardAngle(_ start: CGPoint, _ end: CGPoint) -> CGFloat {
            atan2(end.x - start.x, start.y - end.y) * 180 / .pi
        }
        let path = NSBezierPath()
        for index in vertices.indices {
            let vertex = vertices[index]
            let previous = vertices[(index + 2) % 3]
            let next = vertices[(index + 1) % 3]
            let startAngle = outwardAngle(previous, vertex)
            let endAngle = outwardAngle(vertex, next)
            if index == 0 {
                let radians = startAngle * .pi / 180
                path.move(to: CGPoint(x: vertex.x + cornerRadius * cos(radians), y: vertex.y + cornerRadius * sin(radians)))
            }
            path.appendArc(withCenter: vertex, radius: cornerRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
        }
        path.close()
        path.transform(using: AffineTransform(scaleByX: radius, byY: radius * aspect))
        return path
    }
    #endif
}
struct CharcoalGrain: Equatable, Hashable, Codable {
    var intensity: Float = 0.94
    var size: Float = 1
}
struct BrushProfile: Equatable, Hashable, Codable {
    var tipShape: BrushTipShape
    var hardness: Float
    var roundness: Float
    var angle: Float
    var followDirection: Bool
    var spacing: Float
    var flow: Float
    var pressureSizeEnabled: Bool
    var sizePressureMin: Float
    var sizePressureCurve: Float
    var pressureFlowEnabled: Bool
    var flowPressureMin: Float
    var flowPressureCurve: Float
    var tiltEnabled: Bool
    static let defaultSmoothingStrength: Float = 0.45
    static let defaultPredictionMs: Int = 8
    static let maxPredictionMs: Int = 24

    var smoothing: Float
    private var charcoalGrain: CharcoalGrain?
    // Older presets omitted this setting. Keep their constant stroke opacity.
    private var opacityUsesPressure: Bool?
    // Older presets omitted this setting. Keep short-horizon prediction off by default.
    private var predictionHorizonMs: Int?
    var pressureOpacityEnabled: Bool {
        get { opacityUsesPressure == true }
        set { opacityUsesPressure = newValue ? true : nil }
    }
    var smoothingEnabled: Bool {
        get { smoothing > 0 }
        set {
            if newValue {
                if smoothing <= 0 { smoothing = Self.defaultSmoothingStrength }
            } else {
                smoothing = 0
            }
        }
    }
    var predictionMs: Int {
        get { clamp(predictionHorizonMs ?? 0, 0, Self.maxPredictionMs) }
        set {
            let clamped = clamp(newValue, 0, Self.maxPredictionMs)
            predictionHorizonMs = clamped > 0 ? clamped : nil
        }
    }
    var predictionEnabled: Bool {
        get { predictionMs > 0 }
        set {
            if newValue {
                if predictionMs == 0 { predictionMs = Self.defaultPredictionMs }
            } else {
                predictionMs = 0
            }
        }
    }
    var grain: CharcoalGrain {
        get { charcoalGrain ?? CharcoalGrain() }
        set { charcoalGrain = newValue }
    }
    func usesPencilTilt(for brush: Brush) -> Bool {
        brush == .pencil || tipShape == .grain
    }
    func tiltDirection(_ tilt: V2, for brush: Brush) -> Float? {
        guard followDirection || tiltEnabled else { return nil }
        let minimum: Float = usesPencilTilt(for: brush) ? 0.08 : 0.18
        guard hypot(tilt.x, tilt.y) > minimum else { return nil }
        return atan2(tilt.y, tilt.x)
    }
    func tipScale(for brush: Brush, pressure: Float, tilt: V2) -> (width: Float, aspect: Float) {
        var width = pressureSizeEnabled ? sizePressureMin + (1 - sizePressureMin) * pow(pressure, sizePressureCurve) : 1
        var aspect = roundness
        if tipShape == .bristle && pressureSizeEnabled {
            aspect *= 0.76 + 0.24 * sqrt(pressure)
        }
        if tiltEnabled && usesPencilTilt(for: brush) {
            let amount = min(1, hypot(tilt.x, tilt.y))
            width *= 1 + 1.45 * amount
            aspect *= 1 - 0.65 * amount
        }
        return (width, clamp(aspect, 0.10, 1.0))
    }
    static func defaultProfile(for brush: Brush) -> BrushProfile {
        switch brush {
        case .hard:
            return BrushProfile(
                tipShape: .round, hardness: 1.0, roundness: 1.0, angle: 0, followDirection: false,
                spacing: 0.10, flow: 0.94,
                pressureSizeEnabled: true, sizePressureMin: 0.16, sizePressureCurve: 0.68,
                pressureFlowEnabled: false, flowPressureMin: 1.0, flowPressureCurve: 1.0,
                tiltEnabled: false, smoothing: 0.0)
        case .air:
            return BrushProfile(
                tipShape: .round, hardness: 0.0, roundness: 1.0, angle: 0, followDirection: false,
                spacing: 0.10, flow: 0.35,
                pressureSizeEnabled: false, sizePressureMin: 0.56, sizePressureCurve: 1.0,
                pressureFlowEnabled: true, flowPressureMin: 0.12, flowPressureCurve: 1.15,
                tiltEnabled: false, smoothing: 0.0)
        case .nineteen:
            return BrushProfile(
                tipShape: .obtuseTriangle, hardness: 0.92, roundness: 0.48, angle: -18, followDirection: false,
                spacing: 0.10, flow: 0.94,
                pressureSizeEnabled: true, sizePressureMin: 0.38, sizePressureCurve: 0.73,
                pressureFlowEnabled: true, flowPressureMin: 0.10, flowPressureCurve: 0.95,
                tiltEnabled: false, smoothing: 0.0)
        case .bristle:
            return BrushProfile(
                tipShape: .bristle, hardness: 0.88, roundness: 0.60, angle: 0, followDirection: true,
                spacing: 0.10, flow: 0.52,
                pressureSizeEnabled: true, sizePressureMin: 0.48, sizePressureCurve: 1.0,
                pressureFlowEnabled: true, flowPressureMin: 0.33, flowPressureCurve: 1.0,
                tiltEnabled: true, smoothing: 0.0)
        case .pencil:
            return BrushProfile(
                tipShape: .grain, hardness: 0.78, roundness: 0.85, angle: 0, followDirection: true,
                spacing: 0.105, flow: 0.45,
                pressureSizeEnabled: true, sizePressureMin: 0.32, sizePressureCurve: 0.74,
                pressureFlowEnabled: true, flowPressureMin: 0.24, flowPressureCurve: 1.0,
                tiltEnabled: true, smoothing: 0.0)
        }
    }
}
struct EraserSettings: Codable, Equatable {
    var size: CGFloat = 52
    var opacity: Float = 1
    var hardness: Float = 1
    var pressureSizeEnabled = true
    var pressureOpacityEnabled = false

    func applying(to settings: BrushSettings) -> BrushSettings {
        var profile = BrushProfile.defaultProfile(for: .hard)
        profile.hardness = hardness
        profile.pressureSizeEnabled = pressureSizeEnabled
        profile.pressureOpacityEnabled = pressureOpacityEnabled
        var result = settings
        result.brush = .hard
        result.size = size
        result.opacity = opacity
        result.profile = profile
        return result
    }

    var recipe: BrushRecipe {
        BrushRecipe(applying(to: BrushSettings()))
    }
}
struct BrushSettings {
    var brush = Brush.nineteen
    var size: CGFloat = Brush.nineteen.defaultSize
    var opacity: Float = 1
    var pigment = true
    var strength: Float = 0.62
    var drag: Float = 0.14
    var axisLock = true
    var smudgeDither = false
    var tolerance = 32
    var color = InkColor(hex: 0x364d56)
    var profiles: [Brush: BrushProfile] = Dictionary(
        uniqueKeysWithValues: Brush.allCases.map { ($0, BrushProfile.defaultProfile(for: $0)) })
    var profile: BrushProfile {
        get { profiles[brush] ?? BrushProfile.defaultProfile(for: brush) }
        set { profiles[brush] = newValue }
    }
    func strokeProfile(for tool: Tool) -> BrushProfile {
        profile
    }
    var wandContiguous = true
    var wandSampleAllLayers = true
    var wandAntiAlias = true
    var wandFeather: Float = 0
    var wandExpand: Int = 0
    var bucket = WandOptions(tolerance: 24)
}
struct Sample: Equatable {
    var point: CGPoint
    var pressure: Float
    var tilt: V2
    var time: Double
    var roll: Float = 0
}
struct Dab {
    var shape: V4  // center, radius, pressure
    var dynamics: V4  // angle, tip aspect, deposit, hardness
    var grainPhase: UInt32 = 0
    var bristleTravel: Float = 0
    var bristleDirection: Float = 0
    func bounds(for tool: Tool) -> CGRect {
        let r = CGFloat(tool == .smudge ? shape.z : shape.z * 1.35 + 2)
        return CGRect(x: CGFloat(shape.x) - r, y: CGFloat(shape.y) - r, width: r * 2, height: r * 2).integral
    }
}
/// Arc-length phase persists across event and display batches.
struct StrokeSampler {
    let settings: BrushSettings
    let tool: Tool
    private let profile: BrushProfile
    private var previous: Sample?
    private var initialSample: Sample?
    // Motion estimates are in document pixels/second, using event timestamps.
    private var lastRaw: Sample?
    private var velocity = V2.zero
    private var lastVelocity = V2.zero
    private var predictionVelocity = V2.zero
    private var viewScale: Float = 1
    private var lastDabTime: Double?
    private var remaining: CGFloat = 0
    private(set) var lastAngle: Float = 0
    init(_ settings: BrushSettings, _ tool: Tool, viewScale: CGFloat = 1) {
        self.settings = settings
        self.tool = tool
        profile = settings.strokeProfile(for: tool)
        self.viewScale = Float(clamp(viewScale, 0.0125, 32))
    }
    mutating func setViewScale(_ zoom: CGFloat) {
        viewScale = Float(clamp(zoom, 0.0125, 32))
    }
    private func dab(_ s: Sample, angle: Float, holdElapsed: Double? = nil) -> Dab {
        let p = clamp(s.pressure, 0.001, 1)
        let brush = settings.brush
        var (width, aspect) = profile.tipScale(for: brush, pressure: p, tilt: s.tilt)
        let flowFactor: Float = profile.pressureFlowEnabled
            ? profile.flowPressureMin + (1 - profile.flowPressureMin) * pow(p, profile.flowPressureCurve)
            : 1.0
        var flow: Float
        if brush == .air {
            if let holdElapsed {
                let effective = clamp(profile.flow * flowFactor, 0.005, 1.0)
                flow = clamp(1 - exp(-Float(holdElapsed) * (3.2 * effective)), 0.001, 1.0)
            } else {
                let base = clamp(profile.flow * flowFactor, 0.002, 0.99)
                let sp = clamp(profile.spacing, 0.02, 1.50)
                flow = clamp(1 - pow(1 - base, sp / 0.51), 0.001, 1.0)
            }
        } else if brush == .nineteen {
            let base = clamp(profile.flow * flowFactor, 0.01, 0.99)
            // The shallow tip puts less of each overlapping dab in contact with the stroke.
            let contact: Float = profile.tipShape == .obtuseTriangle ? 1.55 : 1
            flow = 1 - pow(1 - base, profile.spacing * contact)
        } else {
            flow = clamp(profile.flow * flowFactor, 0.01, 1.0)
        }
        let baseAngle = profile.tiltDirection(s.tilt, for: brush) ?? (profile.followDirection ? angle : 0)
        var orientation = baseAngle + profile.angle * (.pi / 180) + s.roll
        if tool == .smudge {
            width = 0.56 + 0.44 * p
            aspect = 1
            let strength = clamp(settings.strength, 0, 1)
            let blend = strength * (1.65 - 0.65 * strength)
            let pressure = p * (1.5 - 0.5 * p)
            flow = blend * pressure
            orientation = angle
        }
        return Dab(
            shape: V4(Float(s.point.x), Float(s.point.y), max(0.55, Float(settings.size) * width / 2), p),
            dynamics: V4(orientation, aspect, flow, profile.hardness), bristleDirection: angle)
    }
    private func spacing(_ d: Dab) -> CGFloat {
        let sp = tool == .smudge ? 0.14 : CGFloat(clamp(profile.spacing, 0.02, 1.50))
        var span = d.shape.z * 2
        if tool.isBrushStroke && profile.tipShape == .bristle {
            // A side-on footprint covers less of the stroke between successive dabs.
            let angle = d.dynamics.x - d.bristleDirection
            span *= max(0.48, hypot(cos(angle), d.dynamics.y * sin(angle)))
        }
        return max(0.55, CGFloat(span) * sp)
    }
    private mutating func startDab(_ s: Sample, angle: Float) -> Dab {
        let first = dab(s, angle: angle)
        lastDabTime = s.time
        remaining = spacing(first)
        return first
    }
    private mutating func resolveStart(angle: Float) -> [Dab] {
        guard let initialSample else { return [] }
        self.initialSample = nil
        return [startDab(initialSample, angle: angle)]
    }
    mutating func input(_ s: Sample) -> [Dab] {
        guard let start = previous else {
            previous = s
            lastRaw = s
            // A following tip can start as soon as there is tilt or a direction of travel.
            if tool.isBrushStroke && profile.followDirection && profile.tiltDirection(s.tilt, for: settings.brush) == nil {
                initialSample = s
                return []
            }
            return [startDab(s, angle: lastAngle)]
        }
        var end = s
        let dt = clamp(s.time - start.time, 0.0005, 0.25)
        end.pressure = start.pressure + (s.pressure - start.pressure) * Float(1 - exp(-dt / 0.006))
        if tool.isBrushStroke && (profile.smoothing > 0 || profile.predictionMs > 0) {
            end.point = trackMotion(s, previous: start.point)
        }
        return segment(start, end)
    }
    private mutating func trackMotion(_ s: Sample, previous: CGPoint) -> CGPoint {
        let last = lastRaw ?? s
        lastRaw = s
        let dt = Float(s.time - last.time)
        predictionVelocity = .zero
        if dt <= 0 && last.point == s.point {
            lastVelocity = .zero
            return previous
        }
        guard dt >= 0.0001 && dt <= 0.1 else {
            velocity = .zero
            lastVelocity = .zero
            return s.point
        }
        let v = V2(Float(s.point.x - last.point.x) / dt, Float(s.point.y - last.point.y) / dt)
        if profile.predictionMs > 0 {
            // Require two agreeing segments. Reduce lead at a bend or when slowing down.
            let oldSpeed = hypot(lastVelocity.x, lastVelocity.y)
            let speed = hypot(v.x, v.y)
            if oldSpeed > 0 && speed * viewScale > 12 {
                let cosine = (v.x * lastVelocity.x + v.y * lastVelocity.y) / (speed * oldSpeed)
                let gain = clamp((cosine - 0.5) * 2, 0, 1) * min(oldSpeed / speed, 1)
                predictionVelocity = v * gain
            }
            lastVelocity = v
        }
        let strength = clamp(profile.smoothing, 0, 1)
        guard strength > 0 else { return s.point }

        // Casiez et al., 1€ Filter (CHI 2012). Use a shared cutoff for both axes
        // so rotating the canvas does not change the feel of the filter.
        func alpha(_ cutoffHz: Float) -> Float {
            let r = (2 * Float.pi) * cutoffHz * dt
            return r / (1 + r)
        }
        let velocityAlpha = alpha(1)
        velocity += (v - velocity) * velocityAlpha
        let speed = hypot(velocity.x, velocity.y) * viewScale
        let minCutoff = 1 / (0.012 + 0.54 * strength * strength)
        let positionAlpha = CGFloat(alpha(minCutoff + 0.09 * speed))
        return CGPoint(
            x: previous.x + positionAlpha * (s.point.x - previous.x),
            y: previous.y + positionAlpha * (s.point.y - previous.y))
    }
    func predictedDabs() -> [Dab] {
        guard tool.isBrushStroke, profile.predictionMs > 0, let start = previous else { return [] }
        let speed = hypot(predictionVelocity.x, predictionVelocity.y)
        guard speed > 0 else { return [] }
        // Cap work at one GPU batch (spacing >= 0.55 px), and the visible lead at 24 points.
        let horizon = min(Float(profile.predictionMs) * 0.001, 24 / max(1, viewScale) / speed)
        guard horizon > 0 else { return [] }
        var end = start
        end.point = CGPoint(
            x: start.point.x + CGFloat(predictionVelocity.x * horizon),
            y: start.point.y + CGFloat(predictionVelocity.y * horizon))
        end.time += Double(horizon)
        var preview = self
        return preview.segment(start, end)
    }
    private mutating func segment(_ start: Sample, _ end: Sample) -> [Dab] {
        let distance = start.point.distance(end.point)
        previous = end
        guard distance > 0.0001 else { return [] }
        let segmentAngle = atan2(Float(end.point.y - start.point.y), Float(end.point.x - start.point.x))
        let startAngle: Float
        if tool == .smudge {
            startAngle = lastAngle
            let turn = atan2(sin(segmentAngle - lastAngle), cos(segmentAngle - lastAngle))
            lastAngle += turn * min(1, Float(distance) / max(1, Float(settings.size) * 0.16))
        } else {
            startAngle = segmentAngle
            lastAngle = segmentAngle
        }
        var dabs = resolveStart(angle: startAngle)
        var at = remaining
        while at <= distance {
            let t = at / distance
            let ft = Float(t)
            let rollDelta = atan2(sin(end.roll - start.roll), cos(end.roll - start.roll))
            let sample = Sample(
                point: CGPoint(
                    x: start.point.x + (end.point.x - start.point.x) * t,
                    y: start.point.y + (end.point.y - start.point.y) * t),
                pressure: start.pressure + (end.pressure - start.pressure) * ft,
                tilt: start.tilt + (end.tilt - start.tilt) * ft, time: start.time + (end.time - start.time) * t,
                roll: start.roll + rollDelta * ft)
            let d = dab(sample, angle: startAngle + (lastAngle - startAngle) * ft)
            lastDabTime = sample.time
            dabs.append(d)
            remaining = spacing(d)
            at += remaining
        }
        remaining = at - distance
        return dabs
    }
    mutating func finish() -> [Dab] {
        predictionVelocity = .zero
        // Release follows the measured tip, even when the low-pass filter was trailing it.
        if tool.isBrushStroke && profile.smoothing > 0,
           let start = previous, let raw = lastRaw,
           start.point.distance(raw.point) > 0.0001
        {
            var end = start
            end.point = raw.point
            var dabs = segment(start, end)
            let needsTip = dabs.last.map {
                CGPoint(x: CGFloat($0.shape.x), y: CGFloat($0.shape.y)).distance(end.point) > 0.25
            } ?? true
            if needsTip {
                dabs.append(dab(end, angle: lastAngle))
            }
            return dabs
        }
        return resolveStart(angle: 0)
    }
    mutating func airHold(_ s: Sample, elapsed: Double) -> [Dab] {
        predictionVelocity = .zero
        var sample = s
        if tool.isBrushStroke && profile.smoothing > 0, let prev = previous {
            sample.point = prev.point
        }
        var dabs = resolveStart(angle: 0)
        let dt = clamp(elapsed, 0, 0.06)
        let next = max(previous?.time ?? sample.time, lastDabTime ?? sample.time) + dt
        previous?.time = next
        lastDabTime = next
        dabs.append(dab(sample, angle: lastAngle, holdElapsed: dt))
        return dabs
    }
}
