// SPDX-License-Identifier: AGPL-3.0-only
// Shared Metal state for the Presentation module: device, queue, runtime-compiled shader library
// (builds do not need the Metal toolchain) and helpers to wrap 420v IOSurface planes.
import CoreVideo
import Foundation
import Metal
import RemotePlay

enum RenderError: Error, CustomStringConvertible {
    case noDevice
    case shaderCompile(String)
    case missingFunction(String)
    case threadgroupTooSmall(function: String, limit: Int, needed: Int)

    var description: String {
        switch self {
        case .noDevice: return "no Metal device"
        case .shaderCompile(let m): return "shader compile failed: \(m)"
        case .missingFunction(let n): return "missing Metal function \(n)"
        case .threadgroupTooSmall(let f, let limit, let needed): return "\(f) runs at most \(limit) threads per threadgroup, needs \(needed)"
        }
    }
}

enum ShaderLibrary {
    /// The shader text and where it came from: the bundled folder's path, or "inline".
    static func source(in host: Bundle = .main) -> (text: String, origin: String) {
        if let dir = AppResources.url(forResource: "Shaders", withExtension: nil, target: "Presentation", in: host) {
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "metal" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let sources = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            if !sources.isEmpty, sources.count == files.count {
                return (sources.joined(separator: "\n"), dir.path)
            }
        }
        return (InlineShaderSources.files.map(\.source).joined(separator: "\n"), "inline")
    }

    static func make(device: MTLDevice) throws -> MTLLibrary {
        let (text, origin) = source()
        let options = MTLCompileOptions()
        options.mathMode = .fast
        options.languageVersion = .version3_1
        do {
            return try device.makeLibrary(source: text, options: options)
        } catch {
            throw RenderError.shaderCompile("\(origin): \(error)")
        }
    }
}

/// One per process: shader compilation costs ~100 ms, so it is shared by every engine.
package final class RenderContext: @unchecked Sendable {
    package let device: MTLDevice
    package let queue: MTLCommandQueue
    let library: MTLLibrary
    let textureCache: CVMetalTextureCache
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private let lock = NSLock()

    nonisolated(unsafe) private static var sharedInstance: RenderContext?
    private static let sharedLock = NSLock()

    package static func shared() throws -> RenderContext {
        sharedLock.lock(); defer { sharedLock.unlock() }
        if let s = sharedInstance { return s }
        let s = try RenderContext()
        sharedInstance = s
        return s
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw RenderError.noDevice }
        self.device = device
        self.queue = queue
        queue.label = "framelift.render"
        library = try ShaderLibrary.make(device: device)
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let cache else { throw RenderError.noDevice }
        textureCache = cache
    }

    /// `threadsPerThreadgroup`: the fixed threadgroup size of kernels whose threadgroup arrays
    /// have one entry per thread. Register pressure decides the real limit, so it is checked here
    /// rather than left to fail every command buffer.
    func compute(_ name: String, threadsPerThreadgroup: Int = 1) throws -> MTLComputePipelineState {
        let p = try pipeline(name)
        guard p.maxTotalThreadsPerThreadgroup >= threadsPerThreadgroup else {
            throw RenderError.threadgroupTooSmall(function: name, limit: p.maxTotalThreadsPerThreadgroup, needed: threadsPerThreadgroup)
        }
        return p
    }

    private func pipeline(_ name: String) throws -> MTLComputePipelineState {
        lock.lock(); defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        guard let fn = library.makeFunction(name: name) else { throw RenderError.missingFunction(name) }
        let p = try device.makeComputePipelineState(function: fn)
        pipelines[name] = p
        return p
    }

    /// Zero-copy read view of one plane (CVMetalTextureCache). Keep the CVMetalTexture alive
    /// until the GPU work using it has completed.
    func planeTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> (MTLTexture, CVMetalTexture)? {
        let w = CVPixelBufferGetWidthOfPlane(buffer, plane), h = CVPixelBufferGetHeightOfPlane(buffer, plane)
        var cv: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, buffer, nil, format, w, h, plane, &cv) == kCVReturnSuccess,
            let cv, let tex = CVMetalTextureGetTexture(cv)
        else { return nil }
        return (tex, cv)
    }

    /// Read views of both planes with formats for 8-bit (r8/rg8) or 10/16-bit (r16/rg16) 4:2:0.
    func yuvTextures(_ buffer: CVPixelBuffer) -> (y: MTLTexture, c: MTLTexture, keep: [CVMetalTexture])? {
        let deep = !PixelFormats.is8Bit420(buffer)
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
            let (y, ky) = planeTexture(buffer, plane: 0, format: deep ? .r16Unorm : .r8Unorm),
            let (c, kc) = planeTexture(buffer, plane: 1, format: deep ? .rg16Unorm : .rg8Unorm)
        else { return nil }
        return (y, c, [ky, kc])
    }

    /// Writable views of both planes, 8-bit (r8/rg8) or 10-bit (r16/rg16) like the buffer.
    func writableYUVTextures(_ buffer: CVPixelBuffer) -> (y: MTLTexture, c: MTLTexture)? {
        let deep = PixelFormats.is10Bit420(buffer)
        guard let y = writablePlaneTexture(buffer, plane: 0, format: deep ? .r16Unorm : .r8Unorm),
            let c = writablePlaneTexture(buffer, plane: 1, format: deep ? .rg16Unorm : .rg8Unorm)
        else { return nil }
        return (y, c)
    }

    /// Writable view of one IOSurface plane (the texture retains the surface).
    private func writablePlaneTexture(_ buffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat) -> MTLTexture? {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: CVPixelBufferGetWidthOfPlane(buffer, plane),
            height: CVPixelBufferGetHeightOfPlane(buffer, plane),
            mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d, iosurface: surface, plane: plane)
    }
}

package enum PixelFormats {
    package static let videoRange420: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    static let fullRange420: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

    package static func is8Bit420(_ buffer: CVPixelBuffer) -> Bool {
        let f = CVPixelBufferGetPixelFormatType(buffer)
        return f == videoRange420 || f == fullRange420
    }

    package static func is10Bit420(_ buffer: CVPixelBuffer) -> Bool {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        return format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    package static func makePool(width: Int, height: Int, minimum: Int, format: OSType = videoRange420) -> CVPixelBufferPool? {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: minimum] as CFDictionary, attrs as CFDictionary, &pool)
        return pool
    }
}

/// Output frames shaped like the frames given; the pool follows size and format changes.
final class FramePool: @unchecked Sendable {
    private let minimum: Int
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var current: (width: Int, height: Int, format: OSType, pool: CVPixelBufferPool)?

    init(minimum: Int) { self.minimum = minimum }

    func buffer(like frame: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        let format = CVPixelBufferGetPixelFormatType(frame)
        return lock.withLock {
            if current.map({ $0.width != width || $0.height != height || $0.format != format }) ?? true {
                current = PixelFormats.makePool(width: width, height: height, minimum: minimum, format: format).map { (width, height, format, $0) }
            }
            var out: CVPixelBuffer?
            if let current { CVPixelBufferPoolCreatePixelBuffer(nil, current.pool, &out) }
            return out
        }
    }
}

extension MTLComputeCommandEncoder {
    /// One thread per element of a `width` x `height` grid, in threadgroups one SIMD group wide.
    func dispatchGrid(_ pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let simdWidth = pipeline.threadExecutionWidth
        let rows = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / simdWidth))
        dispatchThreads(
            MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: simdWidth, height: rows, depth: 1))
    }
}
