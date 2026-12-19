// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct CalibrationSheet: View {
    let apply: (MotionProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var results: [MotionTrial] = []
    @State private var testing: Int?
    @State private var runID = UUID()
    @State private var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Подбор режима", systemImage: "gauge.with.dots.needle.67percent").font(.title2.bold())
            Text("Mac создаст промежуточные кадры для двух коротких тестовых сцен. Подключение к PS5 не требуется.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach([1080, 720], id: \.self) { height in
                trialRow(height)
            }
            if done {
                let choice = MotionTrial.recommendation(results)
                Text(choice == .direct
                     ? "Оба режима не прошли проверку. Можно запросить поток 60 FPS без генерации. Игра в 30 FPS при этом сохранит свою частоту."
                     : "Рекомендуемый режим для игры в 30 FPS — \(choice.label).")
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            Text("Критерий подбора — не менее 97% кадров за 33,3 мс и время генерации p95 до 26 мс. Сеть, масштабирование и частота показа на мониторе проверяются отдельно в игре.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(done ? "Закрыть" : "Отменить") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if done {
                    Button("Ещё раз") { done = false; results = []; runID = UUID() }
                    Button("Применить") {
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
                    Text(String(format: "%d из %d вовремя  ·  p95 %.1f мс", trial.onTime, trial.attempted, p95))
                        .font(.callout.monospacedDigit())
                    Image(systemName: trial.qualifies ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(trial.qualifies ? Color.green : Color.orange)
                        .accessibilityLabel(trial.qualifies ? "Проверка пройдена" : "Мало запаса времени")
                } else { Text("Генерация недоступна").foregroundStyle(.secondary) }
            } else if testing == height {
                ProgressView().controlSize(.small)
                Text("Проверка…")
            } else { Text("В очереди").foregroundStyle(.secondary) }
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
