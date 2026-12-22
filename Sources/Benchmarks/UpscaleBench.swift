// SPDX-License-Identifier: AGPL-3.0-only
// Offline quality benchmark of the upscaling paths against ground truth. Each analytic scene is
// rendered at the output size (the truth), reduced with Lanczos to the stream size (a game's
// anti-aliased 1080p output), passed through the hardware HEVC encoder and decoder at the
// stream bitrate, and then enlarged back by every path the app can take. The output is scored
// against the truth.
//
//   Framelift --upscale [--targets 2560x1440,3024x1701] [--scenes pan,hud] [--frames 12]
//                       [--codec 15000 | --codec 0] [--out DIR]
//
// Scores: luma PSNR, and "detail": the gradient energy of the output relative to the truth
// (1.00 = as sharp as the truth, below = softer, above = oversharpened or noisy).
import Accelerate
import CoreVideo
import Foundation
import Metal
import MetalPerformanceShaders
import Presentation
import RemotePlay

package enum UpscaleBench {
    package static func requested(_ arguments: [String]) -> Bool { arguments.contains("--upscale") }

    struct Target { var width: Int, height: Int; var label: String { "\(width)x\(height)" } }

    struct Options {
        var targets = [Target(width: 2560, height: 1440), Target(width: 3024, height: 1701), Target(width: 3840, height: 2160)]
        var scenes: [BenchScene] = [.pan, .spin, .particles, .hud, .dark, .race]
        var frames = 12
        var codecKbps: Int? = 15000
        var out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("slipstream-upscale")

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
                case "--upscale": break
                case "--targets":
                    o.targets = try value().split(separator: ",").map { item in
                        let p = item.split(separator: "x").compactMap { Int($0) }
                        guard p.count == 2, p[0] >= 1920, p[1] >= 1080 else { throw BenchError.invalid("bad target \(item)") }
                        return Target(width: p[0], height: p[1])
                    }
                case "--scenes":
                    o.scenes = try value().split(separator: ",").map { name in
                        guard let s = BenchScene(rawValue: String(name)) else { throw BenchError.invalid("unknown scene \(name)") }
                        return s
                    }
                case "--frames": o.frames = max(4, Int(try value()) ?? 12)
                case "--codec": o.codecKbps = (Int(try value()) ?? 15000).nonZero
                case "--out": o.out = URL(fileURLWithPath: try value())
                default: break
                }
                i += 1
            }
            return o
        }
    }

    /// One way of getting from the stream to the screen.
    struct Path {
        var name: String
        var upscaler: Upscaler
        var sharpness: Float
        /// Render at this size and let the compositor stretch it (bilinear) to the target.
        var intermediateHeight: Int?
        /// Stream at 1280x720 and enlarge with VideoToolbox's ML scaler to 1080p first.
        var stream720 = false
    }

    static func paths(sharpnessDefault: Float) -> [Path] {
        var list: [Path] = [
            Path(name: "catmullRom", upscaler: .sharp, sharpness: 0),
            Path(name: "sharp", upscaler: .sharp, sharpness: sharpnessDefault),
        ]
        for s: Float in [0, 0.35, 0.75, 1.1, 1.5] {
            list.append(Path(name: String(format: "metalFX s%.2f", s), upscaler: .metalFX, sharpness: s))
        }
        list.append(Path(name: "metalFX→1440+stretch", upscaler: .metalFX, sharpness: sharpnessDefault, intermediateHeight: 1440))
        if AppleMLUpscaler.isSupported {
            list.append(Path(name: "720p+appleML+metalFX", upscaler: .metalFX, sharpness: sharpnessDefault, stream720: true))
        }
        return list
    }

    struct Score {
        var psnr: Double
        var detail: Double
        var gpuMs: Double
    }

    // MARK: Entry

    package static func main() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        do {
            let o = try Options.parse(CommandLine.arguments)
            let text = try run(o)
            try FileManager.default.createDirectory(at: o.out, withIntermediateDirectories: true)
            try text.write(to: o.out.appendingPathComponent("upscale.txt"), atomically: true, encoding: .utf8)
            print(text)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("\(AppIdentity.displayName) upscale: \(error)\n".utf8))
            exit(2)
        }
    }

    static func run(_ o: Options) throws -> String {
        let ctx = try RenderContext.shared()
        let sharpnessDefault = Float(StreamSettingsLimits.defaultSharpness)
        let all = paths(sharpnessDefault: sharpnessDefault)
        let source1080 = try Stream(width: 1920, height: 1080, kbps: o.codecKbps)
        let source720 = try Stream(width: 1280, height: 720, kbps: o.codecKbps)
        let ml = AppleMLUpscaler.isSupported ? AppleMLUpscaler() : nil
        var report = "── \(AppIdentity.displayName) upscaling vs ground truth (\(o.frames) frames/scene"
        report += o.codecKbps.map { ", HEVC \($0 / 1000) Mbps)\n" } ?? ", uncompressed)\n"
        report += "   detail = gradient energy vs truth (1.00 = as sharp as the truth)\n"
        for target in o.targets {
            let renderer = try BenchSceneRenderer(width: target.width, height: target.height, device: ctx.device)
            // One encoder per path and target: each keeps one MetalFX size, so no present waits
            // for a new size to settle.
            let encoders = try Dictionary(uniqueKeysWithValues: all.map { ($0.name, try PresentEncoder(context: ctx)) })
            var totals: [String: [Score]] = [:]
            var perScene: [String] = []
            for scene in o.scenes {
                print("\(target.label) \(scene.rawValue)…")
                try source1080.reset(); try source720.reset()
                var sceneScores: [String: [Score]] = [:]
                for i in 0..<o.frames {
                    let t = 1.0 + Double(i) / 30
                    let truth = try renderer.render(scene, at: t)
                    let stream = try source1080.next(truth)
                    let small = ml != nil ? try source720.next(truth) : nil
                    // The encoder settles after its key frame.
                    guard i >= 2 else { continue }
                    let truthLuma = try Luma(bgra: truth)
                    for path in all {
                        var input = stream
                        if path.stream720 {
                            guard let small, let ml, let up = sync(ml, small) else { continue }
                            input = up
                        }
                        guard let encoder = encoders[path.name] else { continue }
                        encoder.upscaler = path.upscaler
                        encoder.sharpness = path.sharpness
                        let (texture, gpu) = try present(input, encoder: encoder, ctx: ctx, target: target, intermediateHeight: path.intermediateHeight)
                        let luma = try Luma(texture: texture)
                        sceneScores[path.name, default: []].append(Score(psnr: luma.psnr(truthLuma), detail: luma.gradientEnergy / max(truthLuma.gradientEnergy, 1e-9), gpuMs: gpu))
                    }
                }
                var line = "  \(scene.rawValue):"
                for path in all {
                    guard let list = sceneScores[path.name], !list.isEmpty else { continue }
                    totals[path.name, default: []] += list
                    line += String(format: " %@ %.2f/%.2f", path.name as NSString, mean(list.map(\.psnr)), mean(list.map(\.detail)))
                }
                perScene.append(line)
            }
            report += "\n\(target.label) (stream 1920x1080 → \(target.label))\n"
            report += "    path                       PSNR dB   detail   GPU ms\n"
            for path in all {
                guard let list = totals[path.name], !list.isEmpty else { continue }
                report += String(format: "    %-26@ %6.2f    %5.2f    %5.2f\n", path.name as NSString,
                                 mean(list.map(\.psnr)), mean(list.map(\.detail)), list.map(\.gpuMs).sorted()[list.count / 2])
            }
            report += "  per scene (PSNR/detail)\n" + perScene.joined(separator: "\n") + "\n"
        }
        return report
    }

    private static func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }

    // MARK: Stream simulation

    /// Truth -> Lanczos reduction -> 4:2:0 -> optional HEVC round trip, at one stream size.
    final class Stream {
        let width: Int, height: Int
        private let kbps: Int?
        private let converter: YUVConverter
        private var codec: CodecRoundTrip?
        private let pool: CVPixelBufferPool

        init(width: Int, height: Int, kbps: Int?) throws {
            guard let pool = PixelFormats.makePool(width: width, height: height, minimum: 2, format: kCVPixelFormatType_32BGRA) else {
                throw BenchError.metal("pixel buffer pool")
            }
            self.width = width
            self.height = height
            self.kbps = kbps
            converter = try YUVConverter(width: width, height: height)
            self.pool = pool
        }

        func reset() throws { codec = try kbps.map { try CodecRoundTrip(width: width, height: height, kbps: $0) } }

        func next(_ truth: CVPixelBuffer) throws -> CVPixelBuffer {
            var small: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &small)
            guard let small else { throw BenchError.invalid("pool exhausted") }
            CVPixelBufferLockBaseAddress(truth, .readOnly)
            CVPixelBufferLockBaseAddress(small, [])
            defer { CVPixelBufferUnlockBaseAddress(truth, .readOnly); CVPixelBufferUnlockBaseAddress(small, []) }
            var src = vImage_Buffer(data: CVPixelBufferGetBaseAddress(truth), height: vImagePixelCount(CVPixelBufferGetHeight(truth)),
                                    width: vImagePixelCount(CVPixelBufferGetWidth(truth)), rowBytes: CVPixelBufferGetBytesPerRow(truth))
            var dst = vImage_Buffer(data: CVPixelBufferGetBaseAddress(small), height: vImagePixelCount(height),
                                    width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(small))
            guard vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling)) == kvImageNoError else {
                throw BenchError.invalid("vImage scale failed")
            }
            let yuv = try converter.convert(small)
            return try codec?.roundTrip(yuv) ?? yuv
        }
    }

    private static func sync(_ ml: AppleMLUpscaler, _ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: CVPixelBuffer?
        guard ml.submit(frame, completion: { out = $0; done.signal() }) else { return nil }
        _ = done.wait(timeout: .now() + 2)
        return out
    }

    // MARK: Present

    /// The app's present pass into a shared 8-bit texture of the target size; with an intermediate
    /// height, into that 16:9 size first, then a bilinear stretch (what the compositor does).
    private static func present(_ frame: CVPixelBuffer, encoder: PresentEncoder, ctx: RenderContext, target: Target,
                                intermediateHeight: Int?) throws -> (MTLTexture, Double) {
        func texture(_ w: Int, _ h: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead, .shaderWrite]
            d.storageMode = .shared
            guard let t = ctx.device.makeTexture(descriptor: d) else { throw BenchError.metal("texture") }
            return t
        }
        let out = try texture(target.width, target.height)
        let stage = try intermediateHeight.map { try texture($0 * 16 / 9, $0) }
        guard let cb = ctx.queue.makeCommandBuffer(),
            let (_, keep) = encoder.encode(frame, into: stage ?? out, commandBuffer: cb, hud: nil)
        else { throw BenchError.metal("encode") }
        if let stage {
            let scale = MPSImageBilinearScale(device: ctx.device)
            scale.encode(commandBuffer: cb, sourceTexture: stage, destinationTexture: out)
        }
        cb.commit()
        cb.waitUntilCompleted()
        withExtendedLifetime(keep) {}
        return (out, (cb.gpuEndTime - cb.gpuStartTime) * 1000)
    }

    // MARK: Scoring

    /// Rec.709 luma of an 8-bit BGRA image, in code values.
    struct Luma {
        let width: Int, height: Int
        let values: [Float]

        init(bgra buffer: CVPixelBuffer) throws {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw BenchError.invalid("truth frame has no base address") }
            self.init(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                      base: base, rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        }

        init(texture: MTLTexture) throws {
            let rowBytes = texture.width * 4
            var bytes = [UInt8](repeating: 0, count: rowBytes * texture.height)
            self = try bytes.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { throw BenchError.metal("empty output texture") }
                texture.getBytes(base, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
                return Luma(width: texture.width, height: texture.height, base: UnsafeRawPointer(base), rowBytes: rowBytes)
            }
        }

        private init(width: Int, height: Int, base: UnsafeRawPointer, rowBytes: Int) {
            self.width = width
            self.height = height
            var v = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let b = Float(row[x * 4]), g = Float(row[x * 4 + 1]), r = Float(row[x * 4 + 2])
                    v[y * width + x] = 0.2126 * r + 0.7152 * g + 0.0722 * b
                }
            }
            values = v
        }

        func psnr(_ truth: Luma) -> Double {
            var total = 0.0
            for i in 0..<values.count { let d = Double(values[i] - truth.values[i]); total += d * d }
            let mse = total / Double(values.count)
            return mse <= 1e-9 ? 99 : 10 * log10(255 * 255 / mse)
        }

        /// Mean squared horizontal + vertical difference of neighbouring pixels.
        var gradientEnergy: Double {
            var total = 0.0
            for y in 0..<(height - 1) {
                for x in 0..<(width - 1) {
                    let c = values[y * width + x]
                    let dx = Double(values[y * width + x + 1] - c), dy = Double(values[(y + 1) * width + x] - c)
                    total += dx * dx + dy * dy
                }
            }
            return total / Double((width - 1) * (height - 1))
        }
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}
