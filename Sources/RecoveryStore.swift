import CryptoKit
import Foundation

enum RecoverySourceKind: String, Codable {
    case library
    case file
    case untitled
}

struct RecoveryDocumentDescriptor: Equatable {
    let documentKey: String
    let sourceKind: RecoverySourceKind
    let libraryProjectID: UUID?
    let originalFileURL: URL?
    let title: String

    static func library(id: UUID, title: String) -> Self {
        Self(
            documentKey: "library-\(id.uuidString)",
            sourceKind: .library,
            libraryProjectID: id,
            originalFileURL: nil,
            title: title
        )
    }

    static func file(url: URL, title: String) -> Self {
        let standardized = url.standardizedFileURL
        let digest = SHA256.hash(data: Data(standardized.path.utf8))
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return Self(
            documentKey: "file-\(prefix)",
            sourceKind: .file,
            libraryProjectID: nil,
            originalFileURL: standardized,
            title: title
        )
    }

    static func untitled(id: UUID, title: String) -> Self {
        Self(
            documentKey: "untitled-\(id.uuidString)",
            sourceKind: .untitled,
            libraryProjectID: nil,
            originalFileURL: nil,
            title: title
        )
    }
}

struct RecoveryRecord: Codable, Equatable {
    let documentKey: String
    let sourceKind: RecoverySourceKind
    let libraryProjectID: UUID?
    let originalFilePath: String?
    let title: String
    let revision: UUID
    let sequence: UInt64
    let snapshotFileName: String
    let savedAt: Date
}

/// Manages isolated autosave recovery snapshots for dirty documents without
/// ever modifying original user files or corrupting previously committed snapshots.
final class RecoveryStore {
    typealias SnapshotWriter = (Painting, GPU, URL) throws -> Void

    static let defaultInterval: TimeInterval = 30
    static let manifestSuffix = ".recovery.json"

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Inkstone/Recovery", isDirectory: true)
    }

    let directory: URL
    var writer: SnapshotWriter
    var onFailure: ((String) -> Void)?
    var onCaptureComplete: ((Result<RecoveryRecord?, Error>) -> Void)?

    private let writerQueue = DispatchQueue(label: "studio.inkstone.recovery", qos: .utility)
    private(set) var generation: UInt64 = 0
    private var nextSequence: UInt64 = 0
    private(set) var activeDocumentKey: String?
    private(set) var activeRecord: RecoveryRecord?
    private(set) var lastCommittedRevision: UUID?
    private(set) var isWriting = false
    private var inFlightSnapshotFileName: String?
    private var hasReportedFailure = false

    init(
        directory: URL = RecoveryStore.defaultDirectory,
        writer: @escaping SnapshotWriter = { try PaintingFile.save($0, $1, to: $2) }
    ) {
        self.directory = directory
        self.writer = writer
    }

    func manifestURL(for documentKey: String) -> URL {
        directory.appendingPathComponent(documentKey + Self.manifestSuffix)
    }

    func snapshotURL(for record: RecoveryRecord) -> URL {
        directory.appendingPathComponent(record.snapshotFileName)
    }

    func activateDocument(_ descriptor: RecoveryDocumentDescriptor, adopting record: RecoveryRecord? = nil) {
        generation &+= 1
        activeDocumentKey = descriptor.documentKey
        if let record, record.documentKey == descriptor.documentKey {
            activeRecord = record
            lastCommittedRevision = record.revision
            nextSequence = max(nextSequence, record.sequence)
        } else {
            activeRecord = nil
            lastCommittedRevision = nil
        }
        hasReportedFailure = false
    }

    func clearActiveDocument() {
        generation &+= 1
        let key = activeDocumentKey
        let record = activeRecord
        activeRecord = nil
        lastCommittedRevision = nil
        hasReportedFailure = false
        if let record {
            removeFiles(for: record)
        } else if let key {
            removeManifestAndReferencedSnapshot(for: key)
        }
    }

    func clearIfClean(for documentKey: String) {
        guard activeDocumentKey == documentKey else { return }
        let manifestExists = FileManager.default.fileExists(atPath: manifestURL(for: documentKey).path)
        guard activeRecord != nil || isWriting || manifestExists else { return }
        clearActiveDocument()
    }

    @discardableResult
    func captureIfNeeded(
        painting: Painting,
        descriptor: RecoveryDocumentDescriptor,
        gpu: GPU,
        isDirty: Bool,
        canCapture: Bool
    ) -> Bool {
        guard isDirty, canCapture, !isWriting else { return false }
        if activeDocumentKey != descriptor.documentKey {
            activateDocument(descriptor)
        }
        guard lastCommittedRevision != painting.revision else { return false }

        nextSequence &+= 1
        let sequence = nextSequence
        let captureGeneration = generation
        let previousRecord = activeRecord
        let snapshotFileName = "\(descriptor.documentKey)-\(sequence)-\(UUID().uuidString).inkstone"
        let targetURL = directory.appendingPathComponent(snapshotFileName)
        let record = RecoveryRecord(
            documentKey: descriptor.documentKey,
            sourceKind: descriptor.sourceKind,
            libraryProjectID: descriptor.libraryProjectID,
            originalFilePath: descriptor.originalFileURL?.path,
            title: descriptor.title,
            revision: painting.revision,
            sequence: sequence,
            snapshotFileName: snapshotFileName,
            savedAt: Date()
        )
        let directoryURL = directory
        let snapshotWriter = writer

        isWriting = true
        inFlightSnapshotFileName = snapshotFileName

        writerQueue.async { [weak self] in
            let writeResult = autoreleasepool {
                Result<Void, Error> {
                    try FileManager.default.createDirectory(
                        at: directoryURL,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                    try snapshotWriter(painting, gpu, targetURL)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    try? FileManager.default.removeItem(at: targetURL)
                    return
                }
                self.isWriting = false
                if self.inFlightSnapshotFileName == snapshotFileName {
                    self.inFlightSnapshotFileName = nil
                }

                // Drop stale completions after document switch, clean save, or undo-to-clean.
                guard self.generation == captureGeneration,
                      self.activeDocumentKey == descriptor.documentKey
                else {
                    try? FileManager.default.removeItem(at: targetURL)
                    self.onCaptureComplete?(.success(nil))
                    return
                }

                switch writeResult {
                case .success:
                    do {
                        try self.commitManifest(record)
                        if let previousRecord, previousRecord.snapshotFileName != record.snapshotFileName {
                            try? FileManager.default.removeItem(at: self.snapshotURL(for: previousRecord))
                        }
                        self.activeRecord = record
                        self.lastCommittedRevision = painting.revision
                        self.hasReportedFailure = false
                        self.onCaptureComplete?(.success(record))
                    } catch {
                        // Preserve previous valid snapshot A if committing B's manifest fails.
                        try? FileManager.default.removeItem(at: targetURL)
                        self.reportFailureOnce()
                        self.onCaptureComplete?(.failure(error))
                    }
                case let .failure(error):
                    // Preserve previous valid snapshot A intact when snapshot B fails mid-way.
                    try? FileManager.default.removeItem(at: targetURL)
                    self.reportFailureOnce()
                    self.onCaptureComplete?(.failure(error))
                }
            }
        }
        return true
    }

    func availableRecoveries() -> [RecoveryRecord] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let decoder = Self.makeDecoder()
        var records: [RecoveryRecord] = []
        var referencedFiles = Set<String>()
        if let inFlightSnapshotFileName { referencedFiles.insert(inFlightSnapshotFileName) }

        for entry in entries where entry.lastPathComponent.hasSuffix(Self.manifestSuffix) {
            guard let data = try? Data(contentsOf: entry),
                  let record = try? decoder.decode(RecoveryRecord.self, from: data)
            else { continue }
            let snapshot = snapshotURL(for: record)
            let values = try? snapshot.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) > 0 else { continue }
            referencedFiles.insert(record.snapshotFileName)
            records.append(record)
        }

        if !isWriting {
            for entry in entries where entry.pathExtension == "inkstone" {
                if !referencedFiles.contains(entry.lastPathComponent) {
                    try? fm.removeItem(at: entry)
                }
            }
        }

        return records.sorted {
            if $0.savedAt != $1.savedAt { return $0.savedAt > $1.savedAt }
            return $0.sequence > $1.sequence
        }
    }

    func loadPainting(for record: RecoveryRecord, gpu: GPU) throws -> Painting {
        try PaintingFile.load(snapshotURL(for: record), gpu)
    }

    func discard(_ record: RecoveryRecord) {
        if activeDocumentKey == record.documentKey {
            generation &+= 1
            activeRecord = nil
            lastCommittedRevision = nil
            hasReportedFailure = false
        }
        removeFiles(for: record)
    }

    func discardAll() {
        for record in availableRecoveries() {
            discard(record)
        }
    }

    // MARK: - Private

    private func commitManifest(_ record: RecoveryRecord) throws {
        let encoder = Self.makeEncoder()
        let data = try encoder.encode(record)
        try data.write(to: manifestURL(for: record.documentKey), options: .atomic)
    }

    private func removeFiles(for record: RecoveryRecord) {
        let fm = FileManager.default
        try? fm.removeItem(at: manifestURL(for: record.documentKey))
        try? fm.removeItem(at: snapshotURL(for: record))
    }

    private func removeManifestAndReferencedSnapshot(for documentKey: String) {
        let fm = FileManager.default
        let manifest = manifestURL(for: documentKey)
        if let data = try? Data(contentsOf: manifest),
           let record = try? Self.makeDecoder().decode(RecoveryRecord.self, from: data)
        {
            try? fm.removeItem(at: snapshotURL(for: record))
        }
        try? fm.removeItem(at: manifest)
    }

    private func reportFailureOnce() {
        guard !hasReportedFailure else { return }
        hasReportedFailure = true
        onFailure?("自动恢复副本未能保存，已保留上一次有效副本并将在稍后重试。")
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

#if os(macOS)
import AppKit

extension Studio {
    var currentRecoveryDescriptor: RecoveryDocumentDescriptor {
        if let pid = libraryProjectID {
            return .library(id: pid, title: name)
        }
        if let url = projectURL {
            return .file(url: url, title: name)
        }
        return .untitled(id: untitledDocumentID, title: name)
    }

    func startRecoveryTimer(interval: TimeInterval = RecoveryStore.defaultInterval) {
        guard recoveryTimer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.captureRecoveryIfNeeded()
        }
        timer.tolerance = min(5, interval * 0.1)
        recoveryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @discardableResult
    func captureRecoveryIfNeeded() -> Bool {
        let canCapture = engine.stroke == nil && engine.floating == nil && engine.willow == nil && !hasActiveManagedSave
        return recoveryStore.captureIfNeeded(
            painting: engine.doc,
            descriptor: currentRecoveryDescriptor,
            gpu: engine.gpu,
            isDirty: engine.edited,
            canCapture: canCapture
        )
    }

    func syncRecoveryCleanState() {
        guard !engine.edited else { return }
        recoveryStore.clearIfClean(for: currentRecoveryDescriptor.documentKey)
    }

    func handleGPUFailure(_ failure: GPUCommandFailure) {
        if window != nil {
            stage.input.cancelGesture()
        }
        note(failure.localizedDescription)
    }

    func restoreRecovery(_ record: RecoveryRecord) throws {
        let painting = try recoveryStore.loadPainting(for: record, gpu: engine.gpu)
        if record.sourceKind == .library, let pid = record.libraryProjectID, let lib = library, let project = lib.project(pid) {
            libraryProjectID = pid
            projectURL = lib.projectURL(for: pid)
            sourceName = project.title
        } else if record.sourceKind == .file, let path = record.originalFilePath,
                  FileManager.default.fileExists(atPath: path)
        {
            libraryProjectID = nil
            projectURL = URL(fileURLWithPath: path)
            sourceName = nil
        } else {
            libraryProjectID = nil
            projectURL = nil
            sourceName = record.title
            untitledDocumentID = UUID()
        }
        engine.replace(painting, saved: false)
        let descriptor = currentRecoveryDescriptor
        if descriptor.documentKey == record.documentKey {
            recoveryStore.activateDocument(descriptor, adopting: record)
        } else {
            recoveryStore.discard(record)
            recoveryStore.activateDocument(descriptor)
        }
        stateChanged()
    }

    func promptForPendingRecoveryIfNeeded() {
        let pending = recoveryStore.availableRecoveries()
        guard let record = pending.first else { return }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let savedText = formatter.string(from: record.savedAt)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "发现未保存的自动恢复画稿"
        let extra = pending.count > 1 ? "\n（共发现 \(pending.count) 份待处理恢复副本，优先显示最近一份。）" : ""
        alert.informativeText =
            "检测到上次异常退出前为“\(record.title)”保存的自动恢复副本（保存于 \(savedText)）。\n"
            + "恢复不会覆盖原文件；恢复后请确认内容并手动保存。" + extra
        alert.addButton(withTitle: "恢复画稿")
        alert.addButton(withTitle: "稍后处理")
        alert.addButton(withTitle: "放弃恢复")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            do {
                try restoreRecovery(record)
                gallery?.window?.orderOut(nil)
                show()
                stage.resetViewOrientation()
                stage.fit()
                use(.brush)
                note("已从自动恢复副本恢复画稿，请检查后手动保存。")
            } catch {
                presentRecoveryLoadFailure(record, error: error)
            }
        case .alertThirdButtonReturn:
            recoveryStore.discard(record)
        default:
            break
        }
    }

    private func presentRecoveryLoadFailure(_ record: RecoveryRecord, error: Error) {
        let hasOriginalLibrary = record.sourceKind == .library
            && record.libraryProjectID.flatMap { library?.project($0) } != nil
        let hasOriginalFile = record.sourceKind == .file
            && record.originalFilePath.map { FileManager.default.fileExists(atPath: $0) } == true

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法读取自动恢复副本"
        alert.informativeText = "“\(record.title)”的自动恢复副本已损坏或无法读取（\(error.localizedDescription)）。原始画稿未被修改。"
        if hasOriginalLibrary || hasOriginalFile {
            alert.addButton(withTitle: "打开原画稿并清除损坏副本")
            alert.addButton(withTitle: "保留原状")
            if alert.runModal() == .alertFirstButtonReturn {
                recoveryStore.discard(record)
                if hasOriginalLibrary, let pid = record.libraryProjectID, let project = library?.project(pid) {
                    gallery?.window?.orderOut(nil)
                    openLibraryProject(project)
                } else if hasOriginalFile, let path = record.originalFilePath {
                    open(URL(fileURLWithPath: path))
                }
            }
        } else {
            alert.addButton(withTitle: "清除损坏副本")
            alert.addButton(withTitle: "取消")
            if alert.runModal() == .alertFirstButtonReturn {
                recoveryStore.discard(record)
            }
        }
    }
}
#endif
