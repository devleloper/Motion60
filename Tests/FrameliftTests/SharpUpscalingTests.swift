// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

struct SharpUpscalingTests {
    enum SourceFormat: CaseIterable {
        case video8, full8, video10, full10

        var tenBit: Bool { self == .video10 || self == .full10 }
        var fullRange: Bool { self == .full8 || self == .full10 }
        var black: Int { fullRange ? 0 : (tenBit ? 64 : 16) }
        var white: Int { fullRange ? (tenBit ? 1023 : 255) : (tenBit ? 940 : 235) }
        var pixelFormat: OSType {
            switch self {
            case .video8: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            case .full8: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            case .video10: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            case .full10: kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            }
        }

        func code(_ luma: Float) -> UInt16 { UInt16((Float(black) + luma * Float(white - black)).rounded()) }
        func luma(_ code: UInt16) -> Float { Float(Int(code) - black) / Float(white - black) }
    }

    private struct Source {
        let buffer: CVPixelBuffer
        let codes: [UInt16]
        let width, height: Int
        let format: SourceFormat

        func luma(x: Int, y: Int) -> Float {
            format.luma(codes[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)])
        }
    }

    /// High-contrast strokes, diagonal edges and low-contrast texture must not acquire new
    /// local extrema. These scale ratios match 1080p -> 1440p and 1080p -> 2160p.
    @Test(arguments: SourceFormat.allCases)
    func sharpeningDoesNotAddRinging(format: SourceFormat) throws {
        let encoder = try PresentEncoder(context: RenderContext.shared())
        let source = try makeSource(format: format) { x, y in
            if y > 24 && (x % 13 == 3 || y % 9 == 4) { return format.code(0.82) }
            if x > y + 30 && x < y + 33 { return format.code(0.12) }
            return format.code(Float(50 + (x * 7 + y * 3) % 31) / 255)
        }
        for size in [(128, 72), (192, 108)] {
            let output = try render(source, size: size, sharpness: 1.5, encoder: encoder)
            #expect(output.method == .sharp)
            var worstExcursion: Float = 0
            for y in 0..<size.1 {
                for x in 0..<size.0 {
                    let sx = Int(floor((Double(x) + 0.5) * Double(source.width) / Double(size.0) - 0.5))
                    let sy = Int(floor((Double(y) + 0.5) * Double(source.height) / Double(size.1) - 0.5))
                    let local = [
                        source.luma(x: sx, y: sy), source.luma(x: sx + 1, y: sy),
                        source.luma(x: sx, y: sy + 1), source.luma(x: sx + 1, y: sy + 1),
                    ]
                    let value = output.luma[y * size.0 + x]
                    worstExcursion = max(worstExcursion, local.min()! - value, value - local.max()!)
                }
            }
            #expect(worstExcursion < 0.00003, "New luma extrema at \(size): \(worstExcursion)")
        }
    }

    @Test(arguments: SourceFormat.allCases)
    func codeLevelNoiseIsNotSharpened(format: SourceFormat) throws {
        let encoder = try PresentEncoder(context: RenderContext.shared())
        let base = format.code(0.4)
        let source = try makeSource(format: format) { x, y in base + UInt16((x * 7 + y * 3) % 2) }
        for size in [(128, 72), (192, 108)] {
            let plain = try render(source, size: size, sharpness: 0, encoder: encoder)
            let sharp = try render(source, size: size, sharpness: 1.5, encoder: encoder)
            let difference = zip(plain.luma, sharp.luma).map { abs($0 - $1) }.max()!
            #expect(difference < 0.00001)
        }
    }

    /// Thirds are exactly representable in all four luma ranges, so a change in code range or
    /// bit depth must not change the strength of the sharpening applied to this same scene.
    @Test func sharpeningIsIndependentOfCodeRange() throws {
        let encoder = try PresentEncoder(context: RenderContext.shared())
        var reference: [Float]?
        for format in SourceFormat.allCases {
            let source = try makeSource(format: format) { x, y in
                format.code((x / 3 + y / 5) % 2 == 0 ? 1.0 / 3.0 : 2.0 / 3.0)
            }
            let output = try render(source, size: (128, 72), sharpness: 1.5, encoder: encoder)
            if let reference {
                let difference = zip(reference, output.luma).map { abs($0 - $1) }.max()!
                #expect(difference < 0.00003, "Range-dependent sharpening for \(format): \(difference)")
            } else {
                reference = output.luma
            }
        }
    }

    @Test func affineGradientAndNativePresentationStayUnchanged() throws {
        let encoder = try PresentEncoder(context: RenderContext.shared())
        let source = try makeSource(format: .video8) { x, _ in UInt16(40 + 2 * x) }
        for strength: Float in [0, 1.5] {
            for size in [(128, 72), (192, 108)] {
                let output = try render(source, size: size, sharpness: strength, encoder: encoder)
                var error: Float = 0
                for x in 4..<(size.0 - 4) {
                    let sourceX = (Float(x) + 0.5) * Float(source.width) / Float(size.0) - 0.5
                    let expected = (40 + 2 * sourceX - 16) / 219
                    error = max(error, abs(output.luma[size.0 * (size.1 / 2) + x] - expected))
                }
                #expect(error < 0.00003)
            }
            let native = try render(source, size: (source.width, source.height), sharpness: strength, encoder: encoder)
            #expect(native.method == .bilinear)
            let error = zip(native.luma, source.codes).map { abs($0 - source.format.luma($1)) }.max()!
            #expect(error < 0.00003)
        }
    }

    private func makeSource(format: SourceFormat, sample: (Int, Int) -> UInt16) throws -> Source {
        let width = 96, height = 54
        let codes = (0..<(width * height)).map { sample($0 % width, $0 / width) }
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, format.pixelFormat, attrs as CFDictionary, &buffer)
        try #require(status == kCVReturnSuccess)
        let frame = try #require(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        for plane in 0..<2 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane)
            let rows = CVPixelBufferGetHeightOfPlane(frame, plane)
            for y in 0..<rows {
                let row = base.advanced(by: y * stride)
                if format.tenBit {
                    let values = row.assumingMemoryBound(to: UInt16.self)
                    for x in 0..<width { values[x] = (plane == 0 ? codes[y * width + x] : 512) << 6 }
                } else {
                    let values = row.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width { values[x] = plane == 0 ? UInt8(codes[y * width + x]) : 128 }
                }
            }
        }
        return Source(buffer: frame, codes: codes, width: width, height: height, format: format)
    }

    private func render(
        _ source: Source, size: (Int, Int), sharpness: Float, encoder: PresentEncoder
    ) throws -> (luma: [Float], method: UpscaleMethod) {
        let context = try RenderContext.shared()
        encoder.colour = ColourMapping.decide(
            ColourTags(matrix: nil, primaries: nil, transfer: nil, fullRange: source.format.fullRange), mode: .automatic)
        encoder.upscaler = .sharp
        encoder.sharpness = sharpness
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: size.0, height: size.1, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try #require(context.device.makeTexture(descriptor: descriptor))
        let commandBuffer = try #require(context.queue.makeCommandBuffer())
        let encoded = try #require(encoder.encode(source.buffer, into: target, commandBuffer: commandBuffer, hud: nil))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        withExtendedLifetime(encoded.keep) {}
        try #require(commandBuffer.status == .completed)
        var pixels = [SIMD4<Float>](repeating: .zero, count: size.0 * size.1)
        try pixels.withUnsafeMutableBytes {
            target.getBytes(
                try #require($0.baseAddress), bytesPerRow: size.0 * MemoryLayout<SIMD4<Float>>.stride,
                from: MTLRegionMake2D(0, 0, size.0, size.1), mipmapLevel: 0)
        }
        // Neutral chroma makes each RGB component equal to the expanded luma.
        return (pixels.map(\.x), encoded.method)
    }
}
