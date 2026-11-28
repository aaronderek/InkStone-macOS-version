import AppKit
import Compression
import Foundation
import SQLite3

// MARK: - Synthetic Fixture Builders (mirroring windows/core/crates/inkstone-io/tests/brush_import.rs)

private enum SyntheticBrushFixtures {
    // Write a legacy v2 computed ABR matching Tools.abr:
    // size 45, roundness 60%, angle -35°, hardness 70%, spacing 27%.
    static func writeComputedABR(to url: URL) throws {
        var data = Data([0, 2, 0, 1, 0, 1, 0, 0, 0, 14, 0, 0, 0, 0])
        for word: Int16 in [27, 45, 60, -35, 70] {
            var be = word.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    // Write a minimal modern ABR v6.2 with a computed brush descriptor.
    static func writeModernDescriptorABR(to url: URL) throws {
        var desc = Data()
        func u32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { desc.append(contentsOf: $0) }
        }
        func ascii(_ s: String) { desc.append(contentsOf: s.utf8) }
        func key4(_ k: String) { u32(0); ascii(k) }
        func utf16(_ s: String) {
            let units = Array(s.utf16) + [0]
            u32(UInt32(units.count))
            for u in units {
                var be = u.bigEndian
                withUnsafeBytes(of: &be) { desc.append(contentsOf: $0) }
            }
        }
        func f64(_ v: Double) {
            var be = v.bitPattern.bigEndian
            withUnsafeBytes(of: &be) { desc.append(contentsOf: $0) }
        }

        u32(16) // descriptor version
        utf16("")
        key4("null")
        u32(1) // 1 field: Brsh list
        key4("Brsh")
        ascii("VlLs")
        u32(1) // 1 preset
        ascii("Objc")
        utf16("")
        key4("Brsh")
        u32(2) // Nm  , Brsh
        key4("Nm  ")
        ascii("TEXT")
        utf16("Modern Round")
        key4("Brsh")
        ascii("Objc")
        utf16("")
        u32(UInt32("computedBrush".utf8.count))
        ascii("computedBrush")
        u32(5) // Dmtr, Hrdn, Angl, Rndn, Spcn
        key4("Dmtr"); ascii("UntF"); ascii("#Pxl"); f64(64.0)
        key4("Hrdn"); ascii("UntF"); ascii("#Prc"); f64(85.0)
        key4("Angl"); ascii("UntF"); ascii("#Ang"); f64(15.0)
        key4("Rndn"); ascii("UntF"); ascii("#Prc"); f64(75.0)
        key4("Spcn"); ascii("UntF"); ascii("#Prc"); f64(18.0)

        var abr = Data([0, 6, 0, 2]) // version 6, subversion 2
        abr.append(contentsOf: "8BIMdesc".utf8)
        var lenBE = UInt32(desc.count).bigEndian
        withUnsafeBytes(of: &lenBE) { abr.append(contentsOf: $0) }
        abr.append(desc)
        try abr.write(to: url)
    }

    // Write csp.sut matching Windows fixture:
    // Node('Real pen', 10, 7, 8); Variant 7 (active): size 42, roundness 25%, opacity 32%, flow 78%, min pressure size 20%.
    static func writeCSPSUT(to url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw InkError("无法创建测试 SUT 数据库")
        }
        defer { sqlite3_close(db) }

        let sql = """
            CREATE TABLE Node(NodeName,NodeOutputOp,NodeVariantID,NodeInitVariantID);
            CREATE TABLE Variant(VariantID,BrushSize,BrushThickness,Opacity,BrushFlow,BrushSizeEffector);
            INSERT INTO Node VALUES('Real pen',10,7,8);
            INSERT INTO Variant VALUES(7,42,25,32,78,NULL),(8,15,100,100,100,NULL);
            """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw InkError("初始化测试 SUT 表失败")
        }

        var effector = [UInt8](repeating: 0, count: 44)
        effector[3] = 44
        effector[11] = 0x10
        effector[15] = 20

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE Variant SET BrushSizeEffector=?1 WHERE VariantID=7", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            throw InkError("准备测试 SUT 更新语句失败")
        }
        defer { sqlite3_finalize(stmt) }
        _ = effector.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(effector.count), nil)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw InkError("写入测试 SUT Effector 失败")
        }
    }

    static func writeUnrelatedSQLite(to url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw InkError("无法创建无关 SQLite")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "CREATE TABLE Items(id);", nil, nil, nil) == SQLITE_OK else {
            throw InkError("创建无关 SQLite 表失败")
        }
    }

    // Build exact binary plist (`bplist00`) NSKeyedArchiver archive matching `tests/brush_import.rs::archive()`:
    // name = "圆笔", plotSpacing = 0.4, paintSize = 0.25, maxSize = 1.0, paintOpacity = 0.7,
    // dynamicsPressureSize = 0.8, shapeAngle = pi/2.
    static func procreateBrushArchiveData() -> Data {
        enum Obj {
            case ascii(String)
            case utf16(String)
            case real(Double)
            case uid(UInt8)
            case array([Int])
            case dict([(Int, Int)])
        }

        // Build flat object table
        var objs: [Obj] = []
        func add(_ o: Obj) -> Int {
            let idx = objs.count
            objs.append(o)
            return idx
        }

        // 0: root dict (placeholder, filled after children)
        let rootIdx = add(.dict([]))
        // Keys & strings
        let kArchiver = add(.ascii("$archiver"))
        let vArchiver = add(.ascii("NSKeyedArchiver"))
        let kTop = add(.ascii("$top"))
        let kRoot = add(.ascii("root"))
        let vTopRootUID = add(.uid(1))
        let topDict = add(.dict([(kRoot, vTopRootUID)]))
        let kObjects = add(.ascii("$objects"))

        let vNull = add(.ascii("$null"))
        let vNameVal = add(.utf16("圆笔"))
        let kClassName = add(.ascii("$classname"))
        let vSilica = add(.ascii("SilicaBrush"))
        let vClassDict = add(.dict([(kClassName, vSilica)]))

        let kClass = add(.ascii("$class"))
        let vClassUID = add(.uid(3))
        let kName = add(.ascii("name"))
        let vNameUID = add(.uid(2))
        let kSpacing = add(.ascii("plotSpacing"))
        let vSpacing = add(.real(0.4))
        let kPaintSize = add(.ascii("paintSize"))
        let vPaintSize = add(.real(0.25))
        let kMaxSize = add(.ascii("maxSize"))
        let vMaxSize = add(.real(1.0))
        let kPaintOpacity = add(.ascii("paintOpacity"))
        let vPaintOpacity = add(.real(0.7))
        let kDynPressSize = add(.ascii("dynamicsPressureSize"))
        let vDynPressSize = add(.real(0.8))
        let kShapeAngle = add(.ascii("shapeAngle"))
        let vShapeAngle = add(.real(Double.pi / 2.0))

        let mainBrushDict = add(.dict([
            (kClass, vClassUID),
            (kName, vNameUID),
            (kSpacing, vSpacing),
            (kPaintSize, vPaintSize),
            (kMaxSize, vMaxSize),
            (kPaintOpacity, vPaintOpacity),
            (kDynPressSize, vDynPressSize),
            (kShapeAngle, vShapeAngle),
        ]))

        // $objects array: [0: "$null", 1: main, 2: "圆笔", 3: {"$classname": "SilicaBrush"}]
        let objectsArray = add(.array([vNull, mainBrushDict, vNameVal, vClassDict]))
        objs[rootIdx] = .dict([
            (kArchiver, vArchiver),
            (kTop, topDict),
            (kObjects, objectsArray),
        ])

        var out = Data("bplist00".utf8)
        var offsets: [UInt32] = []
        offsets.reserveCapacity(objs.count)

        func writeMarker(_ high: UInt8, count: Int) {
            if count < 0x0F {
                out.append(high | UInt8(count))
            } else if count <= 0xFF {
                out.append(high | 0x0F)
                out.append(0x10)
                out.append(UInt8(count))
            } else {
                out.append(high | 0x0F)
                out.append(0x11)
                var be = UInt16(count).bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            }
        }

        for obj in objs {
            offsets.append(UInt32(out.count))
            switch obj {
            case let .ascii(s):
                let bytes = Array(s.utf8)
                writeMarker(0x50, count: bytes.count)
                out.append(contentsOf: bytes)
            case let .utf16(s):
                let units = Array(s.utf16)
                writeMarker(0x60, count: units.count)
                for u in units {
                    var be = u.bigEndian
                    withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
                }
            case let .real(d):
                out.append(0x23) // 8-byte double
                var be = d.bitPattern.bigEndian
                withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
            case let .uid(id):
                out.append(0x80) // 1-byte UID
                out.append(id)
            case let .array(refs):
                writeMarker(0xA0, count: refs.count)
                for ref in refs { out.append(UInt8(ref)) }
            case let .dict(pairs):
                writeMarker(0xD0, count: pairs.count)
                for (k, _) in pairs { out.append(UInt8(k)) }
                for (_, v) in pairs { out.append(UInt8(v)) }
            }
        }

        let offsetTableOffset = UInt64(out.count)
        for off in offsets {
            var be = off.bigEndian
            withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        }

        // 32-byte trailer
        out.append(contentsOf: [UInt8](repeating: 0, count: 6))
        out.append(4) // offsetIntSize = 4
        out.append(1) // objectRefSize = 1
        var numObjsBE = UInt64(objs.count).bigEndian
        var topObjBE = UInt64(rootIdx).bigEndian
        var offsetTableBE = offsetTableOffset.bigEndian
        withUnsafeBytes(of: &numObjsBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &topObjBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &offsetTableBE) { out.append(contentsOf: $0) }
        return out
    }

    static func writeZip(to url: URL, entries: [(name: String, data: Data, deflate: Bool)]) throws {
        var body = Data()
        var central = Data()

        func appendU16(_ d: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendU32(_ d: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            let crc = BrushImporter.crc32(entry.data)
            let localOffset = UInt32(body.count)

            let payload: Data
            let method: UInt16
            if entry.deflate && !entry.data.isEmpty {
                let dstCap = max(64, entry.data.count * 2)
                var dst = Data(count: dstCap)
                let written = entry.data.withUnsafeBytes { srcRaw in
                    dst.withUnsafeMutableBytes { dstRaw in
                        compression_encode_buffer(
                            dstRaw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            dstCap,
                            srcRaw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                            entry.data.count,
                            nil,
                            COMPRESSION_ZLIB
                        )
                    }
                }
                if written > 0 {
                    payload = dst.prefix(written)
                    method = 8
                } else {
                    payload = entry.data
                    method = 0
                }
            } else {
                payload = entry.data
                method = 0
            }

            // Local file header
            appendU32(&body, 0x04034b50)
            appendU16(&body, 20)
            appendU16(&body, 0)
            appendU16(&body, method)
            appendU16(&body, 0)
            appendU16(&body, 0)
            appendU32(&body, crc)
            appendU32(&body, UInt32(payload.count))
            appendU32(&body, UInt32(entry.data.count))
            appendU16(&body, UInt16(nameBytes.count))
            appendU16(&body, 0)
            body.append(nameBytes)
            body.append(payload)

            // Central directory header
            appendU32(&central, 0x02014b50)
            appendU16(&central, 20)
            appendU16(&central, 20)
            appendU16(&central, 0)
            appendU16(&central, method)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, crc)
            appendU32(&central, UInt32(payload.count))
            appendU32(&central, UInt32(entry.data.count))
            appendU16(&central, UInt16(nameBytes.count))
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU16(&central, 0)
            appendU32(&central, 0)
            appendU32(&central, localOffset)
            central.append(nameBytes)
        }

        let cdOffset = UInt32(body.count)
        let cdSize = UInt32(central.count)
        body.append(central)

        // End of central directory
        appendU32(&body, 0x06054b50)
        appendU16(&body, 0)
        appendU16(&body, 0)
        appendU16(&body, UInt16(entries.count))
        appendU16(&body, UInt16(entries.count))
        appendU32(&body, cdSize)
        appendU32(&body, cdOffset)
        appendU16(&body, 0)

        try body.write(to: url)
    }

    static func writeProcreateFixtures(oneURL: URL, setURL: URL) throws {
        let archive = procreateBrushArchiveData()
        try writeZip(to: oneURL, entries: [
            (name: "Brush.archive", data: archive, deflate: true),
        ])

        let manifestDict: [String: Any] = [
            "name": "水墨",
            "brushes": ["a", "b"],
        ]
        let manifestXML = try PropertyListSerialization.data(fromPropertyList: manifestDict, format: .xml, options: 0)
        try writeZip(to: setURL, entries: [
            (name: "brushset.plist", data: manifestXML, deflate: false),
            (name: "a/Brush.archive", data: archive, deflate: true),
            (name: "a/Reset/Brush.archive", data: archive, deflate: false),
            (name: "b/Brush.archive", data: Data("unknown".utf8), deflate: false),
        ])
    }
}

// MARK: - Verification Entrypoint

func verifyBrushImportAndLibrary(_ gpu: GPU) throws -> Int {
    var checks = 0
    func assertCheck(_ condition: Bool, _ message: String) throws {
        if !condition { throw InkError(message) }
        checks += 1
    }

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("inkstone-brush-import-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Build the 4 canonical synthetic fixtures
    let toolsABR = tempDir.appendingPathComponent("Tools.abr")
    let cspSUT = tempDir.appendingPathComponent("csp.sut")
    let oneBrush = tempDir.appendingPathComponent("One.brush")
    let someBrushset = tempDir.appendingPathComponent("Some.brushset")
    try SyntheticBrushFixtures.writeComputedABR(to: toolsABR)
    try SyntheticBrushFixtures.writeCSPSUT(to: cspSUT)
    try SyntheticBrushFixtures.writeProcreateFixtures(oneURL: oneBrush, setURL: someBrushset)

    // 1a. Tools.abr
    let abrBatch = try BrushImporter.readBrushFiles([toolsABR])
    try assertCheck(abrBatch.report.imported == 1 && abrBatch.report.failedFiles == 0 && abrBatch.report.skippedPresets == 0,
                    "Tools.abr 应导入 1 支笔刷，实际 \(abrBatch.report)")
    let abrPreset = abrBatch.presets[0]
    try assertCheck(abrPreset.folderPath == "Tools", "Tools.abr 文件夹应为 Tools，实际 \(String(describing: abrPreset.folderPath))")
    try assertCheck(abs(abrPreset.recipe.size - 45.0) < 0.01, "Tools.abr 大小应为 45，实际 \(abrPreset.recipe.size)")
    try assertCheck(abs(abrPreset.recipe.profile.roundness - 0.60) < 0.001, "Tools.abr 圆度应为 60%，实际 \(abrPreset.recipe.profile.roundness)")
    try assertCheck(abs(abrPreset.recipe.profile.angle - (-35.0)) < 0.01, "Tools.abr 角度应为 -35°，实际 \(abrPreset.recipe.profile.angle)")
    try assertCheck(abs(abrPreset.recipe.profile.hardness - 0.70) < 0.001, "Tools.abr 硬度应为 70%，实际 \(abrPreset.recipe.profile.hardness)")
    try assertCheck(abs(abrPreset.recipe.profile.spacing - 0.27) < 0.001, "Tools.abr 间距应为 27%，实际 \(abrPreset.recipe.profile.spacing)")

    // 1b. Modern ABR v6.2 descriptor
    let modernABR = tempDir.appendingPathComponent("Modern.abr")
    try SyntheticBrushFixtures.writeModernDescriptorABR(to: modernABR)
    let modernBatch = try BrushImporter.readBrushFiles([modernABR])
    try assertCheck(modernBatch.report.imported == 1 && modernBatch.presets[0].title == "Modern Round"
        && abs(modernBatch.presets[0].recipe.size - 64.0) < 0.01
        && abs(modernBatch.presets[0].recipe.profile.roundness - 0.75) < 0.001
        && abs(modernBatch.presets[0].recipe.profile.spacing - 0.18) < 0.001,
        "现代 ABR v6.2 描述符解析失败")

    // 1c. csp.sut (active Variant 7, not InitVariant 8)
    let sutBatch = try BrushImporter.readBrushFiles([cspSUT])
    try assertCheck(sutBatch.report.imported == 1 && sutBatch.report.failedFiles == 0,
                    "csp.sut 应导入 1 支笔刷，实际 \(sutBatch.report)")
    let sutPreset = sutBatch.presets[0]
    try assertCheck(sutPreset.title == "Real pen", "csp.sut 标题应为 Real pen，实际 \(sutPreset.title)")
    try assertCheck(abs(sutPreset.recipe.size - 42.0) < 0.01, "csp.sut 大小应为 42（Variant 7），实际 \(sutPreset.recipe.size)")
    try assertCheck(abs(sutPreset.recipe.profile.roundness - 0.25) < 0.001, "csp.sut 圆度应为 25%，实际 \(sutPreset.recipe.profile.roundness)")
    try assertCheck(abs(sutPreset.recipe.opacity - 0.32) < 0.001, "csp.sut 不透明度应为 32%，实际 \(sutPreset.recipe.opacity)")
    try assertCheck(sutPreset.recipe.profile.pressureSizeEnabled && abs(sutPreset.recipe.profile.sizePressureMin - 0.20) < 0.001,
                    "csp.sut 最小压感大小应为 20%，实际 enabled=\(sutPreset.recipe.profile.pressureSizeEnabled) min=\(sutPreset.recipe.profile.sizePressureMin)")

    // 1d. One.brush + Some.brushset
    let procreateBatch = try BrushImporter.readBrushFiles([oneBrush, someBrushset])
    try assertCheck(procreateBatch.report.imported == 2 && procreateBatch.report.failedFiles == 0 && procreateBatch.report.skippedPresets == 1,
                    "One.brush + Some.brushset 应导入 2 支、跳过 1 项、失败 0，实际 \(procreateBatch.report)")
    try assertCheck(procreateBatch.presets[1].folderPath == "水墨",
                    "Some.brushset 文件夹应为 水墨，实际 \(String(describing: procreateBatch.presets[1].folderPath))")
    for p in procreateBatch.presets {
        try assertCheck(p.title == "圆笔", "Procreate 笔刷名称应为 圆笔，实际 \(p.title)")
        try assertCheck(abs(p.recipe.size - 128.0) < 0.01, "Procreate 大小应为 128，实际 \(p.recipe.size)")
        try assertCheck(abs(p.recipe.opacity - 0.70) < 0.001, "Procreate 不透明度应为 70%，实际 \(p.recipe.opacity)")
        try assertCheck(abs(p.recipe.profile.spacing - 0.40) < 0.001, "Procreate 间距应为 40%，实际 \(p.recipe.profile.spacing)")
        try assertCheck(p.recipe.profile.pressureSizeEnabled && abs(p.recipe.profile.sizePressureMin - 0.20) < 0.001,
                        "Procreate 压感大小配置异常")
        try assertCheck(abs(p.recipe.profile.angle - 90.0) < 0.01, "Procreate 角度应约 90°，实际 \(p.recipe.profile.angle)")
    }

    // 1e. Combined batch of all 4 canonical fixtures: 4 imported, 1 skipped, 0 failed
    let combined = try BrushImporter.readBrushFiles([toolsABR, cspSUT, oneBrush, someBrushset])
    try assertCheck(
        combined.report.imported == 4 && combined.report.skippedPresets == 1 && combined.report.failedFiles == 0,
        "四文件合并导入应为 4 导入 / 1 跳过 / 0 失败，实际 \(combined.report)"
    )
    try assertCheck(combined.report.hasApproximationNote, "外部导入结果应提供如实的参数近似提示")

    // 2. Unrelated, malformed, and oversized bounds enforcement
    let badABR = tempDir.appendingPathComponent("Bad.abr")
    try Data([0, 42, 0, 1, 0, 0]).write(to: badABR)
    let largeABR = tempDir.appendingPathComponent("Large.abr")
    FileManager.default.createFile(atPath: largeABR.path, contents: nil)
    let largeHandle = try FileHandle(forWritingTo: largeABR)
    try largeHandle.truncate(atOffset: (256 << 20) + 1)
    try largeHandle.close()
    let unrelatedSUT = tempDir.appendingPathComponent("Unrelated.sut")
    try SyntheticBrushFixtures.writeUnrelatedSQLite(to: unrelatedSUT)
    let unrelatedBrush = tempDir.appendingPathComponent("Unrelated.brush")
    try SyntheticBrushFixtures.writeZip(to: unrelatedBrush, entries: [
        (name: "Brush.archive", data: Data("bplist00".utf8), deflate: false),
    ])

    let invalidBatch = try BrushImporter.readBrushFiles([badABR, largeABR, unrelatedSUT, unrelatedBrush])
    try assertCheck(invalidBatch.report.failedFiles == 4 && invalidBatch.presets.isEmpty,
                    "无效/超限文件应全部失败且不产生占位笔刷，实际 \(invalidBatch.report)")

    let tooManyURLs = Array(repeating: toolsABR, count: 257)
    var rejectedTooMany = false
    do { _ = try BrushImporter.readBrushFiles(tooManyURLs) } catch { rejectedTooMany = true }
    try assertCheck(rejectedTooMany, "超过 256 个文件的批次必须拒绝")

    // 3. Atomic batch persistence, legacy v1.0.1 compatibility, and corrupt store preservation
    let catalogURL = tempDir.appendingPathComponent("custom_brushes.json")
    let fileStore = BrushPresetStore(fileURL: catalogURL)
    try fileStore.append(combined.presets)
    let reopenedFileStore = BrushPresetStore(fileURL: catalogURL)
    try assertCheck(try reopenedFileStore.loadPresets() == combined.presets,
                    "批量原子写入后的导入笔刷应在重启后完整保留 ID 与文件夹归属")

    // Legacy v1.0.1 JSON (array of BrushPreset without folderPath)
    let legacyURL = tempDir.appendingPathComponent("legacy_brushes.json")
    let legacyPreset = BrushPreset(id: "custom.legacy-1", title: "旧版笔刷", group: .custom, recipe: combined.presets[0].recipe)
    let legacyData = try JSONEncoder().encode([legacyPreset])
    try legacyData.write(to: legacyURL)
    let legacyStore = BrushPresetStore(fileURL: legacyURL)
    let loadedLegacy = try legacyStore.loadPresets()
    try assertCheck(loadedLegacy.count == 1 && loadedLegacy[0].id == "custom.legacy-1" && loadedLegacy[0].folderPath == nil,
                    "旧版无 folderPath 的自定义笔刷 JSON 应向后兼容并留在自定义根目录")

    // Corrupt store preservation: report error & never overwrite original file
    let brokenBytes = Data("broken catalog".utf8)
    try brokenBytes.write(to: catalogURL)
    try assertCheck(reopenedFileStore.storeHealthError() != nil, "损坏的笔刷库应报告错误")
    var appendThrew = false
    do { try reopenedFileStore.append(combined.presets) } catch { appendThrew = true }
    try assertCheck(appendThrew, "损坏的笔刷库在追加写入时必须抛出错误")
    try assertCheck(try Data(contentsOf: catalogURL) == brokenBytes, "损坏的笔刷库原始文件绝不能被覆盖或破坏")

    // 4. Nested folder CRUD persistence across reopen
    let folderStoreURL = tempDir.appendingPathComponent("nested_brushes.json")
    let folderStore = BrushPresetStore(fileURL: folderStoreURL)
    let createdPath = try folderStore.createFolder("人物 / 线稿 / 勾线")
    try assertCheck(createdPath == "人物/线稿/勾线", "嵌套文件夹路径应规范化，实际 \(createdPath)")
    let added = try folderStore.add(title: "细勾线", recipe: combined.presets[0].recipe)
    try assertCheck(added.folderPath == nil, "默认新增自定义笔刷应位于自定义根目录")
    let moved = try folderStore.move(id: added.id, toFolder: "人物/线稿/勾线")
    try assertCheck(moved.folderPath == "人物/线稿/勾线", "笔刷移入嵌套文件夹失败")

    let renamedFolder = try folderStore.renameFolder("人物/线稿", to: "角色/草稿")
    try assertCheck(renamedFolder == "角色/草稿", "重命名父文件夹失败")
    let reopenedFolders = BrushPresetStore(fileURL: folderStoreURL)
    try assertCheck(reopenedFolders.preset(id: added.id)?.folderPath == "角色/草稿/勾线",
                    "重命名父文件夹后子路径与重启持久化应保持一致")

    try reopenedFolders.deleteFolder("角色/草稿/勾线", removePresets: false)
    let afterDelete = BrushPresetStore(fileURL: folderStoreURL)
    try assertCheck(afterDelete.preset(id: added.id)?.folderPath == "角色/草稿",
                    "删除嵌套文件夹应将笔刷安全移至上级目录")

    // 5. UI integration: nested folders, path search, clear-search ancestor expansion, and 300+ preset reuse/cache integrity
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let suite = "inkstone.brush-lib-v110.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let studio = Studio(gpu, defaults: defaults)
    let folderPool = [
        "水墨/山水/远景",
        "水墨/花鸟",
        "人物/线稿/勾线",
        "人物/厚涂",
        "场景/云雾",
        nil,
    ]
    var syntheticPresets: [BrushPreset] = []
    syntheticPresets.reserveCapacity(320)
    for i in 0..<320 {
        var s = BrushSettings()
        s.brush = Brush.allCases[i % Brush.allCases.count]
        s.size = CGFloat(6 + (i % 80) * 3)
        s.opacity = Float(0.35 + Double(i % 13) * 0.05)
        s.profile.hardness = Float(i % 11) / 10.0
        s.profile.roundness = Float(0.25 + Double(i % 8) * 0.1)
        s.profile.angle = Float((i * 17) % 360)
        s.profile.spacing = Float(0.05 + Double(i % 9) * 0.04)
        let folder = folderPool[i % folderPool.count]
        syntheticPresets.append(BrushPreset(
            id: "custom.synth-\(i)",
            title: "合成笔刷 \(String(format: "%03d", i))",
            group: .custom,
            folderPath: folder,
            recipe: BrushRecipe(s)
        ))
    }
    try studio.presetStore.append(syntheticPresets)
    // Start with .custom collapsed and no custom folders expanded
    studio.workspaceState.expandedBrushGroups = [.painting]
    studio.workspaceState.expandedBrushFolders = []
    studio.show()
    studio.showBrushLibrary()

    func settle(_ duration: TimeInterval = 0.08) {
        let until = Date(timeIntervalSinceNow: duration)
        while Date() < until {
            if let ev = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.002),
                                      inMode: .default, dequeue: true) { app.sendEvent(ev) }
            app.updateWindows()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }

    let library = studio.inspector.library
    library.reload()
    settle(0.05)

    // 5a. Path search finds deeply nested presets by folder path
    let targetNested = syntheticPresets.first { $0.folderPath == "水墨/山水/远景" }!
    try assertCheck(!library.isFolderExpanded(.custom) && library.row(forPresetID: targetNested.id) == nil,
                    "初始折叠自定义分组时深层笔刷不应展开")
    library.search.stringValue = "水墨/山水"
    if let action = library.search.action {
        library.search.sendAction(action, to: library.search.target)
    }
    settle(0.05)
    try assertCheck(library.row(forPresetID: targetNested.id) != nil,
                    "按目录路径搜索“水墨/山水”应匹配深层嵌套笔刷")
    let unrelatedInSearch = syntheticPresets.first { $0.folderPath == "人物/厚涂" }!
    try assertCheck(library.row(forPresetID: unrelatedInSearch.id) == nil,
                    "按目录路径搜索不应混入其他目录笔刷")

    // 5b. Select nested preset from search and clear search -> restores tree, expands all ancestors, selects & scrolls to target
    studio.selectPreset(targetNested, focusCanvas: false)
    library.clearSearch()
    settle(0.08)
    try assertCheck(library.isFolderExpanded(.custom), "清空搜索后应展开自定义根分组")
    try assertCheck(library.isCustomFolderExpanded("水墨")
        && library.isCustomFolderExpanded("水墨/山水")
        && library.isCustomFolderExpanded("水墨/山水/远景"),
        "清空搜索后应展开选中笔刷的全部祖先文件夹")
    guard let targetRow = library.row(forPresetID: targetNested.id) else {
        throw InkError("清空搜索后未能定位到选中笔刷所在行")
    }
    try assertCheck(library.table.selectedRow == targetRow,
                    "清空搜索后大纲视图应保持选中目标行 expected=\(targetRow) actual=\(library.table.selectedRow)")

    // Verify chevron-to-folder-icon spacing is generous (non-crowded)
    if let folderRow = library.row(forCustomFolder: "水墨"),
       let folderCell = library.table.view(atColumn: 0, row: folderRow, makeIfNecessary: true) as? NSTableCellView,
       let iconView = folderCell.subviews.first(where: { $0 is NSImageView }),
       let titleView = folderCell.textField {
        folderCell.layoutSubtreeIfNeeded()
        try assertCheck(iconView.frame.minX >= 7 && titleView.frame.minX >= iconView.frame.maxX + 4,
                        "文件夹图标与展开箭头、标题之间应保留宽松间距 icon=\(iconView.frame) title=\(titleView.frame)")
    }

    // 5c. 300+ preset large-library scroll & row reuse / preview cache integrity
    var allExpandedFolders = Set<String>()
    for p in syntheticPresets {
        allExpandedFolders.formUnion(BrushPreset.ancestorFolders(of: p.folderPath))
    }
    studio.workspaceState.expandedBrushGroups = Set(BrushPresetGroup.allCases)
    studio.workspaceState.expandedBrushFolders = allExpandedFolders
    library.reload()
    settle(0.05)

    let totalRows = library.table.numberOfRows
    try assertCheck(totalRows >= 320, "展开全部 320 支合成笔刷后行数应 >= 320，实际 \(totalRows)")

    let presetsByID = Dictionary(uniqueKeysWithValues: (BrushCatalog.factory + syntheticPresets).map { ($0.id, $0) })
    let scrollTargets = [0, 45, 130, 240, totalRows - 1, 180, 15, totalRows - 20, 90, 0]
    for target in scrollTargets {
        let clampedRow = min(max(0, target), totalRows - 1)
        library.table.scrollRowToVisible(clampedRow)
        settle(0.04)
    }
    // Let visible previews finish rendering
    settle(0.35)

    var verifiedCells = 0
    var renderedPreviews = 0
    for probe in [0, totalRows / 3, (totalRows * 2) / 3, totalRows - 1] {
        library.table.scrollRowToVisible(probe)
        settle(0.22)
        let visible = library.table.rows(in: library.table.visibleRect)
        guard visible.length > 0 else { continue }
        for row in visible.location..<NSMaxRange(visible) {
            guard let cell = library.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? BrushPresetCellView else {
                continue
            }
            guard let cellID = cell.representedPresetID, let expectedPreset = presetsByID[cellID] else {
                throw InkError("滚动后第 \(row) 行出现未知预设标识 \(String(describing: cell.representedPresetID))")
            }
            var expectedSettings = BrushSettings()
            expectedPreset.recipe.apply(to: &expectedSettings)
            let expectedKey = BrushPreviewKey(expectedSettings, height: 52)
            try assertCheck(cell.nameLabel.stringValue == expectedPreset.title,
                            "滚动复用后行标题串行 row=\(row) cell=\(cell.nameLabel.stringValue) expected=\(expectedPreset.title)")
            try assertCheck(cell.representedPreviewKey == expectedKey,
                            "滚动复用后行预览键与配方串行 row=\(row) id=\(cellID)")
            try assertCheck(cell.mark.isHidden == (cellID != studio.workspaceState.currentBrush),
                            "滚动复用后选中勾选标记串行 row=\(row) id=\(cellID)")
            if cell.sample.image != nil { renderedPreviews += 1 }
            verifiedCells += 1
        }
    }
    try assertCheck(verifiedCells > 0 && renderedPreviews > 0,
                    "大笔刷库滚动抽检应验证真实复用行与预览图 verified=\(verifiedCells) rendered=\(renderedPreviews)")
    try assertCheck(library.cachedPreviewCount() <= 512,
                    "预览缓存数量应受上限约束 actual=\(library.cachedPreviewCount())")

    // Verify expanded custom folders persist across Studio reopen
    studio.flushWorkspace()
    studio.panels.hideForGallery()
    studio.window.orderOut(nil)
    let reopenedStudio = Studio(gpu, defaults: defaults)
    reopenedStudio.show()
    reopenedStudio.showBrushLibrary()
    settle(0.05)
    try assertCheck(reopenedStudio.inspector.library.isCustomFolderExpanded("水墨/山水/远景"),
                    "重启工作区后应保留嵌套自定义文件夹展开状态")
    reopenedStudio.panels.hideForGallery()
    reopenedStudio.window.orderOut(nil)

    print("PASS: \(checks) brush import, corrupt store, nested folder, path search, and 320-preset library checks")
    return checks
}
