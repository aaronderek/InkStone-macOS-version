import CoreGraphics
import Foundation
import Metal

struct InkError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct GPUCommandFailure: LocalizedError {
    let label: String
    let status: MTLCommandBufferStatus
    let underlying: Error?
    var strokeOwner: UUID? = nil

    var errorDescription: String? {
        let operation = label.isEmpty ? "图形命令" : label
        if let detail = underlying?.localizedDescription, !detail.isEmpty {
            return "图形渲染出现异常（\(operation)）：\(detail)。可继续绘制或使用“另存为”保存当前画稿。"
        }
        return "图形渲染出现异常（\(operation)）。可继续绘制或使用“另存为”保存当前画稿。"
    }
}
struct RegionGPU {
    var area: SIMD4<UInt32>
    var origin: SIMD4<Int32>
    init(_ rect: CGRect, origin: TileKey, scratch: CGPoint = .zero) {
        area = SIMD4(UInt32(rect.minX), UInt32(rect.minY), UInt32(rect.width), UInt32(rect.height))
        self.origin = SIMD4(Int32(origin.x * tileSide), Int32(origin.y * tileSide), Int32(scratch.x), Int32(scratch.y))
    }
}
struct PaintGPU {
    static func flags(alphaLocked: Bool, erasing: Bool, pigment: Bool) -> UInt32 {
        (alphaLocked ? 1 : 0) | (erasing ? 2 : 0) | (pigment ? 4 : 0)
    }

    var color: V4
    var controls: V4
    var flags: SIMD4<UInt32>
    var grain: V4
}
struct WarpGPU {
    var invX: V4
    var invY: V4
    var source: SIMD4<Int32>
    var core: SIMD4<Int32>
    var sampleOriginAndPass: SIMD4<Int32>
}
struct ViewGPU {
    var box: V4
    var view: V4
    var uv: V4
    var rowX: V4
    var rowY: V4
}
final class GPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let kernels: [String: MTLComputePipelineState]
    let tilesPipeline: MTLRenderPipelineState
    let edgePipeline: MTLRenderPipelineState
    let thumbnailPipeline: MTLRenderPipelineState
    let empty: MTLTexture
    let emptySmudge: MTLTexture
    let black: MTLTexture
    let paper: MTLTexture
    let fullMask: MTLTexture
    private let supportsNonUniformThreadgroups: Bool
    private let commandStateLock = NSLock()
    private var commandErrorObservers: [UUID: (GPUCommandFailure) -> Void] = [:]
    private var lastCommandFailureValue: GPUCommandFailure?
    #if INKSTONE_VERIFICATION
    private var injectedCommandFailures: [Error] = []
    #endif
    init() throws {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else {
            throw InkError("当前设备无法使用 Metal。")
        }
        device = dev
        queue = q
        #if targetEnvironment(simulator)
        supportsNonUniformThreadgroups = false
        #else
        supportsNonUniformThreadgroups = dev.supportsFamily(.apple4) || dev.supportsFamily(.mac2)
        #endif
        let bundle = Bundle.main
        guard let metal = bundle.url(forResource: "Engine", withExtension: "metal"),
            let spec = bundle.url(forResource: "Spectral", withExtension: "metal")
        else { throw InkError("缺少绘画引擎资源。") }
        let source = try String(contentsOf: metal, encoding: .utf8).replacingOccurrences(
            of: "// SPECTRAL_TABLES", with: String(contentsOf: spec, encoding: .utf8))
        let library = try dev.makeLibrary(source: source, options: nil)
        var pipelines: [String: MTLComputePipelineState] = [:]
        for name in ["fillTex", "paint", "paintWillow", "smudge", "reduceSmudgeColor", "filterSmudgeColor", "loadSmudgeTile", "resolveSmudgeTile",
                     "applyLayerMask", "invertLayerMask", "pasteLayerMask", "composite", "bakeMergeBackdrop", "thumbnailGround", "thumbnailTile", "thumbnailResolve",
                     "boundsK", "lift", "warp", "liquifyPixels", "compareLiquifyTile", "editSelection", "applyGradient"] {
            guard let f = library.makeFunction(name: name) else { throw InkError("缺少着色器 " + name) }
            pipelines[name] = try dev.makeComputePipelineState(function: f)
        }
        kernels = pipelines
        func pipeline(_ name: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "canvasQuad")
            d.fragmentFunction = library.makeFunction(name: name)
            d.colorAttachments[0].pixelFormat = format
            return try dev.makeRenderPipelineState(descriptor: d)
        }
        tilesPipeline = try pipeline("displayTile", .bgra8Unorm)
        edgePipeline = try pipeline("selectionEdge", .bgra8Unorm)
        thumbnailPipeline = try pipeline("displayTile", .rgba8Unorm)
        empty = GPU.makeTexture(dev, tileSide, tileSide, .rgba8Unorm)
        emptySmudge = GPU.makeTexture(dev, tileSide, tileSide, .rgba16Float)
        black = GPU.makeTexture(dev, tileSide, tileSide, .rgba8Unorm)
        paper = GPU.makeTexture(dev, tileSide, tileSide, .rgba8Unorm)
        fullMask = GPU.makeTexture(dev, 1, 1, .r8Unorm)
        let cb = command()
        fill(empty, .zero, cb)
        fill(emptySmudge, .zero, cb)
        fill(black, V4(0, 0, 0, 1), cb)
        fill(paper, V4(repeating: 1), cb)
        fill(fullMask, V4(repeating: 1), cb)
        cb.commit()
        cb.waitUntilCompleted()
        if cb.status == .error || cb.error != nil {
            throw GPUCommandFailure(label: "初始化基础纹理", status: cb.status, underlying: cb.error)
        }
    }
    private static func textureDescriptor(_ w: Int, _ h: Int, _ fmt: MTLPixelFormat, _ render: Bool = false)
        -> MTLTextureDescriptor {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = render ? [.shaderRead, .shaderWrite, .renderTarget] : [.shaderRead, .shaderWrite]
        return desc
    }
    private static func makeTexture(_ d: MTLDevice, _ w: Int, _ h: Int, _ fmt: MTLPixelFormat, _ render: Bool = false)
        -> MTLTexture
    {
        guard let texture = d.makeTexture(descriptor: textureDescriptor(w, h, fmt, render)) else {
            preconditionFailure("无法分配纹理 \(w)×\(h)")
        }
        return texture
    }
    func documentTile() throws -> MTLTexture {
        try checkedTexture(tileSide, tileSide, .rgba8Unorm)
    }
    func checkedTexture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) throws -> MTLTexture {
        let descriptor = Self.textureDescriptor(w, h, format)
        let size = UInt64(device.heapTextureSizeAndAlign(descriptor: descriptor).size)
        guard canAllocateTexture(bytes: size),
            let tile = device.makeTexture(descriptor: descriptor)
        else { throw InkError("当前可用内存不足以载入这份画稿。") }
        return tile
    }
    func texture(_ w: Int = tileSide, _ h: Int = tileSide, _ fmt: MTLPixelFormat = .rgba8Unorm, render: Bool = false)
        -> MTLTexture
    {
        Self.makeTexture(device, w, h, fmt, render)
    }
    func command() -> MTLCommandBuffer { queue.makeCommandBuffer()! }

    var lastCommandFailure: GPUCommandFailure? {
        commandStateLock.lock()
        defer { commandStateLock.unlock() }
        return lastCommandFailureValue
    }

    func clearLastCommandFailure() {
        commandStateLock.lock()
        lastCommandFailureValue = nil
        commandStateLock.unlock()
    }

    @discardableResult
    func addCommandErrorObserver(_ observer: @escaping (GPUCommandFailure) -> Void) -> UUID {
        let id = UUID()
        commandStateLock.lock()
        commandErrorObservers[id] = observer
        commandStateLock.unlock()
        return id
    }

    func removeCommandErrorObserver(_ id: UUID) {
        commandStateLock.lock()
        commandErrorObservers.removeValue(forKey: id)
        commandStateLock.unlock()
    }

    #if INKSTONE_VERIFICATION
    func injectNextCommandFailure(_ error: Error = InkError("模拟 Metal 命令缓冲执行失败")) {
        commandStateLock.lock()
        injectedCommandFailures.append(error)
        commandStateLock.unlock()
    }

    func clearInjectedCommandFailures() {
        commandStateLock.lock()
        injectedCommandFailures.removeAll()
        commandStateLock.unlock()
    }
    #endif

    private func consumeInjectedFailure() -> Error? {
        #if INKSTONE_VERIFICATION
        commandStateLock.lock()
        defer { commandStateLock.unlock() }
        return injectedCommandFailures.isEmpty ? nil : injectedCommandFailures.removeFirst()
        #else
        return nil
        #endif
    }

    private func inspectCommandFailure(_ cb: MTLCommandBuffer, injected: Error?, label: String?) -> GPUCommandFailure? {
        guard injected != nil || cb.status == .error || cb.error != nil else { return nil }
        return GPUCommandFailure(
            label: label ?? cb.label ?? "",
            status: injected != nil ? .error : cb.status,
            underlying: injected ?? cb.error
        )
    }

    private func notifyCommandFailure(_ failure: GPUCommandFailure) {
        commandStateLock.lock()
        lastCommandFailureValue = failure
        let observers = Array(commandErrorObservers.values)
        commandStateLock.unlock()
        guard !observers.isEmpty else { return }
        if Thread.isMainThread {
            for observer in observers { observer(failure) }
        } else {
            DispatchQueue.main.async {
                for observer in observers { observer(failure) }
            }
        }
    }

    func commit(_ cb: MTLCommandBuffer, label: String? = nil, strokeOwner: UUID? = nil, completion: ((Bool) -> Void)? = nil) {
        if let label, cb.label == nil { cb.label = label }
        let injected = consumeInjectedFailure()
        cb.addCompletedHandler { [weak self] completed in
            guard let self else {
                completion?(injected == nil && completed.status != .error && completed.error == nil)
                return
            }
            if var failure = self.inspectCommandFailure(completed, injected: injected, label: label) {
                failure.strokeOwner = strokeOwner
                self.notifyCommandFailure(failure)
                completion?(false)
            } else {
                completion?(true)
            }
        }
        cb.commit()
    }

    func commitAndWait(_ cb: MTLCommandBuffer, label: String? = nil) throws {
        if let label, cb.label == nil { cb.label = label }
        let injected = consumeInjectedFailure()
        cb.commit()
        cb.waitUntilCompleted()
        if let failure = inspectCommandFailure(cb, injected: injected, label: label) {
            notifyCommandFailure(failure)
            throw failure
        }
    }

    func syncChecked() throws {
        let c = command()
        try commitAndWait(c, label: "GPU 同步")
    }

    func sync() {
        try? syncChecked()
    }
    func bindSelection(_ mask: PixelMask?, to encoder: MTLComputeCommandEncoder, textureIndex: Int) {
        var mapping = mask?.textureMapping ?? SIMD4<Int32>(0, 0, 255, 0)
        encoder.setTexture(mask?.texture ?? fullMask, index: textureIndex)
        encoder.setBytes(&mapping, length: MemoryLayout<SIMD4<Int32>>.stride, index: 3)
    }
    func compute(
        _ name: String, _ cb: MTLCommandBuffer, _ width: Int, _ height: Int, _ bind: (MTLComputeCommandEncoder) -> Void
    ) {
        guard width > 0, height > 0, let e = cb.makeComputeCommandEncoder(), let pipeline = kernels[name] else { return }
        e.setComputePipelineState(pipeline)
        bind(e)
        let tgW = min(16, max(1, pipeline.threadExecutionWidth))
        let tgH = min(8, max(1, pipeline.maxTotalThreadsPerThreadgroup / tgW))
        let threadsPerGroup = MTLSize(width: tgW, height: tgH, depth: 1)
        if supportsNonUniformThreadgroups {
            e.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: threadsPerGroup
            )
        } else {
            let groups = MTLSize(
                width: (width + tgW - 1) / tgW,
                height: (height + tgH - 1) / tgH,
                depth: 1
            )
            e.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerGroup)
        }
        e.endEncoding()
    }
    func fill(_ t: MTLTexture, _ color: V4, _ cb: MTLCommandBuffer) {
        compute("fillTex", cb, t.width, t.height) { e in
            var c = color
            e.setTexture(t, index: 0)
            e.setBytes(&c, length: 16, index: 0)
        }
    }
    func copy(
        _ src: MTLTexture, _ dst: MTLTexture, _ cb: MTLCommandBuffer, from: CGPoint = .zero, to: CGPoint = .zero,
        size: CGSize? = nil
    ) {
        guard let b = cb.makeBlitCommandEncoder() else { return }
        copy(src, dst, using: b, from: from, to: to, size: size)
        b.endEncoding()
    }
    func copy(
        _ src: MTLTexture, _ dst: MTLTexture, using b: MTLBlitCommandEncoder, from: CGPoint, to: CGPoint, size: CGSize?
    ) {
        let s = size ?? CGSize(width: src.width, height: src.height)
        b.copy(
            from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: Int(from.x), y: Int(from.y), z: 0),
            sourceSize: MTLSize(width: Int(s.width), height: Int(s.height), depth: 1),
            to: dst, destinationSlice: 0, destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: Int(to.x), y: Int(to.y), z: 0))
    }
    func drawQuad(
        _ e: MTLRenderCommandEncoder, _ tex: MTLTexture, _ rect: CGRect, _ size: CGSize, uv: V4 = V4(0, 0, 1, 1),
        transform: CGAffineTransform = .identity, options: V4
    ) {
        var u = ViewGPU(
            box: V4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
            view: V4(Float(size.width), Float(size.height), 0, 0),
            uv: uv,
            rowX: V4(Float(transform.a), Float(transform.c), Float(transform.tx), 0),
            rowY: V4(Float(transform.b), Float(transform.d), Float(transform.ty), 0)
        )
        var o = options
        e.setVertexBytes(&u, length: MemoryLayout<ViewGPU>.stride, index: 0)
        e.setFragmentTexture(tex, index: 0)
        e.setFragmentBytes(&o, length: 16, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    func tileData(_ t: MTLTexture) -> Data {
        var data = Data(count: tileBytes)
        data.withUnsafeMutableBytes {
            t.getBytes(
                $0.baseAddress!, bytesPerRow: tileSide * 4, from: MTLRegionMake2D(0, 0, tileSide, tileSide), mipmapLevel: 0)
        }
        return data
    }
}
