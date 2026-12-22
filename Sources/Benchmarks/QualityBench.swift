// SPDX-License-Identifier: AGPL-3.0-only
// Offline quality benchmark of the mid-frame generators against ground truth. The synthetic
// scenes are analytic, so the true frame half-way between two 30 fps frames can be rendered
// exactly: every generator gets frames t and t + 1/30 (4:2:0, as the decoder gives them) and is
// scored on its output against the rendered frame at t + 1/60.
//
//   Framelift --quality [--scenes pan,spin,...] [--pairs 40] [--codec] [--out DIR]
//
// Scores: luma PSNR over the frame and over its moving pixels, and the 99th percentile of 16x16
// block error (where ghosting and broken edges show up). "repeat" (show the older frame again)
// and "blend" (cross-fade) are the baselines a real generator has to beat.
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Metal
import Presentation
import RemotePlay
import UniformTypeIdentifiers
import VideoToolbox

package enum QualityBench {
    package static func requested(_ arguments: [String]) -> Bool { arguments.contains("--quality") }

    struct Options {
        var scenes: [BenchScene] = [.pan, .spin, .particles, .hud, .dark, .race]
        var pairs = 40
        /// Extra back-to-back runs of the Metal generator per pair; the last one is timed.
        var hotRuns = 0
        /// Pair index whose frames are written as PNG (nil: none).
        var dumpPair: Int?
        var width = 1920, height = 1080
        /// Run the inputs through the hardware HEVC encoder and decoder (as a stream would) at this rate.
        var codecKbps: Int?
        var out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("slipstream-quality")

        static func parse(_ args: [String]) throws -> Options {
            var o = Options()
            var i = 1
            func value() throws -> String {
                i += 1
                guard i < args.count else { throw BenchError.invalid("missing value for \(args[i - 1])") }
                return args[i]
            }
            while i < args.count {
                switch args[i] {
                case "--quality": break
                case "--scenes":
                    o.scenes = try value().split(separator: ",").map { name in
                        guard let s = BenchScene(rawValue: String(name)) else { throw BenchError.invalid("unknown scene \(name)") }
                        return s
                    }
                case "--pairs": o.pairs = max(2, Int(try value()) ?? 40)
                case "--dump": o.dumpPair = Int(try value())
                case "--hot": o.hotRuns = max(0, Int(try value()) ?? 0)
                case "--codec": o.codecKbps = Int(try value()) ?? 20000
                case "--out": o.out = URL(fileURLWithPath: try value())
                default: break
                }
                i += 1
            }
            return o
        }
    }

    struct Score: Codable {
        var psnr: Double
        var movingPsnr: Double
        var block99: Double
        var ms: Double
        var gpuMs: Double = 0
    }

    struct SceneResult: Codable {
        var scene: String
        var generators: [String: Score]
    }

    // MARK: Entry

    package static func main() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        do {
            let o = try Options.parse(CommandLine.arguments)
            let results = try run(o)
            try write(results, options: o)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(AppIdentity.displayName) quality: \(error)\n".utf8))
            exit(2)
        }
    }

    static let generatorNames = ["repeat", "blend", "appleML", "metalMotion"]

    static func run(_ o: Options) throws -> [SceneResult] {
        let ctx = try RenderContext.shared()
        let renderer = try BenchSceneRenderer(width: o.width, height: o.height, device: ctx.device)
        let converter = try YUVConverter(width: o.width, height: o.height)
        let codec = try o.codecKbps.map { try CodecRoundTrip(width: o.width, height: o.height, kbps: $0) }
        let llfi = AppleLLFIInterpolator.isSupported ? AppleLLFIInterpolator(keepWarm: false) : nil
        let metal = try MetalMotionInterpolator(context: ctx)
        llfi?.prepare(width: o.width, height: o.height)
        metal.prepare(width: o.width, height: o.height)
        if let llfi {
            let probe = try converter.convert(try renderer.render(.pan, at: 0))
            let deadline = Date().addingTimeInterval(20)
            while !llfi.isReady(for: probe), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        }
        var results: [SceneResult] = []
        for scene in o.scenes {
            print("scene \(scene.rawValue)…")
            var scores: [String: [Score]] = [:]
            llfi?.reset()
            metal.reset()
            codec?.reset()
            // Scenes start their motion at t = 0; skip the first second.
            var previous: CVPixelBuffer?
            for i in 0...o.pairs {
                let t = 1.0 + Double(i) / 30
                var frame = try converter.convert(try renderer.render(scene, at: t))
                if let codec { frame = try codec.roundTrip(frame) }
                defer { previous = frame }
                guard let previous else { continue }
                let truth = try converter.convert(try renderer.render(scene, at: t - 1.0 / 60))
                let motion = LumaPlane(previous).movingMask(LumaPlane(frame))
                func score(_ name: String, _ out: CVPixelBuffer?, ms: Double, gpuMs: Double = 0) {
                    guard let out else { return }
                    var s = Self.score(out, truth: truth, moving: motion, ms: ms)
                    s.gpuMs = gpuMs
                    scores[name, default: []].append(s)
                }
                score("repeat", previous, ms: 0)
                score("blend", LumaPlane.blend(previous, frame), ms: 0)
                var llfiOut: CVPixelBuffer?
                if let llfi {
                    let run = sync(llfi, previous, frame)
                    llfiOut = run.frame
                    score("appleML", run.frame, ms: run.wallMs)
                }
                // Hot timing: the GPU idles while the CPU scores, so its clocks drop between pairs;
                // a few back-to-back runs show the cost at streaming clocks (the last one is kept).
                let metalRun = sync(metal, previous, frame)
                var timing = (wallMs: metalRun.wallMs, gpuMs: metalRun.gpuMs)
                for _ in 0..<o.hotRuns {
                    metal.reset()
                    let hotRun = sync(metal, previous, frame)
                    timing = (hotRun.wallMs, hotRun.gpuMs)
                }
                score("metalMotion", metalRun.frame, ms: timing.wallMs, gpuMs: timing.gpuMs)
                if o.dumpPair == i {
                    let dir = o.out.appendingPathComponent("frames/\(scene.rawValue)")
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for (name, buffer) in [("0-previous", previous), ("1-truth", truth), ("2-current", frame), ("3-metal", metalRun.frame), ("4-appleML", llfiOut)] {
                        if let buffer { PNGDump.write(buffer, to: dir.appendingPathComponent("\(name).png")) }
                    }
                }
            }
            var merged: [String: Score] = [:]
            for (name, list) in scores where !list.isEmpty {
                let n = Double(list.count)
                let msSorted = list.map(\.ms).sorted()
                merged[name] = Score(
                    psnr: list.map(\.psnr).reduce(0, +) / n,
                    movingPsnr: list.map(\.movingPsnr).reduce(0, +) / n,
                    block99: list.map(\.block99).reduce(0, +) / n,
                    ms: msSorted[msSorted.count / 2],
                    gpuMs: list.map(\.gpuMs).sorted()[list.count / 2])
            }
            let result = SceneResult(scene: scene.rawValue, generators: merged)
            results.append(result)
            print(table([result]))
        }
        return results
    }

    private static func sync(_ g: FrameInterpolating, _ a: CVPixelBuffer, _ b: CVPixelBuffer)
        -> (frame: CVPixelBuffer?, wallMs: Double, gpuMs: Double)
    {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: InterpolationResult?
        g.interpolate(previous: a, current: b) { r in result = r; done.signal() }
        _ = done.wait(timeout: .now() + 2)
        return (result?.frame, result?.wallMs ?? 0, result?.gpuMs ?? 0)
    }

    private static func score(_ out: CVPixelBuffer, truth: CVPixelBuffer, moving: [Bool], ms: Double) -> Score {
        let a = LumaPlane(out), b = LumaPlane(truth)
        var total = 0.0, movingTotal = 0.0, movingCount = 0
        let bw = a.width / 16, bh = a.height / 16
        var blocks = [Double](repeating: 0, count: bw * bh)
        for y in 0..<a.height {
            for x in 0..<a.width {
                let d = Double(a[x, y]) - Double(b[x, y])
                let e = d * d
                total += e
                if moving[y * a.width + x] { movingTotal += e; movingCount += 1 }
                let bx = x / 16, by = y / 16
                if bx < bw, by < bh { blocks[by * bw + bx] += e }
            }
        }
        func psnr(_ mse: Double) -> Double { mse <= 1e-9 ? 99 : 10 * log10(255 * 255 / mse) }
        blocks.sort()
        let p99 = blocks[min(blocks.count - 1, Int(Double(blocks.count) * 0.99))] / 256
        return Score(
            psnr: psnr(total / Double(a.width * a.height)),
            movingPsnr: movingCount > 0 ? psnr(movingTotal / Double(movingCount)) : psnr(total / Double(a.width * a.height)),
            block99: sqrt(p99), ms: ms)
    }

    static func table(_ results: [SceneResult]) -> String {
        var lines: [String] = []
        for r in results {
            lines.append("  \(r.scene)")
            for name in generatorNames {
                guard let s = r.generators[name] else { continue }
                lines.append(String(format: "    %-12@ PSNR %5.2f dB · moving %5.2f dB · worst-1%% block RMS %5.1f · %5.2f ms%@",
                                    name as NSString, s.psnr, s.movingPsnr, s.block99, s.ms,
                                    (s.gpuMs > 0 ? String(format: " (GPU %.2f ms)", s.gpuMs) : "") as NSString))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func write(_ results: [SceneResult], options o: Options) throws {
        try FileManager.default.createDirectory(at: o.out, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: o.out.appendingPathComponent("quality.json"))
        var text = "── \(AppIdentity.displayName) mid-frame quality vs ground truth (\(o.width)x\(o.height), \(o.pairs) pairs/scene"
        text += o.codecKbps.map { ", HEVC \($0 / 1000) Mbps round trip)" } ?? ", uncompressed inputs)"
        text += "\n" + table(results) + "\n"
        var means: [String: (Double, Double, Double)] = [:]
        for r in results {
            for (name, s) in r.generators {
                let sum = means[name, default: (0, 0, 0)]
                means[name] = (sum.0 + s.psnr, sum.1 + s.movingPsnr, sum.2 + s.ms)
            }
        }
        text += "  mean over scenes\n"
        for name in generatorNames {
            guard let m = means[name] else { continue }
            let n = Double(results.count)
            text += String(format: "    %-12@ PSNR %5.2f dB · moving %5.2f dB · %5.2f ms\n", name as NSString, m.0 / n, m.1 / n, m.2 / n)
        }
        try text.write(to: o.out.appendingPathComponent("quality.txt"), atomically: true, encoding: .utf8)
        print(text)
    }
}

/// CPU view of a 4:2:0 buffer's 8-bit luma plane (10-bit is reduced to 8).
private struct LumaPlane {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init(_ buffer: CVPixelBuffer) {
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let deep = PixelFormats.is10Bit420(buffer)
        var out = [UInt8](repeating: 0, count: width * height)
        if let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            for y in 0..<height {
                let row = base.advanced(by: y * stride)
                for x in 0..<width {
                    out[y * width + x] = deep ? UInt8(row.load(fromByteOffset: x * 2, as: UInt16.self) >> 8) : row.load(fromByteOffset: x, as: UInt8.self)
                }
            }
        }
        bytes = out
    }

    subscript(x: Int, y: Int) -> UInt8 { bytes[y * width + x] }

    /// Pixels whose luma changes by more than 6 code values between the two real frames.
    func movingMask(_ other: LumaPlane) -> [Bool] {
        zip(bytes, other.bytes).map { abs(Int($0) - Int($1)) > 6 }
    }

    /// Per-sample average of both planes of two 8-bit 4:2:0 buffers.
    static func blend(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> CVPixelBuffer? {
        guard PixelFormats.is8Bit420(a), PixelFormats.is8Bit420(b),
            let pool = PixelFormats.makePool(width: CVPixelBufferGetWidth(a), height: CVPixelBufferGetHeight(a), minimum: 1, format: CVPixelBufferGetPixelFormatType(a))
        else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        for buffer in [a, b, out] { CVPixelBufferLockBaseAddress(buffer, []) }
        defer { for buffer in [a, b, out] { CVPixelBufferUnlockBaseAddress(buffer, []) } }
        for plane in 0..<2 {
            guard let pa = CVPixelBufferGetBaseAddressOfPlane(a, plane), let pb = CVPixelBufferGetBaseAddressOfPlane(b, plane),
                let po = CVPixelBufferGetBaseAddressOfPlane(out, plane)
            else { continue }
            let rows = CVPixelBufferGetHeightOfPlane(a, plane)
            let bytes = CVPixelBufferGetWidthOfPlane(a, plane) * (plane == 0 ? 1 : 2)
            let sa = CVPixelBufferGetBytesPerRowOfPlane(a, plane), sb = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
            let so = CVPixelBufferGetBytesPerRowOfPlane(out, plane)
            for y in 0..<rows {
                let ra = pa.advanced(by: y * sa).assumingMemoryBound(to: UInt8.self)
                let rb = pb.advanced(by: y * sb).assumingMemoryBound(to: UInt8.self)
                let ro = po.advanced(by: y * so).assumingMemoryBound(to: UInt8.self)
                for x in 0..<bytes { ro[x] = UInt8((Int(ra[x]) + Int(rb[x]) + 1) / 2) }
            }
        }
        CVBufferPropagateAttachments(a, out)
        return out
    }
}

/// BGRA -> 4:2:0 video range, BT.709 (what the decoder hands the presentation engine).
final class YUVConverter {
    private let session: VTPixelTransferSession
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int) throws {
        var s: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s) == noErr, let s,
            let pool = PixelFormats.makePool(width: width, height: height, minimum: 4)
        else { throw BenchError.invalid("pixel transfer unavailable") }
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(s, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        session = s
        self.pool = pool
    }

    func convert(_ bgra: CVPixelBuffer) throws -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out, VTPixelTransferSessionTransferImage(session, from: bgra, to: out) == noErr else {
            throw BenchError.invalid("pixel transfer failed")
        }
        return out
    }
}

/// HEVC encode + decode of single frames, so inputs carry real compression artifacts.
final class CodecRoundTrip {
    private let encoder: VTCompressionSession
    private var decoder: VTDecompressionSession?
    private var format: CMFormatDescription?
    private var frameIndex: Int64 = 0

    init(width: Int, height: Int, kbps: Int) throws {
        var e: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true] as CFDictionary
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &e) == noErr, let e
        else { throw BenchError.invalid("HEVC encoder unavailable") }
        VTSessionSetProperty(e, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(e, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(e, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: kbps * 1000))
        VTSessionSetProperty(e, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 600))
        VTCompressionSessionPrepareToEncodeFrames(e)
        encoder = e
    }

    func reset() { frameIndex = 0 }

    func roundTrip(_ frame: CVPixelBuffer) throws -> CVPixelBuffer {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var sample: CMSampleBuffer?
        let pts = CMTime(value: frameIndex, timescale: 30)
        let props = frameIndex == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        frameIndex += 1
        VTCompressionSessionEncodeFrame(encoder, imageBuffer: frame, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props, infoFlagsOut: nil) { _, _, s in sample = s; done.signal() }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: pts)
        _ = done.wait(timeout: .now() + 2)
        guard let sample, let fd = CMSampleBufferGetFormatDescription(sample) else { throw BenchError.invalid("encode failed") }
        if decoder == nil || format.map({ !CMFormatDescriptionEqual($0, otherFormatDescription: fd) }) ?? true {
            if let decoder { VTDecompressionSessionInvalidate(decoder) }
            var d: VTDecompressionSession?
            let attrs = [kCVPixelBufferPixelFormatTypeKey as String: PixelFormats.videoRange420,
                         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
            guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fd, decoderSpecification: nil,
                                               imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &d) == noErr
            else { throw BenchError.invalid("decoder unavailable") }
            decoder = d
            format = fd
        }
        guard let decoder else { throw BenchError.invalid("decoder unavailable") }
        nonisolated(unsafe) var image: CVPixelBuffer?
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, buffer, _, _ in
            image = buffer
        }
        VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        guard status == noErr, let image else { throw BenchError.invalid("decode failed") }
        return image
    }
}

/// PNG of a video buffer for eyeballing artifacts (Core Image does the 4:2:0 -> RGB).
enum PNGDump {
    static func write(_ buffer: CVPixelBuffer, to url: URL) {
        let image = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let cg = context.createCGImage(image, from: image.extent),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
    }
}
