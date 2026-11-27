import CoreGraphics
import Foundation
import ImageIO
import Metal

enum PSDImporter {
    private struct BinaryReader {
        let data: Data
        var offset = 0

        init(data: Data) {
            self.data = data.startIndex == 0 ? data : Data(data)
        }

        var remaining: Int { data.count - offset }

        mutating func seek(to newOffset: Int) throws {
            guard newOffset >= 0, newOffset <= data.count else { throw InkError("PSD 数据偏移越界。") }
            offset = newOffset
        }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, offset + count <= data.count else { throw InkError("PSD 数据长度不足。") }
            offset += count
        }

        mutating func readBytes(_ count: Int) throws -> Data {
            guard count >= 0, offset + count <= data.count else { throw InkError("PSD 数据意外结束。") }
            let slice = data[offset..<(offset + count)]
            offset += count
            return Data(slice)
        }

        mutating func readASCII(_ count: Int) throws -> String {
            let bytes = try readBytes(count)
            return String(bytes: bytes, encoding: .ascii) ?? ""
        }

        mutating func readUInt8() throws -> UInt8 {
            guard offset + 1 <= data.count else { throw InkError("PSD 数据意外结束。") }
            let value = data[offset]
            offset += 1
            return value
        }

        mutating func readUInt16() throws -> UInt16 {
            guard offset + 2 <= data.count else { throw InkError("PSD 数据意外结束。") }
            let b0 = UInt16(data[offset])
            let b1 = UInt16(data[offset + 1])
            offset += 2
            return (b0 << 8) | b1
        }

        mutating func readInt16() throws -> Int16 {
            Int16(bitPattern: try readUInt16())
        }

        mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= data.count else { throw InkError("PSD 数据意外结束。") }
            let b0 = UInt32(data[offset])
            let b1 = UInt32(data[offset + 1])
            let b2 = UInt32(data[offset + 2])
            let b3 = UInt32(data[offset + 3])
            offset += 4
            return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
        }

        mutating func readInt32() throws -> Int32 {
            Int32(bitPattern: try readUInt32())
        }

        func peekASCII(at pos: Int, count: Int) -> String? {
            guard pos >= 0, count >= 0, pos + count <= data.count else { return nil }
            return String(bytes: data[pos..<(pos + count)], encoding: .ascii)
        }
    }

    private struct ChannelMeta {
        let id: Int16
        let length: UInt32
        var compression: UInt16 = 0
        var payloadStart = 0
    }

    private struct MaskRect {
        let top: Int
        let left: Int
        let bottom: Int
        let right: Int
        let defaultColor: UInt8
        let flags: UInt8

        var width: Int { max(0, right - left) }
        var height: Int { max(0, bottom - top) }
        var isDisabled: Bool { (flags & 2) != 0 }
        var isInverted: Bool { (flags & 4) != 0 }
    }

    private struct LayerRecord {
        let top: Int
        let left: Int
        let bottom: Int
        let right: Int
        var channels: [ChannelMeta]
        let blend: Blend
        let opacity: Float
        let clipped: Bool
        let alphaLock: Bool
        let visible: Bool
        let name: String
        let mask: MaskRect?
        let sectionDivider: Int?  // 1 or 2 = folder header, 3 = bounding divider </Layer group>

        var width: Int { max(0, right - left) }
        var height: Int { max(0, bottom - top) }
    }

    private enum ParseOutcome {
        case painting(Painting)
        case fallback(colorSpace: CanvasColorSpace, dpi: Int)
    }

    static func importPSD(_ url: URL, _ gpu: GPU) throws -> Painting {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw InkError("无法读取 PSD 文件。")
        }

        let outcome = try parsePSD(data, gpu)
        switch outcome {
        case let .fallback(colorSpace, dpi):
            return try PaintingFile.importCompositeImage(
                url, gpu, overrideColorSpace: colorSpace, overrideDPI: dpi)
        case .painting(let document):
            return document
        }
    }

    private static func parsePSD(_ data: Data, _ gpu: GPU) throws -> ParseOutcome {
        var r = BinaryReader(data: data)
        guard r.remaining >= 26 else { throw InkError("PSD 文件头不完整。") }
        let sig = try r.readASCII(4)
        let version = try r.readUInt16()
        guard sig == "8BPS", version == 1 else { throw InkError("仅支持标准 PSD v1 格式。") }
        try r.skip(6)  // reserved
        let _ = try r.readUInt16()  // channels
        let height = Int(try r.readUInt32())
        let width = Int(try r.readUInt32())
        let depth = Int(try r.readUInt16())
        let colorMode = Int(try r.readUInt16())
        guard (1...PaintingFile.maxSize).contains(width), (1...PaintingFile.maxSize).contains(height) else {
            throw InkError("PSD 画布尺寸超出支持范围（最大 8192 像素）。")
        }

        // Color Mode Data section
        let colorModeLen = Int(try r.readUInt32())
        try r.skip(colorModeLen)

        // Image Resources section
        var dpi = 300
        var colorSpace: CanvasColorSpace = .sRGB
        let resourcesLen = Int(try r.readUInt32())
        let resourcesEnd = r.offset + resourcesLen
        guard resourcesEnd <= data.count else { throw InkError("PSD 图像资源区损坏。") }
        while r.offset + 12 <= resourcesEnd {
            let resSig = try r.readASCII(4)
            guard resSig == "8BIM" else { break }
            let resID = try r.readUInt16()
            let pascalLen = Int(try r.readUInt8())
            let namePad = ((1 + pascalLen) % 2 == 0) ? 0 : 1
            try r.skip(pascalLen + namePad)
            guard r.offset + 4 <= resourcesEnd else { break }
            let resSize = Int(try r.readUInt32())
            guard r.offset + resSize <= resourcesEnd else { break }
            let end = r.offset + resSize
            if resID == 1005, resSize >= 6 {
                var rr = r
                let hResFixed = try rr.readUInt32()
                let hResUnit = try rr.readInt16()
                let hRes = Double(hResFixed) / 65536.0
                let rawDPI = hResUnit == 2 ? hRes * 2.54 : hRes
                if rawDPI.isFinite, rawDPI >= 1 {
                    dpi = clamp(Int(rawDPI.rounded()), 1, 2400)
                }
            } else if resID == 1039, resSize > 0 {
                colorSpace = detectICCColorSpace(try r.readBytes(resSize))
            }
            try r.seek(to: end)
            if resSize % 2 != 0 && r.offset < resourcesEnd { try r.skip(1) }
        }
        try r.seek(to: resourcesEnd)

        // Layer and Mask Information section
        guard r.remaining >= 4 else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
        let layerMaskSectionLen = Int(try r.readUInt32())
        guard layerMaskSectionLen > 0, r.offset + layerMaskSectionLen <= data.count else {
            return .fallback(colorSpace: colorSpace, dpi: dpi)
        }
        let layerMaskEnd = r.offset + layerMaskSectionLen

        guard r.offset + 4 <= layerMaskEnd else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
        let layerInfoLen = Int(try r.readUInt32())
        guard layerInfoLen > 0, r.offset + layerInfoLen <= layerMaskEnd else {
            return .fallback(colorSpace: colorSpace, dpi: dpi)
        }
        let layerInfoEnd = r.offset + layerInfoLen

        guard r.offset + 2 <= layerInfoEnd else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
        let rawLayerCount = try r.readInt16()
        let layerCount = abs(Int(rawLayerCount))
        guard layerCount > 0, layerCount <= 4096, depth == 8, (colorMode == 1 || colorMode == 3) else {
            return .fallback(colorSpace: colorSpace, dpi: dpi)
        }

        var records: [LayerRecord] = []
        records.reserveCapacity(layerCount)

        for i in 0..<layerCount {
            guard r.offset + 18 <= layerInfoEnd else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
            let top = Int(try r.readInt32())
            let left = Int(try r.readInt32())
            let bottom = Int(try r.readInt32())
            let right = Int(try r.readInt32())
            let numChannels = Int(try r.readUInt16())
            guard numChannels <= 64, r.offset + numChannels * 6 + 16 <= layerInfoEnd else {
                return .fallback(colorSpace: colorSpace, dpi: dpi)
            }

            var channels: [ChannelMeta] = []
            channels.reserveCapacity(numChannels)
            for _ in 0..<numChannels {
                let cid = try r.readInt16()
                let clen = try r.readUInt32()
                channels.append(ChannelMeta(id: cid, length: clen))
            }

            let blendSig = try r.readASCII(4)
            guard blendSig == "8BIM" else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
            let blendKey = try r.readASCII(4)
            let opByte = try r.readUInt8()
            let clipByte = try r.readUInt8()
            let flags = try r.readUInt8()
            _ = try r.readUInt8()  // filler

            let extraLen = Int(try r.readUInt32())
            let extraEnd = r.offset + extraLen
            guard extraEnd <= layerInfoEnd else { return .fallback(colorSpace: colorSpace, dpi: dpi) }

            // 1. Layer mask / adjustment layer data
            var maskRect: MaskRect?
            if r.offset + 4 <= extraEnd {
                let maskLen = Int(try r.readUInt32())
                let maskEnd = min(extraEnd, r.offset + maskLen)
                if maskLen >= 18, r.offset + 18 <= maskEnd {
                    let mTop = Int(try r.readInt32())
                    let mLeft = Int(try r.readInt32())
                    let mBottom = Int(try r.readInt32())
                    let mRight = Int(try r.readInt32())
                    let defaultColor = try r.readUInt8()
                    let maskFlags = try r.readUInt8()
                    maskRect = MaskRect(
                        top: mTop, left: mLeft, bottom: mBottom, right: mRight,
                        defaultColor: defaultColor, flags: maskFlags)
                }
                try r.seek(to: maskEnd)
            }

            // 2. Layer blending ranges
            if r.offset + 4 <= extraEnd {
                let rangesLen = Int(try r.readUInt32())
                let rangesEnd = min(extraEnd, r.offset + rangesLen)
                try r.seek(to: rangesEnd)
            }

            // 3. Layer name (Pascal string padded to 4-byte boundary)
            var name = "图层 \(i + 1)"
            if r.offset < extraEnd {
                let pascalLen = Int(try r.readUInt8())
                let readable = min(pascalLen, extraEnd - r.offset)
                let nameBytes = try r.readBytes(readable)
                if let decoded = String(data: nameBytes, encoding: .macOSRoman)
                    ?? String(data: nameBytes, encoding: .utf8),
                    !decoded.isEmpty
                {
                    name = decoded
                }
                let pad = (4 - ((1 + pascalLen) % 4)) % 4
                let paddedOffset = min(extraEnd, r.offset + pad)
                try r.seek(to: paddedOffset)
            }

            // 4. Additional Layer Information blocks
            var sectionDivider: Int?
            while r.offset + 12 <= extraEnd {
                let blockSig = try r.readASCII(4)
                guard blockSig == "8BIM" || blockSig == "8B64" else { break }
                let key = try r.readASCII(4)
                let blockLen = Int(try r.readUInt32())
                let blockDataStart = r.offset
                let blockDataEnd = blockDataStart + blockLen
                guard blockDataEnd <= extraEnd else { break }

                if key == "luni", blockLen >= 4 {
                    var lr = r
                    let charCount = Int(try lr.readUInt32())
                    if charCount >= 0, 4 + charCount * 2 <= blockLen {
                        var units: [UInt16] = []
                        units.reserveCapacity(charCount)
                        for _ in 0..<charCount {
                            units.append(try lr.readUInt16())
                        }
                        while units.last == 0 { units.removeLast() }
                        let unicodeName = String(utf16CodeUnits: units, count: units.count)
                        if !unicodeName.isEmpty { name = unicodeName }
                    }
                } else if (key == "lsct" || key == "lsdk"), blockLen >= 4 {
                    var sr = r
                    sectionDivider = Int(try sr.readUInt32())
                }

                let evenEnd = blockDataStart + ((blockLen + 1) & ~1)
                let quadEnd = blockDataStart + ((blockLen + 3) & ~3)
                if evenEnd <= extraEnd,
                    let nextSig = r.peekASCII(at: evenEnd, count: 4),
                    nextSig == "8BIM" || nextSig == "8B64"
                {
                    try r.seek(to: evenEnd)
                } else if quadEnd <= extraEnd,
                    let nextSig = r.peekASCII(at: quadEnd, count: 4),
                    nextSig == "8BIM" || nextSig == "8B64"
                {
                    try r.seek(to: quadEnd)
                } else {
                    try r.seek(to: min(extraEnd, evenEnd))
                }
            }
            try r.seek(to: extraEnd)

            records.append(
                LayerRecord(
                    top: top, left: left, bottom: bottom, right: right,
                    channels: channels,
                    blend: mapBlend(blendKey),
                    opacity: Float(opByte) / 255.0,
                    clipped: clipByte != 0,
                    alphaLock: (flags & 1) != 0,
                    visible: (flags & 2) == 0,
                    name: name,
                    mask: maskRect,
                    sectionDivider: sectionDivider
                ))
        }

        // Resolve codec support before allocating any textures. A late ZIP channel still uses
        // the document's merged image without decoding the preceding layers first.
        for i in records.indices {
            for j in records[i].channels.indices {
                let channel = records[i].channels[j]
                let end = r.offset + Int(channel.length)
                guard end <= layerInfoEnd else { throw InkError("PSD 图层通道数据不完整。") }
                let mask = channel.id == -2 ? records[i].mask : nil
                let hasPixels = (mask?.width ?? records[i].width) > 0 && (mask?.height ?? records[i].height) > 0
                if hasPixels {
                    guard channel.length >= 2 else { throw InkError("PSD 图层通道缺少压缩信息。") }
                    let compression = try r.readUInt16()
                    guard compression <= 1 else { return .fallback(colorSpace: colorSpace, dpi: dpi) }
                    records[i].channels[j].compression = compression
                    records[i].channels[j].payloadStart = r.offset
                }
                try r.seek(to: end)
            }
        }
        if let document = try buildPainting(width: width, height: height, colorSpace: colorSpace, dpi: dpi,
                                            records: records, data: data, gpu: gpu) {
            return .painting(document)
        }
        return .fallback(colorSpace: colorSpace, dpi: dpi)
    }

    // Offsets refer to the original mapped file. Only rows intersecting the canvas need an index.
    private struct ChannelPlane {
        enum Storage {
            case raw(start: Int, rowBytes: Int)
            case packBits(firstRow: Int, offsets: [Int])
        }
        let left: Int, top: Int, width: Int, height: Int
        let storage: Storage

        func stripe(_ file: UnsafeBufferPointer<UInt8>, x: Range<Int>, y: Range<Int>,
                    background: UInt8 = 0) throws -> [UInt8] {
            // x is clipped to the canvas and y to one tile-high stripe.
            var bytes = [UInt8](repeating: background, count: x.count * y.count)
            let x0 = max(left, x.lowerBound), x1 = min(left + width, x.upperBound)
            let y0 = max(top, y.lowerBound), y1 = min(top + height, y.upperBound)
            guard x0 < x1, y0 < y1 else { return bytes }
            let columns = (x0 - left)..<(x1 - left)
            try bytes.withUnsafeMutableBufferPointer { output in
                for docY in y0..<y1 {
                    let dst = output.baseAddress!.advanced(by: (docY - y.lowerBound) * x.count + x0 - x.lowerBound)
                    switch storage {
                    case .raw(let start, let rowBytes):
                        let row = start + (docY - top) * rowBytes
                        dst.update(from: file.baseAddress!.advanced(by: row + columns.lowerBound), count: columns.count)
                    case .packBits(let firstRow, let offsets):
                        let index = docY - firstRow
                        try Self.unpackRow(file, encoded: offsets[index]..<offsets[index + 1],
                                           width: width, columns: columns, into: dst)
                    }
                }
            }
            return bytes
        }

        private static func unpackRow(_ file: UnsafeBufferPointer<UInt8>, encoded: Range<Int>, width: Int,
                                      columns: Range<Int>, into dst: UnsafeMutablePointer<UInt8>) throws {
            var src = encoded.lowerBound, x = 0
            while src < encoded.upperBound, x < width {
                let header = Int(Int8(bitPattern: file[src]))
                src += 1
                if header == -128 { continue }
                let literal = header >= 0
                let count = literal ? header + 1 : 1 - header
                let consumed = literal ? count : 1
                // Some writers include the alignment byte in the last run of an odd-width row.
                guard consumed <= encoded.upperBound - src, count <= width + (width & 1) - x else {
                    throw InkError("PSD 图层的 RLE 行长度无效。")
                }
                let lo = max(x, columns.lowerBound), hi = min(x + count, columns.upperBound)
                if hi > lo {
                    let start = dst.advanced(by: lo - columns.lowerBound)
                    if literal {
                        start.update(from: file.baseAddress!.advanced(by: src + lo - x), count: hi - lo)
                    } else {
                        memset(start, Int32(file[src]), hi - lo)
                    }
                }
                x += count
                src += consumed
            }
            guard x >= width else { throw InkError("PSD 图层的 RLE 行缺少像素。") }
        }
    }

    private static func channelPlanes(_ record: LayerRecord, data: Data,
                                      canvasHeight: Int) throws -> [Int16: ChannelPlane] {
        var planes: [Int16: ChannelPlane] = [:]
        for channel in record.channels {
            let mask = channel.id == -2 ? record.mask : nil
            let left = mask?.left ?? record.left, top = mask?.top ?? record.top
            let width = mask?.width ?? record.width, height = mask?.height ?? record.height
            guard width > 0, height > 0 else { continue }
            let payload = Int(channel.length) - 2
            let start = channel.payloadStart
            let end = start + payload
            let retain = (-2...2).contains(channel.id) && (channel.id != -2 || mask != nil)
            let storage: ChannelPlane.Storage
            if channel.compression == 0 {
                // Division checks the full byte range before computing any source row offset.
                guard width <= payload / height else { throw InkError("PSD 原始图层通道数据不足。") }
                let padded = !width.isMultiple(of: 2) && payload / height == width + 1 && payload % height == 0
                storage = .raw(start: start, rowBytes: padded ? width + 1 : width)
            } else {
                guard height <= payload / 2 else { throw InkError("PSD 图层缺少 RLE 行索引。") }
                let table = start
                let first = max(0, top), last = min(canvasHeight, top + height)
                var offsets: [Int] = []
                if retain, first < last { offsets.reserveCapacity(last - first + 1) }
                var position = table + height * 2
                for row in 0..<height {
                    let index = table + row * 2
                    let length = Int(data[index]) << 8 | Int(data[index + 1])
                    guard length <= end - position else { throw InkError("PSD 图层的 RLE 行越界。") }
                    let docY = top + row
                    if retain, docY >= first, docY < last {
                        offsets.append(position)
                        if docY + 1 == last { offsets.append(position + length) }
                    }
                    position += length
                }
                storage = .packBits(firstRow: first, offsets: offsets)
            }
            if retain {
                planes[channel.id] = ChannelPlane(left: left, top: top, width: width, height: height, storage: storage)
            }
        }
        return planes
    }

    private static func buildPainting(
        width: Int, height: Int, colorSpace: CanvasColorSpace, dpi: Int,
        records: [LayerRecord], data: Data, gpu: GPU
    ) throws -> Painting? {
        var layers: [UUID: Layer] = [:]
        var roots: [UUID] = []
        var groupStack: [[UUID]] = []

        for record in records {
            let channels = try channelPlanes(record, data: data, canvasHeight: height)
            let mask = try data.withUnsafeBytes { raw in
                try uploadMask(record, channel: channels[-2], file: raw.bindMemory(to: UInt8.self),
                               canvas: CGRect(x: 0, y: 0, width: width, height: height), gpu: gpu)
            }
            if let div = record.sectionDivider {
                if div == 3 {
                    groupStack.append([])
                    continue
                } else if div == 1 || div == 2 {
                    guard let children = groupStack.popLast() else { return nil }
                    let info = LayerInfo(
                        name: record.name, kind: .group, visible: record.visible,
                        alphaLock: record.alphaLock, clipped: record.clipped,
                        opacity: clamp(record.opacity, 0, 1), blend: record.blend, children: children)
                    let groupLayer = Layer(info: info, layerMask: mask)
                    layers[info.id] = groupLayer
                    if groupStack.isEmpty {
                        roots.append(info.id)
                    } else {
                        groupStack[groupStack.count - 1].append(info.id)
                    }
                    continue
                }
            }

            let info = LayerInfo(
                name: record.name, kind: .paint, visible: record.visible,
                alphaLock: record.alphaLock, clipped: record.clipped,
                opacity: clamp(record.opacity, 0, 1), blend: record.blend)
            let tiles = try data.withUnsafeBytes { file in
                try uploadTiles(record: record, channels: channels, file: file.bindMemory(to: UInt8.self),
                                canvasW: width, canvasH: height, gpu: gpu)
            }
            layers[info.id] = Layer(info: info, tiles: tiles, layerMask: mask)
            if groupStack.isEmpty {
                roots.append(info.id)
            } else {
                groupStack[groupStack.count - 1].append(info.id)
            }
        }

        // Unclosed groups or empty layer tree -> fallback cleanly.
        guard groupStack.isEmpty, !layers.isEmpty else { return nil }

        guard let active = chooseActiveLayer(roots: roots, layers: layers) else { return nil }
        return Painting(
            width: width, height: height, roots: roots, layers: layers, active: active,
            colorSpace: colorSpace, dpi: dpi)
    }

    private static func uploadMask(_ record: LayerRecord, channel: ChannelPlane?, file: UnsafeBufferPointer<UInt8>,
                                   canvas: CGRect, gpu: GPU) throws -> LayerMask? {
        guard let mask = record.mask, record.channels.contains(where: { $0.id == -2 }) else { return nil }
        let background = mask.isInverted ? 255 - mask.defaultColor : mask.defaultColor
        var result = LayerMask(background, gpu: gpu)
        result.enabled = !mask.isDisabled
        let rect = CGRect(x: mask.left, y: mask.top, width: mask.width, height: mask.height).intersection(canvas)
        guard let channel, !rect.isEmpty else { return result }
        let xs = Int(rect.minX)..<Int(rect.maxX)
        for ty in Int(rect.minY) / tileSide...(Int(rect.maxY) - 1) / tileSide {
            let ys = max(Int(rect.minY), ty * tileSide)..<min(Int(rect.maxY), (ty + 1) * tileSide)
            let stripe = try channel.stripe(file, x: xs, y: ys, background: mask.defaultColor)
            for tx in xs.lowerBound / tileSide...(xs.upperBound - 1) / tileSide {
                var bytes = [UInt8](repeating: background, count: tileSide * tileSide)
                for y in ys {
                    for x in max(xs.lowerBound, tx * tileSide)..<min(xs.upperBound, (tx + 1) * tileSide) {
                        let v = stripe[(y - ys.lowerBound) * xs.count + x - xs.lowerBound]
                        bytes[(y % tileSide) * tileSide + x % tileSide] = mask.isInverted ? 255 - v : v
                    }
                }
                try result.store(bytes, at: TileKey(x: tx, y: ty), gpu: gpu)
            }
        }
        return result
    }

    private static func uploadTiles(
        record: LayerRecord, channels: [Int16: ChannelPlane], file: UnsafeBufferPointer<UInt8>,
        canvasW: Int, canvasH: Int, gpu: GPU
    ) throws -> [TileKey: MTLTexture] {
        let ix0 = max(0, record.left), ix1 = min(canvasW, record.right)
        let iy0 = max(0, record.top), iy1 = min(canvasH, record.bottom)
        guard ix0 < ix1, iy0 < iy1, let first = channels[0] else { return [:] }
        let xRange = ix0..<ix1
        let tx0 = ix0 / tileSide
        let tx1 = (ix1 - 1) / tileSide
        let ty0 = iy0 / tileSide
        let ty1 = (iy1 - 1) / tileSide

        var tiles: [TileKey: MTLTexture] = [:]
        var tileBuf = [UInt8](repeating: 0, count: tileBytes)

        for ty in ty0...ty1 {
            let yRange = max(iy0, ty * tileSide)..<min(iy1, (ty + 1) * tileSide)
            let red = try first.stripe(file, x: xRange, y: yRange)
            let green: [UInt8], blue: [UInt8]
            if let g = channels[1], let b = channels[2] {
                green = try g.stripe(file, x: xRange, y: yRange)
                blue = try b.stripe(file, x: xRange, y: yRange)
            } else {
                green = red
                blue = red
            }
            let alpha = try channels[-1]?.stripe(file, x: xRange, y: yRange)

            for tx in tx0...tx1 {
                let tileOriginX = tx * tileSide
                let tileOriginY = ty * tileSide
                let ox0 = max(ix0, tileOriginX)
                let ox1 = min(ix1, tileOriginX + tileSide)

                tileBuf.withUnsafeMutableBytes { raw in
                    _ = memset(raw.baseAddress!, 0, tileBytes)
                }

                var hasVisiblePixel = false
                for y in yRange {
                    let stripeRow = (y - yRange.lowerBound) * xRange.count
                    let tileRowOffset = (y - tileOriginY) * tileSide

                    for x in ox0..<ox1 {
                        let srcIdx = stripeRow + x - ix0
                        let a = Int(alpha?[srcIdx] ?? 255)
                        guard a > 0 else { continue }
                        hasVisiblePixel = true

                        let rVal = Int(red[srcIdx])
                        let gVal = Int(green[srcIdx])
                        let bVal = Int(blue[srcIdx])

                        let dstIdx = (tileRowOffset + (x - tileOriginX)) * 4
                        tileBuf[dstIdx] = UInt8((rVal * a + 127) / 255)
                        tileBuf[dstIdx + 1] = UInt8((gVal * a + 127) / 255)
                        tileBuf[dstIdx + 2] = UInt8((bVal * a + 127) / 255)
                        tileBuf[dstIdx + 3] = UInt8(a)
                    }
                }

                if hasVisiblePixel {
                    let tex = try gpu.documentTile()
                    tileBuf.withUnsafeBytes { raw in
                        tex.replace(
                            region: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: tileSide * 4)
                    }
                    tiles[TileKey(x: tx, y: ty)] = tex
                }
            }
        }

        return tiles
    }

    private static func chooseActiveLayer(roots: [UUID], layers: [UUID: Layer]) -> UUID? {
        func findPaint(_ ids: [UUID], requireVisible: Bool, ancestorsVisible: Bool) -> UUID? {
            for id in ids.reversed() {
                guard let layer = layers[id] else { continue }
                let vis = ancestorsVisible && layer.info.visible
                switch layer.info.kind {
                case .paint:
                    if !requireVisible || vis { return id }
                case .group:
                    if let hit = findPaint(layer.info.children, requireVisible: requireVisible, ancestorsVisible: vis) {
                        return hit
                    }
                case .paper:
                    continue
                }
            }
            return nil
        }

        return findPaint(roots, requireVisible: true, ancestorsVisible: true)
            ?? findPaint(roots, requireVisible: false, ancestorsVisible: true)
            ?? roots.last
            ?? layers.keys.first
    }

    private static func detectICCColorSpace(_ iccData: Data) -> CanvasColorSpace {
        if let cg = CGColorSpace(iccData: iccData as CFData) {
            let detected = PaintingFile.detectColorSpace(cg)
            if detected != .sRGB { return detected }
        }
        // Strip NUL bytes so UTF-16BE ICC 'desc'/'mluc' tags match alongside ASCII tags.
        let asciiBytes = iccData.filter { $0 != 0 && $0 >= 32 && $0 <= 126 }
        if let text = String(bytes: asciiBytes, encoding: .ascii) {
            if text.localizedCaseInsensitiveContains("Display P3")
                || text.localizedCaseInsensitiveContains("DCI-P3")
                || text.localizedCaseInsensitiveContains("P3")
            {
                return .displayP3
            }
            if text.localizedCaseInsensitiveContains("Adobe RGB")
                || text.localizedCaseInsensitiveContains("AdobeRGB")
            {
                return .adobeRGB
            }
        }
        return .sRGB
    }

    private static func mapBlend(_ key: String) -> Blend {
        switch key {
        case "norm": return .normal
        case "mul ": return .multiply
        case "scrn": return .screen
        case "over": return .overlay
        case "sLit": return .softLight
        case "hLit": return .hardLight
        case "dark": return .darken
        case "lite": return .lighten
        case "div ": return .dodge
        case "idiv": return .burn
        case "diff": return .difference
        case "smud": return .exclusion
        case "lddg": return .add
        default: return .normal
        }
    }
}
