// SPDX-License-Identifier: AGPL-3.0-only
// The stream's measured numbers for Performance and the stream controls, taken once per second from the same
// counters as the report. A number that wasn't measured is nil and shows as a dash, never as a target.
import Foundation
import RemotePlay

struct SessionReadings: Equatable {
    enum Freshness: Equatable {
        /// Nothing measured in this run of the app.
        case none
        case live
        /// The game window is hidden or the stream ended: these are the last values from a visible window.
        case lastVisible
    }

    var freshness = Freshness.none
    /// Frames confirmed on screen per second.
    var presentedFPS: Double?
    /// Of those, frames received from the PS5 and frames generated on the Mac.
    var receivedFPS: Double?
    var generatedFPS: Double?
    /// Arrival at the Mac to the screen, median. Not the whole input-to-picture delay.
    var videoMs: Double?
    /// 95% of frame intervals are at most this long.
    var intervalP95Ms: Double?
    var gpuMs: Double?
    var lostFraction: Double?
    var bitrateKbps: Double?
    var panelHz: Double?
    var source: CGSize?
    var output: CGSize?
    /// What enlarged the picture, known once both sizes are.
    var scaler: UpscaleMethod?

    init() {}

    init(history: MotionHistory, isStreaming: Bool, gpuMs: Double, bitrateKbps: Double) {
        let latest = history.points.last
        let live = isStreaming && history.live && latest?.visible != false
        guard let point = live ? latest : history.lastVisiblePoint else { return }
        freshness = live ? .live : .lastVisible
        presentedFPS = point.displayed
        receivedFPS = point.real
        generatedFPS = point.generated
        videoMs = Self.measured(point.videoMs)
        intervalP95Ms = point.gapMs
        lostFraction = point.lostFraction
        panelHz = Self.measured(point.panelHz)
        if point.inputWidth > 0 { source = CGSize(width: point.inputWidth, height: point.inputHeight) }
        if point.outputWidth > 0 { output = CGSize(width: point.outputWidth, height: point.outputHeight) }
        if source != nil, output != nil { scaler = point.encodedScale }
        // These two counters have no history, so they are only valid while the stream runs.
        if live {
            self.gpuMs = Self.measured(gpuMs)
            self.bitrateKbps = Self.measured(bitrateKbps)
        }
    }

    @MainActor static func current(_ coordinator: StreamCoordinator) -> SessionReadings {
        SessionReadings(history: coordinator.motionHistory, isStreaming: coordinator.phase == .streaming,
                        gpuMs: GPUTiming.shared.percentiles().p50, bitrateKbps: Telemetry.shared.snapshot.bitrateKbps)
    }

    private static func measured(_ value: Double) -> Double? { value.isFinite && value > 0 ? value : nil }
}
