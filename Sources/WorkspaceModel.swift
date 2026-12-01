import CoreGraphics
import Foundation

enum StudioPanel: String, Codable, CaseIterable {
    case color, parameters, strokeOptimization, layers, library

    var title: String {
        switch self {
        case .color: return "颜色"
        case .parameters: return "笔刷设置"
        case .strokeOptimization: return "笔迹优化"
        case .layers: return "图层"
        case .library: return "笔刷库"
        }
    }
    var size: CGSize {
        switch self {
        case .library: return CGSize(width: 342, height: 410)
        case .parameters: return CGSize(width: 320, height: 540)
        case .strokeOptimization: return CGSize(width: 282, height: 248)
        case .color: return CGSize(width: 282, height: 414)
        case .layers: return CGSize(width: 282, height: 320)
        }
    }
}

struct WorkspaceState: Codable {
    var currentBrush = BrushCatalog.defaultPreset.id
    var edits: [String: BrushRecipe] = [:]
    // Legacy v1.1.x eraser parameters, retained for one-time migration into currentEraserBrush / eraserEdits.
    var eraser: EraserSettings?
    var currentEraserBrush: String?
    var eraserEdits: [String: BrushRecipe]?
    var transparentSlot: TransparentSlot?
    var swappedFromTransparentBG: Bool?
    var eyedropperSampleSource: EyedropperSampleSource?
    var liquifySize: CGFloat?
    var liquifyMode: LiquifyMode?
    var foreground = InkColor(hex: 0x364d56)
    var background = InkColor(hex: 0xffffff)
    var history: [InkColor] = []
    var sidebarVisible = true
    var sidebarWidth: CGFloat = 290
    var splitRatio: CGFloat?
    var foldedLayers: Set<UUID>?
    var toolTabs: [String: Int] = [:]
    var showsLibrary = false
    // Older workspaces stored a single selected category.
    var brushGroup = BrushCatalog.defaultPreset.group
    var expandedBrushGroups: Set<BrushPresetGroup>?
    var expandedBrushFolders: Set<String>?
    var paletteExpanded = false
    var palette = 0
    var colorMode = 0
    var floating: [String: CGRect] = [:]

    static let key = "Inkstone.Workspace.v1"

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return state
    }
}
