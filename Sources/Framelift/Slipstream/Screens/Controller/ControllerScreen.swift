// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import RemotePlay
import SwiftUI

/// The Controller screen on the app's settings and the connected controller.
struct ControllerScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator
    @EnvironmentObject private var input: InputManager
    @EnvironmentObject private var navigation: AppNavigation
    @StateObject private var view = HardwareViewControl()
    /// Nil until the connected controller has answered.
    @State private var hasMotion: Bool?

    var body: some View {
        let summary = ControllerSummary(input.controllerStatus)
        ControllerContent(
            summary: summary, hasMotion: hasMotion, usesFallbackEffects: input.usesFallbackEffects, mirror: summary.isConnected ? input.mirror : nil, showsModel: showsModel, view: view,
            section: $navigation.controllerSection, settings: $model.inputSettings,
            pairAnother: { navigation.pairingController = true }
        )
        .task(id: MotionCheck(controller: input.controllerStatus?.connected, active: showsModel)) { await checkMotion() }
    }

    /// The game and the full-window flows need the graphics time more than a model behind them.
    private var showsModel: Bool {
        coordinator.phase != .streaming && navigation.pairing == nil && !navigation.optimizing && !navigation.pairingController
    }

    private struct MotionCheck: Equatable {
        let controller: ControllerIdentity?
        let active: Bool
    }

    /// Sensors start a moment after the controller connects, so a missing reading counts only after two seconds.
    private func checkMotion() async {
        hasMotion = nil
        guard input.controllerStatus?.connected != nil, showsModel else { return }
        for _ in 0..<10 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            if input.mirror.current?.gyro != nil { return hasMotion = true }
        }
        if input.mirror.current != nil { hasMotion = false }
    }
}
