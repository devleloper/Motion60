// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Metal
import MetalFX
import Testing
@testable import Presentation
@testable import RemotePlay

/// A live window resize changes the drawable size every frame; the MetalFX scaler (and its two
/// output-sized textures) is rebuilt only once a new size holds.
struct MetalFXScalerRebuildTests {
    static var metalFXAvailable: Bool {
        (try? RenderContext.shared()).map { MTLFXSpatialScalerDescriptor.supportsDevice($0.device) } ?? false
    }

    @Test(.enabled(if: metalFXAvailable, "MetalFX spatial scaling is not available on this GPU"))
    func scalerWaitsForAStableSizeBeforeRebuilding() throws {
        let context = try RenderContext.shared()
        let encoder = try PresentEncoder(context: context)
        encoder.upscaler = .metalFX
        let pool = try #require(PixelFormats.makePool(width: 640, height: 360, minimum: 1))
        var frame: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &frame)
        let source = try #require(frame)

        func present(_ width: Int, _ height: Int) throws -> UpscaleMethod {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: PresentEncoder.outputFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            let target = try #require(context.device.makeTexture(descriptor: descriptor))
            let commandBuffer = try #require(context.queue.makeCommandBuffer())
            let (method, keep) = try #require(encoder.encode(source, into: target, commandBuffer: commandBuffer, hud: nil))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            withExtendedLifetime(keep) {}
            return method
        }

        // The first scaler is built at once.
        #expect(try present(1280, 720) == .metalFX)
        // A live resize: a new size every frame keeps the sharp pass and the old scaler.
        for step in 1...6 {
            #expect(try present(1280 + 64 * step, 720 + 36 * step) == .sharp)
        }
        // A size that holds for two presents gets its scaler.
        #expect(try present(1920, 1080) == .sharp)
        #expect(try present(1920, 1080) == .metalFX)
        #expect(try present(1920, 1080) == .metalFX)
    }
}
