import Foundation

enum BrushPresetGroup: String, CaseIterable, Codable {
    case painting, sketching, texture, custom

    var title: String {
        switch self {
        case .painting: return "厚涂"
        case .sketching: return "素描"
        case .texture: return "质感"
        case .custom: return "自定义"
        }
    }
}

struct BrushRecipe: Equatable, Codable {
    let brush: Brush
    let profile: BrushProfile
    let size: CGFloat
    let opacity: Float
    let pigment: Bool

    init(_ settings: BrushSettings) {
        brush = settings.brush
        profile = settings.profile
        size = settings.size
        opacity = settings.opacity
        pigment = settings.pigment
    }

    func apply(to settings: inout BrushSettings) {
        settings.brush = brush
        settings.profile = profile
        settings.size = size
        settings.opacity = opacity
        settings.pigment = pigment
    }
}

struct BrushPreset: Identifiable, Equatable, Codable {
    let id: String
    var title: String
    let group: BrushPresetGroup
    let recipe: BrushRecipe
}

enum BrushCatalog {
    static let defaultPreset = make("nineteen", .painting, .nineteen)
    private static let hardRound = make("hard-round", .painting, .hard)
    private static let bristle = make("bristle", .painting, .bristle)
    private static let airbrush = make("airbrush", .painting, .air)
    private static let graphite = make("graphite", .sketching, .pencil, pigment: false) {
        $0.grain = CharcoalGrain(intensity: 0.55, size: 1)
        $0.flow = 0.38
        $0.flowPressureCurve = 1.14
    }

    static let factory: [BrushPreset] = [
        defaultPreset,
        hardRound,
        make("flat", .painting, .hard, "扁平刷", size: 56) {
            $0.tipShape = .flat
            $0.hardness = 0.96
            $0.roundness = 0.37
            $0.angle = 343
            $0.spacing = 0.052
            $0.flow = 0.66
            $0.sizePressureMin = 0.50
            $0.pressureFlowEnabled = true
            $0.flowPressureMin = 0.34
        },
        bristle,
        airbrush,

        make("graphite-2h", .sketching, .pencil, "2H 结构铅笔", size: 5, opacity: 0.73, pigment: false) {
            $0.hardness = 0.94
            $0.roundness = 0.97
            $0.spacing = 0.09
            $0.flow = 0.26
            $0.sizePressureMin = 0.58
            $0.sizePressureCurve = 0.82
            $0.flowPressureMin = 0.17
            $0.flowPressureCurve = 1.30
            $0.followDirection = false
            $0.tiltEnabled = false
            $0.grain = CharcoalGrain(intensity: 0.34, size: 1)
        },
        graphite,
        make("graphite-6b", .sketching, .pencil, "6B 石墨侧锋", size: 18, pigment: false) {
            $0.hardness = 0.57
            $0.roundness = 0.74
            $0.spacing = 0.10
            $0.flow = 0.56
            $0.sizePressureMin = 0.48
            $0.sizePressureCurve = 0.84
            $0.flowPressureMin = 0.28
            $0.flowPressureCurve = 0.90
            $0.grain = CharcoalGrain(intensity: 0.67, size: 1.2)
        },

        make("soft-charcoal", .texture, .pencil, "软炭条", size: 32, pigment: false) {
            $0.hardness = 0.74
            $0.roundness = 0.78
            $0.spacing = 0.12
            $0.flow = 0.49
            $0.sizePressureMin = 0.36
            $0.sizePressureCurve = 0.82
            $0.flowPressureMin = 0.25
            $0.flowPressureCurve = 1.15
            $0.grain = CharcoalGrain(intensity: 0.96, size: 2)
        },
        make("dry-pastel", .texture, .pencil, "干粉彩", size: 42, opacity: 0.90, pigment: false) {
            $0.hardness = 0.67
            $0.roundness = 0.55
            $0.spacing = 0.11
            $0.flow = 0.64
            $0.sizePressureMin = 0.62
            $0.sizePressureCurve = 0.78
            $0.flowPressureMin = 0.45
            $0.flowPressureCurve = 0.82
            $0.grain = CharcoalGrain(intensity: 0.74, size: 3.3)
        },
        make("dry-bristle", .texture, .bristle, "干扫鬃毛", size: 54) {
            $0.hardness = 0.78
            $0.roundness = 0.73
            $0.spacing = 0.145
            $0.flow = 0.31
            $0.sizePressureMin = 0.63
            $0.flowPressureMin = 0.13
            $0.flowPressureCurve = 1.21
        },
    ]

    static func factoryPreset(for brush: Brush) -> BrushPreset {
        switch brush {
        case .hard: return hardRound
        case .air: return airbrush
        case .nineteen: return defaultPreset
        case .bristle: return bristle
        case .pencil: return graphite
        }
    }

    private static func make(
        _ id: String, _ group: BrushPresetGroup, _ brush: Brush, _ title: String? = nil,
        size: CGFloat? = nil, opacity: Float = 1, pigment: Bool = true,
        profile configure: (inout BrushProfile) -> Void = { _ in }
    ) -> BrushPreset {
        var settings = BrushSettings()
        settings.brush = brush
        settings.size = size ?? brush.defaultSize
        settings.opacity = opacity
        settings.pigment = pigment
        var profile = settings.profile
        configure(&profile)
        settings.profile = profile
        return BrushPreset(id: id, title: title ?? brush.title, group: group, recipe: BrushRecipe(settings))
    }
}

enum BrushPresetStoreError: LocalizedError {
    case emptyTitle
    case missingCustomPreset

    var errorDescription: String? {
        switch self {
        case .emptyTitle: return "请输入笔刷名称。"
        case .missingCustomPreset: return "找不到这支自定义笔刷。"
        }
    }
}

struct BrushPresetStore {
    private static let key = "inkstone.custom-brushes"
    private static let writeLock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var presets: [BrushPreset] { (try? read()) ?? [] }

    func preset(id: String) -> BrushPreset? {
        BrushCatalog.factory.first { $0.id == id } ?? presets.first { $0.id == id }
    }

    @discardableResult
    func add(title: String, recipe: BrushRecipe) throws -> BrushPreset {
        let preset = BrushPreset(
            id: "custom.\(UUID().uuidString)", title: try validatedTitle(title), group: .custom, recipe: recipe)
        return try change { presets in
            presets.append(preset)
            return preset
        }
    }

    @discardableResult
    func rename(id: String, title: String) throws -> BrushPreset {
        let title = try validatedTitle(title)
        return try change { presets in
            guard let index = presets.firstIndex(where: { $0.id == id }) else {
                throw BrushPresetStoreError.missingCustomPreset
            }
            presets[index].title = title
            return presets[index]
        }
    }

    func remove(id: String) throws {
        try change { presets in
            guard let index = presets.firstIndex(where: { $0.id == id }) else {
                throw BrushPresetStoreError.missingCustomPreset
            }
            presets.remove(at: index)
        }
    }

    private func validatedTitle(_ title: String) throws -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw BrushPresetStoreError.emptyTitle }
        return name
    }

    private func read() throws -> [BrushPreset] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return try JSONDecoder().decode([BrushPreset].self, from: data)
    }

    private func change<Result>(_ mutation: (inout [BrushPreset]) throws -> Result) throws -> Result {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        var presets = try read()
        let result = try mutation(&presets)
        defaults.set(try JSONEncoder().encode(presets), forKey: Self.key)
        return result
    }
}
