// SPDX-License-Identifier: AGPL-3.0-only
import Presentation
import SwiftUI

struct CalibrationSheet: View {
    let apply: (PictureMode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var results: [MotionTrial] = []
    @State private var testing: Int?
    @State private var runID = UUID()
    @State private var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Find best mode", systemImage: "gauge.with.dots.needle.67percent").font(.title2.bold())
            Text("The Mac will render generated frames for two short test scenes. No PS5 connection is needed.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach([1080, 720], id: \.self) { height in
                trialRow(height)
            }
            if done {
                let choice = MotionTrial.recommendation(results)
                Text(choice == .direct
                     ? "Neither mode passed. You can request a native 60 FPS stream instead; a 30 FPS game will keep its frame rate."
                     : "Recommended mode for 30 FPS games: \(choice.label).")
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            Text("Pass criteria: at least 97% of frames within 33.3 ms and p95 generation time under 26 ms. Network, scaling and display refresh are checked separately in game.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(done ? "Close" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if done {
                    Button("Run Again") { done = false; results = []; runID = UUID() }
                    Button("Apply") {
                        apply(MotionTrial.recommendation(results))
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 504, alignment: .leading).padding(24)
        .task(id: runID) { await calibrate() }
    }

    private func trialRow(_ height: Int) -> some View {
        HStack(spacing: 12) {
            Text(String(height) + "p").font(.headline.monospacedDigit())
            Spacer()
            if let trial = results.first(where: { $0.height == height }) {
                if let p95 = trial.p95 {
                    Text(String(format: "%d of %d on time  ·  p95 %.1f ms", trial.onTime, trial.attempted, p95))
                        .font(.callout.monospacedDigit())
                    Image(systemName: trial.qualifies ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(trial.qualifies ? Color.green : Color.orange)
                        .accessibilityLabel(trial.qualifies ? "Passed" : "Too little headroom")
                } else { Text("Frame generation unavailable").foregroundStyle(.secondary) }
            } else if testing == height {
                ProgressView().controlSize(.small)
                Text("Testing…")
            } else { Text("Queued").foregroundStyle(.secondary) }
        }
        .padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    @MainActor private func calibrate() async {
        for height in [1080, 720] {
            if Task.isCancelled { return }
            testing = height
            do {
                let result = try await FrameGenerationCheck.run(lightweight: height == 720)
                try Task.checkCancellation()
                results.append(MotionTrial(height: result.height, attempted: result.sourceFrames,
                                           onTime: result.generatedFrames, p95: result.interpolationP95))
            } catch {
                if Task.isCancelled { return }
                results.append(MotionTrial(height: height, attempted: 0, onTime: 0, p95: nil))
            }
        }
        testing = nil
        done = true
    }
}
