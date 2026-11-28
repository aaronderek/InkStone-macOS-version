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
    var folderPath: String?
    let recipe: BrushRecipe

    init(id: String, title: String, group: BrushPresetGroup, folderPath: String? = nil, recipe: BrushRecipe) {
        self.id = id
        self.title = title
        self.group = group
        self.folderPath = Self.cleanedFolderPath(folderPath)
        self.recipe = recipe
    }

    static func cleanedFolderPath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let segments = raw.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return segments.isEmpty ? nil : segments.joined(separator: "/")
    }

    static func normalizeFolderPath(_ raw: String) throws -> String? {
        var segments: [String] = []
        for piece in raw.split(separator: "/", omittingEmptySubsequences: false) {
            let name = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { continue }
            if segments.count >= 32 || name.utf8.count > 512
                || name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            {
                throw BrushPresetStoreError.invalidFolderPath
            }
            segments.append(name)
        }
        return segments.isEmpty ? nil : segments.joined(separator: "/")
    }

    static func ancestorFolders(of path: String?) -> [String] {
        guard let cleaned = cleanedFolderPath(path) else { return [] }
        var result: [String] = []
        var current = ""
        for part in cleaned.split(separator: "/") {
            current = current.isEmpty ? String(part) : "\(current)/\(part)"
            result.append(current)
        }
        return result
    }

    static func parentFolder(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        let prefix = String(path[..<slash])
        return prefix.isEmpty ? nil : prefix
    }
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
    case invalidFolderPath
    case missingFolder
    case corruptedStore(String)

    var errorDescription: String? {
        switch self {
        case .emptyTitle: return "请输入笔刷名称。"
        case .missingCustomPreset: return "找不到这支自定义笔刷。"
        case .invalidFolderPath: return "笔刷文件夹名称或层级超出范围。"
        case .missingFolder: return "找不到该自定义文件夹。"
        case let .corruptedStore(reason):
            return "自定义笔刷库文件已损坏（\(reason)）。已保留原始文件，未执行覆盖。"
        }
    }
}

private struct BrushCatalogArchive: Codable {
    var presets: [BrushPreset]
    var folders: [String]

    init(presets: [BrushPreset] = [], folders: [String] = []) {
        self.presets = presets
        self.folders = folders
    }
}

struct BrushPresetStore {
    private static let key = "inkstone.custom-brushes"
    private static let writeLock = NSLock()

    private enum Storage {
        case file(URL, legacyDefaults: UserDefaults?)
        case defaults(UserDefaults)
    }

    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Inkstone", isDirectory: true)
            .appendingPathComponent("custom_brushes.json", isDirectory: false)
    }

    private let storage: Storage

    init(defaults: UserDefaults = .standard) {
        if defaults === UserDefaults.standard {
            storage = .file(Self.defaultFileURL, legacyDefaults: defaults)
        } else {
            storage = .defaults(defaults)
        }
    }

    init(fileURL: URL) {
        storage = .file(fileURL, legacyDefaults: nil)
    }

    var presets: [BrushPreset] { (try? loadPresets()) ?? [] }

    var customFolders: [String] { (try? loadCustomFolders()) ?? [] }

    func loadPresets() throws -> [BrushPreset] {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        return try readArchiveUnlocked().presets
    }

    func loadCustomFolders() throws -> [String] {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        let archive = try readArchiveUnlocked()
        var set = Set<String>()
        for folder in archive.folders {
            for ancestor in BrushPreset.ancestorFolders(of: folder) {
                set.insert(ancestor)
            }
        }
        for preset in archive.presets {
            for ancestor in BrushPreset.ancestorFolders(of: preset.folderPath) {
                set.insert(ancestor)
            }
        }
        return set.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func storeHealthError() -> Error? {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        do {
            _ = try readArchiveUnlocked()
            return nil
        } catch {
            return error
        }
    }

    func preset(id: String) -> BrushPreset? {
        BrushCatalog.factory.first { $0.id == id } ?? presets.first { $0.id == id }
    }

    @discardableResult
    func add(title: String, recipe: BrushRecipe, folderPath: String? = nil) throws -> BrushPreset {
        let normalizedFolder = try folderPath.flatMap { try BrushPreset.normalizeFolderPath($0) }
        let preset = BrushPreset(
            id: "custom.\(UUID().uuidString)",
            title: try validatedTitle(title),
            group: .custom,
            folderPath: normalizedFolder,
            recipe: recipe
        )
        return try changeArchive { archive in
            archive.presets.append(preset)
            return preset
        }
    }

    func append(_ newPresets: [BrushPreset]) throws {
        guard !newPresets.isEmpty else { return }
        try changeArchive { archive in
            for item in newPresets {
                let normalizedFolder = try item.folderPath.flatMap { try BrushPreset.normalizeFolderPath($0) }
                let copy = BrushPreset(
                    id: item.id,
                    title: item.title,
                    group: item.group,
                    folderPath: normalizedFolder,
                    recipe: item.recipe
                )
                archive.presets.append(copy)
            }
        }
    }

    @discardableResult
    func rename(id: String, title: String) throws -> BrushPreset {
        let title = try validatedTitle(title)
        return try changeArchive { archive in
            guard let index = archive.presets.firstIndex(where: { $0.id == id }) else {
                throw BrushPresetStoreError.missingCustomPreset
            }
            archive.presets[index].title = title
            return archive.presets[index]
        }
    }

    func remove(id: String) throws {
        try changeArchive { archive in
            guard let index = archive.presets.firstIndex(where: { $0.id == id }) else {
                throw BrushPresetStoreError.missingCustomPreset
            }
            archive.presets.remove(at: index)
        }
    }

    @discardableResult
    func move(id: String, toFolder folderPath: String?) throws -> BrushPreset {
        let normalized = try folderPath.flatMap { try BrushPreset.normalizeFolderPath($0) }
        return try changeArchive { archive in
            guard let index = archive.presets.firstIndex(where: { $0.id == id }) else {
                throw BrushPresetStoreError.missingCustomPreset
            }
            archive.presets[index].folderPath = normalized
            return archive.presets[index]
        }
    }

    @discardableResult
    func createFolder(_ folderPath: String) throws -> String {
        guard let normalized = try BrushPreset.normalizeFolderPath(folderPath) else {
            throw BrushPresetStoreError.invalidFolderPath
        }
        return try changeArchive { archive in
            var folders = Set(archive.folders.compactMap { BrushPreset.cleanedFolderPath($0) })
            for ancestor in BrushPreset.ancestorFolders(of: normalized) {
                folders.insert(ancestor)
            }
            archive.folders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return normalized
        }
    }

    @discardableResult
    func renameFolder(_ oldFolderPath: String, to newFolderPath: String) throws -> String {
        guard let oldPath = try BrushPreset.normalizeFolderPath(oldFolderPath),
              let newPath = try BrushPreset.normalizeFolderPath(newFolderPath) else {
            throw BrushPresetStoreError.invalidFolderPath
        }
        if oldPath == newPath { return newPath }
        if newPath.hasPrefix(oldPath + "/") {
            throw BrushPresetStoreError.invalidFolderPath
        }
        let oldPrefix = oldPath + "/"
        func rewrite(_ path: String) -> String? {
            if path == oldPath { return newPath }
            if path.hasPrefix(oldPrefix) { return newPath + "/" + path.dropFirst(oldPrefix.count) }
            return nil
        }
        return try changeArchive { archive in
            let hasInFolders = archive.folders.contains {
                guard let clean = BrushPreset.cleanedFolderPath($0) else { return false }
                return clean == oldPath || clean.hasPrefix(oldPrefix)
            }
            let hasInPresets = archive.presets.contains {
                guard let clean = BrushPreset.cleanedFolderPath($0.folderPath) else { return false }
                return clean == oldPath || clean.hasPrefix(oldPrefix)
            }
            guard hasInFolders || hasInPresets else {
                throw BrushPresetStoreError.missingFolder
            }

            for i in archive.presets.indices {
                if let current = BrushPreset.cleanedFolderPath(archive.presets[i].folderPath),
                   let updated = rewrite(current) {
                    archive.presets[i].folderPath = updated
                }
            }
            var updatedFolders = Set<String>()
            for raw in archive.folders {
                guard let clean = BrushPreset.cleanedFolderPath(raw) else { continue }
                let target = rewrite(clean) ?? clean
                for ancestor in BrushPreset.ancestorFolders(of: target) {
                    updatedFolders.insert(ancestor)
                }
            }
            if hasInFolders {
                for ancestor in BrushPreset.ancestorFolders(of: newPath) {
                    updatedFolders.insert(ancestor)
                }
            }
            archive.folders = updatedFolders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return newPath
        }
    }

    func deleteFolder(_ folderPath: String, removePresets: Bool = false) throws {
        guard let target = try BrushPreset.normalizeFolderPath(folderPath) else {
            throw BrushPresetStoreError.invalidFolderPath
        }
        let prefix = target + "/"
        let parent = BrushPreset.parentFolder(of: target)
        try changeArchive { archive in
            let matchesFolder: (String?) -> Bool = { raw in
                guard let clean = BrushPreset.cleanedFolderPath(raw) else { return false }
                return clean == target || clean.hasPrefix(prefix)
            }
            let exists = archive.folders.contains { matchesFolder($0) }
                || archive.presets.contains { matchesFolder($0.folderPath) }
            guard exists else { throw BrushPresetStoreError.missingFolder }

            archive.folders.removeAll { matchesFolder($0) }
            if removePresets {
                archive.presets.removeAll { matchesFolder($0.folderPath) }
            } else {
                for i in archive.presets.indices where matchesFolder(archive.presets[i].folderPath) {
                    archive.presets[i].folderPath = parent
                }
            }
        }
    }

    private func validatedTitle(_ title: String) throws -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw BrushPresetStoreError.emptyTitle }
        return name
    }

    private func decodeArchive(from data: Data) throws -> BrushCatalogArchive {
        let decoder = JSONDecoder()
        if let archive = try? decoder.decode(BrushCatalogArchive.self, from: data) {
            return archive
        }
        do {
            let legacy = try decoder.decode([BrushPreset].self, from: data)
            return BrushCatalogArchive(presets: legacy, folders: [])
        } catch {
            throw BrushPresetStoreError.corruptedStore(error.localizedDescription)
        }
    }

    private func readArchiveUnlocked() throws -> BrushCatalogArchive {
        switch storage {
        case let .file(url, legacyDefaults):
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                return try decodeArchive(from: data)
            }
            if let legacyData = legacyDefaults?.data(forKey: Self.key) {
                return try decodeArchive(from: legacyData)
            }
            return BrushCatalogArchive()
        case let .defaults(defaults):
            guard let data = defaults.data(forKey: Self.key) else { return BrushCatalogArchive() }
            return try decodeArchive(from: data)
        }
    }

    private func writeArchiveUnlocked(_ archive: BrushCatalogArchive) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(archive)
        switch storage {
        case let .file(url, _):
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent(".custom_brushes.\(UUID().uuidString).tmp")
            do {
                try data.write(to: tmp, options: [])
                if let handle = try? FileHandle(forUpdating: tmp) {
                    try? handle.synchronize()
                    try? handle.close()
                }
                if Darwin.rename(tmp.path, url.path) != 0 {
                    if let code = POSIXErrorCode(rawValue: errno) {
                        throw POSIXError(code)
                    }
                    throw InkError("无法原子替换自定义笔刷库。")
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
        case let .defaults(defaults):
            defaults.set(data, forKey: Self.key)
        }
    }

    private func changeArchive<Result>(_ mutation: (inout BrushCatalogArchive) throws -> Result) throws -> Result {
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        var archive = try readArchiveUnlocked()
        let result = try mutation(&archive)
        try writeArchiveUnlocked(archive)
        return result
    }
}
