// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

/// Pixel conversion and upscaling for 10-bit decoder output.
struct PixelFormatTests {
    private let wideTags = ColourTags(
        matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020 as String,
        primaries: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
        transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String,
        fullRange: false)

    /// Video-range 10-bit Y'CbCr: 64 is black and 940 is white (code value 1.0 on the layer).
    @Test(arguments: [Upscaler.sharp, .metalFX])
    func tenBitVideoRangeMapsToFullCodeRange(upscaler: Upscaler) throws {
        let context = try RenderContext.shared()
        let encoder = try PresentEncoder(context: context)
        encoder.colour = ColourMapping.decide(wideTags, mode: .automatic)
        encoder.upscaler = upscaler
        let (outputWidth, outputHeight) = (128, 72)  // twice the source, so MetalFX runs when chosen
        for (y, expected) in [(940, 1023), (64, 0), (502, 511)] {
            let frame = try Self.frame(width: 64, height: 36, y: UInt16(y), c: 512)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgr10a2Unorm, width: outputWidth, height: outputHeight, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let target = try #require(context.device.makeTexture(descriptor: descriptor))
            let commandBuffer = try #require(context.queue.makeCommandBuffer())
            let encoded = try #require(encoder.encode(frame, into: target, commandBuffer: commandBuffer, hud: nil))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            withExtendedLifetime(encoded.keep) {}
            #expect(encoded.method == (upscaler == .metalFX ? .metalFX : .sharp))
            var pixel: UInt32 = 0
            target.getBytes(
                &pixel, bytesPerRow: outputWidth * 4, from: MTLRegionMake2D(outputWidth / 2, outputHeight / 2, 1, 1), mipmapLevel: 0)
            let (r, g, b) = ((pixel >> 20) & 0x3ff, (pixel >> 10) & 0x3ff, pixel & 0x3ff)
            for channel in [r, g, b] {
                #expect(abs(Int(channel) - expected) <= 3, "Y \(y) -> \(r),\(g),\(b), expected \(expected)")
            }
        }
    }

    @Test func outputFramesFollowTheSizeAndBitDepthOfTheInput() throws {
        let context = try RenderContext.shared()
        let outputs = FramePool(minimum: 2)
        let tenBit = try Self.frame(width: 64, height: 36, y: 64, c: 512)
        let eightBit = try Self.frame(width: 128, height: 72, y: 64, c: 512, format: PixelFormats.videoRange420)
        for source in [tenBit, eightBit, tenBit] {
            let output = try #require(outputs.buffer(like: source))
            #expect(CVPixelBufferGetWidth(output) == CVPixelBufferGetWidth(source))
            #expect(CVPixelBufferGetHeight(output) == CVPixelBufferGetHeight(source))
            #expect(CVPixelBufferGetPixelFormatType(output) == CVPixelBufferGetPixelFormatType(source))
            let planes = try #require(context.writableYUVTextures(output))
            let deep = PixelFormats.is10Bit420(source)
            #expect(planes.y.pixelFormat == (deep ? .r16Unorm : .r8Unorm))
            #expect(planes.c.pixelFormat == (deep ? .rg16Unorm : .rg8Unorm))
            #expect(planes.c.width == CVPixelBufferGetWidth(source) / 2)
        }
    }

    /// An x420 (10-bit video range) IOSurface frame of one colour; samples sit in the top 10 bits.
    static func frame(width: Int, height: Int, y: UInt16, c: UInt16,
                      format: OSType = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:], kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for (plane, value) in [(0, y), (1, c)] {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            for row in 0..<rows {
                let samples = base.advanced(by: row * stride).assumingMemoryBound(to: UInt16.self)
                for index in 0..<(stride / 2) { samples[index] = value << 6 }
            }
        }
        return buffer
    }
}
