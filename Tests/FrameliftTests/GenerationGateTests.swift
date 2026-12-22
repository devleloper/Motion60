// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Testing
@testable import Presentation

struct GenerationGateTests {
    /// The event log and the telemetry backend column keep their wording.
    @Test func textKeepsTheLoggedWording() {
        #expect(GenerationGate.generating(.appleML).text == "Apple ML interpolation")
        #expect(GenerationGate.generating(.metalMotion).text == "Metal motion interpolation")
        #expect(GenerationGate.loading(.appleML).text == "none (Apple ML interpolation loading)")
        #expect(GenerationGate.unavailable(nil).text == "none (frame generation unavailable)")
        #expect(GenerationGate.source60.text == "real frames (60 fps source)")
    }

    @Test func hudNamesTheGeneratorAndExplainsWhyNothingIsGenerated() {
        #expect(GenerationGate.generating(.appleML).hudBackend == "Apple ML")
        #expect(GenerationGate.generating(.metalMotion).hudBackend == "Metal")
        #expect(GenerationGate.source60.hudBackend == "real 60")
        #expect(GenerationGate.loading(.metalMotion).hudBackend == "none")

        #expect(GenerationGate.loading(nil).hudStatus == "Frame generation is loading")
        #expect(GenerationGate.unavailable(.appleML).hudStatus == "Frame generation unavailable")
        #expect(GenerationGate.noMetal.hudStatus == "Frame generation unavailable")
        #expect(GenerationGate.displayTooSlow.hudStatus == "Display refresh too low for generation")
        #expect(GenerationGate.unsupportedFormat.hudStatus == "Frame format cannot be interpolated")
        #expect(GenerationGate.generating(.metalMotion).hudStatus == nil)
        #expect(GenerationGate.direct.hudStatus == nil)
    }
}

/// Each generator says which pixel formats it takes; the engine routes other formats to Metal Motion.
struct FrameInterpolatorFormatTests {
    private func buffer(_ format: OSType) throws -> CVPixelBuffer {
        let pool = try #require(PixelFormats.makePool(width: 64, height: 36, minimum: 1, format: format))
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return try #require(buffer)
    }

    @Test func appleMLTakesOnlyEightBitVideoRange() throws {
        let apple = AppleLLFIInterpolator(keepWarm: false)
        #expect(apple.accepts(try buffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)))
        #expect(!apple.accepts(try buffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)))
        #expect(!apple.accepts(try buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)))
    }

    @Test func metalMotionTakesEightAndTenBit() throws {
        let metal = try MetalMotionInterpolator(context: RenderContext.shared())
        for format in [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        ] {
            #expect(metal.accepts(try buffer(format)), "format \(format)")
        }
        #expect(!metal.accepts(try buffer(kCVPixelFormatType_32BGRA)))
    }
}
