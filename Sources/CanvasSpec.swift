#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation

// MARK: - Canvas Spec & Presets

struct CanvasSpec: Equatable {
    var title: String
    var width: Int
    var height: Int
    var dpi: Int
    var colorSpace: CanvasColorSpace
    var paper: Bool

    init(
        title: String = "未命名作品",
        width: Int = 3000,
        height: Int = 4000,
        dpi: Int = 300,
        colorSpace: CanvasColorSpace = .displayP3,
        paper: Bool = true
    ) {
        self.title = title
        self.width = width
        self.height = height
        self.dpi = dpi
        self.colorSpace = colorSpace
        self.paper = paper
    }
}

struct CanvasPreset: Identifiable, Equatable {
    let id: String
    let title: String
    let category: String
    let width: Int
    let height: Int
    let dpi: Int
    let colorSpace: CanvasColorSpace

    private static func currentScreenPixelSize() -> (width: Int, height: Int) {
        #if os(macOS)
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return (2880, 1800)
        }
        let scale = max(1, screen.backingScaleFactor)
        let w = clamp(Int((screen.frame.width * scale).rounded()), 1, PaintingFile.maxSize)
        let h = clamp(Int((screen.frame.height * scale).rounded()), 1, PaintingFile.maxSize)
        return (w > 0 && h > 0) ? (w, h) : (2880, 1800)
        #elseif canImport(UIKit)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let screen = scene?.screen else {
            return (2732, 2048)
        }
        let scale = max(1, screen.scale)
        let w = clamp(Int((screen.bounds.width * scale).rounded()), 1, PaintingFile.maxSize)
        let h = clamp(Int((screen.bounds.height * scale).rounded()), 1, PaintingFile.maxSize)
        return (w > 0 && h > 0) ? (w, h) : (2732, 2048)
        #else
        return (2732, 2048)
        #endif
    }

    static var defaults: [CanvasPreset] {
        let screen = currentScreenPixelSize()
        return [
            CanvasPreset(
                id: "screen",
                title: "屏幕尺寸",
                category: "屏幕",
                width: screen.width,
                height: screen.height,
                dpi: 144,
                colorSpace: .displayP3
            ),
            CanvasPreset(
                id: "illustration-portrait",
                title: "插画竖版",
                category: "插画",
                width: 3000,
                height: 4000,
                dpi: 300,
                colorSpace: .displayP3
            ),
            CanvasPreset(
                id: "illustration-landscape",
                title: "插画横版",
                category: "插画",
                width: 4000,
                height: 3000,
                dpi: 300,
                colorSpace: .displayP3
            ),
            CanvasPreset(
                id: "square",
                title: "方形画稿",
                category: "插画",
                width: 2400,
                height: 2400,
                dpi: 300,
                colorSpace: .displayP3
            ),
            CanvasPreset(
                id: "4k-widescreen",
                title: "4K 宽屏",
                category: "屏幕",
                width: 3840,
                height: 2160,
                dpi: 144,
                colorSpace: .displayP3
            ),
            CanvasPreset(
                id: "a4-print",
                title: "A4 印刷",
                category: "印刷",
                width: 2480,
                height: 3508,
                dpi: 300,
                colorSpace: .adobeRGB
            ),
            CanvasPreset(
                id: "social-portrait",
                title: "社媒竖版",
                category: "社媒",
                width: 1242,
                height: 1660,
                dpi: 144,
                colorSpace: .sRGB
            ),
        ]
    }

    /// Grouped template catalogue shown by the Gallery's 新建与模板 studio.
    static var templateGroups: [CanvasTemplateGroup] {
        let base = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        func preset(_ id: String) -> [CanvasPreset] { base[id].map { [$0] } ?? [] }

        let storyVertical = CanvasPreset(
            id: "story-vertical", title: "竖屏故事", category: "社媒",
            width: 1080, height: 1920, dpi: 144, colorSpace: .sRGB
        )
        let sketchbook = CanvasPreset(
            id: "sketchbook", title: "速写本", category: "插画",
            width: 2732, height: 2048, dpi: 264, colorSpace: .displayP3
        )
        let a3Print = CanvasPreset(
            id: "a3-print", title: "A3 印刷", category: "印刷",
            width: 3508, height: 4961, dpi: 300, colorSpace: .adobeRGB
        )
        let postcard = CanvasPreset(
            id: "postcard", title: "明信片", category: "印刷",
            width: 1748, height: 1240, dpi: 300, colorSpace: .adobeRGB
        )
        let fullHD = CanvasPreset(
            id: "fhd-screen", title: "1080p 屏幕", category: "屏幕",
            width: 1920, height: 1080, dpi: 72, colorSpace: .sRGB
        )

        return [
            CanvasTemplateGroup(
                id: "default",
                title: "默认画布",
                presets: preset("illustration-portrait") + preset("screen"),
                showsDimensions: true
            ),
            CanvasTemplateGroup(
                id: "creative",
                title: "常用创作",
                presets: preset("illustration-landscape") + preset("square") + [sketchbook]
                    + preset("social-portrait") + [storyVertical],
                showsDimensions: false
            ),
            CanvasTemplateGroup(
                id: "print-screen",
                title: "印刷与屏幕",
                presets: preset("a4-print") + [a3Print, postcard] + preset("4k-widescreen") + [fullHD],
                showsDimensions: false
            ),
        ]
    }

    static var allTemplates: [CanvasPreset] { templateGroups.flatMap(\.presets) }

    func matches(_ spec: CanvasSpec) -> Bool {
        width == spec.width && height == spec.height && dpi == spec.dpi && colorSpace == spec.colorSpace
    }
}

struct CanvasTemplateGroup: Equatable {
    let id: String
    let title: String
    let presets: [CanvasPreset]
    let showsDimensions: Bool
}
