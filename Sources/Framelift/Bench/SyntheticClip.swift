// SPDX-License-Identifier: AGPL-3.0-only
// Reproducible local test streams: procedural scenes rendered on the GPU and encoded with the hardware
// HEVC/H.264 encoder into the same Annex-B access units the PS5 sends. No console or network needed.
import CoreMedia
import CoreVideo
import Foundation
import Metal
import VideoToolbox

enum BenchScene: String, CaseIterable, Sendable {
    case pan, spin, particles, hud, dark, race, cuts, mixed
    var shaderIndex: UInt32 {
        switch self {
        case .pan: 0
        case .spin: 1
        case .particles: 2
        case .hud: 3
        case .dark: 4
        case .race: 5
        case .cuts: 6
        case .mixed: 7
        }
    }
    var summary: String {
        switch self {
        case .pan: "steady camera pan with fine detail, text and round shapes"
        case .spin: "fast camera flicks (~2700 px/s) with roll"
        case .particles: "90 small objects crossing and occluding each other, sweeping pillar"
        case .hud: "fast pan under a static crosshair, score, ammo counter, health bar and minimap"
        case .dark: "low-light scene with a moving torch and grain"
        case .race: "perspective racing road, static car and speedometer"
        case .cuts: "hard scene cuts every 1.5 s"
        case .mixed: "6 s of each scene in turn"
        }
    }
}

/// How the content's frame rate relates to the transport (the PS5 stream) rate.
enum BenchCadence: String, CaseIterable, Sendable {
    /// 30 fps stream of a 30 fps game (the main use case).
    case source30
    /// 60 fps stream of a true 60 fps game: generation must switch itself off.
    case native60
    /// 60 fps stream carrying a 30 fps game (every frame sent twice).
    case repeated60
    var transportFPS: Int { self == .source30 ? 30 : 60 }
    var contentFPS: Int { self == .native60 ? 60 : 30 }
}

struct EncodedClip: Sendable {
    struct Unit: Sendable {
        var data: Data
        var isKeyframe: Bool
        /// Content time of this frame (s).
        var contentTime: Double
    }
    var units: [Unit]
    var codec: VideoCodecKind
    var width: Int, height: Int
    var transportFPS: Int
    var contentFPS: Int
    var scene: BenchScene
    var encodeBitrateKbps: Int
}

enum BenchError: Error, CustomStringConvertible {
    case metal(String), encoder(OSStatus, String), timeout(String), invalid(String)
    var description: String {
        switch self {
        case .metal(let m): "Metal: \(m)"
        case .encoder(let s, let m): "encoder \(m) (status \(s))"
        case .timeout(let m): "timeout: \(m)"
        case .invalid(let m): m
        }
    }
}

/// Renders the procedural scenes into BGRA IOSurface pixel buffers.
final class BenchSceneRenderer: @unchecked Sendable {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    let width: Int, height: Int
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int, device: MTLDevice? = nil) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw BenchError.metal("no device")
        }
        self.device = device
        self.queue = queue
        self.width = width
        self.height = height
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let library = try device.makeLibrary(source: BenchSceneShader.source, options: options)
        guard let fn = library.makeFunction(name: "bench_scene") else { throw BenchError.metal("bench_scene missing") }
        pipeline = try device.makeComputePipelineState(function: fn)
        var c: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &c)
        guard let c else { throw BenchError.metal("texture cache") }
        cache = c
        guard let p = PixelFormats.makePool(width: width, height: height, minimum: 4, format: kCVPixelFormatType_32BGRA) else {
            throw BenchError.metal("pixel buffer pool")
        }
        pool = p
    }

    /// The scene at content time `t` (s). Synchronous (the GPU work is waited for).
    func render(_ scene: BenchScene, at t: Double) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let pb else { throw BenchError.metal("pool exhausted") }
        var cv: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, width, height, 0, &cv) == kCVReturnSuccess,
            let cv, let tex = CVMetalTextureGetTexture(cv), let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder()
        else { throw BenchError.metal("texture") }
        struct Params { var scene: UInt32; var t: Float; var size: SIMD2<Float> }
        var params = Params(scene: scene.shaderIndex, t: Float(t), size: SIMD2(Float(width), Float(height)))
        enc.setComputePipelineState(pipeline)
        enc.setTexture(tex, index: 0)
        enc.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        enc.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: tg)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        withExtendedLifetime(cv) {}
        return pb
    }
}

/// Hardware encoder producing PS5-like Annex-B units: no B-frames (decode order = display order),
/// one IDR at the start, real-time rate control.
final class SyntheticClipEncoder {
    private final class Sink: @unchecked Sendable {
        let lock = NSLock()
        var samples: [(CMSampleBuffer, Double)] = []
        var error: OSStatus = noErr
    }

    static func make(
        scene: BenchScene, cadence: BenchCadence, seconds: Double, width: Int = 1920, height: Int = 1080,
        codec: VideoCodecKind = .hevc, bitrateKbps: Int = 20000, renderer existing: BenchSceneRenderer? = nil
    ) throws -> EncodedClip {
        let renderer = try existing ?? BenchSceneRenderer(width: width, height: height)
        let fps = cadence.transportFPS
        let count = Int((seconds * Double(fps)).rounded())
        let sink = Sink()
        var session: VTCompressionSession?
        let spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { throw BenchError.encoder(status, "create") }
        defer { VTCompressionSessionInvalidate(session) }
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue!)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse!)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrateKbps * 1000)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, count + 1)
        set(kVTCompressionPropertyKey_ProfileLevel, codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(session)

        for i in 0..<count {
            // Content time: a repeated-60 stream sends each 30 fps picture twice.
            let contentIndex = cadence == .repeated60 ? i / 2 : i
            let t = Double(contentIndex) / Double(cadence.contentFPS)
            let pb = try renderer.render(scene, at: t)
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            let props: CFDictionary? = i == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
            let s = VTCompressionSessionEncodeFrame(
                session, imageBuffer: pb, presentationTimeStamp: pts, duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                frameProperties: props, infoFlagsOut: nil
            ) { status, _, sample in
                sink.lock.withLock {
                    if status != noErr { sink.error = status }
                    if let sample { sink.samples.append((sample, t)) }
                }
            }
            guard s == noErr else { throw BenchError.encoder(s, "encode frame \(i)") }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        let (samples, err) = sink.lock.withLock { (sink.samples, sink.error) }
        guard err == noErr else { throw BenchError.encoder(err, "output") }
        guard samples.count == count else { throw BenchError.invalid("encoder produced \(samples.count) of \(count) frames") }
        let units = try samples.map { sample, t in
            let (data, key) = try annexB(sample, hevc: codec == .hevc)
            return EncodedClip.Unit(data: data, isKeyframe: key, contentTime: t)
        }
        return EncodedClip(
            units: units, codec: codec, width: width, height: height, transportFPS: fps, contentFPS: cadence.contentFPS,
            scene: scene, encodeBitrateKbps: bitrateKbps)
    }

    /// Length-prefixed sample -> Annex-B; keyframes carry their parameter sets first (as the PS5 sends them).
    static func annexB(_ sample: CMSampleBuffer, hevc: Bool) throws -> (Data, Bool) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var out = Data()
        let start: [UInt8] = [0, 0, 0, 1]
        if key, let fmt = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            if hevc {
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            } else {
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            }
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let s =
                    hevc
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                guard s == noErr, let ptr else { throw BenchError.encoder(s, "parameter set") }
                out.append(contentsOf: start)
                out.append(ptr, count: size)
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { throw BenchError.invalid("empty sample") }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
            let pointer
        else { throw BenchError.invalid("block buffer") }
        var offset = 0
        while offset + 4 <= length {
            let raw = UnsafeRawPointer(pointer).advanced(by: offset)
            let n = Int(UInt32(bigEndian: raw.loadUnaligned(as: UInt32.self)))
            offset += 4
            guard n > 0, offset + n <= length else { break }
            out.append(contentsOf: start)
            out.append(raw.advanced(by: 4).assumingMemoryBound(to: UInt8.self), count: n)
            offset += n
        }
        return (out, key)
    }
}
