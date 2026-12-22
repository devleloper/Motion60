// SPDX-License-Identifier: AGPL-3.0-only
// "Optimize for Mac": the frame generation check, step by step. Every step stands for work done while it is shown.
import AppKit
import Presentation
import RemotePlay

enum OptimizeStep: Int, CaseIterable {
    /// Whether this Mac can generate frames at all.
    case mac = 1
    case trial1080, trial720
    /// Size and refresh rate of the display the game opens on.
    case display

    /// The stages the page counts: these steps, the recommendation and the saving.
    static let stages = allCases.count + 2

    var title: String {
        switch self {
        case .mac: L("Checking your Mac")
        case .trial1080: L("Measuring frame generation")
        case .trial720: L("Testing the lighter 720p mode")
        case .display: L("Evaluating your display")
        }
    }

    /// What is being done meanwhile.
    var detail: String {
        switch self {
        case .mac: L("Checking available Metal features.")
        case .trial1080: L("Timing each frame generated at 1080p.")
        case .trial720: L("Timing each frame generated at 720p.")
        case .display: L("Reading resolution and refresh rate.")
        }
    }

    /// The source height measured in this step.
    var trialHeight: Int? {
        switch self {
        case .trial1080: 1080
        case .trial720: 720
        case .mac, .display: nil
        }
    }
}

struct OptimizeDisplay: Equatable {
    var pixels: CGSize
    var refreshHz: Double
    var name: String? = nil
}

struct OptimizeResult: Equatable {
    var trials: [MotionTrial]
    var display: OptimizeDisplay?

    var mode: PictureMode { MotionTrial.recommendation(trials) }

    /// `settings` with the recommended stream, generation and scaler. The bitrate, codec, network profile, display,
    /// output size and audio stay.
    func applied(to settings: StreamSettings) -> StreamSettings {
        var result = settings
        mode.apply(to: &result)
        return result
    }
}

@MainActor
final class OptimizeModel: ObservableObject {
    enum Phase: Equatable {
        case intro
        case scanning(OptimizeStep)
        case recommendation, applying, applied
    }

    struct Work {
        var isSupported: () -> Bool = { AppleLLFIInterpolator.isSupported }
        /// Generates frames for a two-second test scene.
        var trial: (_ height: Int) async throws -> MotionTrial = OptimizeModel.measure
        var display: () -> OptimizeDisplay? = { nil }
        /// The shortest time a finished step stays up, so its text can be read; the trials take longer by themselves.
        var minimumStep = Duration.milliseconds(700)
    }

    @Published private(set) var phase = Phase.intro
    @Published private(set) var result = OptimizeResult(trials: [])
    private let work: Work
    private var task: Task<Void, Never>?

    init(work: Work) { self.work = work }

    func start() {
        guard phase == .intro || phase == .recommendation else { return }
        let previous = task
        previous?.cancel()
        result = OptimizeResult(trials: [])
        phase = .scanning(.mac)
        task = Task { [weak self] in
            // A cancelled trial ends at its next frame; two at once would slow each other down.
            await previous?.value
            await self?.scan()
        }
    }

    /// Stops the check and returns to its start. While the settings are being applied it returns to the recommendation.
    func cancel() {
        task?.cancel()
        switch phase {
        case .scanning: phase = .intro
        case .applying: phase = .recommendation
        case .intro, .recommendation, .applied: break
        }
    }

    /// `write` saves the settings after a moment in which "Cancel" still keeps the old ones.
    func apply(_ write: @escaping @MainActor (OptimizeResult) -> Void) {
        guard phase == .recommendation else { return }
        phase = .applying
        task = Task { [weak self, pause = work.minimumStep] in
            try? await Task.sleep(for: pause)
            guard let self, !Task.isCancelled, phase == .applying else { return }
            write(result)
            phase = .applied
        }
    }

    private func scan() async {
        for step in OptimizeStep.allCases {
            guard !Task.isCancelled else { return }
            phase = .scanning(step)
            let shown = ContinuousClock.now
            switch step {
            case .mac:
                // Without support the trials have nothing to measure and are recorded as such.
                if !work.isSupported() { result.trials = [1080, 720].map(Self.unavailable) }
            case .trial1080, .trial720:
                guard let height = step.trialHeight, !result.trials.contains(where: { $0.height == height }) else { continue }
                let trial = await attempt(height)
                guard !Task.isCancelled else { return }
                result.trials.append(trial)
            case .display: result.display = work.display()
            }
            try? await Task.sleep(until: shown + work.minimumStep, clock: .continuous)
        }
        guard !Task.isCancelled else { return }
        phase = .recommendation
    }

    private func attempt(_ height: Int) async -> MotionTrial {
        do { return try await work.trial(height) } catch { return Self.unavailable(height) }
    }

    private static func unavailable(_ height: Int) -> MotionTrial { MotionTrial(height: height, attempted: 0, onTime: 0, p95: nil) }

    static func measure(_ height: Int) async throws -> MotionTrial {
        let report = try await FrameGenerationCheck.run(lightweight: height == 720)
        return MotionTrial(height: report.height, attempted: report.sourceFrames, onTime: report.generatedFrames, p95: report.interpolationP95)
    }

    /// The display chosen for the game, or the one with this window.
    static func display(for id: UInt32?) -> OptimizeDisplay? {
        guard let screen = HomeDisplay.screen(for: id), let screenID = DisplayCatalog.displayID(of: screen),
              let info = DisplayCatalog.displays().first(where: { $0.id == screenID }) else { return nil }
        return OptimizeDisplay(pixels: HomeDisplay.pixels(of: screen), refreshHz: info.refreshHz, name: info.name)
    }
}
