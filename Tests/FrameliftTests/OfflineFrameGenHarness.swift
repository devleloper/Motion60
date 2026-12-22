// SPDX-License-Identifier: AGPL-3.0-only
// Offline check of frame generation on a recorded stream (dev only). Runs when FRAMELIFT_CLIP points to a
// recording; FRAMELIFT_FRAMES lists frame indices k (each pair k, k+1 is interpolated); PNGs go to FRAMELIFT_OUT:
// <k>-a-real.png, <k>-b-plain.png (Apple ML only), <k>-c-guard.png (with the subtitle/HUD guard), <k>-d-real.png.
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

@Suite struct OfflineFrameGenHarness {
    static let hasClipAndOutput = ProcessInfo.processInfo.environment["FRAMELIFT_CLIP"] != nil
        && ProcessInfo.processInfo.environment["FRAMELIFT_OUT"] != nil

    @Test(.enabled(if: hasClipAndOutput, "Needs a recording in FRAMELIFT_CLIP and an output folder in FRAMELIFT_OUT"))
    func renderPairs() throws {
        let env = ProcessInfo.processInfo.environment
        let clip = try #require(env["FRAMELIFT_CLIP"]), out = try #require(env["FRAMELIFT_OUT"])
        func frameList(_ key: String, default fallback: String = "") -> [Int] {
            (env[key] ?? fallback).split(separator: ",").compactMap { Int($0) }
        }
        let frames = frameList("FRAMELIFT_FRAMES", default: "0")
        let expectReticle = Set(frameList("FRAMELIFT_RETICLE_FRAMES"))
        let expectNoReticle = Set(frameList("FRAMELIFT_NO_RETICLE_FRAMES"))
        let expectNoText = Set(frameList("FRAMELIFT_NO_SUBTITLE_FRAMES"))
        let (width, height) = (1920, 1080)
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

        if env["FRAMELIFT_DETECT_ONLY"] == "1" {
            for index in frames {
                let pair = try Self.decode(clip: clip, from: index, count: 2, width: width, height: height)
                try #require(pair.count == 2)
                let regions = CrosshairDetector.regions(previous: pair[0], current: pair[1])
                if expectReticle.contains(index) { #expect(regions.count == 3) }
                if expectNoReticle.contains(index) { #expect(regions.isEmpty) }
                print("reticle detector-only frame \(index): \(regions.count) arms")
            }
            return
        }

        let interpolator = AppleLLFIInterpolator(keepWarm: false)
        interpolator.prepare(width: width, height: height)
        let probe = try #require(Self.decode(clip: clip, from: frames[0], count: 1, width: width, height: height).first)
        for _ in 0..<200 where !interpolator.isReady(for: probe) { Thread.sleep(forTimeInterval: 0.05) }
        try #require(interpolator.isReady(for: probe))
        let blender = try FrameBlender(context: RenderContext.shared())

        for index in frames {
            let pair = try Self.decode(clip: clip, from: index, count: 2, width: width, height: height)
            try #require(pair.count == 2)
            let plainBox = Box(), guardBox = Box()
            let finished = DispatchSemaphore(value: 0)
            interpolator.interpolate(previous: pair[0], current: pair[1]) { result in
                plainBox.value = result.frame; finished.signal()
            }
            finished.wait()
            let plain = try #require(plainBox.value)
            let regions = try SubtitleDetector.detect(in: pair[1])
            let reticle = CrosshairDetector.regions(previous: pair[0], current: pair[1])
            if expectReticle.contains(index) { #expect(reticle.count == 3) }
            if expectNoReticle.contains(index) { #expect(reticle.isEmpty) }
            print("reticle frame \(index): detected \(reticle)")
            if expectNoText.contains(index) { #expect(regions.isEmpty) }
            let hud = HUDDetector.detect(previous: pair[0], current: pair[1])
            blender.keepSubtitles(previous: pair[0], current: pair[1], generated: plain, regions: regions, hudRegions: hud) { output in
                guardBox.value = output; finished.signal()
            }
            finished.wait()
            let guarded = try #require(guardBox.value)
            print("subtitle frame \(index): detected \(regions)")
            try checkSubtitleRegions(plain: plain, guarded: guarded, regions: Array(regions.prefix(5)) + reticle + hud)
            let name = String(format: "%05d", index)
            try Self.png(pair[0], "\(out)/\(name)-a-real.png")
            try Self.png(plain, "\(out)/\(name)-b-plain.png")
            try Self.png(guarded, "\(out)/\(name)-c-guard.png")
            try Self.png(pair[1], "\(out)/\(name)-d-real.png")
        }
    }

    private func checkSubtitleRegions(plain: CVPixelBuffer, guarded: CVPixelBuffer, regions: [SIMD4<Float>]) throws {
        CVPixelBufferLockBaseAddress(plain, .readOnly)
        CVPixelBufferLockBaseAddress(guarded, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(guarded, .readOnly)
            CVPixelBufferUnlockBaseAddress(plain, .readOnly)
        }
        let width = CVPixelBufferGetWidth(plain), height = CVPixelBufferGetHeight(plain)
        let plainLuma = try #require(CVPixelBufferGetBaseAddressOfPlane(plain, 0)).assumingMemoryBound(to: UInt8.self)
        let guardedLuma = try #require(CVPixelBufferGetBaseAddressOfPlane(guarded, 0)).assumingMemoryBound(to: UInt8.self)
        let plainStride = CVPixelBufferGetBytesPerRowOfPlane(plain, 0)
        let guardedStride = CVPixelBufferGetBytesPerRowOfPlane(guarded, 0)
        var outsideChanged = 0, insideChanged = 0
        for y in 0..<height {
            for x in 0..<width {
                guard plainLuma[y * plainStride + x] != guardedLuma[y * guardedStride + x] else { continue }
                let u = (Double(x) + 0.5) / Double(width), v = (Double(y) + 0.5) / Double(height)
                let inside = regions.contains { u >= Double($0.x) && u <= Double($0.z) && v >= Double($0.y) && v <= Double($0.w) }
                if inside { insideChanged += 1 } else { outsideChanged += 1 }
            }
        }
        #expect(outsideChanged == 0, "\(outsideChanged) luma pixels changed outside detected regions")
        print("subtitle guard: \(insideChanged) pixels changed inside detected lines; \(outsideChanged) outside")
    }

    final class Box: @unchecked Sendable { var value: CVPixelBuffer? }

    enum HarnessError: Error { case ffmpeg }

    /// Decodes `count` frames starting at index `from` with ffmpeg into IOSurface-backed 420v buffers.
    static func decode(clip: String, from: Int, count: Int, width: Int, height: Int) throws -> [CVPixelBuffer] {
        let ffmpeg = Process()
        ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ffmpeg.arguments = [
            "-v", "error", "-i", clip, "-vf", "select=gte(n\\,\(from))", "-fps_mode", "passthrough",
            "-frames:v", "\(count)", "-pix_fmt", "nv12", "-f", "rawvideo", "-",
        ]
        let pipe = Pipe()
        ffmpeg.standardOutput = pipe
        try ffmpeg.run()
        let raw = pipe.fileHandleForReading.readDataToEndOfFile()
        ffmpeg.waitUntilExit()
        let frameBytes = width * height * 3 / 2
        guard ffmpeg.terminationStatus == 0, raw.count >= frameBytes else { throw HarnessError.ffmpeg }
        return (0..<(raw.count / frameBytes)).compactMap { index in
            makeBuffer(raw.subdata(in: index * frameBytes..<(index + 1) * frameBytes), width: width, height: height)
        }
    }

    static func makeBuffer(_ nv12: Data, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
            let buffer
        else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let copied = nv12.withUnsafeBytes { source -> Bool in
            guard let base = source.baseAddress, source.count >= width * height * 3 / 2 else { return false }
            for plane in 0..<2 {
                guard let destination = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return false }
                let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                let rows = plane == 0 ? height : height / 2
                let offset = plane == 0 ? 0 : width * height
                for row in 0..<rows { memcpy(destination + row * stride, base + offset + row * width, width) }
            }
            return true
        }
        guard copied else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return buffer
    }

    static func png(_ buffer: CVPixelBuffer, _ path: String) throws {
        try CIContext().writePNGRepresentation(
            of: CIImage(cvPixelBuffer: buffer), to: URL(fileURLWithPath: path),
            format: .RGBA8, colorSpace: try #require(CGColorSpace(name: CGColorSpace.sRGB)))
    }

    /// A BGRA render target the CPU can read back.
    static func presentTarget(width: Int, height: Int, context: RenderContext) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return try #require(context.device.makeTexture(descriptor: descriptor))
    }

    /// Runs the app's present pass on `frame` and waits for the GPU.
    @discardableResult
    static func present(
        _ frame: CVPixelBuffer, into target: MTLTexture, encoder: PresentEncoder, context: RenderContext
    ) throws -> (gpuMs: Double, method: UpscaleMethod) {
        let commandBuffer = try #require(context.queue.makeCommandBuffer())
        let encoded = try #require(encoder.encode(frame, into: target, commandBuffer: commandBuffer, hud: nil))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        withExtendedLifetime(encoded.keep) {}
        return ((commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000, encoded.method)
    }

    static func bgraBytes(_ texture: MTLTexture) -> [UInt8] {
        let (width, height) = (texture.width, texture.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    static func png(_ texture: MTLTexture, _ path: String) throws {
        let (width, height) = (texture.width, texture.height)
        let provider = try #require(CGDataProvider(data: Data(bgraBytes(texture)) as CFData))
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: sRGB,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = URL(fileURLWithPath: path) as CFURL
        let destination = try #require(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// Renders one recorded frame through the app's own Metal present shader into BGRA (dev only).
/// FRAMELIFT_CLIP + FRAMELIFT_COLOUR_FRAME + FRAMELIFT_OUT -> <out>/present-<k>.bgra (1920x1080x4).
@Suite struct OfflineColourHarness {
    @Test(.enabled(if: OfflineFrameGenHarness.hasClipAndOutput && ProcessInfo.processInfo.environment["FRAMELIFT_COLOUR_FRAME"] != nil,
                   "Needs FRAMELIFT_CLIP, FRAMELIFT_OUT and FRAMELIFT_COLOUR_FRAME"))
    func renderThroughPresentShader() throws {
        let env = ProcessInfo.processInfo.environment
        let clip = try #require(env["FRAMELIFT_CLIP"]), out = try #require(env["FRAMELIFT_OUT"])
        let index = try #require(env["FRAMELIFT_COLOUR_FRAME"].flatMap(Int.init))
        let frame = try #require(OfflineFrameGenHarness.decode(clip: clip, from: index, count: 1, width: 1920, height: 1080).first)
        let context = try RenderContext.shared()
        let target = try OfflineFrameGenHarness.presentTarget(width: 1920, height: 1080, context: context)
        try OfflineFrameGenHarness.present(frame, into: target, encoder: PresentEncoder(context: context), context: context)
        try Data(OfflineFrameGenHarness.bgraBytes(target)).write(to: URL(fileURLWithPath: "\(out)/present-\(index).bgra"))
    }
}

/// FRAMELIFT_SHARP_FRAME rendered at 4480x2520 per FRAMELIFT_SHARPNESS: <out>/sharp-<s>.png and edge strength.
@Suite struct OfflineSharpnessHarness {
    @Test(.enabled(if: OfflineFrameGenHarness.hasClipAndOutput && ProcessInfo.processInfo.environment["FRAMELIFT_SHARP_FRAME"] != nil,
                   "Needs FRAMELIFT_CLIP, FRAMELIFT_OUT and FRAMELIFT_SHARP_FRAME"))
    func renderSharpnessLevels() throws {
        let env = ProcessInfo.processInfo.environment
        let clip = try #require(env["FRAMELIFT_CLIP"]), out = try #require(env["FRAMELIFT_OUT"])
        let index = try #require(env["FRAMELIFT_SHARP_FRAME"].flatMap(Int.init))
        let levels = (env["FRAMELIFT_SHARPNESS"] ?? "0,0.6,1,1.5").split(separator: ",").compactMap { Float($0) }
        let (width, height) = (4480, 2520)
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let frame = try #require(OfflineFrameGenHarness.decode(clip: clip, from: index, count: 1, width: 1920, height: 1080).first)
        let context = try RenderContext.shared()
        let encoder = try PresentEncoder(context: context)
        let target = try OfflineFrameGenHarness.presentTarget(width: width, height: height, context: context)
        for sharpness in levels {
            encoder.sharpness = sharpness
            try OfflineFrameGenHarness.present(frame, into: target, encoder: encoder, context: context)
            let bytes = OfflineFrameGenHarness.bgraBytes(target)
            func green(_ x: Int, _ y: Int) -> Double { Double(bytes[(y * width + x) * 4 + 1]) }
            var laplacian = 0.0
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    laplacian += abs(4 * green(x, y) - green(x - 1, y) - green(x + 1, y) - green(x, y - 1) - green(x, y + 1))
                }
            }
            print(String(format: "sharpness %.2f: mean |laplacian| %.3f", sharpness, laplacian / Double((width - 2) * (height - 2))))
            try OfflineFrameGenHarness.png(target, String(format: "%@/sharp-%.2f.png", out, sharpness))
        }
    }
}
