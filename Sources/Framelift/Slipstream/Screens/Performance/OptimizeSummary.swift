// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Presentation
import RemotePlay

/// The recommendation in words. `target` is what the settings aim at; only `measurements` were measured.
struct OptimizeSummary: Equatable {
    var profile: String
    var target: String
    var enhancement: String
    /// Why the result isn't generated 60 FPS, or what limits it.
    var note: String?
    var measurements: [String]
    /// What saving is for.
    var saving: String

    init(result: OptimizeResult, settings: StreamSettings) {
        let applied = result.applied(to: settings)
        profile = GraphicsProfile.matching(applied).title + "   ·   " + Self.stream(result.mode)
        target = L("Target") + "   ·   " + L("%@ at %@", PictureLabels.output(applied, screenPixels: result.display?.pixels),
                                             SlipFormat.fps(Double(PictureLabels.targetFPS(applied))))
        enhancement = L("Enhancement") + ": " + PictureLabels.upscaler(applied.upscaler)
        saving = result.display?.name.map { L("Saving the profile for %@.", $0) } ?? L("Saving the profile.")
        measurements = result.trials.map(Self.measurement)
        if result.mode == .direct {
            note = result.trials.contains { $0.attempted > 0 }
                ? L("Frame generation didn't keep up. Games that run at 30 FPS will stay at 30.")
                : L("Frame generation isn't available on this Mac. Games that run at 30 FPS will stay at 30.")
        } else if let hz = result.display?.refreshHz, hz < 59 {
            note = L("This display runs at %@. Set it to 60 Hz or higher to see 60 FPS.", SlipFormat.hertz(hz))
        }
    }

    /// What the recommended mode asks the PS5 for.
    private static func stream(_ mode: PictureMode) -> String {
        switch mode {
        case .smooth: L("1080p stream, 30 → 60 FPS")
        case .light: L("720p stream, 30 → 60 FPS")
        default: L("1080p stream at 60 FPS")
        }
    }

    static func measurement(_ trial: MotionTrial) -> String {
        guard let p95 = trial.p95 else { return L("%@: not measured", "\(trial.height)p") }
        return L("%@: %@ of %@ on time, %@", "\(trial.height)p", String(trial.onTime), String(trial.attempted),
                 SlipFormat.milliseconds(p95, digits: 1))
    }

    var help: SlipHelp {
        SlipHelp(title: L("Measured on this Mac"), text: (measurements + [enhancement, "", Self.criteria]).joined(separator: "\n"))
    }

    private static var criteria: String {
        L("A mode passes when at least 97% of the frames are ready within 33.3 ms and 95% of them take under 26 ms. The network, scaling and display are measured in the game.")
    }
}
