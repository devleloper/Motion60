// SPDX-License-Identifier: AGPL-3.0-only
import Presentation
import SwiftUI

/// The full-window check of this Mac, up to the applied settings.
struct OptimizeFlow: View {
    /// The setup passes its dots, and what follows the check.
    var setupStep: SlipSetupStep?
    /// `applied` is false when the user left without new settings.
    var onClose: ((_ applied: Bool) -> Void)?
    var chooseProfile: (() -> Void)?

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: AppNavigation
    @StateObject private var check = OptimizeModel(work: .init(display: {
        OptimizeModel.display(for: AppModel.shared.effectiveSettings.targetDisplayID)
    }))

    var body: some View {
        OptimizeContent(
            phase: check.phase, summary: OptimizeSummary(result: check.result, settings: model.settings), setupStep: setupStep,
            canStart: !model.isBusy,
            actions: .init(
                start: check.start, cancel: cancel, close: close,
                apply: { check.apply { model.settings = $0.applied(to: model.settings) } },
                chooseProfile: {
                    if let chooseProfile { return chooseProfile() }
                    navigation.screen = .graphics
                    close()
                }))
        // The page before has already offered the check, so it starts at once.
        .onAppear { if !model.isBusy { check.start() } }
        // The setup goes on by itself; elsewhere the result stays until it is closed.
        .onChange(of: check.phase) { if setupStep != nil, check.phase == .applied { close() } }
        // The check and a game would slow each other down.
        .onChange(of: model.isBusy) { if model.isBusy { check.cancel() } }
        .onDisappear { check.cancel() }
    }

    /// Stopping the check leaves it; stopping the saving returns to the recommendation.
    private func cancel() {
        if check.phase == .applying { check.cancel() } else { close() }
    }

    private func close() {
        let applied = check.phase == .applied
        check.cancel()
        if let onClose { onClose(applied) } else { navigation.optimizing = false }
    }
}
