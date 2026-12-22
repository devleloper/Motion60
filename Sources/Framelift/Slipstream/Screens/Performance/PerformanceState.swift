// SPDX-License-Identifier: AGPL-3.0-only
// What Performance says about the stream, worked out from its counters. No view code, so every state is testable.
import Foundation
import RemotePlay

struct PerformanceState: Equatable {
    enum Status: Equatable {
        /// Nothing measured and no stream.
        case idle
        /// The stream runs, but no frame has been confirmed in a visible window yet.
        case collecting
        case live
        /// The numbers are from the last time the game window was visible.
        case lastVisible
    }

    var readings = SessionReadings()
    var isStreaming = false
    var advice: MotionHistory.Advice?
    /// There are samples to chart and export.
    var hasReport = false
    /// The last seconds of the chart.
    var bars: [Bar] = []
    /// The game shows the source picture for a before/after comparison.
    var comparing = false

    init() {}

    init(readings: SessionReadings, history: MotionHistory, isStreaming: Bool, comparing: Bool) {
        self.readings = readings
        self.isStreaming = isStreaming
        self.comparing = isStreaming && comparing
        hasReport = !history.points.isEmpty
        bars = Self.bars(history.points.filter { $0.visible != false }.compactMap(\.gapMs))
        // Advice from old samples would describe a stream that has ended or was just reconfigured.
        if isStreaming, history.live, readings.freshness == .live || history.advice == .hidden { advice = history.advice }
    }

    @MainActor static func current(_ coordinator: StreamCoordinator) -> PerformanceState {
        PerformanceState(readings: .current(coordinator), history: coordinator.motionHistory,
                         isStreaming: coordinator.phase == .streaming, comparing: coordinator.isComparing)
    }

    var status: Status {
        switch readings.freshness {
        case .none: isStreaming ? .collecting : .idle
        case .live: .live
        case .lastVisible: .lastVisible
        }
    }

    /// Whose numbers these are and how they were taken; nil without any.
    var subtitle: String? {
        let session = isStreaming ? L("Current session") : L("Last session")
        switch status {
        case .idle: return nil
        case .collecting: return session + "   ·   " + L("Collecting data from the screen…")
        case .live: return session + "   ·   " + L("Measured on screen")
        case .lastVisible: return session + "   ·   " + L("Last visible reading")
        }
    }

    var headline: String { Self.text(readings.presentedFPS) { SlipFormat.number($0, digits: 1) } }

    /// The frames the headline is made of, or what to do to get a number.
    var composition: String {
        guard let received = readings.receivedFPS, let generated = readings.generatedFPS else {
            return status == .idle ? L("Start a session to see live readings") : "—"
        }
        return L("%@ source   +   %@ generated", Self.short(received), Self.short(generated))
    }

    /// One second of the chart; `height` is a share of it.
    struct Bar: Equatable {
        let height: Double
        let uneven: Bool
    }

    static let barLimit = 54

    /// The usual interval is a bit over half the chart, whatever the frame rate; a third more counts as uneven.
    static func bars(_ intervals: [Double]) -> [Bar] {
        let recent = intervals.suffix(barLimit).filter { $0.isFinite && $0 > 0 }
        guard !recent.isEmpty else { return [] }
        let usual = recent.sorted()[recent.count / 2]
        return recent.map { Bar(height: min(1, max(0.05, $0 / usual * 0.53)), uneven: $0 > usual * 1.33) }
    }

    struct Row: Identifiable, Equatable {
        let title: String
        let value: String
        let help: String
        var id: String { title }
    }

    /// The readings under the headline, with a dash for whatever wasn't measured: four on each side.
    var rows: [Row] {
        [Row(title: L("Video delay"), value: Self.text(readings.videoMs) { SlipFormat.milliseconds($0) },
             help: L("From a frame's arrival at the Mac to the screen, median. The PS5's response and the network aren't included.")),
         Row(title: L("Frame pacing"), value: Self.text(readings.intervalP95Ms) { SlipFormat.milliseconds($0, digits: 1) },
             help: L("95% of the intervals between frames are at most this long.")),
         Row(title: L("GPU time"), value: Self.text(readings.gpuMs) { SlipFormat.milliseconds($0, digits: 1) },
             help: L("Time the graphics processor takes to draw a frame, median.")),
         Row(title: L("Packet loss"), value: Self.text(readings.lostFraction) { SlipFormat.percent($0, digits: 2) },
             help: L("Share of video packets that didn't arrive.")),
         Row(title: L("Bitrate"), value: Self.text(readings.bitrateKbps, SlipFormat.megabits),
             help: L("Video received from the PS5 now, not the limit from Settings.")),
         Row(title: L("Display refresh"), value: Self.text(readings.panelHz, SlipFormat.hertz),
             help: L("Measured rate of the display with the game window.")),
         Row(title: L("Source stream"), value: ReadingText.size(readings.source), help: L("The size of the picture the PS5 sends.")),
         Row(title: L("Output"), value: ReadingText.size(readings.output), help: outputHelp)]
    }

    private var outputHelp: String {
        var parts = [L("The picture drawn on this Mac.")]
        if let source = readings.source { parts.append(L("Received from the PS5: %@.", ReadingText.size(source))) }
        if let scaler = readings.scaler { parts.append(scaler.label) }
        return parts.joined(separator: " ")
    }

    /// "30", but "29.8".
    private static func short(_ value: Double) -> String {
        SlipFormat.number(value, digits: abs(value - value.rounded()) < 0.05 ? 0 : 1)
    }

    private static func text(_ value: Double?, _ format: (Double) -> String) -> String { value.map(format) ?? "—" }
}
