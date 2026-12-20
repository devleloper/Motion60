// SPDX-License-Identifier: AGPL-3.0-only
// "Metal motion interpolation": hierarchical bilateral block matching and motion-compensated
// averaging on the GPU (Shaders/Motion.metal). One mid frame per pair, like the VideoToolbox
// interpolator, at a fraction of its time and with no input size limit.
import CoreVideo
import Foundation
import Metal

/// A generator of the frame half-way between two real ones. Implementations take 4:2:0 IOSurface
/// buffers and give back one of the same format; one request in flight at a time.
protocol FrameInterpolating: AnyObject, Sendable {
    var backendName: String { get }
    func isReady(for buffer: CVPixelBuffer) -> Bool
    func prepare(width: Int, height: Int)
    func failed(width: Int, height: Int) -> Bool
    /// A pair is in flight: a request now would fail with "busy".
    var isBusy: Bool { get }
    /// Asynchronous; `completion` runs on an arbitrary thread, exactly once.
    func interpolate(previous: CVPixelBuffer, current: CVPixelBuffer, completion: @escaping (InterpolationResult) -> Void)
    /// Forget motion history (scene cut, seek, new stream).
    func reset()
}

extension AppleLLFIInterpolator: FrameInterpolating {}

/// Which generator makes the mid frames.
enum InterpolatorKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// VideoToolbox low-latency frame interpolation (ML), ~11-13 ms per 1080p pair on M4 Pro.
    case appleML
    /// Metal motion compensation, ~1-2 ms per 1080p pair.
    case metalMotion
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appleML: "Apple ML (качество)"
        case .metalMotion: "Metal Motion (мин. задержка)"
        }
    }
}

final class MetalMotionInterpolator: FrameInterpolating, @unchecked Sendable {
    var backendName: String { "Metal motion interpolation" }

    /// Pyramid levels below full resolution (1/2 .. 1/16).
    static let levels = 4
    /// Block size at every level, pixels of that level: 8x8 luma pixels at the finest (1/2) level.
    static let block = 4
    /// Exhaustive search radius at the coarsest level (1/16): ±7 -> ±112 px per frame pair.
    static let coarseRadius: Int32 = 7
    /// Integer refinement passes per level and compose candidates (own block + 4 edge neighbours
    /// instead of 9): measured equal PSNR to 2 passes / 9 neighbours, 2.9 instead of 3.6 ms.
    static let refinePasses: Int32 = 1
    static let crossNeighbours: Int32 = 1
    /// Compose: cost per luma pixel a candidate's vector strays from the smooth field.
    /// Swept 0.0008 / 0.0015 / 0.002 / 0.003: 0.0015-0.003 equal, 0 erases thin moving lines.
    static let distancePenalty: Float = 0.002

    private struct Plan {
        let width: Int, height: Int
        let pyramidA: [MTLTexture], pyramidB: [MTLTexture]
        let fields: [MTLTexture]
        let median: MTLTexture
        let temporal: MTLTexture
    }

    private let ctx: RenderContext
    private let queue: MTLCommandQueue
    private let reducePSO, coarsePSO, searchPSO, medianPSO, composePSO: MTLComputePipelineState
    private let lock = NSLock()
    private var plan: Plan?
    private var pool: (width: Int, height: Int, format: OSType, pool: CVPixelBufferPool)?
    private var busy = false
    var isBusy: Bool { lock.withLock { busy } }
    private var hasTemporal = false

    init(context: RenderContext) throws {
        ctx = context
        guard let q = context.device.makeCommandQueue() else { throw RenderError.noDevice }
        q.label = "framelift.motion"
        queue = q
        reducePSO = try context.compute("mc_reduce")
        coarsePSO = try context.compute("mc_search_coarse")
        searchPSO = try context.compute("mc_search")
        medianPSO = try context.compute("mc_median")
        composePSO = try context.compute("mc_compose")
    }

    func isReady(for buffer: CVPixelBuffer) -> Bool {
        guard Self.accepts(buffer) else { return false }
        return lock.withLock { plan.map { $0.width == CVPixelBufferGetWidth(buffer) && $0.height == CVPixelBufferGetHeight(buffer) } ?? false }
    }

    func failed(width: Int, height: Int) -> Bool { false }

    func prepare(width: Int, height: Int) {
        lock.lock()
        defer { lock.unlock() }
        if let plan, plan.width == width, plan.height == height { return }
        plan = makePlan(width: width, height: height)
        hasTemporal = false
    }

    func reset() { lock.withLock { hasTemporal = false } }

    private static func accepts(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetPlaneCount(buffer) == 2 && (PixelFormats.is8Bit420(buffer) || PixelFormats.is10Bit420(buffer))
    }

    private func makePlan(width: Int, height: Int) -> Plan? {
        func texture(_ w: Int, _ h: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, w), height: max(1, h), mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return ctx.device.makeTexture(descriptor: d)
        }
        var a: [MTLTexture] = [], b: [MTLTexture] = [], fields: [MTLTexture] = []
        var w = width, h = height
        for _ in 0..<Self.levels {
            w = (w + 1) / 2; h = (h + 1) / 2
            guard let ta = texture(w, h, .r16Float), let tb = texture(w, h, .r16Float),
                let f = texture((w + Self.block - 1) / Self.block, (h + Self.block - 1) / Self.block, .rgba32Float)
            else { return nil }
            a.append(ta); b.append(tb); fields.append(f)
        }
        guard let finest = fields.first, let median = texture(finest.width, finest.height, .rgba32Float),
            let temporal = texture(finest.width, finest.height, .rgba32Float)
        else { return nil }
        return Plan(width: width, height: height, pyramidA: a, pyramidB: b, fields: fields, median: median, temporal: temporal)
    }

    private func outputBuffer(like current: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(current), h = CVPixelBufferGetHeight(current)
        let format = CVPixelBufferGetPixelFormatType(current)
        if pool.map({ $0.width != w || $0.height != h || $0.format != format }) ?? true {
            pool = PixelFormats.makePool(width: w, height: h, minimum: 8, format: format).map { (w, h, format, $0) }
        }
        var out: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool.pool, &out) }
        return out
    }

    func interpolate(previous: CVPixelBuffer, current: CVPixelBuffer, completion: @escaping (InterpolationResult) -> Void) {
        let start = HostClock.now()
        lock.lock()
        guard !busy else {
            lock.unlock()
            completion(InterpolationResult(frames: [], wallMs: 0, error: "busy"))
            return
        }
        let width = CVPixelBufferGetWidth(current), height = CVPixelBufferGetHeight(current)
        guard let plan, plan.width == width, plan.height == height, Self.accepts(previous), Self.accepts(current),
            CVPixelBufferGetPixelFormatType(previous) == CVPixelBufferGetPixelFormatType(current),
            CVPixelBufferGetWidth(previous) == width, CVPixelBufferGetHeight(previous) == height
        else {
            lock.unlock()
            completion(InterpolationResult(frames: [], wallMs: 0, error: "not ready"))
            return
        }
        let useTemporal = hasTemporal
        let out = outputBuffer(like: current)
        busy = true
        lock.unlock()

        let deep = PixelFormats.is10Bit420(current)
        guard let out, let srcA = ctx.yuvTextures(previous), let srcB = ctx.yuvTextures(current),
            let yOut = ctx.writablePlaneTexture(out, plane: 0, format: deep ? .r16Unorm : .r8Unorm),
            let cOut = ctx.writablePlaneTexture(out, plane: 1, format: deep ? .rg16Unorm : .rg8Unorm),
            let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder()
        else {
            lock.withLock { busy = false }
            completion(InterpolationResult(frames: [], wallMs: 0, error: "resources"))
            return
        }
        cb.label = "framelift.motion"
        encode(enc, plan: plan, a: srcA, b: srcB, yOut: yOut, cOut: cOut, useTemporal: useTemporal)
        enc.endEncoding()
        if let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: plan.median, to: plan.temporal)
            blit.endEncoding()
        }
        CVBufferPropagateAttachments(current, out)
        let keep: [AnyObject] = srcA.keep + srcB.keep + [yOut, cOut, previous, current]
        cb.addCompletedHandler { [weak self] cb in
            withExtendedLifetime(keep) {}
            let ok = cb.status == .completed
            self?.lock.withLock {
                self?.busy = false
                self?.hasTemporal = ok
            }
            let ms = HostClock.milliseconds(from: start, to: HostClock.now())
            let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            completion(ok ? InterpolationResult(frames: [out], wallMs: ms, error: nil, gpuMs: gpu)
                       : InterpolationResult(frames: [], wallMs: ms, error: cb.error.map { "\($0)" } ?? "GPU"))
        }
        cb.commit()
    }

    private struct SearchParams {
        var fieldSize: SIMD2<UInt32>
        var coarseSize: SIMD2<UInt32>
        var temporalSize: SIMD2<UInt32>
        var temporalScale: Float
        var temporalMap: Float
        var block: Float
        var lambda: Float
        var exhaustive: Int32
        var refine: Int32
        var subpixel: Int32
    }

    private struct ComposeParams {
        var fieldSize: SIMD2<UInt32>
        var fieldBlock: Float
        var fieldScale: Float
        var occlusion: Float
        var distancePenalty: Float
        var cross: Int32
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, width: Int, height: Int) {
        let tw = pso.threadExecutionWidth
        let th = max(1, min(8, pso.maxTotalThreadsPerThreadgroup / tw))
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    private func encode(
        _ enc: MTLComputeCommandEncoder, plan: Plan, a: (y: MTLTexture, c: MTLTexture, keep: [CVMetalTexture]),
        b: (y: MTLTexture, c: MTLTexture, keep: [CVMetalTexture]), yOut: MTLTexture, cOut: MTLTexture, useTemporal: Bool
    ) {
        // Pyramids.
        enc.setComputePipelineState(reducePSO)
        for (source, pyramid) in [(a.y, plan.pyramidA), (b.y, plan.pyramidB)] {
            var src = source
            for level in pyramid {
                enc.setTexture(src, index: 0)
                enc.setTexture(level, index: 1)
                dispatch(enc, reducePSO, width: level.width, height: level.height)
                src = level
            }
        }
        // Coarse-to-fine search; the finest field (1/2) is median-filtered into plan.median.
        let finest = plan.fields[0]
        for index in stride(from: Self.levels - 1, through: 0, by: -1) {
            let field = plan.fields[index]
            let coarser = index + 1 < Self.levels ? plan.fields[index + 1] : nil
            // Field vectors are in pixels of their own level; the temporal field is the finest one.
            let levelScale = Float(1 << index)
            var p = SearchParams(
                fieldSize: SIMD2(UInt32(field.width), UInt32(field.height)),
                coarseSize: coarser.map { SIMD2(UInt32($0.width), UInt32($0.height)) } ?? .zero,
                temporalSize: useTemporal ? SIMD2(UInt32(finest.width), UInt32(finest.height)) : .zero,
                temporalScale: 1 / levelScale,
                temporalMap: levelScale,
                block: Float(Self.block),
                lambda: 0.0015,
                // A ±3 search around the best candidate at the middle levels was measured: no
                // quality gain (small fast objects stay hard), +1.1 ms. Only the coarse kernel searches.
                exhaustive: coarser == nil ? Self.coarseRadius : 0,
                refine: Self.refinePasses,
                subpixel: index == 0 ? 1 : 0)
            enc.setTexture(plan.pyramidA[index], index: 0)
            enc.setTexture(plan.pyramidB[index], index: 1)
            enc.setTexture(coarser ?? field, index: 2)
            enc.setTexture(plan.temporal, index: 3)
            enc.setTexture(field, index: 4)
            enc.setBytes(&p, length: MemoryLayout<SearchParams>.stride, index: 0)
            if coarser == nil {
                enc.setComputePipelineState(coarsePSO)
                enc.dispatchThreadgroups(MTLSize(width: field.width, height: field.height, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
            } else {
                enc.setComputePipelineState(searchPSO)
                dispatch(enc, searchPSO, width: field.width, height: field.height)
            }
        }
        enc.setComputePipelineState(medianPSO)
        enc.setTexture(finest, index: 0)
        enc.setTexture(plan.median, index: 1)
        dispatch(enc, medianPSO, width: finest.width, height: finest.height)
        // Compose at full resolution.
        enc.setComputePipelineState(composePSO)
        var c = ComposeParams(
            fieldSize: SIMD2(UInt32(finest.width), UInt32(finest.height)),
            fieldBlock: Float(Self.block * 2), fieldScale: 2, occlusion: 0.05, distancePenalty: Self.distancePenalty, cross: Self.crossNeighbours)
        enc.setTexture(a.y, index: 0); enc.setTexture(b.y, index: 1)
        enc.setTexture(a.c, index: 2); enc.setTexture(b.c, index: 3)
        enc.setTexture(plan.median, index: 4)
        enc.setTexture(yOut, index: 5); enc.setTexture(cOut, index: 6)
        enc.setTexture(plan.pyramidA[0], index: 7); enc.setTexture(plan.pyramidB[0], index: 8)
        enc.setBytes(&c, length: MemoryLayout<ComposeParams>.stride, index: 0)
        dispatch(enc, composePSO, width: cOut.width, height: cOut.height)
    }
}
