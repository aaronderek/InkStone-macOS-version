import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

struct DecodedRaster {
    let width: Int
    let height: Int
    let pixels: Data
}

enum ImagePlacement {
    static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "tif", "tiff", "bmp", "webp", "heic",
    ]

    static let allowedContentTypes: [UTType] = [
        .png,
        .jpeg,
        .tiff,
        .bmp,
        .webP,
        .heic,
    ]

    static func isSupportedImageURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        if supportedExtensions.contains(ext) { return true }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return allowedContentTypes.contains { type.conforms(to: $0) }
    }

    static func placedSize(
        imageWidth: Int, imageHeight: Int, canvasWidth: Int, canvasHeight: Int
    ) -> (width: Int, height: Int) {
        guard imageWidth > 0, imageHeight > 0, canvasWidth > 0, canvasHeight > 0 else {
            return (0, 0)
        }
        if imageWidth <= canvasWidth && imageHeight <= canvasHeight {
            return (imageWidth, imageHeight)
        }
        let scale = min(Double(canvasWidth) / Double(imageWidth), Double(canvasHeight) / Double(imageHeight))
        let width = max(1, min(canvasWidth, Int((Double(imageWidth) * scale).rounded())))
        let height = max(1, min(canvasHeight, Int((Double(imageHeight) * scale).rounded())))
        return (width, height)
    }

    static func decodeImageForLayer(
        from url: URL, canvasWidth: Int, canvasHeight: Int, colorSpace: CanvasColorSpace
    ) throws -> DecodedRaster {
        guard canvasWidth > 0, canvasHeight > 0 else {
            throw InkError("当前画布尺寸无效。")
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let rawW = properties[kCGImagePropertyPixelWidth] as? Int,
            let rawH = properties[kCGImagePropertyPixelHeight] as? Int,
            rawW >= 1, rawH >= 1
        else {
            throw InkError("图片无法读取或格式不受支持。")
        }
        let maxDecodeEdge = min(max(rawW, rawH), max(PaintingFile.maxSize, max(canvasWidth, canvasHeight)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDecodeEdge,
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw InkError("图片解码失败。")
        }
        let target = placedSize(
            imageWidth: oriented.width,
            imageHeight: oriented.height,
            canvasWidth: canvasWidth,
            canvasHeight: canvasHeight
        )
        return try rasterize(oriented, width: target.width, height: target.height, colorSpace: colorSpace)
    }

    static func rasterize(
        _ image: CGImage, width: Int, height: Int, colorSpace: CanvasColorSpace
    ) throws -> DecodedRaster {
        guard width > 0, height > 0 else {
            throw InkError("图片尺寸无效。")
        }
        // Premultiply in the canvas color space before downscaling so translucent edges do not bleed hidden RGB.
        let sourceImage: CGImage
        if image.width != width || image.height != height {
            let premulBytes = Data(count: image.width * image.height * 4)
            var prepared: CGImage?
            var mutablePremul = premulBytes
            mutablePremul.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress,
                    let ctx = CGContext(
                        data: base,
                        width: image.width,
                        height: image.height,
                        bitsPerComponent: 8,
                        bytesPerRow: image.width * 4,
                        space: colorSpace.cgColorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )
                else { return }
                ctx.interpolationQuality = .none
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                prepared = ctx.makeImage()
            }
            sourceImage = prepared ?? image
        } else {
            sourceImage = image
        }

        var pixels = Data(count: width * height * 4)
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace.cgColorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else {
            throw InkError("图片解码失败。")
        }
        return DecodedRaster(width: width, height: height, pixels: pixels)
    }

    static func makeTiles(
        from raster: DecodedRaster, at origin: (x: Int, y: Int), canvasBounds: CGRect, gpu: GPU
    ) throws -> [TileKey: MTLTexture] {
        guard raster.width > 0, raster.height > 0,
            raster.pixels.count == raster.width * raster.height * 4
        else {
            throw InkError("图像像素尺寸无效。")
        }
        let rect = CGRect(x: origin.x, y: origin.y, width: raster.width, height: raster.height)
        let tileKeys = keys(in: rect, canvas: canvasBounds)
        guard !tileKeys.isEmpty else { return [:] }

        var tiles: [TileKey: MTLTexture] = [:]
        var padded = Data(count: tileBytes)
        try raster.pixels.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.baseAddress else { return }
            let srcRowBytes = raster.width * 4
            for key in tileKeys {
                let area = key.rect.intersection(rect).intersection(canvasBounds)
                guard !area.isNull, area.width > 0, area.height > 0 else { continue }
                let copyW = Int(area.width)
                let copyH = Int(area.height)
                let srcX = Int(area.minX) - origin.x
                let srcY = Int(area.minY) - origin.y
                let dstX = Int(area.minX - key.rect.minX)
                let dstY = Int(area.minY - key.rect.minY)

                var hasNonZero = false
                for y in 0..<copyH {
                    let rowPtr = srcBase.advanced(by: (srcY + y) * srcRowBytes + srcX * 4)
                    let words = rowPtr.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<(copyW * 4) where words[i] != 0 {
                        hasNonZero = true
                        break
                    }
                    if hasNonZero { break }
                }
                guard hasNonZero else { continue }

                let tile = try gpu.documentTile()
                let fullRegion = MTLRegionMake2D(0, 0, tileSide, tileSide)
                if copyW == tileSide && copyH == tileSide && dstX == 0 && dstY == 0 {
                    let ptr = srcBase.advanced(by: srcY * srcRowBytes + srcX * 4)
                    tile.replace(region: fullRegion, mipmapLevel: 0, withBytes: ptr, bytesPerRow: srcRowBytes)
                } else {
                    padded.withUnsafeMutableBytes { dstRaw in
                        guard let dstBase = dstRaw.baseAddress else { return }
                        memset(dstBase, 0, tileBytes)
                        for y in 0..<copyH {
                            let srcPtr = srcBase.advanced(by: (srcY + y) * srcRowBytes + srcX * 4)
                            let dstPtr = dstBase.advanced(by: ((dstY + y) * tileSide + dstX) * 4)
                            memcpy(dstPtr, srcPtr, copyW * 4)
                        }
                        tile.replace(region: fullRegion, mipmapLevel: 0, withBytes: dstBase, bytesPerRow: tileSide * 4)
                    }
                }
                tiles[key] = tile
            }
        }
        return tiles
    }
}

extension Engine {
    func insertRasterLayer(
        _ raster: DecodedRaster,
        name: String,
        at origin: (x: Int, y: Int)? = nil,
        undoLabel: String,
        allowMaskPaste: Bool = false
    ) throws {
        let resolvedOrigin = origin ?? ((doc.width - raster.width) / 2, (doc.height - raster.height) / 2)
        // Build all GPU tiles before touching the document so failures leave state intact.
        let tiles = try ImagePlacement.makeTiles(from: raster, at: resolvedOrigin, canvasBounds: doc.bounds, gpu: gpu)

        if allowMaskPaste && doc.editingMask {
            pasteIntoLayerMask(tiles)
            return
        }

        endStroke()
        if floating != nil { applyTransform() }
        let before = snapshot
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "图片" : name
        var layer = Layer(info: LayerInfo(name: resolvedName, kind: .paint))
        layer.tiles = tiles

        let parent = doc.layers[doc.active]?.info.kind == .group ? doc.active : doc.parent(of: doc.active)
        var siblings = doc.children(parent)
        let insertIndex = siblings.firstIndex(of: doc.active).map { $0 + 1 } ?? siblings.count
        siblings.insert(layer.info.id, at: insertIndex)
        doc.setChildren(siblings, of: parent)
        doc.layers[layer.info.id] = layer
        doc.active = layer.info.id
        doc.maskTarget = nil
        soloMask = false
        mask = nil

        record(before, undoLabel, cost: tiles.count * tileBytes)
        invalidate()
        onState?()
    }

    func placeImageFile(_ url: URL) throws {
        let raster = try ImagePlacement.decodeImageForLayer(
            from: url,
            canvasWidth: doc.width,
            canvasHeight: doc.height,
            colorSpace: doc.colorSpace
        )
        let stem = url.deletingPathExtension().lastPathComponent
        let layerName = stem.isEmpty ? "图片" : stem
        try insertRasterLayer(
            raster,
            name: layerName,
            at: nil,
            undoLabel: "添加图片为图层",
            allowMaskPaste: false
        )
    }
}

extension Studio {
    func placeImagePanel() {
        guard window?.isVisible == true else { return }
        let panel = NSOpenPanel()
        panel.title = "添加图片为图层"
        panel.prompt = "添加"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ImagePlacement.allowedContentTypes

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            self?.placeImageFiles(panel.urls)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    @discardableResult
    func placeImageFiles(_ urls: [URL]) -> Int {
        guard !urls.isEmpty else { return 0 }
        stage.input.endContact()
        var placed = 0
        var failedNames: [String] = []
        var firstError: Error?

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try engine.placeImageFile(url)
                placed += 1
            } catch {
                failedNames.append(url.lastPathComponent)
                if firstError == nil { firstError = error }
            }
        }

        if !failedNames.isEmpty {
            if urls.count == 1, let firstError {
                note("无法添加图片：\(firstError.localizedDescription)")
            } else {
                let list = failedNames.prefix(3).joined(separator: "、")
                let suffix = failedNames.count > 3 ? " 等 \(failedNames.count) 个文件" : ""
                note("部分图片添加失败：\(list)\(suffix)")
            }
        } else if placed > 1 {
            note("已添加 \(placed) 个图片图层")
        }
        window?.makeFirstResponder(stage.input)
        return placed
    }
}

extension CanvasInput {
    func supportedDraggedImageURLs(from info: NSDraggingInfo) -> [URL] {
        guard let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return []
        }
        return urls.filter(ImagePlacement.isSupportedImageURL)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = supportedDraggedImageURLs(from: sender)
        let active = !urls.isEmpty
        if isImageDropTarget != active {
            isImageDropTarget = active
            needsDisplay = true
        }
        return active ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if isImageDropTarget {
            isImageDropTarget = false
            needsDisplay = true
        }
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        if isImageDropTarget {
            isImageDropTarget = false
            needsDisplay = true
        }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if isImageDropTarget {
            isImageDropTarget = false
            needsDisplay = true
        }
        let urls = supportedDraggedImageURLs(from: sender)
        guard !urls.isEmpty else { return false }
        return studio.placeImageFiles(urls) > 0
    }
}
