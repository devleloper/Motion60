// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import Testing
@testable import Presentation
@testable import RemotePlay

private final class NullController: ControllerSink { var sent = 0; func send(_ state: ControllerSnapshot) { sent += 1 } }
private final class NullFrames: FrameSink { var submitted = 0; func submit(_ frame: DecodedFrame) { submitted += 1 }; func reset() {} }

private func frame(luma: UInt8, sequence: UInt64, arrival: UInt64) throws -> DecodedFrame {
    var created: CVPixelBuffer?
    CVPixelBufferCreate(nil, 128, 72, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &created)
    let buffer = try #require(created)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
    memset(base, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * 72)
    return DecodedFrame(pixelBuffer: buffer, sequence: sequence, arrivalHostTime: arrival, decodedHostTime: arrival, discontinuity: false)
}

struct LatencyProbeTests {
    @Test func sessionAndProbeDoNotKeepEachOtherAlive() {
        final class Session: ControllerSink {
            var frames: FrameSink?
            func send(_ state: ControllerSnapshot) {}
        }
        weak var releasedSession: Session?
        weak var releasedProbe: LatencyProbe?
        do {
            let session = Session()
            let probe = LatencyProbe(controller: session, frames: NullFrames(), status: ProbeStatus())
            session.frames = probe
            releasedSession = session
            releasedProbe = probe
        }
        #expect(releasedSession == nil)
        #expect(releasedProbe == nil)
    }

    @Test func measuresPressToFirstBigPictureChange() throws {
        let controller = NullController(), frames = NullFrames()
        let status = ProbeStatus()
        let probe = LatencyProbe(controller: controller, frames: frames, status: status)
        #expect(probe.toggle())
        let start = HostClock.now()
        probe.submit(try frame(luma: 100, sequence: 0, arrival: start))
        probe.submit(try frame(luma: 101, sequence: 1, arrival: start + HostClock.ticks(seconds: 0.033)))
        var pressed = ControllerSnapshot(); pressed.buttons = [.options]
        probe.send(pressed)  // the probe stamps the press with HostClock.now()
        let press = HostClock.now()
        probe.submit(try frame(luma: 102, sequence: 2, arrival: press + HostClock.ticks(seconds: 0.040)))  // small change: ignored
        probe.submit(try frame(luma: 30, sequence: 3, arrival: press + HostClock.ticks(seconds: 0.080)))  // pause menu
        let text = status.text ?? ""
        #expect(text.contains("round trip"))
        #expect(text.contains("of 1"))
        #expect(controller.sent == 1 && frames.submitted == 4)  // everything still forwarded
        #expect(!probe.toggle())
        #expect(status.text == nil)
    }
}
