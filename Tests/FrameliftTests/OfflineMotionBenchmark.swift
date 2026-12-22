// SPDX-License-Identifier: GPL-3.0-or-later
// Metal adaptation of PushFPS a11d8803 portable/app/shaders/frame.frag.
// Copyright (C) 2026 DosukaSOL and the PushFPS contributors.
import CoreImage
import CoreVideo
import Darwin
import Foundation
import Metal
import MotionBenchmarkSupport
import QuartzCore
import Testing
@testable import Presentation

@Suite(.serialized) struct OfflineMotionBenchmark {
    @Test func metalMatchesUpstreamCPUReference() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let width = 320, height = 192, gpu = try MotionGPU(), state = try #require(fmotion_create())
        defer { fmotion_destroy(state) }
        var previous = [UInt8](repeating: 255, count: width * height * 4), current = previous
        for y in 0..<height {
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                for channel in 0..<3 {
                    previous[pixel + channel] = UInt8((x * 3 + y * 5 + channel * 17) % 220)
                    current[pixel + channel] = UInt8((max(0, x - 8) * 3 + y * 5 + channel * 17) % 220)
                }
            }
        }
        let fields = fmotion_estimate(state, &previous, &current, Int32(width), Int32(height), 0)
        let output = try gpu.render(previous: Data(previous), current: Data(current), fields: fields, width: width, height: height).frame
        var reference = [UInt8](repeating: 0, count: width * height * 4)
        #expect(fmotion_reference(state, &previous, &current, &reference, Int32(width), Int32(height)) == 1)
        let actual = try bgra(output, context: CIContext())
        let quality = lumaQuality(actual, Data(reference), width: width, height: height)
        #expect(quality.psnr > 44, "GPU/reference luma PSNR \(quality.psnr)")
        #expect(quality.ssim > 0.99)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FRAMELIFT_MOTION_OUT"] != nil
                   && ProcessInfo.processInfo.environment["FRAMELIFT_MOTION_CLIPS"] != nil,
                   "Needs recordings in FRAMELIFT_MOTION_CLIPS and an output folder in FRAMELIFT_MOTION_OUT"))
    func compareRecordedFrames() async throws {
        let env = ProcessInfo.processInfo.environment
        let output = try #require(env["FRAMELIFT_MOTION_OUT"]), clips = try #require(env["FRAMELIFT_MOTION_CLIPS"])
        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
        let context = CIContext(options: [.cacheIntermediates: false])
        let gpu = try MotionGPU()
        var rows = ["clip,case,frame,method,wall_ms,cpu_ms,pyramid_ms,motion_ms,gpu_ms,missed_33ms,scene_cut,psnr_y,ssim_y,worst_tile_mae,source_psnr,thermal"]
        defer { try? (rows.joined(separator: "\n") + "\n").write(toFile: output + "/results.csv", atomically: true, encoding: .utf8) }
        for (clipID, clip) in clips.components(separatedBy: "|").enumerated() {
            let starts = (env["FRAMELIFT_MOTION_STARTS"] ?? "").split(separator: ",").compactMap { Int($0) }
            let first = clipID < starts.count ? starts[clipID] : 60
            let frames = try OfflineFrameGenHarness.decode(clip: clip, from: first, count: 40, width: 1920, height: 1080)
            try #require(frames.count >= 20)
            let count = min(36, frames.count - 2)
            let rgb = try frames.map { try bgra($0, context: context) }
            for method in ["apple", "cpu-fast", "cpu-balanced"] {
                let apple = AppleLLFIInterpolator(keepWarm: true)
                let state = try #require(fmotion_create())
                defer { fmotion_destroy(state); apple.reset() }
                if method == "apple" {
                    apple.prepare(width: 1920, height: 1080)
                    let limit = Date().addingTimeInterval(30)
                    while !apple.isReady(for: frames[0]), Date() < limit { try await Task.sleep(for: .milliseconds(25)) }
                    #expect(apple.isReady(for: frames[0]))
                }
                for kind in ["adjacent", "heldout"] {
                    for i in 0..<count where kind == "adjacent" || i % 3 == 0 {
                        let next = i + (kind == "adjacent" ? 1 : 2)
                        let cpuStart = cpuTime(), start = CACurrentMediaTime()
                        var pyramidMs = 0.0, motionMs = 0.0, gpuMs = 0.0, cut = false
                        let result: CVPixelBuffer
                        if method == "apple" {
                            let generated = await withCheckedContinuation { continuation in
                                apple.interpolate(previous: frames[i], current: frames[next]) { continuation.resume(returning: $0) }
                            }
                            result = try #require(generated.frame, "Apple interpolation failed: \(generated.failure?.description ?? "unknown")")
                        } else {
                            // Include NV12→BGRA conversion in the CPU path's end-to-end cost.
                            let previous = try bgra(frames[i], context: context), current = try bgra(frames[next], context: context)
                            let fields = previous.withUnsafeBytes { previousBytes in
                                current.withUnsafeBytes { currentBytes in
                                    fmotion_estimate(
                                        state, previousBytes.bindMemory(to: UInt8.self).baseAddress!,
                                        currentBytes.bindMemory(to: UInt8.self).baseAddress!, 1920, 1080,
                                        method == "cpu-fast" ? 1 : 0)
                                }
                            }
                            try #require(fields.columns > 0)
                            pyramidMs = fields.pyramidMs; motionMs = fields.estimateMs; cut = fields.sceneCut != 0
                            let rendered = try gpu.render(previous: previous, current: current, fields: fields, width: 1920, height: 1080)
                            result = rendered.frame; gpuMs = rendered.gpuMs
                        }
                        let wall = (CACurrentMediaTime() - start) * 1000, cpu = (cpuTime() - cpuStart) * 1000
                        var quality = FMotionQuality()
                        let sourceQuality = lumaQuality(rgb[i], rgb[next], width: 1920, height: 1080)
                        if kind == "heldout" {
                            quality = try lumaQuality(bgra(result, context: context), rgb[i + 1], width: 1920, height: 1080)
                            if i == 6 || i == 18 {
                                try OfflineFrameGenHarness.png(result, "\(output)/\(clipID)-\(i)-\(method).png")
                                if method == "apple" {
                                    for (label, index) in [("a", i), ("truth", i + 1), ("b", next)] {
                                        try OfflineFrameGenHarness.png(frames[index], "\(output)/\(clipID)-\(i)-\(label).png")
                                    }
                                }
                            }
                        }
                        rows.append(
                            "\(clipID),\(kind),\(i+first),\(method),\(wall),\(cpu),\(pyramidMs),\(motionMs),\(gpuMs),\(wall > 1000/30 ? 1 : 0),\(cut ? 1 : 0),\(quality.psnr),\(quality.ssim),\(quality.worstTileMAE),\(sourceQuality.psnr),\(ProcessInfo.processInfo.thermalState.rawValue)"
                        )
                        // A 30 fps input cadence; do not overlap work from different methods.
                        let remaining = 1.0 / 30 - (CACurrentMediaTime() - start)
                        if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                    }
                }
                print("motion benchmark clip \(clipID) \(method) complete")
            }
        }
        try clips.write(toFile: output + "/clips.txt", atomically: true, encoding: .utf8)
    }

    private func cpuTime() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// Luma PSNR, SSIM and worst-tile error of `actual` against `expected`, both BGRA.
    private func lumaQuality(_ actual: Data, _ expected: Data, width: Int, height: Int) -> FMotionQuality {
        actual.withUnsafeBytes { actualBytes in
            expected.withUnsafeBytes { expectedBytes in
                fmotion_quality(
                    actualBytes.bindMemory(to: UInt8.self).baseAddress!, expectedBytes.bindMemory(to: UInt8.self).baseAddress!,
                    Int32(width), Int32(height))
            }
        }
    }

    private func bgra(_ frame: CVPixelBuffer, context: CIContext) throws -> Data {
        let width = CVPixelBufferGetWidth(frame), height = CVPixelBufferGetHeight(frame)
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { pixels in
            let options: [CIImageOption: Any] =
                CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA
                ? [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!] : [:]
            context.render(
                CIImage(cvPixelBuffer: frame, options: options), toBitmap: pixels.baseAddress!, rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .BGRA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return data
    }
}

private final class MotionGPU {
    let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLComputePipelineState
    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        queue = try #require(device.makeCommandQueue())
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: "push_interpolate")))
    }
    func render(previous: Data, current: Data, fields: FMotionResult, width: Int, height: Int) throws -> (frame: CVPixelBuffer, gpuMs: Double) {
        func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat, _ bytes: UnsafeRawPointer, _ rowBytes: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared; descriptor.usage = [.shaderRead]
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: rowBytes)
            return texture
        }
        let previousTexture = try previous.withUnsafeBytes { try texture(width, height, .bgra8Unorm, $0.baseAddress!, width * 4) }
        let currentTexture = try current.withUnsafeBytes { try texture(width, height, .bgra8Unorm, $0.baseAddress!, width * 4) }
        let columns = Int(fields.columns), rows = Int(fields.rows)
        let forward = try texture(columns, rows, .rg32Float, #require(fields.forward), columns * 8)
        let backward = try texture(columns, rows, .rg32Float, #require(fields.backward), columns * 8)
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
        let output = try #require(buffer), surface = try #require(CVPixelBufferGetIOSurface(output)?.takeUnretainedValue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = [.shaderWrite]
        let target = try #require(device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0))
        let commandBuffer = try #require(queue.makeCommandBuffer()), encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in [previousTexture, currentTexture, forward, backward, target].enumerated() {
            encoder.setTexture(texture, index: index)
        }
        var constants = SIMD4<Float>(Float(width), Float(height), Float(fields.blockSize), Float(fields.sceneCut))
        encoder.setBytes(&constants, length: 16, index: 0)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        encoder.endEncoding(); commandBuffer.commit(); commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)
        return (output, (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000)
    }
    static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        kernel void push_interpolate(texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
            texture2d<float> f [[texture(2)]], texture2d<float> k [[texture(3)]],
            texture2d<float, access::write> out [[texture(4)]], constant float4& c [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
            if (at.x >= out.get_width() || at.y >= out.get_height()) return;
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 p=float2(at)+0.5, size=c.xy;
            if(c.w>0.5) { out.write(b.read(at),at); return; }
            float2 grid=float2(f.get_width(),f.get_height());
            float2 uv=(clamp(p/c.z-0.5,float2(0),grid-1)+0.5)/grid;
            float2 vf=f.sample(s,uv).rg, vk=-k.sample(s,uv).rg;
            float3 a1=a.sample(s,(p-0.5*vf)/size).rgb*255, b1=b.sample(s,(p+0.5*vf)/size).rgb*255;
            float3 a2=a.sample(s,(p-0.5*vk)/size).rgb*255, b2=b.sample(s,(p+0.5*vk)/size).rgb*255;
            float e1=dot(abs(a1-b1),float3(1.0/3)), e2=dot(abs(a2-b2),float3(1.0/3));
            float w1=1/((e1+4)*(e1+4)), w2=1/((e2+4)*(e2+4));
            float3 color=(mix(a1,b1,0.5)*w1+mix(a2,b2,0.5)*w2)/(w1+w2);
            color=mix(color,e1<=e2?b1:b2,smoothstep(24.0,48.0,min(e1,e2)));
            out.write(float4(clamp(color/255,0.0,1.0),1),at);
        }
        """
}
