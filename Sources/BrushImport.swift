import Compression
import CoreGraphics
import Foundation
import ImageIO
import SQLite3

struct BrushImportReport: Equatable {
    var imported: Int = 0
    var failedFiles: Int = 0
    var skippedPresets: Int = 0
    var firstID: String?
    var details: [String] = []
    var hasApproximationNote: Bool = false

    static let approximationNote =
        "已保留可识别的大小、形状、硬度、间距、不透明度与压感参数；复杂纹理、混色与高级动态效果已按基础笔尖近似或省略。"
}

struct BrushImportBatch {
    var presets: [BrushPreset] = []
    var report: BrushImportReport = BrushImportReport()
}

enum BrushImporter {
    static let maxFileBytes: UInt64 = 256 << 20      // 256 MiB per file
    static let maxBatchBytes: UInt64 = 1 << 30       // 1 GiB per batch
    static let maxPresets: Int = 4096
    static let maxFiles: Int = 256
    static let defaultDPI: Double = 300.0
    static let supportedExtensions: Set<String> = ["abr", "sut", "brush", "brushset"]

    private static let maxDetailEntries = 20

    private struct Pack {
        var presets: [BrushPreset] = []
        var skipped: Int = 0
        var note: String?
        var approximated: Bool = false
    }

    static func readBrushFiles(_ urls: [URL]) throws -> BrushImportBatch {
        guard !urls.isEmpty, urls.count <= maxFiles else {
            throw InkError("每次可选择 1–256 个笔刷文件。")
        }
        var batch = BrushImportBatch()
        var remainingBytes = maxBatchBytes

        for url in urls {
            let fileName = sanitizedLabel(url.lastPathComponent, fallback: "笔刷文件")
            let remainingPresets = max(0, maxPresets - batch.presets.lenSafe)
            let detail: String?
            do {
                let pack = try readFile(url, remainingBytes: &remainingBytes, capacity: remainingPresets)
                batch.report.skippedPresets += pack.skipped
                if pack.presets.isEmpty {
                    batch.report.failedFiles += 1
                } else if pack.approximated {
                    batch.report.hasApproximationNote = true
                }
                batch.presets.append(contentsOf: pack.presets)
                detail = pack.note
            } catch {
                batch.report.failedFiles += 1
                detail = error.localizedDescription
            }
            if let detail, batch.report.details.count < maxDetailEntries {
                batch.report.details.append("\(fileName)：\(sanitizedLabel(detail, fallback: "无法读取"))")
            }
        }

        batch.report.imported = batch.presets.count
        batch.report.firstID = batch.presets.first?.id
        if batch.report.imported > 0 {
            batch.report.hasApproximationNote = true
        }
        return batch
    }

    private static func readFile(_ url: URL, remainingBytes: inout UInt64, capacity: Int) throws -> Pack {
        guard capacity > 0 else {
            throw InkError("每批最多导入 4096 支笔刷。")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let rawSize = values.fileSize, rawSize >= 0 else {
            throw InkError("文件无法读取或不是常规文件。")
        }
        let fileSize = UInt64(rawSize)
        guard fileSize <= maxFileBytes, fileSize <= remainingBytes else {
            throw InkError("文件超过 256 MiB 或本批文件超过 1 GiB。")
        }
        remainingBytes -= fileSize

        let stem = sanitizedLabel(url.deletingPathExtension().lastPathComponent, fallback: "导入笔刷")
        let parentFolder = sanitizedFolderSegment(url.deletingLastPathComponent().lastPathComponent)
        let ext = url.pathExtension.lowercased()

        if ext == "sut" {
            return try readSUT(at: url, stem: stem, folder: parentFolder, capacity: capacity)
        }
        guard ext == "abr" || ext == "brush" || ext == "brushset" else {
            throw InkError("请选择 .abr、.sut、.brush 或 .brushset 文件。")
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = Int(fileSize) + 1
        let data = try handle.read(upToCount: limit) ?? Data()
        guard UInt64(data.count) == fileSize else {
            throw InkError("文件在导入期间发生变化。")
        }

        switch ext {
        case "abr":
            return try readABR(data, stem: stem, capacity: capacity)
        case "brush":
            return try readProcreate(data, stem: stem, parentFolder: parentFolder, isSet: false, capacity: capacity)
        case "brushset":
            return try readProcreate(data, stem: stem, parentFolder: parentFolder, isSet: true, capacity: capacity)
        default:
            throw InkError("请选择 .abr、.sut、.brush 或 .brushset 文件。")
        }
    }

    // MARK: - Helpers

    private static func sanitizedLabel(_ source: String, fallback: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        out.reserveCapacity(min(trimmed.count, 120))
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            out.unicodeScalars.append(scalar)
            if out.count >= 120 { break }
        }
        let result = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? fallback : result
    }

    private static func sanitizedFolderSegment(_ source: String) -> String {
        sanitizedLabel(source, fallback: "导入笔刷")
            .replacingOccurrences(of: "/", with: "／")
            .replacingOccurrences(of: "\\", with: "／")
    }

    private static func makePreset(title: String, folder: String, recipe: BrushRecipe) -> BrushPreset {
        BrushPreset(
            id: "custom.\(UUID().uuidString)",
            title: sanitizedLabel(title, fallback: "未命名笔刷"),
            group: .custom,
            folderPath: folder.isEmpty ? nil : folder,
            recipe: recipe
        )
    }

    private static func baseRecipe() -> BrushRecipe {
        var settings = BrushSettings()
        settings.brush = .hard
        settings.size = Brush.hard.defaultSize
        settings.opacity = 1.0
        settings.pigment = false
        var profile = BrushProfile.defaultProfile(for: .hard)
        profile.flow = 1.0
        profile.pressureSizeEnabled = false
        profile.sizePressureCurve = 1.0
        profile.sizePressureMin = 0.0
        profile.flowPressureMin = 0.0
        settings.profile = profile
        return BrushRecipe(settings)
    }

    private static func clampedNumber(_ value: Double?, default fallback: Float, min lo: Float, max hi: Float) -> Float {
        guard let value, value.isFinite else { return fallback }
        return Float(min(Double(hi), max(Double(lo), value)))
    }

    private static func clampedPercent(_ value: Double?, default fallback: Float) -> Float {
        clampedNumber(value.map { $0 * 0.01 }, default: fallback, min: 0.0, max: 1.0)
    }

    private static func applyRecipeUpdate(_ recipe: BrushRecipe, _ update: (inout BrushSettings) -> Void) -> BrushRecipe {
        var settings = BrushSettings()
        recipe.apply(to: &settings)
        update(&settings)
        return BrushRecipe(settings)
    }

    // MARK: - Tip Sampling (port of inkstone-io/src/brush_import/tip.rs)

    private static func sampleTip(width: Int, height: Int, depth: Int, data: Data) -> BrushRecipe? {
        let strideBytes: Int
        switch depth {
        case 8: strideBytes = 1
        case 16: strideBytes = 2
        default: return nil
        }
        guard width > 0, height > 0 else { return nil }
        let (pixelCount, ov1) = width.multipliedReportingOverflow(by: height)
        if ov1 { return nil }
        let (expectedBytes, ov2) = pixelCount.multipliedReportingOverflow(by: strideBytes)
        if ov2 || expectedBytes != data.count { return nil }

        let maxDim = max(width, height)
        let step = max(1, (maxDim + 511) / 512)
        var mass = 0.0
        var sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        var core: UInt32 = 0
        var visible: UInt32 = 0

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var y = 0
            while y < height {
                let rowBase = y * width
                var x = 0
                while x < width {
                    let a = ptr[(rowBase + x) * strideBytes]
                    if a > 0 {
                        if a >= 12 { visible &+= 1 }
                        if a >= 220 { core &+= 1 }
                        let fx = Double(x), fy = Double(y), fa = Double(a)
                        mass += fa
                        sx += fx * fa
                        sy += fy * fa
                        xx += fx * fx * fa
                        yy += fy * fy * fa
                        xy += fx * fy * fa
                    }
                    x += step
                }
                y += step
            }
        }
        guard mass > 0 else { return nil }

        let mx = sx / mass
        let my = sy / mass
        let vx = xx / mass - mx * mx
        let vy = yy / mass - my * my
        let cov = xy / mass - mx * my
        let spread = hypot(vx - vy, 2.0 * cov)
        let major = vx + vy + spread

        return applyRecipeUpdate(baseRecipe()) { s in
            s.size = CGFloat(clamp(maxDim, 1, 512))
            if major > 0 {
                let ratio = max(0.0, (vx + vy - spread) / major)
                s.profile.roundness = clamp(Float(sqrt(ratio)), 0.05, 1.0)
                s.profile.angle = Float(0.5 * atan2(2.0 * cov, vx - vy) * 180.0 / .pi)
            }
            s.profile.hardness = sqrt(Float(core) / Float(max(1, visible)))
        }
    }

    // MARK: - ABR (Photoshop Brush File: V1/V2 + V6/V7/V10)

    private struct ABRDescriptor {
        var name: String = ""
        var isComputed: Bool = false
        var sampledID: String?
        var diameterPx: Double?
        var hardnessPct: Double?
        var roundnessPct: Double?
        var angleDeg: Double?
        var spacingPct: Double?
        var pressureSizeControl: Int?
        var minimumDiameterPct: Double?
        var flowControl: Int?
        var pressureOpacityControl: Int?
        var angleControl: Int?
        var opacityPct: Double?
        var flowPct: Double?
        var smoothingEnabled: Bool?
        var smoothingPct: Double?
    }

    private struct ABRSampleTip {
        var id: String
        var width: Int
        var height: Int
        var depth: Int
        var compression: UInt8
        var payload: Data
    }

    private static func readABR(_ data: Data, stem: String, capacity: Int) throws -> Pack {
        guard data.count >= 4 else {
            throw InkError("ABR 文件头不完整。")
        }
        let version = readUInt16BE(data, at: 0)
        let subOrCount = readUInt16BE(data, at: 2)

        switch version {
        case 1, 2:
            return try readLegacyABR(data, version: Int(version), declaredCount: Int(subOrCount), stem: stem, capacity: capacity)
        case 6, 7, 10:
            return try readModernABR(data, version: Int(version), subversion: Int(subOrCount), stem: stem, capacity: capacity)
        default:
            throw InkError("不支持的 ABR 文件版本（v\(version)）。")
        }
    }

    private static func readLegacyABR(
        _ data: Data, version: Int, declaredCount: Int, stem: String, capacity: Int
    ) throws -> Pack {
        guard declaredCount <= capacity else {
            throw InkError("ABR 笔刷数量超过本批次上限。")
        }
        if declaredCount == 0 {
            return Pack(presets: [], skipped: 0, note: "未找到任何 ABR 笔刷记录。")
        }

        var cursor = 4
        var recipes: [(Int, String, BrushRecipe)] = []
        var pixelBudget = 256 << 20
        var approximated = false

        for index in 0..<declaredCount {
            guard cursor + 6 <= data.count else {
                throw InkError("ABR 记录头不完整。")
            }
            let kind = readUInt16BE(data, at: cursor)
            let size = Int(readUInt32BE(data, at: cursor + 2))
            cursor += 6
            guard size >= 0, cursor + size <= data.count else {
                throw InkError("ABR 记录长度无效。")
            }
            let body = data[cursor..<(cursor + size)]
            cursor += size
            guard body.count >= 6 else { continue }

            let baseOffset = body.startIndex
            let spacingWord = readInt16BE(data, at: baseOffset + 4)
            let spacing = clamp(Float(spacingWord) / 100.0, 0.02, 1.5)

            if kind == 1 {
                if body.count == 14 {
                    let diameter = readInt16BE(data, at: baseOffset + 6)
                    let roundness = readInt16BE(data, at: baseOffset + 8)
                    let angle = readInt16BE(data, at: baseOffset + 10)
                    let hardness = readInt16BE(data, at: baseOffset + 12)
                    if diameter > 0 && (0...100).contains(roundness) && (0...100).contains(hardness) {
                        let recipe = applyRecipeUpdate(baseRecipe()) { s in
                            s.size = CGFloat(clamp(Float(diameter), 1.0, 512.0))
                            s.profile.roundness = max(0.05, Float(roundness) / 100.0)
                            s.profile.angle = Float(angle)
                            s.profile.hardness = Float(hardness) / 100.0
                            s.profile.spacing = spacing
                        }
                        recipes.append((index, "", recipe))
                    }
                } else if version == 2, body.count > 14 {
                    // V2 computed brush with optional UTF-16BE name before geometry
                    var pos = baseOffset + 6
                    var name = ""
                    if pos + 4 <= body.endIndex {
                        let charCount = Int(readUInt32BE(data, at: pos))
                        pos += 4
                        if charCount >= 0, pos + charCount * 2 + 8 <= body.endIndex {
                            name = readUTF16BE(data, at: pos, charCount: charCount)
                            pos += charCount * 2
                            let diameter = readInt16BE(data, at: pos)
                            let roundness = readInt16BE(data, at: pos + 2)
                            let angle = readInt16BE(data, at: pos + 4)
                            let hardness = readInt16BE(data, at: pos + 6)
                            if diameter > 0 && (0...100).contains(roundness) && (0...100).contains(hardness) {
                                let recipe = applyRecipeUpdate(baseRecipe()) { s in
                                    s.size = CGFloat(clamp(Float(diameter), 1.0, 512.0))
                                    s.profile.roundness = max(0.05, Float(roundness) / 100.0)
                                    s.profile.angle = Float(angle)
                                    s.profile.hardness = Float(hardness) / 100.0
                                    s.profile.spacing = spacing
                                }
                                recipes.append((index, name, recipe))
                            }
                        }
                    }
                }
            } else if kind == 2 {
                // Legacy sampled brush
                var pos = baseOffset + 6
                var name = ""
                if version == 2 {
                    guard pos + 4 <= body.endIndex else { continue }
                    let charCount = Int(readUInt32BE(data, at: pos))
                    pos += 4
                    guard charCount >= 0, pos + charCount * 2 <= body.endIndex else { continue }
                    name = readUTF16BE(data, at: pos, charCount: charCount)
                    pos += charCount * 2
                }
                // antiAlias (1) + short bounds (8) + long bounds (16) + depth (2) + compression (1) = 28 bytes
                guard pos + 28 <= body.endIndex else { continue }
                pos += 9 // skip antiAlias + 4x Int16 bounds
                let top = Int(readInt32BE(data, at: pos))
                let left = Int(readInt32BE(data, at: pos + 4))
                let bottom = Int(readInt32BE(data, at: pos + 8))
                let right = Int(readInt32BE(data, at: pos + 12))
                let depth = Int(readUInt16BE(data, at: pos + 16))
                let compression = data[pos + 18]
                pos += 19
                let width = right - left
                let height = bottom - top
                guard width > 0, height > 0, width <= 16384, height <= 16384, depth == 8 || depth == 16 else { continue }
                let bytesPerPixel = depth / 8
                let (decodedLen, ov) = (width * height).multipliedReportingOverflow(by: bytesPerPixel)
                guard !ov, decodedLen > 0, decodedLen <= (32 << 20), decodedLen <= pixelBudget else { continue }
                pixelBudget -= decodedLen
                let payload = data[pos..<body.endIndex]
                guard let pixels = decodeABRSamplePixels(
                    payload, width: width, height: height, bytesPerPixel: bytesPerPixel, compression: compression
                ) else { continue }
                guard let sampled = sampleTip(width: width, height: height, depth: depth, data: pixels) else { continue }
                let recipe = applyRecipeUpdate(sampled) { $0.profile.spacing = spacing }
                approximated = true
                recipes.append((index, name, recipe))
            }
        }

        recipes.sort { $0.0 < $1.0 }
        let groupFolder = sanitizedFolderSegment(stem)
        let skipped = max(0, declaredCount - recipes.count)
        let presets = recipes.enumerated().map { idx, item in
            let title = sanitizedLabel(item.1, fallback: "\(stem) \(idx + 1)")
            return makePreset(title: title, folder: groupFolder, recipe: item.2)
        }
        let note = skipped > 0
            ? "ABR v\(version)：跳过 \(skipped) 支无可用笔尖、超出解码限制或不支持的笔刷。"
            : nil
        return Pack(presets: presets, skipped: skipped, note: note, approximated: approximated)
    }

    private static func readModernABR(
        _ data: Data, version: Int, subversion: Int, stem: String, capacity: Int
    ) throws -> Pack {
        guard subversion == 1 || subversion == 2 else {
            throw InkError("不支持的 ABR 子版本（v\(version).\(subversion)）。")
        }
        var offset = 4
        var sampData: Data?
        var descData: Data?

        while offset + 12 <= data.count {
            // Allow 1-3 padding bytes between 8BIM blocks if present
            if !matchesASCII(data, at: offset, "8BIM") {
                var aligned = false
                for pad in 1...3 where offset + pad + 12 <= data.count {
                    if matchesASCII(data, at: offset + pad, "8BIM") {
                        offset += pad
                        aligned = true
                        break
                    }
                }
                if !aligned { break }
            }
            let tag = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            let len = Int(readUInt32BE(data, at: offset + 8))
            offset += 12
            guard len >= 0, offset + len <= data.count else {
                throw InkError("ABR 8BIM 分段长度无效。")
            }
            let section = data[offset..<(offset + len)]
            offset += len
            if tag == "samp" {
                sampData = Data(section)
            } else if tag == "desc" {
                descData = Data(section)
            }
        }

        let tips = sampData.map { parseABRSampSection($0, subversion: subversion) } ?? []
        var tipsByID: [String: ABRSampleTip] = [:]
        for tip in tips where !tip.id.isEmpty {
            tipsByID[tip.id] = tip
        }

        var descriptors: [ABRDescriptor] = []
        var descParseFailed = false
        if let descData {
            do {
                descriptors = try parseABRDescSection(descData)
            } catch {
                descParseFailed = true
            }
        }

        let declared = max(descriptors.count, tips.count)
        guard declared <= capacity else {
            throw InkError("ABR 笔刷数量超过本批次上限。")
        }
        if declared == 0 {
            return Pack(presets: [], skipped: 0, note: "未找到任何 ABR 笔刷记录。")
        }

        var pixelBudget = 256 << 20
        var recipes: [(Int, String, BrushRecipe)] = []
        var approximated = false

        func decodeTipRecipe(_ tip: ABRSampleTip) -> BrushRecipe? {
            let bytesPerPixel = tip.depth / 8
            let (needed, ov) = (tip.width * tip.height).multipliedReportingOverflow(by: bytesPerPixel)
            guard !ov, needed > 0, needed <= (32 << 20), needed <= pixelBudget else { return nil }
            pixelBudget -= needed
            guard let pixels = decodeABRSamplePixels(
                tip.payload, width: tip.width, height: tip.height, bytesPerPixel: bytesPerPixel, compression: tip.compression
            ) else { return nil }
            approximated = true
            return sampleTip(width: tip.width, height: tip.height, depth: tip.depth, data: pixels)
        }

        if !descriptors.isEmpty {
            for (idx, desc) in descriptors.enumerated() {
                if desc.isComputed {
                    guard let diameter = desc.diameterPx, diameter.isFinite, diameter > 0 else { continue }
                    var recipe = applyRecipeUpdate(baseRecipe()) { s in
                        s.size = CGFloat(clampedNumber(diameter, default: Float(s.size), min: 1.0, max: 512.0))
                        s.profile.hardness = clampedPercent(desc.hardnessPct, default: 1.0)
                        s.profile.roundness = max(0.05, clampedPercent(desc.roundnessPct, default: 1.0))
                        s.profile.angle = clampedNumber(desc.angleDeg, default: 0.0, min: -360.0, max: 360.0)
                    }
                    recipe = applyABRDescriptor(recipe, desc)
                    recipes.append((idx, desc.name, recipe))
                } else {
                    let tip: ABRSampleTip? = desc.sampledID.flatMap { tipsByID[$0] }
                        ?? (idx < tips.count ? tips[idx] : nil)
                    guard let tip, var recipe = decodeTipRecipe(tip) else { continue }
                    recipe = applyABRDescriptor(recipe, desc)
                    recipes.append((idx, desc.name, recipe))
                }
            }
        } else {
            for (idx, tip) in tips.enumerated() {
                guard let recipe = decodeTipRecipe(tip) else { continue }
                recipes.append((idx, "", recipe))
            }
        }

        let groupFolder = sanitizedFolderSegment(stem)
        let skipped = max(0, declared - recipes.count)
        let presets = recipes.enumerated().map { idx, item in
            let title = sanitizedLabel(item.1, fallback: "\(stem) \(idx + 1)")
            return makePreset(title: title, folder: groupFolder, recipe: item.2)
        }

        let note: String?
        if descParseFailed {
            note = "预设描述符无法读取；已按可解码的采样笔尖近似。"
        } else if skipped > 0 {
            note = "ABR v\(version)：跳过 \(skipped) 支无可用笔尖、超出解码限制或不支持的笔刷。"
        } else {
            note = nil
        }
        return Pack(presets: presets, skipped: skipped, note: note, approximated: approximated)
    }

    private static func applyABRDescriptor(_ recipe: BrushRecipe, _ desc: ABRDescriptor) -> BrushRecipe {
        applyRecipeUpdate(recipe) { s in
            s.size = CGFloat(clampedNumber(desc.diameterPx, default: Float(s.size), min: 1.0, max: 512.0))
            s.profile.roundness = max(0.05, clampedPercent(desc.roundnessPct, default: s.profile.roundness))
            s.profile.angle = clampedNumber(desc.angleDeg, default: s.profile.angle, min: -360.0, max: 360.0)
            s.profile.spacing = clampedNumber(desc.spacingPct.map { $0 * 0.01 }, default: s.profile.spacing, min: 0.02, max: 1.5)
            s.profile.pressureSizeEnabled = desc.pressureSizeControl == 2
            s.profile.sizePressureMin = clampedPercent(desc.minimumDiameterPct, default: 0.0)
            s.profile.pressureFlowEnabled = desc.flowControl == 2
            s.profile.pressureOpacityEnabled = desc.pressureOpacityControl == 2
            s.profile.followDirection = desc.angleControl == 6
            s.profile.tiltEnabled = desc.angleControl == 3
            if let op = desc.opacityPct {
                s.opacity = clampedPercent(op, default: s.opacity)
            }
            if let fl = desc.flowPct {
                s.profile.flow = max(0.01, clampedPercent(fl, default: s.profile.flow))
            }
            if desc.smoothingEnabled != false, let sm = desc.smoothingPct {
                s.profile.smoothing = clampedPercent(sm, default: 0.0)
            }
        }
    }

    private static func parseABRSampSection(_ section: Data, subversion: Int) -> [ABRSampleTip] {
        var tips: [ABRSampleTip] = []
        var offset = 0
        while offset + 4 <= section.count {
            let entryLen = Int(readUInt32BE(section, at: offset))
            offset += 4
            let paddedLen = (entryLen + 3) & ~3
            guard entryLen > 0, offset + entryLen <= section.count else { break }
            let entry = section[offset..<(offset + entryLen)]
            offset += min(paddedLen, section.count - offset)

            let start = entry.startIndex
            guard start < entry.endIndex else { continue }
            let idLen = Int(section[start])
            let idStart = start + 1
            let idEnd = idStart + idLen
            guard idEnd <= entry.endIndex else { continue }
            let id = String(decoding: section[idStart..<idEnd], as: UTF8.self)

            let candidateSkips: [Int] = subversion == 1 ? [0, 10] : [264, 263, 265, 0]
            var parsed: ABRSampleTip?
            for skip in candidateSkips {
                let hdr = idEnd + skip
                guard hdr + 19 <= entry.endIndex else { continue }
                let top = Int(readInt32BE(section, at: hdr))
                let left = Int(readInt32BE(section, at: hdr + 4))
                let bottom = Int(readInt32BE(section, at: hdr + 8))
                let right = Int(readInt32BE(section, at: hdr + 12))
                let depth = Int(readUInt16BE(section, at: hdr + 16))
                let comp = section[hdr + 18]
                let w = right - left
                let h = bottom - top
                guard w > 0, h > 0, w <= 16384, h <= 16384, depth == 8 || depth == 16, comp == 0 || comp == 1 else {
                    continue
                }
                let payloadStart = hdr + 19
                let payload = section[payloadStart..<entry.endIndex]
                if comp == 0 {
                    if payload.count >= w * h * (depth / 8) {
                        parsed = ABRSampleTip(id: id, width: w, height: h, depth: depth, compression: comp, payload: Data(payload.prefix(w * h * (depth / 8))))
                        break
                    }
                } else if payload.count >= h * 2 {
                    parsed = ABRSampleTip(id: id, width: w, height: h, depth: depth, compression: comp, payload: Data(payload))
                    break
                }
            }
            if let parsed { tips.append(parsed) }
        }
        return tips
    }

    private static func decodeABRSamplePixels(
        _ payload: Data, width: Int, height: Int, bytesPerPixel: Int, compression: UInt8
    ) -> Data? {
        let rowBytes = width * bytesPerPixel
        let totalBytes = rowBytes * height
        if compression == 0 {
            guard payload.count >= totalBytes else { return nil }
            return Data(payload.prefix(totalBytes))
        }
        guard compression == 1 else { return nil }
        let start = payload.startIndex
        let headerBytes = height * 2
        guard payload.count >= headerBytes else { return nil }

        var rowCounts = [Int](repeating: 0, count: height)
        var totalCompressed = 0
        for r in 0..<height {
            let count = Int(readUInt16BE(payload, at: start + r * 2))
            rowCounts[r] = count
            totalCompressed += count
        }
        guard headerBytes + totalCompressed <= payload.count else { return nil }

        var output = Data(count: totalBytes)
        var inPos = start + headerBytes
        let ok = output.withUnsafeMutableBytes { outRaw -> Bool in
            guard let outBase = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            for r in 0..<height {
                let rowEnd = inPos + rowCounts[r]
                var outPos = r * rowBytes
                let outLimit = outPos + rowBytes
                while inPos < rowEnd && outPos < outLimit {
                    let control = Int8(bitPattern: payload[inPos])
                    inPos += 1
                    if control >= 0 {
                        let count = Int(control) + 1
                        guard inPos + count <= rowEnd else { return false }
                        let copyLen = min(count, outLimit - outPos)
                        payload.copyBytes(to: outBase.advanced(by: outPos), from: inPos..<(inPos + copyLen))
                        inPos += count
                        outPos += copyLen
                    } else if control != -128 {
                        let count = 1 - Int(control)
                        guard inPos < rowEnd else { return false }
                        let value = payload[inPos]
                        inPos += 1
                        let fillLen = min(count, outLimit - outPos)
                        memset(outBase.advanced(by: outPos), Int32(value), fillLen)
                        outPos += fillLen
                    }
                }
                inPos = rowEnd
            }
            return true
        }
        return ok ? output : nil
    }

    // Minimal Photoshop Action Descriptor (version 16) parser for ABR `desc` section
    private indirect enum DescValue {
        case object(classID: String, fields: [String: DescValue])
        case list([DescValue])
        case double(Double)
        case text(String)
        case int(Int64)
        case bool(Bool)
        case enumValue(type: String, value: String)
        case other

        var asDouble: Double? {
            switch self {
            case let .double(d): return d
            case let .int(i): return Double(i)
            default: return nil
            }
        }
        var asInt: Int? {
            switch self {
            case let .int(i): return Int(clamping: i)
            case let .double(d) where d.isFinite: return Int(d.rounded())
            default: return nil
            }
        }
        var asText: String? {
            if case let .text(s) = self { return s }
            return nil
        }
        var asBool: Bool? {
            if case let .bool(b) = self { return b }
            return nil
        }
        var asFields: [String: DescValue]? {
            if case let .object(_, f) = self { return f }
            return nil
        }
        var asList: [DescValue]? {
            if case let .list(l) = self { return l }
            return nil
        }
    }

    private struct DescReader {
        let data: Data
        var offset: Int = 0
        var nodesRead: Int = 0
        static let maxNodes = 65536
        static let maxDepth = 48

        mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= data.count else { throw InkError("ABR 描述符截断") }
            defer { offset += 4 }
            return BrushImporter.readUInt32BE(data, at: offset)
        }

        mutating func readInt32() throws -> Int32 {
            Int32(bitPattern: try readUInt32())
        }

        mutating func readInt64() throws -> Int64 {
            guard offset + 8 <= data.count else { throw InkError("ABR 描述符截断") }
            defer { offset += 8 }
            var v: UInt64 = 0
            for i in 0..<8 { v = (v << 8) | UInt64(data[offset + i]) }
            return Int64(bitPattern: v)
        }

        mutating func readDouble() throws -> Double {
            Double(bitPattern: UInt64(bitPattern: try readInt64()))
        }

        mutating func readByte() throws -> UInt8 {
            guard offset < data.count else { throw InkError("ABR 描述符截断") }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func readASCII(_ count: Int) throws -> String {
            guard count >= 0, offset + count <= data.count else { throw InkError("ABR 描述符截断") }
            defer { offset += count }
            return String(decoding: data[offset..<(offset + count)], as: UTF8.self)
        }

        mutating func readKey() throws -> String {
            let len = Int(try readUInt32())
            return try readASCII(len == 0 ? 4 : len)
        }

        mutating func readUnicodeString() throws -> String {
            let count = Int(try readUInt32())
            guard count >= 0, count <= 65536, offset + count * 2 <= data.count else {
                throw InkError("ABR 字符串长度无效")
            }
            defer { offset += count * 2 }
            return BrushImporter.readUTF16BE(data, at: offset, charCount: count)
        }

        mutating func readObject(depth: Int) throws -> DescValue {
            guard depth < Self.maxDepth else { throw InkError("ABR 描述符嵌套过深") }
            nodesRead += 1
            guard nodesRead <= Self.maxNodes else { throw InkError("ABR 描述符节点过多") }

            _ = try readUnicodeString() // class name
            let classID = try readKey()
            let count = Int(try readUInt32())
            guard count >= 0, count <= 4096 else { throw InkError("ABR 描述符项数无效") }
            var fields: [String: DescValue] = [:]
            fields.reserveCapacity(min(count, 64))
            for _ in 0..<count {
                let key = try readKey()
                let value = try readTypedValue(depth: depth + 1)
                fields[key] = value
            }
            return .object(classID: classID, fields: fields)
        }

        mutating func readTypedValue(depth: Int) throws -> DescValue {
            guard depth < Self.maxDepth else { throw InkError("ABR 描述符嵌套过深") }
            nodesRead += 1
            guard nodesRead <= Self.maxNodes else { throw InkError("ABR 描述符节点过多") }

            let osType = try readASCII(4)
            switch osType {
            case "Objc", "GlbO":
                return try readObject(depth: depth + 1)
            case "VlLs":
                let count = Int(try readUInt32())
                guard count >= 0, count <= 16384 else { throw InkError("ABR 列表长度无效") }
                var items: [DescValue] = []
                items.reserveCapacity(min(count, 128))
                for _ in 0..<count {
                    items.append(try readTypedValue(depth: depth + 1))
                }
                return .list(items)
            case "doub":
                return .double(try readDouble())
            case "UntF":
                _ = try readASCII(4) // unit e.g. #Pxl, #Prc, #Ang
                return .double(try readDouble())
            case "TEXT":
                return .text(try readUnicodeString())
            case "enum":
                let typeKey = try readKey()
                let enumKey = try readKey()
                return .enumValue(type: typeKey, value: enumKey)
            case "long":
                return .int(Int64(try readInt32()))
            case "comp":
                return .int(try readInt64())
            case "bool":
                return .bool((try readByte()) != 0)
            case "GlbC", "type":
                _ = try readUnicodeString()
                _ = try readKey()
                return .other
            case "alis", "tdta", "Pth ":
                let len = Int(try readUInt32())
                guard len >= 0, offset + len <= data.count else { throw InkError("ABR 数据块无效") }
                offset += len
                return .other
            default:
                throw InkError("不支持的 ABR 描述符类型 \(osType)")
            }
        }
    }

    private static func parseABRDescSection(_ section: Data) throws -> [ABRDescriptor] {
        var reader = DescReader(data: section)
        let version = try reader.readUInt32()
        guard version == 16 else { throw InkError("不支持的 ABR 描述符版本") }
        let root = try reader.readObject(depth: 0)
        guard let fields = root.asFields, let list = fields["Brsh"]?.asList else { return [] }

        var result: [ABRDescriptor] = []
        for entry in list {
            guard let f = entry.asFields else { continue }
            var d = ABRDescriptor()
            d.name = f["Nm  "]?.asText ?? ""

            if case let .object(tipClass, tipFields)? = f["Brsh"] {
                d.isComputed = tipClass == "computedBrush"
                d.sampledID = tipFields["sampledData"]?.asText
                d.diameterPx = tipFields["Dmtr"]?.asDouble
                d.hardnessPct = tipFields["Hrdn"]?.asDouble
                d.roundnessPct = tipFields["Rndn"]?.asDouble
                d.angleDeg = tipFields["Angl"]?.asDouble
                d.spacingPct = tipFields["Spcn"]?.asDouble
            }

            if f["useTipDynamics"]?.asBool != false {
                if let szVr = f["szVr"]?.asFields {
                    d.pressureSizeControl = szVr["bVTy"]?.asInt
                    d.minimumDiameterPct = szVr["Mnm "]?.asDouble
                }
                if let angleDyn = f["angleDynamics"]?.asFields {
                    d.angleControl = angleDyn["bVTy"]?.asInt
                }
            }
            if f["usePaintDynamics"]?.asBool != false {
                if let opVr = f["opVr"]?.asFields {
                    d.pressureOpacityControl = opVr["bVTy"]?.asInt
                }
                if let prVr = f["prVr"]?.asFields {
                    d.flowControl = prVr["bVTy"]?.asInt
                }
            }
            if let toolOpts = f["toolOptions"]?.asFields {
                d.opacityPct = toolOpts["Opct"]?.asDouble
                d.flowPct = toolOpts["flow"]?.asDouble
                d.smoothingEnabled = toolOpts["Smoo"]?.asBool ?? toolOpts["smoothing"]?.asBool
                d.smoothingPct = toolOpts["smoothingValue"]?.asDouble ?? toolOpts["Smoo"]?.asDouble
            }
            result.append(d)
        }
        return result
    }

    // MARK: - SUT (Clip Studio Paint Sub Tool SQLite)

    private static let sutOptionalColumns = [
        "BrushSizeUnit",
        "Opacity",
        "BrushFlow",
        "BrushHardness",
        "BrushThickness",
        "BrushRotation",
        "BrushVerticalThicknes",
        "BrushInterval",
        "BrushAutoIntervalType",
        "Stickness",
        "BrushSizeEffector",
        "BrushFlowEffector",
        "BrushOpacityEffector",
    ]

    private static func readSUT(at url: URL, stem: String, folder: String, capacity: Int) throws -> Pack {
        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, openFlags, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "无法打开 SQLite 文件。"
            if let db { sqlite3_close(db) }
            throw InkError(msg)
        }
        defer {
            sqlite3_progress_handler(db, 0, nil, nil)
            sqlite3_close(db)
        }

        try execSQLite(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;")
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 << 20)

        var stepCount = 0
        return try withUnsafeMutablePointer(to: &stepCount) { stepsPtr in
            sqlite3_progress_handler(db, 1000, { ctx in
                guard let ctx else { return 1 }
                let count = ctx.assumingMemoryBound(to: Int.self)
                count.pointee += 1
                return count.pointee > 2000 ? 1 : 0
            }, stepsPtr)
            defer { sqlite3_progress_handler(db, 0, nil, nil) }

            // Verify ordinary Node and Variant tables exist in main schema.
            var checkStmt: OpaquePointer?
            let checkSQL = "SELECT count(*) FROM main.sqlite_master WHERE type='table' AND lower(name) IN ('node','variant')"
            guard sqlite3_prepare_v2(db, checkSQL, -1, &checkStmt, nil) == SQLITE_OK, let checkStmt else {
                throw InkError("无法校验 SUT 数据表结构。")
            }
            defer { sqlite3_finalize(checkStmt) }
            guard sqlite3_step(checkStmt) == SQLITE_ROW, sqlite3_column_int(checkStmt, 0) == 2 else {
                throw InkError("此 SQLite 文件缺少 CSP Node/Variant 数据表。")
            }

            // Inspect available columns on main.Variant
            var colStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT * FROM main.Variant LIMIT 0", -1, &colStmt, nil) == SQLITE_OK,
                  let colStmt else {
                throw InkError("无法读取 Variant 表字段。")
            }
            defer { sqlite3_finalize(colStmt) }
            var availableCols = Set<String>()
            let colCount = sqlite3_column_count(colStmt)
            for i in 0..<colCount {
                if let namePtr = sqlite3_column_name(colStmt, i) {
                    availableCols.insert(String(cString: namePtr).lowercased())
                }
            }
            guard availableCols.contains("variantid"), availableCols.contains("brushsize") else {
                throw InkError("此 SQLite 文件缺少必需的 VariantID/BrushSize 字段。")
            }

            var selectedFields = ["n.NodeName", "v.BrushSize"]
            var selectedNames = ["NodeName", "BrushSize"]
            for opt in sutOptionalColumns where availableCols.contains(opt.lowercased()) {
                selectedFields.append("v.\(opt)")
                selectedNames.append(opt)
            }
            var columnIndex: [String: Int32] = [:]
            for (idx, name) in selectedNames.enumerated() {
                columnIndex[name] = Int32(idx)
            }

            let sql = """
                SELECT \(selectedFields.joined(separator: ","))
                FROM main.Node n JOIN main.Variant v ON v.VariantID=n.NodeVariantID
                WHERE n.NodeVariantID > 0 AND v.BrushSize > 0 AND n.NodeOutputOp IN (10,11,14)
                LIMIT ?1
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw InkError(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(capacity + 1))

            func scalar(_ name: String) -> Double? {
                guard let idx = columnIndex[name] else { return nil }
                switch sqlite3_column_type(stmt, idx) {
                case SQLITE_INTEGER:
                    return Double(sqlite3_column_int64(stmt, idx))
                case SQLITE_FLOAT:
                    let v = sqlite3_column_double(stmt, idx)
                    return v.isFinite ? v : nil
                default:
                    return nil
                }
            }

            func pct(_ name: String, default fallback: Float, min lo: Float, max hi: Float) -> Float {
                clampedNumber(scalar(name).map { $0 / 100.0 }, default: fallback, min: lo, max: hi)
            }

            func dynamics(_ name: String) -> (pressureMin: Float?, tilt: Bool) {
                guard let idx = columnIndex[name], sqlite3_column_type(stmt, idx) == SQLITE_BLOB else {
                    return (nil, false)
                }
                let byteLen = Int(sqlite3_column_bytes(stmt, idx))
                guard byteLen >= 16, let ptr = sqlite3_column_blob(stmt, idx) else {
                    return (nil, false)
                }
                let blob = Data(bytes: ptr, count: byteLen)
                let header = readUInt32BE(blob, at: 0)
                guard (header == 0x28 || header == 0x2c || header == 0x30), byteLen >= Int(header) else {
                    return (nil, false)
                }
                let flags = readUInt32BE(blob, at: 8)
                let pressureMin: Float? = (flags & 0x10 != 0)
                    ? Float(min(readUInt32BE(blob, at: 12), 100)) / 100.0
                    : nil
                let tilt = (flags & 0x20) != 0
                return (pressureMin, tilt)
            }

            var pack = Pack()
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else {
                    throw InkError(String(cString: sqlite3_errmsg(db)))
                }
                if pack.presets.count + pack.skipped >= capacity {
                    throw InkError("SUT 笔刷数量超过本批次上限。")
                }
                guard let brushSize = scalar("BrushSize"), brushSize > 0 else {
                    pack.skipped += 1
                    continue
                }
                let unitCode = Int(scalar("BrushSizeUnit") ?? 0.0)
                let scale: Double
                switch unitCode {
                case 0: scale = 1.0
                case 1: scale = defaultDPI / 2.54
                case 2: scale = defaultDPI / 25.4
                case 3: scale = defaultDPI
                case 4: scale = defaultDPI / 72.0
                default:
                    pack.skipped += 1
                    continue
                }

                let recipe = applyRecipeUpdate(baseRecipe()) { s in
                    s.size = CGFloat(clampedNumber(brushSize * scale, default: Float(s.size), min: 1.0, max: 512.0))
                    s.opacity = pct("Opacity", default: 1.0, min: 0.0, max: 1.0)
                    s.profile.flow = pct("BrushFlow", default: 1.0, min: 0.01, max: 1.0)
                    s.profile.hardness = pct("BrushHardness", default: 1.0, min: 0.0, max: 1.0)
                    s.profile.roundness = pct("BrushThickness", default: 1.0, min: 0.05, max: 1.0)
                    var angle = clampedNumber(scalar("BrushRotation"), default: 0.0, min: -360.0, max: 360.0)
                    if scalar("BrushVerticalThicknes") == 1.0 {
                        angle += 90.0
                    }
                    s.profile.angle = angle
                    let autoInterval = Int(scalar("BrushAutoIntervalType") ?? 0.0)
                    switch autoInterval {
                    case 1: s.profile.spacing = 0.05
                    case 2: s.profile.spacing = 0.10
                    case 3: s.profile.spacing = 0.25
                    default: s.profile.spacing = pct("BrushInterval", default: s.profile.spacing, min: 0.02, max: 1.5)
                    }
                    s.profile.smoothing = pct("Stickness", default: 0.0, min: 0.0, max: 1.0)

                    let sizeDyn = dynamics("BrushSizeEffector")
                    s.profile.tiltEnabled = sizeDyn.tilt
                    s.profile.pressureSizeEnabled = sizeDyn.pressureMin != nil
                    s.profile.sizePressureMin = sizeDyn.pressureMin ?? 0.0

                    let flowDyn = dynamics("BrushFlowEffector")
                    s.profile.pressureFlowEnabled = flowDyn.pressureMin != nil
                    s.profile.flowPressureMin = flowDyn.pressureMin ?? 0.0

                    let opacityDyn = dynamics("BrushOpacityEffector")
                    s.profile.pressureOpacityEnabled = opacityDyn.pressureMin != nil
                }

                let title: String
                if let idx = columnIndex["NodeName"], sqlite3_column_type(stmt, idx) == SQLITE_TEXT,
                   let textPtr = sqlite3_column_text(stmt, idx) {
                    let len = Int(sqlite3_column_bytes(stmt, idx))
                    title = String(decoding: UnsafeBufferPointer(start: textPtr, count: len), as: UTF8.self)
                } else {
                    title = stem
                }

                pack.presets.append(makePreset(title: title, folder: folder, recipe: recipe))
            }

            if pack.presets.isEmpty {
                pack.note = "没有可映射的绘画子工具或尺寸单位。"
            }
            return pack
        }
    }

    private static func execSQLite(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let text = errMsg.map { String(cString: $0) } ?? "SQLite 执行失败。"
            sqlite3_free(errMsg)
            throw InkError(text)
        }
    }

    // MARK: - Procreate (.brush & .brushset)

    private static func readProcreate(
        _ data: Data, stem: String, parentFolder: String, isSet: Bool, capacity: Int
    ) throws -> Pack {
        let zip = try BoundedZipArchive(data: data)
        if zip.hasConflictingNames {
            throw InkError("ZIP 含有重名成员。")
        }

        var tipBudget = 128 << 20
        if !isSet {
            let archiveData = try zip.readEntry("Brush.archive", maxBytes: 1 << 20)
            let shape = readProcreateShape(zip: zip, name: "Shape.png", budget: &tipBudget)
            let preset = try parseProcreateBrush(archiveData, fallbackTitle: stem, folder: parentFolder, shape: shape)
            return Pack(presets: [preset], skipped: 0, note: nil, approximated: shape != nil)
        }

        let setName: String?
        let members: [String]
        if zip.contains("brushset.plist") {
            let manifestData = try zip.readEntry("brushset.plist", maxBytes: 1 << 20)
            let parsed = try parseBrushsetManifest(manifestData)
            setName = parsed.name
            members = parsed.members
        } else {
            setName = nil
            members = zip.procreateMembersInOrder()
        }

        guard !members.isEmpty, members.count <= capacity else {
            throw InkError("笔刷组为空或数量超过本批次上限。")
        }

        let groupFolder = sanitizedFolderSegment(sanitizedLabel(setName ?? "", fallback: stem))
        var seen = Set<String>()
        var bytesLeft = 64 << 20
        var pack = Pack()

        for (i, member) in members.enumerated() {
            if member.isEmpty || member.count > 256 || member.contains("/") || member.contains("\\")
                || !seen.insert(member).inserted
            {
                pack.skipped += 1
                continue
            }
            let entryPath = "\(member)/Brush.archive"
            do {
                let archiveData = try zip.readEntry(entryPath, maxBytes: min(bytesLeft, 1 << 20))
                bytesLeft = max(0, bytesLeft - archiveData.count)
                let shape = readProcreateShape(zip: zip, name: "\(member)/Shape.png", budget: &tipBudget)
                let preset = try parseProcreateBrush(
                    archiveData,
                    fallbackTitle: "\(stem) \(i + 1)",
                    folder: groupFolder,
                    shape: shape
                )
                if shape != nil { pack.approximated = true }
                pack.presets.append(preset)
            } catch {
                pack.skipped += 1
                if pack.note == nil {
                    pack.note = "成员 \(i + 1)：\(error.localizedDescription)"
                }
            }
        }

        if pack.skipped > 0 && pack.note == nil {
            pack.note = "笔刷组包含重复或无效的成员。"
        }
        return pack
    }

    private static func parseBrushsetManifest(_ data: Data) throws -> (name: String?, members: [String]) {
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw InkError("brushset.plist 格式无效。")
        }
        let name = plist["name"] as? String
        guard let rawBrushes = plist["brushes"] as? [Any] else {
            throw InkError("brushset.plist 缺少 brushes 清单。")
        }
        var members: [String] = []
        members.reserveCapacity(rawBrushes.count)
        for item in rawBrushes {
            if let str = item as? String {
                members.append(str)
            }
        }
        return (name, members)
    }

    private static func readProcreateShape(zip: BoundedZipArchive, name: String, budget: inout Int) -> BrushRecipe? {
        guard budget > 0, zip.contains(name) else { return nil }
        guard let pngData = try? zip.readEntry(name, maxBytes: min(budget, 8 << 20)) else { return nil }
        budget -= pngData.count
        let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52]
        guard pngData.count >= 24, pngData.prefix(16).elementsEqual(pngSig) else { return nil }
        let width = Int(readUInt32BE(pngData, at: 16))
        let height = Int(readUInt32BE(pngData, at: 20))
        let (pixels, ov1) = width.multipliedReportingOverflow(by: height)
        if ov1 || pixels == 0 { return nil }
        let (cost, ov2) = pixels.multipliedReportingOverflow(by: 8)
        if ov2 || cost > min(budget, 32 << 20) { return nil }
        budget -= cost

        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, w * h <= (4 << 20) else { return nil }
        var gray = Data(count: w * h)
        let ok = gray.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return sampleTip(width: w, height: h, depth: 8, data: gray)
    }

    private static func parseProcreateBrush(
        _ data: Data, fallbackTitle: String, folder: String, shape: BrushRecipe?
    ) throws -> BrushPreset {
        guard data.starts(with: Data("bplist00".utf8)) else {
            throw InkError("画笔归档不是受支持的二进制 plist。")
        }
        let plist = try BinaryPlistParser.parse(data)
        guard case let .dict(root) = plist else {
            throw InkError("无效的 Brush.archive。")
        }
        guard case let .array(objects)? = root["$objects"] else {
            throw InkError("缺少画笔对象表。")
        }

        func resolve(_ value: BPValue) -> BPValue? {
            guard case let .uid(uid) = value else { return nil }
            let idx = Int(uid)
            guard idx >= 0, idx < objects.count else { return nil }
            return objects[idx]
        }

        guard case let .dict(top)? = root["$top"],
              let rootRef = top["root"],
              let resolvedMain = resolve(rootRef),
              case let .dict(main) = resolvedMain else {
            throw InkError("缺少归档根画笔对象。")
        }

        let archiver = root["$archiver"]?.asString
        let className: String? = main["$class"]
            .flatMap(resolve)
            .flatMap { value -> String? in
                guard case let .dict(cls) = value else { return nil }
                return cls["$classname"]?.asString
            }
        guard archiver == "NSKeyedArchiver", (className == "SilicaBrush" || className == "ValkyrieBrush") else {
            throw InkError("不支持的 Procreate 画笔对象类型。")
        }

        func field(_ key: String) -> BPValue? {
            guard let raw = main[key] else { return nil }
            return resolve(raw) ?? raw
        }

        func scalar(_ key: String) -> Double? {
            guard let v = field(key)?.asDouble, v.isFinite else { return nil }
            return v
        }

        let requiredAny = ["paintSize", "maxSize", "plotSpacing", "shapeRoundness", "paintOpacity"]
        guard requiredAny.contains(where: { scalar($0) != nil }) else {
            throw InkError("此画笔未包含可映射的参数。")
        }

        func get(_ key: String, default fallback: Float, min lo: Float, max hi: Float) -> Float {
            clampedNumber(scalar(key), default: fallback, min: lo, max: hi)
        }

        func text(_ key: String) -> String? {
            guard let s = field(key)?.asString, s != "$null" else { return nil }
            return s
        }

        let initialRecipe: BrushRecipe
        if let shape {
            initialRecipe = shape
        } else {
            let bundled = text("bundledShapePath")
            initialRecipe = applyRecipeUpdate(baseRecipe()) { s in
                switch bundled {
                case "Brush-Preset-Soft.png": s.profile.hardness = 0.0
                case "Brush-Preset-Oval.png": s.profile.roundness = 0.5
                default: break
                }
            }
        }

        let recipe = applyRecipeUpdate(initialRecipe) { s in
            let maxSize = get("maxSize", default: 1.0, min: 0.0, max: 16.0)
            let minSize = get("minSize", default: 0.0, min: 0.0, max: maxSize)
            let paintSize = get("paintSize", default: 0.5, min: 0.0, max: 1.0)
            s.size = CGFloat(clamp((minSize + paintSize * (maxSize - minSize)) * 512.0, 1.0, 512.0))

            let maxOp = get("maxOpacity", default: 1.0, min: 0.0, max: 1.0)
            let minOp = get("minOpacity", default: 0.0, min: 0.0, max: maxOp)
            let paintOp = get("paintOpacity", default: 1.0, min: 0.0, max: 1.0)
            s.opacity = minOp + paintOp * (maxOp - minOp)

            s.profile.spacing = get("plotSpacing", default: s.profile.spacing, min: 0.02, max: 1.5)
            s.profile.roundness = max(0.05, s.profile.roundness * get("shapeRoundness", default: 1.0, min: 0.05, max: 1.0))
            let twoPi = Float.pi * 2.0
            s.profile.angle += get("shapeAngle", default: 0.0, min: -twoPi, max: twoPi) * 180.0 / .pi
            s.profile.followDirection = get("shapeRotation", default: 0.0, min: -1.0, max: 1.0) >= 0.5
            s.profile.flow = get("dynamicsGlazedFlow", default: 1.0, min: 0.01, max: 1.0)

            s.profile.sizePressureMin = 1.0 - get("dynamicsPressureSize", default: 0.0, min: 0.0, max: 1.0)
            s.profile.pressureSizeEnabled = s.profile.sizePressureMin < 1.0

            s.profile.flowPressureMin = 1.0 - get("dynamicsPressureOpacity", default: 0.0, min: 0.0, max: 1.0)
            s.profile.pressureFlowEnabled = s.profile.flowPressureMin < 1.0

            s.profile.pressureOpacityEnabled = get("dynamicsPressureOpacityTransfer", default: 0.0, min: 0.0, max: 1.0) > 0.0
            s.profile.tiltEnabled = get("dynamicsTiltSize", default: 0.0, min: -1.0, max: 1.0) != 0.0
            s.profile.smoothing = max(
                get("plotSmoothing", default: 0.0, min: 0.0, max: 1.0),
                get("plotMovingAverageStabilization", default: 0.0, min: 0.0, max: 1.0)
            )
        }

        return makePreset(title: text("name") ?? fallbackTitle, folder: folder, recipe: recipe)
    }

    // MARK: - Guarded Binary Plist (`bplist00`) Parser

    private indirect enum BPValue {
        case null
        case bool(Bool)
        case int(Int64)
        case real(Double)
        case date(Double)
        case data(Data)
        case string(String)
        case uid(UInt64)
        case array([BPValue])
        case dict([String: BPValue])

        var asString: String? {
            if case let .string(s) = self { return s }
            return nil
        }

        var asDouble: Double? {
            switch self {
            case let .real(d): return d
            case let .int(i): return Double(i)
            default: return nil
            }
        }
    }

    private struct BinaryPlistParser {
        let data: Data
        let offsetIntSize: Int
        let objectRefSize: Int
        let numObjects: Int
        let offsetTableOffset: Int
        var visited = 0
        static let maxObjects = 65536
        static let maxDepth = 64

        static func parse(_ data: Data) throws -> BPValue {
            guard data.count >= 40, data.starts(with: Data("bplist00".utf8)) else {
                throw InkError("无效的二进制 plist。")
            }
            let trailerStart = data.count - 32
            let offsetIntSize = Int(data[trailerStart + 6])
            let objectRefSize = Int(data[trailerStart + 7])
            let numObjects64 = BrushImporter.readUInt64BE(data, at: trailerStart + 8)
            let topObject64 = BrushImporter.readUInt64BE(data, at: trailerStart + 16)
            let offsetTableOffset64 = BrushImporter.readUInt64BE(data, at: trailerStart + 24)

            guard [1, 2, 4, 8].contains(offsetIntSize),
                  [1, 2, 4, 8].contains(objectRefSize),
                  numObjects64 > 0, numObjects64 <= UInt64(maxObjects),
                  topObject64 < numObjects64,
                  offsetTableOffset64 >= 8 else {
                throw InkError("二进制 plist 头尾元数据无效。")
            }
            let numObjects = Int(numObjects64)
            let offsetTableOffset = Int(offsetTableOffset64)
            let (tableBytes, ov) = numObjects.multipliedReportingOverflow(by: offsetIntSize)
            guard !ov, offsetTableOffset + tableBytes <= trailerStart else {
                throw InkError("二进制 plist 偏移表越界。")
            }

            var parser = BinaryPlistParser(
                data: data,
                offsetIntSize: offsetIntSize,
                objectRefSize: objectRefSize,
                numObjects: numObjects,
                offsetTableOffset: offsetTableOffset
            )
            return try parser.readObject(atIndex: Int(topObject64), depth: 0)
        }

        private func readSizedUInt(at pos: Int, size: Int) throws -> UInt64 {
            guard pos >= 0, pos + size <= data.count else { throw InkError("二进制 plist 数据截断。") }
            var value: UInt64 = 0
            for i in 0..<size {
                value = (value << 8) | UInt64(data[pos + i])
            }
            return value
        }

        private func readSignedInt(at pos: Int, size: Int) throws -> Int64 {
            guard pos >= 0, pos + size <= data.count else { throw InkError("二进制 plist 整数截断。") }
            if size == 8 {
                let raw = try readSizedUInt(at: pos, size: 8)
                return Int64(bitPattern: raw)
            }
            if size == 16 {
                let raw = try readSizedUInt(at: pos + 8, size: 8)
                return Int64(bitPattern: raw)
            }
            let raw = try readSizedUInt(at: pos, size: size)
            return Int64(bitPattern: raw)
        }

        private func readCount(lowNibble: UInt8, cursor: inout Int) throws -> Int {
            if lowNibble < 0x0F { return Int(lowNibble) }
            guard cursor < data.count else { throw InkError("二进制 plist 长度截断。") }
            let intMarker = data[cursor]
            cursor += 1
            guard (intMarker & 0xF0) == 0x10 else { throw InkError("二进制 plist 长度标记无效。") }
            let byteCount = 1 << Int(intMarker & 0x0F)
            guard byteCount <= 8 else { throw InkError("二进制 plist 长度字段过大。") }
            let val = try readSignedInt(at: cursor, size: byteCount)
            cursor += byteCount
            guard val >= 0, val <= Int64(data.count) else { throw InkError("二进制 plist 长度无效。") }
            return Int(val)
        }

        private mutating func readObject(atIndex index: Int, depth: Int) throws -> BPValue {
            guard depth < Self.maxDepth else { throw InkError("二进制 plist 嵌套过深。") }
            visited += 1
            guard visited <= Self.maxObjects * 2 else { throw InkError("二进制 plist 节点过多。") }
            guard index >= 0, index < numObjects else { throw InkError("二进制 plist 对象索引越界。") }

            let offsetPos = offsetTableOffset + index * offsetIntSize
            let objOffset64 = try readSizedUInt(at: offsetPos, size: offsetIntSize)
            guard objOffset64 >= 8, objOffset64 < UInt64(offsetTableOffset) else {
                throw InkError("二进制 plist 对象偏移越界。")
            }
            var cursor = Int(objOffset64)
            let marker = data[cursor]
            cursor += 1
            let high = marker & 0xF0
            let low = marker & 0x0F

            switch high {
            case 0x00:
                switch low {
                case 0x00, 0x0F: return .null
                case 0x08: return .bool(false)
                case 0x09: return .bool(true)
                default: throw InkError("无效的二进制 plist 原始标记。")
                }
            case 0x10:
                let byteCount = 1 << Int(low)
                guard byteCount <= 16 else { throw InkError("二进制 plist 整数宽度无效。") }
                let val = try readSignedInt(at: cursor, size: byteCount)
                return .int(val)
            case 0x20:
                let byteCount = 1 << Int(low)
                if byteCount == 4 {
                    let bits = UInt32(try readSizedUInt(at: cursor, size: 4))
                    return .real(Double(Float(bitPattern: bits)))
                } else if byteCount == 8 {
                    let bits = try readSizedUInt(at: cursor, size: 8)
                    return .real(Double(bitPattern: bits))
                } else {
                    throw InkError("二进制 plist 浮点宽度无效。")
                }
            case 0x30:
                guard low == 0x03 else { throw InkError("无效的二进制 plist 日期标记。") }
                let bits = try readSizedUInt(at: cursor, size: 8)
                return .date(Double(bitPattern: bits))
            case 0x40:
                let count = try readCount(lowNibble: low, cursor: &cursor)
                guard cursor + count <= offsetTableOffset else { throw InkError("二进制 plist 数据越界。") }
                return .data(Data(data[cursor..<(cursor + count)]))
            case 0x50:
                let count = try readCount(lowNibble: low, cursor: &cursor)
                guard cursor + count <= offsetTableOffset else { throw InkError("二进制 plist ASCII 字符串越界。") }
                return .string(String(decoding: data[cursor..<(cursor + count)], as: UTF8.self))
            case 0x60:
                let charCount = try readCount(lowNibble: low, cursor: &cursor)
                let (byteCount, ov) = charCount.multipliedReportingOverflow(by: 2)
                guard !ov, cursor + byteCount <= offsetTableOffset else {
                    throw InkError("二进制 plist UTF-16 字符串越界。")
                }
                return .string(BrushImporter.readUTF16BE(data, at: cursor, charCount: charCount))
            case 0x80:
                let byteCount = Int(low) + 1
                guard byteCount <= 8 else { throw InkError("二进制 plist UID 宽度无效。") }
                return .uid(try readSizedUInt(at: cursor, size: byteCount))
            case 0xA0:
                let count = try readCount(lowNibble: low, cursor: &cursor)
                let (refBytes, ov) = count.multipliedReportingOverflow(by: objectRefSize)
                guard !ov, cursor + refBytes <= offsetTableOffset else { throw InkError("二进制 plist 数组越界。") }
                var arr: [BPValue] = []
                arr.reserveCapacity(min(count, 256))
                for i in 0..<count {
                    let ref = Int(try readSizedUInt(at: cursor + i * objectRefSize, size: objectRefSize))
                    arr.append(try readObject(atIndex: ref, depth: depth + 1))
                }
                return .array(arr)
            case 0xD0:
                let count = try readCount(lowNibble: low, cursor: &cursor)
                let (pairBytes, ov) = count.multipliedReportingOverflow(by: objectRefSize * 2)
                guard !ov, cursor + pairBytes <= offsetTableOffset else { throw InkError("二进制 plist 字典越界。") }
                let valsStart = cursor + count * objectRefSize
                var dict: [String: BPValue] = [:]
                dict.reserveCapacity(min(count, 128))
                for i in 0..<count {
                    let keyRef = Int(try readSizedUInt(at: cursor + i * objectRefSize, size: objectRefSize))
                    let valRef = Int(try readSizedUInt(at: valsStart + i * objectRefSize, size: objectRefSize))
                    let keyObj = try readObject(atIndex: keyRef, depth: depth + 1)
                    let valObj = try readObject(atIndex: valRef, depth: depth + 1)
                    if let keyStr = keyObj.asString {
                        dict[keyStr] = valObj
                    }
                }
                return .dict(dict)
            default:
                throw InkError("不支持的二进制 plist 对象类型。")
            }
        }
    }

    // MARK: - Bounded ZIP Reader (Store & Deflate via Apple Compression framework)

    private struct BoundedZipArchive {
        struct Entry {
            let name: String
            let method: UInt16
            let crc32: UInt32
            let compressedSize: Int
            let uncompressedSize: Int
            let localHeaderOffset: Int
        }

        let data: Data
        let entriesInOrder: [Entry]
        let entriesByName: [String: Entry]
        let hasConflictingNames: Bool

        init(data: Data) throws {
            self.data = data
            guard data.count >= 22 else { throw InkError("不是有效的 ZIP 归档。") }

            let searchStart = max(0, data.count - 22 - 65535)
            var eocdOffset: Int?
            var pos = data.count - 22
            while pos >= searchStart {
                if BrushImporter.readUInt32LE(data, at: pos) == 0x06054b50 {
                    let commentLen = Int(BrushImporter.readUInt16LE(data, at: pos + 20))
                    if pos + 22 + commentLen == data.count {
                        eocdOffset = pos
                        break
                    }
                }
                pos -= 1
            }
            guard let eocd = eocdOffset else {
                throw InkError("ZIP 缺少中央目录尾记录。")
            }

            let entryCount = Int(BrushImporter.readUInt16LE(data, at: eocd + 10))
            let cdSize = Int(BrushImporter.readUInt32LE(data, at: eocd + 12))
            let cdOffset = Int(BrushImporter.readUInt32LE(data, at: eocd + 16))
            guard entryCount <= 65536, cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= eocd else {
                throw InkError("ZIP 中央目录元数据无效。")
            }

            var list: [Entry] = []
            list.reserveCapacity(min(entryCount, 256))
            var byName: [String: Entry] = [:]
            var conflict = false
            var cursor = cdOffset
            let cdEnd = cdOffset + cdSize

            for _ in 0..<entryCount {
                guard cursor + 46 <= cdEnd, BrushImporter.readUInt32LE(data, at: cursor) == 0x02014b50 else {
                    throw InkError("ZIP 中央目录记录损坏。")
                }
                let method = BrushImporter.readUInt16LE(data, at: cursor + 10)
                let crc = BrushImporter.readUInt32LE(data, at: cursor + 16)
                let compSize = Int(BrushImporter.readUInt32LE(data, at: cursor + 20))
                let uncompSize = Int(BrushImporter.readUInt32LE(data, at: cursor + 24))
                let nameLen = Int(BrushImporter.readUInt16LE(data, at: cursor + 28))
                let extraLen = Int(BrushImporter.readUInt16LE(data, at: cursor + 30))
                let commentLen = Int(BrushImporter.readUInt16LE(data, at: cursor + 32))
                let localOffset = Int(BrushImporter.readUInt32LE(data, at: cursor + 42))

                let nameStart = cursor + 46
                let nextCursor = nameStart + nameLen + extraLen + commentLen
                guard nextCursor <= cdEnd else {
                    throw InkError("ZIP 中央目录记录越界。")
                }
                let name = String(decoding: data[nameStart..<(nameStart + nameLen)], as: UTF8.self)
                let entry = Entry(
                    name: name,
                    method: method,
                    crc32: crc,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                )
                if byName[name] != nil {
                    conflict = true
                } else {
                    byName[name] = entry
                }
                list.append(entry)
                cursor = nextCursor
            }

            self.entriesInOrder = list
            self.entriesByName = byName
            self.hasConflictingNames = conflict
        }

        func contains(_ name: String) -> Bool {
            entriesByName[name] != nil
        }

        func procreateMembersInOrder() -> [String] {
            var seen = Set<String>()
            var result: [String] = []
            for entry in entriesInOrder {
                let parts = entry.name.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 2, parts[1] == "Brush.archive" {
                    let member = String(parts[0])
                    if !member.isEmpty && member != "Reset" && seen.insert(member).inserted {
                        result.append(member)
                    }
                }
            }
            return result
        }

        func readEntry(_ name: String, maxBytes: Int) throws -> Data {
            guard let entry = entriesByName[name] else {
                throw InkError("ZIP 缺少成员 \(name)。")
            }
            guard maxBytes >= 0, entry.uncompressedSize <= maxBytes else {
                throw InkError("ZIP 成员 \(name) 超出读取上限。")
            }
            let local = entry.localHeaderOffset
            guard local >= 0, local + 30 <= data.count,
                  BrushImporter.readUInt32LE(data, at: local) == 0x04034b50 else {
                throw InkError("ZIP 本地文件头损坏。")
            }
            let localNameLen = Int(BrushImporter.readUInt16LE(data, at: local + 26))
            let localExtraLen = Int(BrushImporter.readUInt16LE(data, at: local + 28))
            let payloadStart = local + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + entry.compressedSize
            guard payloadStart >= local + 30, payloadEnd <= data.count else {
                throw InkError("ZIP 成员数据越界。")
            }
            let compressed = data[payloadStart..<payloadEnd]

            let output: Data
            switch entry.method {
            case 0:
                guard entry.compressedSize == entry.uncompressedSize else {
                    throw InkError("ZIP 未压缩成员长度不一致。")
                }
                output = Data(compressed)
            case 8:
                output = try Self.inflateRawDeflate(compressed, maxBytes: maxBytes)
                guard output.count == entry.uncompressedSize else {
                    throw InkError("ZIP 解压后大小与声明不一致。")
                }
            default:
                throw InkError("不支持的 ZIP 压缩方式（\(entry.method)）。")
            }

            guard BrushImporter.crc32(output) == entry.crc32 else {
                throw InkError("ZIP 成员 \(name) 校验和失败。")
            }
            return output
        }

        private static func inflateRawDeflate(_ compressed: Data, maxBytes: Int) throws -> Data {
            if compressed.isEmpty { return Data() }
            let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummy.deallocate() }
            var stream = compression_stream(
                dst_ptr: dummy, dst_size: 0, src_ptr: dummy, src_size: 0, state: nil
            )
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                throw InkError("无法初始化 DEFLATE 解压器。")
            }
            defer { compression_stream_destroy(&stream) }

            let chunkSize = 65536
            let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { dstBuf.deallocate() }

            var output = Data()
            return try compressed.withUnsafeBytes { srcRaw in
                guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    throw InkError("ZIP 压缩缓冲区无效。")
                }
                stream.src_ptr = srcBase
                stream.src_size = compressed.count

                while true {
                    stream.dst_ptr = dstBuf
                    stream.dst_size = chunkSize
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        if output.count + produced > maxBytes {
                            throw InkError("ZIP 成员解压超过安全上限。")
                        }
                        output.append(dstBuf, count: produced)
                    }
                    switch status {
                    case COMPRESSION_STATUS_OK:
                        if produced == 0 && stream.src_size == 0 {
                            throw InkError("ZIP 流未正常结束。")
                        }
                    case COMPRESSION_STATUS_END:
                        return output
                    default:
                        throw InkError("ZIP DEFLATE 解压失败。")
                    }
                }
            }
        }
    }

    // MARK: - Low-level Byte & Checksum Helpers

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<data.count {
                let idx = Int((crc ^ UInt32(ptr[i])) & 0xFF)
                crc = crc32Table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func matchesASCII(_ data: Data, at offset: Int, _ ascii: String) -> Bool {
        let bytes = Array(ascii.utf8)
        guard offset >= 0, offset + bytes.count <= data.count else { return false }
        for i in 0..<bytes.count {
            if data[offset + i] != bytes[i] { return false }
        }
        return true
    }

    private static func readUInt16BE(_ data: Data, at i: Int) -> UInt16 {
        (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private static func readInt16BE(_ data: Data, at i: Int) -> Int16 {
        Int16(bitPattern: readUInt16BE(data, at: i))
    }

    private static func readUInt32BE(_ data: Data, at i: Int) -> UInt32 {
        (UInt32(data[i]) << 24) | (UInt32(data[i + 1]) << 16) | (UInt32(data[i + 2]) << 8) | UInt32(data[i + 3])
    }

    private static func readInt32BE(_ data: Data, at i: Int) -> Int32 {
        Int32(bitPattern: readUInt32BE(data, at: i))
    }

    private static func readUInt64BE(_ data: Data, at i: Int) -> UInt64 {
        (UInt64(readUInt32BE(data, at: i)) << 32) | UInt64(readUInt32BE(data, at: i + 4))
    }

    private static func readUInt16LE(_ data: Data, at i: Int) -> UInt16 {
        UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at i: Int) -> UInt32 {
        UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
    }

    private static func readUTF16BE(_ data: Data, at start: Int, charCount: Int) -> String {
        guard charCount > 0 else { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(charCount)
        for i in 0..<charCount {
            let unit = readUInt16BE(data, at: start + i * 2)
            if unit == 0 { break }
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }
}

private extension Array {
    var lenSafe: Int { count }
}
