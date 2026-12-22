// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

struct ColourMappingTests {
    private let ps5SDR = ColourTags(
        matrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String,
        primaries: kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
        transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String,
        fullRange: false)

    @Test func ps5SDRMapsToBT709VideoRangeSRGB() {
        let mapping = ColourMapping.decide(ps5SDR, mode: .automatic)
        #expect(mapping == ColourMapping.standard)
        #expect(!mapping.matrixAssumed)
        #expect(mapping.layer.makeColorSpace()?.name == CGColorSpace.sRGB)
    }

    @Test func untaggedDefaultsTo709VideoSRGB() {
        let mapping = ColourMapping.decide(.untagged, mode: .automatic)
        #expect(mapping.matrix == .bt709 && !mapping.fullRange && mapping.layer == .sRGB && mapping.matrixAssumed)
    }

    @Test func matrixRangeAndPrimariesFollowTags() {
        var tags = ColourTags.untagged
        tags.matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String
        tags.fullRange = true
        let sd = ColourMapping.decide(tags, mode: .automatic)
        #expect(sd.matrix == .bt601 && sd.fullRange && sd.layer == .sRGB)

        tags = ColourTags(
            matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020 as String,
            primaries: kCVImageBufferColorPrimaries_ITU_R_2020 as String,
            transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String, fullRange: false)
        let wide = ColourMapping.decide(tags, mode: .automatic)
        #expect(wide.matrix == .bt2020 && wide.layer == LayerColourSpace(primaries: .bt2020, curve: .sRGB))
        #expect(wide.layer.makeColorSpace()?.name == CGColorSpace.itur_2020_sRGBGamma)
    }

    @Test func manualModesPickTheCurve() {
        #expect(ColourMapping.decide(ps5SDR, mode: .bt1886).layer == LayerColourSpace(primaries: .bt709, curve: .gamma24))
        #expect(ColourMapping.decide(ps5SDR, mode: .sRGB).layer == .sRGB)
        let legacy = ColourMapping.decide(ps5SDR, mode: .legacy709).layer
        #expect(legacy.makeColorSpace()?.name == CGColorSpace.itur_709)
        #expect(LayerColourSpace(primaries: .bt709, curve: .gamma24).makeColorSpace() != nil)
    }

    @Test func bt709VideoRangeConstantsAreTheStandardCoefficients() {
        let constants = ColourMapping.standard.constants(tenBit: false)
        let close = { (value: Float, expected: Double) in abs(Double(value) - expected) < 1e-4 }
        #expect(close(constants.r.z, 1.5748) && close(constants.g.y, -0.1873))
        #expect(close(constants.g.z, -0.4681) && close(constants.b.y, 1.8556))
        #expect(close(constants.range.x, 255.0 / 219) && close(constants.range.y, -16.0 / 219))
        #expect(close(constants.range.z, 255.0 / 224) && close(constants.range.w, -128.0 / 224))
        #expect(MemoryLayout<PresentColourConstants>.stride == 80)  // 5 x float4 in Present.metal
    }

    /// Chroma is sampled where the stream sites it; untagged H.264/HEVC is left-sited.
    @Test func chromaOffsetFollowsSiting() {
        #expect(ColourMapping.decide(ps5SDR, mode: .automatic).chromaOffset == SIMD2(0.5, 0))
        var tags = ps5SDR
        let expected: [(CFString, SIMD2<Double>)] = [
            (kCVImageBufferChromaLocation_Left, SIMD2(0.5, 0)), (kCVImageBufferChromaLocation_Center, SIMD2(0, 0)),
            (kCVImageBufferChromaLocation_TopLeft, SIMD2(0.5, 0.5)), (kCVImageBufferChromaLocation_Top, SIMD2(0, 0.5)),
            (kCVImageBufferChromaLocation_BottomLeft, SIMD2(0.5, -0.5)), (kCVImageBufferChromaLocation_Bottom, SIMD2(0, -0.5)),
            (kCVImageBufferChromaLocation_DV420, SIMD2(0.5, 0)),
        ]
        for (location, offset) in expected {
            tags.chromaLocation = location as String
            #expect(ColourMapping.decide(tags, mode: .automatic).chromaOffset == offset, "\(location)")
        }
    }

    @Test func chromaLocationIsReadFromTheFrame() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
        let frame = try #require(buffer)
        #expect(ColourTags.read(frame).chromaLocation == nil)
        CVBufferSetAttachment(frame, kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Center, .shouldPropagate)
        #expect(ColourTags.read(frame).chromaLocation == kCVImageBufferChromaLocation_Center as String)
    }

    /// Shaders compile at runtime: catch Metal errors in Present.metal here, not at stream start.
    @Test func presentPipelinesBuild() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        _ = try PresentEncoder(context: RenderContext.shared())
    }
}
