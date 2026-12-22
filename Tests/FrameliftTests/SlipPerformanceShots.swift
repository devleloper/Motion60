// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI
import Testing
@testable import Framelift

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipPerformanceShots {
    private static let wide = CGSize(width: 1280, height: 800)

    @Test func performance() async throws {
        for language in AppLanguage.allCases { try await take("Performance", language: language, state: Self.state()) }
        try await take("Performance_820", size: Slip.Size.minimum, state: Self.state())
        try await take("Performance_1280", size: Self.wide, state: Self.state())
        try await take("Performance_idle", state: PerformanceState())
        try await take("Performance_idle_820", size: Slip.Size.minimum, state: PerformanceState())
        try await take("Performance_idle", language: .english, state: PerformanceState())
        // With the longest advice, and with extreme values.
        try await take("Performance_uneven", size: Slip.Size.minimum, state: Self.state(advice: .pacing))
        try await take("Performance_extreme", state: Self.state(extreme: true))
        try await take("Performance_extreme_820", size: Slip.Size.minimum, language: .english, state: Self.state(extreme: true))
        try await take("Performance_hidden", state: Self.state(hidden: true))
        try await take("Performance_ended", state: Self.state(streaming: false))
        for language in AppLanguage.allCases {
            try await SlipShots.take(prefix(language) + "Performance_report", size: CGSize(width: 580, height: 460), language: language) {
                PerformanceReport(history: Self.history(samples: 60), save: {}, close: {})
            }
        }
    }

    @Test func optimize() async throws {
        for language in AppLanguage.allCases {
            try await flow("Optimize", .intro, trials: 0, language: language)
            for step in OptimizeStep.allCases {
                try await flow("Scan\(step.rawValue - 1)", .scanning(step), trials: max(0, min(2, step.rawValue - 2)), language: language)
            }
            try await flow("Scan4", .recommendation, language: language)
            try await flow("Scan5", .applying, language: language)
            try await flow("Applied", .applied, language: language)
        }
        try await flow("Optimize_820", .intro, trials: 0, size: Slip.Size.minimum)
        try await flow("Optimize_busy", .intro, trials: 0, canStart: false)
        try await flow("Scan3_820", .scanning(.display), size: Slip.Size.minimum)
        try await flow("Scan3_1280", .scanning(.display), size: Self.wide)
        try await flow("Optimize_1280", .intro, trials: 0, size: Self.wide)
        try await flow("Recommendation_direct_820", .recommendation, onTime: 12, size: Slip.Size.minimum)
        try await flow("Recommendation_1280", .recommendation, size: Self.wide)
    }

    private func prefix(_ language: AppLanguage) -> String { language == .russian ? "RU_" : "EN_" }

    private func take(_ name: String, size: CGSize = Slip.Size.window, language: AppLanguage = .russian, state: PerformanceState) async throws {
        try await SlipShots.take(prefix(language) + name, size: size, language: language) {
            HStack(spacing: 0) {
                Sidebar(screen: .constant(.performance), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                PerformanceContent(state: state, targetFPS: 60)
            }
        }
    }

    private func flow(_ name: String, _ phase: OptimizeModel.Phase, trials: Int = 2, onTime: Int = 60, canStart: Bool = true, size: CGSize = Slip.Size.window,
                      language: AppLanguage = .russian) async throws {
        LanguageStore.shared.language = language // The summary is made here, before the shot sets it.
        let measured = [MotionTrial(height: 1080, attempted: 60, onTime: onTime, p95: 14.2),
                        MotionTrial(height: 720, attempted: 60, onTime: onTime, p95: 7.6)]
        let result = OptimizeResult(trials: Array(measured.prefix(trials)),
                                    display: .init(pixels: CGSize(width: 2560, height: 1440), refreshHz: 60, name: "Studio Display"))
        try await SlipShots.take(prefix(language) + name, size: size, language: language) {
            OptimizeContent(phase: phase, summary: OptimizeSummary(result: result, settings: StreamSettings()),
                            setupStep: phase == .intro ? .init(current: 7, count: 8) : nil, canStart: canStart)
        }
    }

    /// Invented measurements, uneven like the design's.
    private static func history(samples: Int, hidden: Bool = false, extreme: Bool = false) -> MotionHistory {
        var history = MotionHistory()
        for index in 1...samples {
            let gap = index % 24 == 0 ? 25.2 : 16.7 + 1.6 * sin(Double(index) * 1.7) + 1.1 * sin(Double(index) * 0.6)
            let last = index == samples
            var point = MotionHistory.Point(displayed: last ? 59.8 : 59.8 - (index % 17 == 0 ? 6 : 0), generated: 29.8, videoMs: extreme ? 1234 : 38,
                                            gapMs: last ? extreme ? 1016.7 : 16.7 : gap, linkHz: 60, lostFraction: extreme ? 1 : 0.0002,
                                            generationEnabled: true, source30: true)
            (point.inputWidth, point.inputHeight, point.outputWidth, point.outputHeight) = extreme ? (1920, 1080, 15360, 8640) : (1920, 1080, 2560, 1440)
            point.panelHz = extreme ? 239.76 : 60
            point.visible = !(hidden && last)
            history.append(point, measuredAt: Double(index), now: Double(index))
        }
        return history
    }

    private static func state(hidden: Bool = false, streaming: Bool = true, extreme: Bool = false, advice: MotionHistory.Advice? = nil) -> PerformanceState {
        let history = history(samples: 60, hidden: hidden, extreme: extreme)
        var state = PerformanceState(readings: .init(history: history, isStreaming: streaming, gpuMs: extreme ? 412.5 : 4.2, bitrateKbps: extreme ? 100_000 : 15_000),
                                     history: history, isStreaming: streaming, comparing: false)
        if let advice { state.advice = advice }
        return state
    }
}
