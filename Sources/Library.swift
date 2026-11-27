#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import CoreImage
import Metal

enum LibrarySort: String, Codable, CaseIterable {
    case modifiedDesc
    case createdDesc
    case nameAsc
    case sizeDesc

    var title: String {
        switch self {
        case .modifiedDesc: return "最近修改"
        case .createdDesc: return "创建时间"
        case .nameAsc: return "名称 A–Z"
        case .sizeDesc: return "画布尺寸"
        }
    }
}

struct LibraryProject: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var fileName: String
    var thumbFileName: String
    var width: Int
    var height: Int
    var dpi: Int
    var colorSpace: CanvasColorSpace
    var createdAt: Date
    var modifiedAt: Date
    var stackID: UUID?
    var isLocked: Bool
    var fileSizeBytes: Int64
}

struct LibraryStack: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var modifiedAt: Date
}

enum GalleryItem {
    case project(LibraryProject)
    case stack(LibraryStack, [LibraryProject])
}

private struct LibraryIndex: Codable {
    var version: Int = 1
    var sort: LibrarySort = .modifiedDesc
    var projects: [LibraryProject] = []
    var stacks: [LibraryStack] = []
}

final class ProjectLibrary {
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Inkstone/Library", isDirectory: true)
    }

    let directory: URL
    let projectsDir: URL
    let thumbsDir: URL
    let vault: VaultManager

    private(set) var sort: LibrarySort = .modifiedDesc
    private(set) var projects: [LibraryProject] = []
    private(set) var stacks: [LibraryStack] = []
    var onChange: (() -> Void)?

    private let indexURL: URL
    private let thumbCache = NSCache<NSUUID, PlatformImage>()
    private let lockedThumbCache = NSCache<NSUUID, PlatformImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    init(directory: URL = ProjectLibrary.defaultDirectory) {
        self.directory = directory
        self.projectsDir = directory.appendingPathComponent("Projects", isDirectory: true)
        self.thumbsDir = directory.appendingPathComponent("Thumbnails", isDirectory: true)
        self.indexURL = directory.appendingPathComponent("library.json")
        self.vault = VaultManager(directory: directory)

        thumbCache.totalCostLimit = 24 * 1024 * 1024
        lockedThumbCache.totalCostLimit = 12 * 1024 * 1024
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbsDir, withIntermediateDirectories: true)

        var indexReadable = !fm.fileExists(atPath: indexURL.path)
        if let data = try? Data(contentsOf: indexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let index = try? decoder.decode(LibraryIndex.self, from: data) {
                indexReadable = true
                self.sort = index.sort
                self.stacks = index.stacks
                let stackIDs = Set(index.stacks.map(\.id))
                self.projects = index.projects.map { project in
                    var copy = project
                    if let sid = copy.stackID, !stackIDs.contains(sid) {
                        copy.stackID = nil
                    }
                    return copy
                }
            }
        }
        if indexReadable { recoverPendingProjects() }
    }

    func projectURL(for id: UUID) -> URL {
        if let name = project(id)?.fileName {
            return projectsDir.appendingPathComponent(name)
        }
        return projectsDir.appendingPathComponent("\(id.uuidString).inkstone")
    }

    func thumbURL(for id: UUID) -> URL {
        if let name = project(id)?.thumbFileName {
            return thumbsDir.appendingPathComponent(name)
        }
        return thumbsDir.appendingPathComponent("\(id.uuidString).png")
    }

    func thumbnail(for id: UUID) -> PlatformImage? {
        if let cached = thumbCache.object(forKey: id as NSUUID) {
            return cached
        }
        let url = thumbURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        #if os(macOS)
        guard let image = NSImage(contentsOf: url) else { return nil }
        thumbCache.setObject(image, forKey: id as NSUUID, cost: Int(image.size.width * image.size.height) * 4)
        return image
        #elseif canImport(UIKit)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let pxW = image.size.width * image.scale
        let pxH = image.size.height * image.scale
        thumbCache.setObject(image, forKey: id as NSUUID, cost: Int(pxW * pxH) * 4)
        return image
        #endif
    }

    func lockedThumbnail(for id: UUID) -> PlatformImage? {
        if let cached = lockedThumbCache.object(forKey: id as NSUUID) {
            return cached
        }
        guard let base = thumbnail(for: id) else { return nil }
        #if os(macOS)
        var rect = CGRect(origin: .zero, size: base.size)
        guard let cgBase = base.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return base
        }
        #elseif canImport(UIKit)
        guard let cgBase = base.cgImage else {
            return base
        }
        #endif
        let ciInput = CIImage(cgImage: cgBase)
        let extent = ciInput.extent
        let radius = max(12.0, min(extent.width, extent.height) * 0.08)
        let blurred = ciInput
            .clampedToExtent()
            .applyingGaussianBlur(sigma: radius)
            .cropped(to: extent)
        guard let cgOut = ciContext.createCGImage(blurred, from: extent) else {
            return base
        }
        #if os(macOS)
        let result = NSImage(cgImage: cgOut, size: base.size)
        #elseif canImport(UIKit)
        let result = UIImage(cgImage: cgOut, scale: base.scale, orientation: base.imageOrientation)
        #endif
        lockedThumbCache.setObject(result, forKey: id as NSUUID, cost: cgOut.width * cgOut.height * 4)
        return result
    }

    func createProject(title: String, painting: Painting, gpu: GPU, stackID: UUID? = nil) throws -> LibraryProject {
        let id = UUID()
        let fileName = "\(id.uuidString).inkstone"
        let thumbFileName = "\(id.uuidString).png"
        let fileURL = projectsDir.appendingPathComponent(fileName)
        let thumbFileURL = thumbsDir.appendingPathComponent(thumbFileName)

        let now = Date()
        let resolvedStackID = stackID.flatMap { stack($0) != nil ? $0 : nil }
        let cleanTitle = sanitizeTitle(title, fallback: "未命名画稿")
        let entry = LibraryProject(
            id: id,
            title: cleanTitle,
            fileName: fileName,
            thumbFileName: thumbFileName,
            width: painting.width,
            height: painting.height,
            dpi: painting.dpi,
            colorSpace: painting.colorSpace,
            createdAt: now,
            modifiedAt: now,
            stackID: resolvedStackID,
            isLocked: false,
            fileSizeBytes: 0
        )
        return try addProject(entry) {
            try Self.writePainting(painting, gpu: gpu, to: fileURL, thumbnail: thumbFileURL)
        }
    }

    func importFile(_ url: URL, gpu: GPU, stackID: UUID? = nil) throws -> LibraryProject {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let painting: Painting
        if url.pathExtension.lowercased() == "inkstone" {
            painting = try PaintingFile.load(url, gpu)
        } else {
            painting = try PaintingFile.importImage(url, gpu)
        }
        let title = sanitizeTitle(url.deletingPathExtension().lastPathComponent, fallback: "导入画稿")
        return try createProject(title: title, painting: painting, gpu: gpu, stackID: stackID)
    }

    static func writePainting(_ painting: Painting, gpu: GPU, to url: URL, thumbnail: URL) throws {
        try PaintingFile.save(painting, gpu, to: url)
        writePreview(painting, gpu: gpu, to: thumbnail)
    }

    static func writePreview(_ painting: Painting, gpu: GPU, to thumbnail: URL) {
        let renderer = Engine(gpu)
        renderer.replace(painting)
        do {
            let image = try renderer.documentPreview()
            try PaintingFile.png(image, dpi: 72, to: thumbnail)
        } catch {
            // This is a rebuildable cover. The saved painting remains valid if the cover cannot be written.
            if (try? thumbnail.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? FileManager.default.removeItem(at: thumbnail)
            }
        }
    }

    func saveProject(id: UUID, painting: Painting, gpu: GPU) throws {
        guard project(id) != nil else { throw InkError("在作品库中找不到该画稿。") }
        try Self.writePainting(painting, gpu: gpu, to: projectURL(for: id), thumbnail: thumbURL(for: id))
        try finishSave(id: id, painting: painting)
    }

    func finishSave(id: UUID, painting: Painting) throws {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { throw InkError("在作品库中找不到该画稿。") }
        let oldProject = projects[idx]
        let oldStacks = stacks
        let fileURL = projectURL(for: id)
        thumbCache.removeObject(forKey: id as NSUUID)
        lockedThumbCache.removeObject(forKey: id as NSUUID)
        let now = Date()
        projects[idx].width = painting.width
        projects[idx].height = painting.height
        projects[idx].dpi = painting.dpi
        projects[idx].colorSpace = painting.colorSpace
        projects[idx].modifiedAt = now
        projects[idx].fileSizeBytes = fileSize(at: fileURL)
        if let sid = projects[idx].stackID {
            touchStack(sid, at: now)
        }
        do { try writeIndex() } catch {
            projects[idx] = oldProject
            stacks = oldStacks
            throw error
        }
        onChange?()
    }

    func loadPainting(id: UUID, gpu: GPU) throws -> Painting {
        guard project(id) != nil else {
            throw InkError("在作品库中找不到该画稿。")
        }
        return try PaintingFile.load(projectURL(for: id), gpu)
    }

    func duplicateProject(id: UUID) throws -> LibraryProject {
        guard let src = project(id) else {
            throw InkError("找不到要复制的画稿。")
        }
        let newID = UUID()
        let newFileName = "\(newID.uuidString).inkstone"
        let newThumbName = "\(newID.uuidString).png"
        let dstFileURL = projectsDir.appendingPathComponent(newFileName)
        let dstThumbURL = thumbsDir.appendingPathComponent(newThumbName)

        let now = Date()
        let copy = LibraryProject(
            id: newID,
            title: "\(src.title) 副本",
            fileName: newFileName,
            thumbFileName: newThumbName,
            width: src.width,
            height: src.height,
            dpi: src.dpi,
            colorSpace: src.colorSpace,
            createdAt: now,
            modifiedAt: now,
            stackID: src.stackID,
            isLocked: src.isLocked,
            fileSizeBytes: 0
        )
        return try addProject(copy) {
            let fm = FileManager.default
            let staging = dstFileURL.appendingPathExtension("copying")
            defer { try? fm.removeItem(at: staging) }
            try fm.copyItem(at: projectURL(for: id), to: staging)
            try fm.moveItem(at: staging, to: dstFileURL)
            if FileManager.default.fileExists(atPath: thumbURL(for: id).path) {
                try? fm.copyItem(at: thumbURL(for: id), to: dstThumbURL)
            }
        }
    }

    func renameProject(id: UUID, title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InkError("请输入作品名称。") }
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { throw InkError("找不到此作品。") }
        let previousProjects = projects
        let previousStacks = stacks
        let now = Date()
        projects[idx].title = trimmed
        projects[idx].modifiedAt = now
        if let sid = projects[idx].stackID {
            touchStack(sid, at: now)
        }
        do {
            try writeIndex()
        } catch {
            projects = previousProjects
            stacks = previousStacks
            throw error
        }
        onChange?()
    }

    func deleteProject(id: UUID) {
        let fileURL = projectURL(for: id)
        let thumbFileURL = thumbURL(for: id)
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: thumbFileURL)
        thumbCache.removeObject(forKey: id as NSUUID)
        lockedThumbCache.removeObject(forKey: id as NSUUID)

        if let idx = projects.firstIndex(where: { $0.id == id }) {
            let sid = projects[idx].stackID
            projects.remove(at: idx)
            if let sid {
                touchStack(sid, at: Date())
            }
            saveIndex()
            onChange?()
        }
    }

    func setLocked(id: UUID, locked: Bool) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].isLocked = locked
        saveIndex()
        onChange?()
    }

    func setSort(_ sort: LibrarySort) {
        guard self.sort != sort else { return }
        self.sort = sort
        saveIndex()
        onChange?()
    }

    func createStack(title: String, projectIDs: [UUID]) -> LibraryStack {
        let now = Date()
        let newStack = LibraryStack(
            id: UUID(),
            title: sanitizeTitle(title, fallback: "新建叠放组"),
            createdAt: now,
            modifiedAt: now
        )
        stacks.append(newStack)
        let idSet = Set(projectIDs)
        for i in projects.indices where idSet.contains(projects[i].id) {
            projects[i].stackID = newStack.id
        }
        saveIndex()
        onChange?()
        return newStack
    }

    func addToStack(projectID: UUID, stackID: UUID) {
        guard stack(stackID) != nil, let idx = projects.firstIndex(where: { $0.id == projectID }) else { return }
        projects[idx].stackID = stackID
        touchStack(stackID, at: Date())
        saveIndex()
        onChange?()
    }

    func removeFromStack(projectID: UUID) {
        guard let idx = projects.firstIndex(where: { $0.id == projectID }), let sid = projects[idx].stackID else { return }
        projects[idx].stackID = nil
        touchStack(sid, at: Date())
        saveIndex()
        onChange?()
    }

    func renameStack(id: UUID, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = stacks.firstIndex(where: { $0.id == id }) else { return }
        stacks[idx].title = trimmed
        stacks[idx].modifiedAt = Date()
        saveIndex()
        onChange?()
    }

    func ungroupStack(id: UUID) {
        guard let stackIdx = stacks.firstIndex(where: { $0.id == id }) else { return }
        for i in projects.indices where projects[i].stackID == id {
            projects[i].stackID = nil
        }
        stacks.remove(at: stackIdx)
        saveIndex()
        onChange?()
    }

    func deleteStack(id: UUID, deleteProjects: Bool) {
        guard let stackIdx = stacks.firstIndex(where: { $0.id == id }) else { return }
        if deleteProjects {
            let memberIDs = projects.filter { $0.stackID == id }.map(\.id)
            for pid in memberIDs {
                try? FileManager.default.removeItem(at: projectURL(for: pid))
                try? FileManager.default.removeItem(at: thumbURL(for: pid))
                thumbCache.removeObject(forKey: pid as NSUUID)
                lockedThumbCache.removeObject(forKey: pid as NSUUID)
            }
            projects.removeAll { $0.stackID == id }
        } else {
            for i in projects.indices where projects[i].stackID == id {
                projects[i].stackID = nil
            }
        }
        stacks.remove(at: stackIdx)
        saveIndex()
        onChange?()
    }

    func project(_ id: UUID) -> LibraryProject? {
        projects.first { $0.id == id }
    }

    func stack(_ id: UUID) -> LibraryStack? {
        stacks.first { $0.id == id }
    }

    func sortedTopLevelItems(search: String = "", lockedOnly: Bool = false) -> [GalleryItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var items: [GalleryItem] = []

        for project in projects where project.stackID == nil {
            if lockedOnly && !project.isLocked { continue }
            if !query.isEmpty && !project.title.lowercased().contains(query) { continue }
            items.append(.project(project))
        }

        for stack in stacks {
            var children = projects.filter { $0.stackID == stack.id }
            if lockedOnly {
                children = children.filter(\.isLocked)
            }
            if !query.isEmpty && !stack.title.lowercased().contains(query) {
                children = children.filter { $0.title.lowercased().contains(query) }
            }
            if (lockedOnly || !query.isEmpty) && children.isEmpty {
                continue
            }
            let sortedChildren = sortProjects(children)
            items.append(.stack(stack, sortedChildren))
        }

        return items.sorted { compareGalleryItems($0, $1) }
    }

    func sortedProjects(inStack stackID: UUID, search: String = "") -> [LibraryProject] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = projects.filter { project in
            guard project.stackID == stackID else { return false }
            if !query.isEmpty {
                return project.title.lowercased().contains(query)
            }
            return true
        }
        return sortProjects(filtered)
    }

    // MARK: - Private Helpers

    // Keep the title, stack and lock state recoverable between the document and index commits.
    private func addProject(_ entry: LibraryProject, writeFiles: () throws -> Void) throws -> LibraryProject {
        let receipt = projectsDir.appendingPathComponent(entry.id.uuidString + ".pending")
        try JSONEncoder().encode(entry).write(to: receipt, options: .atomic)
        do { try writeFiles() } catch {
            let fm = FileManager.default
            try? fm.removeItem(at: projectsDir.appendingPathComponent(entry.fileName))
            try? fm.removeItem(at: thumbsDir.appendingPathComponent(entry.thumbFileName))
            try? fm.removeItem(at: receipt)
            throw error
        }
        var saved = entry
        saved.fileSizeBytes = fileSize(at: projectsDir.appendingPathComponent(entry.fileName))
        let oldStacks = stacks
        projects.append(saved)
        if let sid = saved.stackID { touchStack(sid, at: saved.modifiedAt) }
        do { try writeIndex() } catch {
            projects.removeLast()
            stacks = oldStacks
            throw error
        }
        try? FileManager.default.removeItem(at: receipt)
        onChange?()
        return saved
    }

    private func recoverPendingProjects() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: nil) else { return }
        var receipts: [URL] = []
        var recovered: [LibraryProject] = []
        for file in files where file.pathExtension == "pending" {
            guard let data = try? Data(contentsOf: file),
                  var entry = try? JSONDecoder().decode(LibraryProject.self, from: data),
                  file.deletingPathExtension().lastPathComponent == entry.id.uuidString,
                  entry.fileName == entry.id.uuidString + ".inkstone",
                  entry.thumbFileName == entry.id.uuidString + ".png"
            else { continue }
            receipts.append(file)
            let url = projectsDir.appendingPathComponent(entry.fileName)
            try? fm.removeItem(at: url.appendingPathExtension("copying"))
            guard project(entry.id) == nil, fm.fileExists(atPath: url.path) else { continue }
            if let sid = entry.stackID, stack(sid) == nil { entry.stackID = nil }
            entry.fileSizeBytes = fileSize(at: url)
            recovered.append(entry)
        }
        if !recovered.isEmpty {
            projects.append(contentsOf: recovered)
            do { try writeIndex() } catch { return }
        }
        for file in receipts { try? fm.removeItem(at: file) }
    }

    func discardThumbnailCaches() {
        thumbCache.removeAllObjects()
        lockedThumbCache.removeAllObjects()
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func sanitizeTitle(_ title: String, fallback: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func touchStack(_ id: UUID, at date: Date) {
        if let idx = stacks.firstIndex(where: { $0.id == id }) {
            stacks[idx].modifiedAt = date
        }
    }

    private func saveIndex() {
        try? writeIndex()
    }

    private func writeIndex() throws {
        let index = LibraryIndex(version: 1, sort: sort, projects: projects, stacks: stacks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(index).write(to: indexURL, options: .atomic)
    }

    private func sortProjects(_ list: [LibraryProject]) -> [LibraryProject] {
        list.sorted { compareProjects($0, $1) }
    }

    private func compareProjects(_ lhs: LibraryProject, _ rhs: LibraryProject) -> Bool {
        switch sort {
        case .modifiedDesc:
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
        case .createdDesc:
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        case .nameAsc:
            let cmp = lhs.title.localizedStandardCompare(rhs.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
        case .sizeDesc:
            let la = Int64(lhs.width) * Int64(lhs.height)
            let ra = Int64(rhs.width) * Int64(rhs.height)
            if la != ra { return la > ra }
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private func compareGalleryItems(_ lhs: GalleryItem, _ rhs: GalleryItem) -> Bool {
        switch sort {
        case .modifiedDesc:
            let lm = modifiedDate(of: lhs), rm = modifiedDate(of: rhs)
            if lm != rm { return lm > rm }
        case .createdDesc:
            let lc = createdDate(of: lhs), rc = createdDate(of: rhs)
            if lc != rc { return lc > rc }
        case .nameAsc:
            let cmp = title(of: lhs).localizedStandardCompare(title(of: rhs))
            if cmp != .orderedSame { return cmp == .orderedAscending }
        case .sizeDesc:
            let la = area(of: lhs), ra = area(of: rhs)
            if la != ra { return la > ra }
            let lm = modifiedDate(of: lhs), rm = modifiedDate(of: rhs)
            if lm != rm { return lm > rm }
        }
        return identifier(of: lhs).uuidString < identifier(of: rhs).uuidString
    }

    private func modifiedDate(of item: GalleryItem) -> Date {
        switch item {
        case .project(let p): return p.modifiedAt
        case .stack(let s, let children):
            return children.map(\.modifiedAt).max().map { max($0, s.modifiedAt) } ?? s.modifiedAt
        }
    }

    private func createdDate(of item: GalleryItem) -> Date {
        switch item {
        case .project(let p): return p.createdAt
        case .stack(let s, _): return s.createdAt
        }
    }

    private func title(of item: GalleryItem) -> String {
        switch item {
        case .project(let p): return p.title
        case .stack(let s, _): return s.title
        }
    }

    private func area(of item: GalleryItem) -> Int64 {
        switch item {
        case .project(let p): return Int64(p.width) * Int64(p.height)
        case .stack(_, let children): return children.map { Int64($0.width) * Int64($0.height) }.max() ?? 0
        }
    }

    private func identifier(of item: GalleryItem) -> UUID {
        switch item {
        case .project(let p): return p.id
        case .stack(let s, _): return s.id
        }
    }
}
