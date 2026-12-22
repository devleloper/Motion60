// SPDX-License-Identifier: AGPL-3.0-only
import CoreMedia
import Metal
import Testing
import VideoToolbox
@testable import Benchmarks

private let hasHardwareHEVCEncoder: Bool = {
    guard MTLCreateSystemDefaultDevice() != nil else { return false }
    var list: CFArray?
    guard VTCopyVideoEncoderList(nil, &list) == noErr, let encoders = list as? [[CFString: Any]] else { return false }
    return encoders.contains {
        ($0[kVTVideoEncoderList_CodecType] as? UInt32) == kCMVideoCodecType_HEVC
            && ($0[kVTVideoEncoderList_IsHardwareAccelerated] as? Bool) == true
    }
}()

struct BenchLossTests {
    @Test func lossRunsEncodeAnIDREveryHalfSecond() throws {
        #expect(try BenchOptions.parse(["Framelift", "--bench", "--loss", "0.01"]).keyframeInterval == 15)
        #expect(try BenchOptions.parse(["Framelift", "--bench", "--loss", "0.01", "--cadence", "repeated60"]).keyframeInterval == 30)
        #expect(try BenchOptions.parse(["Framelift", "--bench", "--jitter-ms", "8"]).keyframeInterval == nil)
    }

    @Test(.enabled(if: hasHardwareHEVCEncoder, "Needs Metal and a hardware HEVC encoder"))
    func syntheticClipPlacesIDRsAtTheRequestedInterval() throws {
        let clip = try SyntheticClipEncoder.make(
            scene: .pan, cadence: .source30, seconds: 1, width: 320, height: 192, keyframeInterval: 10)
        #expect(clip.units.indices.filter { clip.units[$0].isKeyframe } == [0, 10, 20])
    }
}
