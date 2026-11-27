import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable {
    case png, jpeg, inkstone
    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .inkstone: return "InkStone 画稿"
        }
    }
    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .inkstone: return "inkstone"
        }
    }
}

enum PaintingFile {
    static let maxSize = 8192
    private static let exportQueue = DispatchQueue(label: "studio.inkstone.file-export", qos: .userInitiated)
    static func image(_ bytes: [UInt8], _ w: Int, _ h: Int, colorSpace: CanvasColorSpace = .sRGB) -> CGImage? {
        image(Data(bytes), w, h, colorSpace: colorSpace)
    }
    static func image(_ data: Data, _ w: Int, _ h: Int, colorSpace: CanvasColorSpace) -> CGImage? {
        guard w > 0, h > 0, data.count >= w * h * 4,
            let provider = CGDataProvider(data: data as CFData)
        else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: colorSpace.cgColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    static func png(_ image: CGImage, dpi: Int = 300, to url: URL) throws {
        try exportImage(image, format: .png, dpi: dpi, to: url)
    }

    static func exportImage(
        _ image: CGImage, format: ExportFormat, quality: Double = 0.92, dpi: Int = 300, to url: URL,
        progress: Progress? = nil
    ) throws {
        if progress?.isCancelled == true { throw CocoaError(.userCancelled) }
        let resolvedDPI = max(1, dpi)
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: resolvedDPI, kCGImagePropertyDPIHeight: resolvedDPI]
        let type: UTType
        switch format {
        case .png:
            type = .png
        case .jpeg:
            type = .jpeg
            properties[kCGImageDestinationLossyCompressionQuality] = clamp(quality, 0.1, 1)
            properties[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
        case .inkstone:
            throw InkError("请使用画稿保存功能导出 InkStone 格式。")
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".inkstone-export-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let dest = CGImageDestinationCreateWithURL(temp as CFURL, type.identifier as CFString, 1, nil)
        else { throw InkError("无法创建图像文件。") }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw InkError("图像写入失败。") }
        if progress?.isCancelled == true { throw CocoaError(.userCancelled) }
        guard Darwin.rename(temp.path, url.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    static func enqueueExport(
        gpu: GPU, format: ExportFormat, quality: Double, to url: URL,
        document: @escaping () throws -> Painting, completion: @escaping (Error?) -> Void
    ) {
        let progress = Progress(parent: nil, userInfo: nil)
        progress.kind = .file
        progress.fileURL = url
        progress.isCancellable = format != .inkstone
        progress.totalUnitCount = -1
        #if os(macOS)
        progress.publish()
        #endif
        exportQueue.async {
            #if os(macOS)
            defer { progress.unpublish() }
            #endif
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                if progress.isCancelled { throw CocoaError(.userCancelled) }
                let painting = try document()
                progress.totalUnitCount = Int64(painting.height + 1)
                try exportPainting(painting, gpu: gpu, format: format, quality: quality, to: url, progress: progress)
                DispatchQueue.main.async { completion(nil) }
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    static func exportPainting(
        _ document: Painting, gpu: GPU, format: ExportFormat, quality: Double = 0.92, to url: URL,
        progress: Progress? = nil
    ) throws {
        if progress?.isCancelled == true { throw CocoaError(.userCancelled) }
        if format == .inkstone {
            gpu.sync()
            try save(document, gpu, to: url)
            if let progress { progress.completedUnitCount = progress.totalUnitCount }
            return
        }
        let renderer = Engine(gpu, width: 1, height: 1)
        renderer.replace(document)
        let image = try exportRaster(renderer, opaque: format == .jpeg, progress: progress)
        try exportImage(image, format: format, quality: quality, dpi: document.dpi, to: url, progress: progress)
        if let progress { progress.completedUnitCount = progress.totalUnitCount }
    }

    private static func flattenOnWhite(_ band: inout Data, count: Int) {
        band.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to: UInt8.self)
            for offset in stride(from: 0, to: count, by: 4) {
                let white = 255 - Int(pixels[offset + 3])
                if white == 0 { continue }
                // Source RGB is already premultiplied in the document color space.
                for channel in offset..<(offset + 3) {
                    pixels[channel] = UInt8(clamping: Int(pixels[channel]) + white)
                }
                pixels[offset + 3] = 255
            }
        }
    }

    private static func exportRaster(_ renderer: Engine, opaque: Bool, progress: Progress?) throws -> CGImage {
        let doc = renderer.doc
        let count = doc.width * doc.height * 4
        let provider: CGDataProvider?
        if count <= 2 * 1024 * 1024 {
            var pixels = Data()
            pixels.reserveCapacity(count)
            try renderer.forEachMergedBand(progress: progress) { band, length in
                if opaque { flattenOnWhite(&band, count: length) }
                pixels.append(band.prefix(length))
            }
            provider = CGDataProvider(data: pixels as CFData)
        } else {
            // ImageIO can request the entire raster from a callback provider in one allocation.
            // A read-only mapping supplies that pointer while the OS can reclaim clean pages.
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("inkstone-raster-" + UUID().uuidString)
            let fd = Darwin.open(path.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            guard Darwin.unlink(path.path) == 0 else {
                let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                try? FileManager.default.removeItem(at: path)
                throw error
            }
            try renderer.forEachMergedBand(progress: progress) { band, length in
                if opaque { flattenOnWhite(&band, count: length) }
                try file.write(contentsOf: band.prefix(length))
            }
            if progress?.isCancelled == true { throw CocoaError(.userCancelled) }
            let mapped = mmap(nil, count, PROT_READ, MAP_PRIVATE, fd, 0)
            guard let mapped, mapped != MAP_FAILED else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            _ = madvise(mapped, count, MADV_SEQUENTIAL)
            provider = CGDataProvider(dataInfo: nil, data: mapped, size: count) { _, pointer, length in
                munmap(UnsafeMutableRawPointer(mutating: pointer), length)
            }
            if provider == nil { munmap(mapped, count) }
        }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let provider, let image = CGImage(
            width: doc.width, height: doc.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: doc.width * 4,
            space: doc.colorSpace.cgColorSpace, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw InkError("无法生成导出图像。") }
        return image
    }

    static func detectColorSpace(_ cgColorSpace: CGColorSpace?) -> CanvasColorSpace {
        guard let name = cgColorSpace?.name as String? else { return .sRGB }
        if name == (CGColorSpace.displayP3 as String) || name.localizedCaseInsensitiveContains("Display P3")
            || name.localizedCaseInsensitiveContains("P3")
        {
            return .displayP3
        }
        if name == (CGColorSpace.adobeRGB1998 as String) || name.localizedCaseInsensitiveContains("Adobe RGB")
            || name.localizedCaseInsensitiveContains("AdobeRGB")
        {
            return .adobeRGB
        }
        return .sRGB
    }
    static func importImage(_ url: URL, _ gpu: GPU) throws -> Painting {
        if url.pathExtension.lowercased() == "psd" {
            return try PSDImporter.importPSD(url, gpu)
        }
        return try importCompositeImage(url, gpu)
    }
    static func importCompositeImage(
        _ url: URL, _ gpu: GPU, overrideColorSpace: CanvasColorSpace? = nil, overrideDPI: Int? = nil
    ) throws -> Painting {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
            let meta = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
            let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
            (1...maxSize).contains(w), (1...maxSize).contains(h)
        else { throw InkError("图片无法读取，或边长超过 8192 像素。") }
        // ImageIO applies JPEG/HEIC EXIF orientation before splitting into document tiles.
        let opts =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h),
            ] as CFDictionary
        guard let img = CGImageSourceCreateThumbnailAtIndex(s, 0, opts) else { throw InkError("图片解码失败。") }
        let colorSpace = overrideColorSpace ?? detectColorSpace(img.colorSpace)
        let metaDPI = (meta[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        let dpi = overrideDPI ?? metaDPI.flatMap { $0.isFinite && $0 >= 1 ? Int($0.rounded()) : nil } ?? 300
        guard
            let c = CGContext(
                data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                space: colorSpace.cgColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let ptr = c.data
        else { throw InkError("图片解码失败。") }
        let iw = img.width
        let ih = img.height
        c.draw(img, in: CGRect(x: 0, y: 0, width: iw, height: ih))
        var d = Painting.blank(iw, ih, paper: false, colorSpace: colorSpace, dpi: dpi)
        d.layers[d.active]!.info.name = url.deletingPathExtension().lastPathComponent
        struct SolidTile: Hashable {
            let rgba: UInt32
            let width: Int
            let height: Int
        }
        var solids: [SolidTile: MTLTexture] = [:]
        for key in keys(in: d.bounds, canvas: d.bounds) {
            let r = key.rect.intersection(d.bounds)
            let w = Int(r.width), h = Int(r.height)
            let first = ptr.advanced(by: (Int(r.minY) * iw + Int(r.minX)) * 4)
            let pixel = first.loadUnaligned(as: UInt32.self)
            let uniform = (0..<h).allSatisfy { y in
                let row = first.advanced(by: y * iw * 4)
                return row.loadUnaligned(as: UInt32.self) == pixel && (w == 1 || memcmp(row, row + 4, (w - 1) * 4) == 0)
            }
            let solid = SolidTile(rgba: pixel, width: w, height: h)
            if uniform {
                if pixel == 0 { continue }
                if let existing = solids[solid] {
                    d.layers[d.active]!.tiles[key] = existing
                    continue
                }
            }
            let tile = try gpu.documentTile()
            let region = MTLRegionMake2D(0, 0, tileSide, tileSide)
            if w == tileSide && h == tileSide {
                tile.replace(region: region, mipmapLevel: 0, withBytes: first, bytesPerRow: iw * 4)
            } else {
                var padded = Data(count: tileBytes)
                padded.withUnsafeMutableBytes { dest in
                    for y in 0..<h {
                        memcpy(dest.baseAddress! + y * tileSide * 4, first + y * iw * 4, w * 4)
                    }
                    tile.replace(region: region, mipmapLevel: 0, withBytes: dest.baseAddress!, bytesPerRow: tileSide * 4)
                }
            }
            d.layers[d.active]!.tiles[key] = tile
            if uniform { solids[solid] = tile }
        }
        return d
    }
}
