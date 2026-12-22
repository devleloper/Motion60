// SPDX-License-Identifier: AGPL-3.0-only
import Presentation
import SwiftUI

/// Performance: the stream's measured numbers, the report, and the way into the Mac check.
struct PerformanceScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: AppNavigation
    /// Changes once per second while a stream is measured.
    @EnvironmentObject private var coordinator: StreamCoordinator
    @State private var showsReport = false

    var body: some View {
        PerformanceContent(state: .current(coordinator), targetFPS: PictureLabels.targetFPS(model.settings), actions: .init(
            optimize: { navigation.optimizing = true }, openReport: { showsReport = true },
            toggleCompare: { coordinator.streamWindowToggledCompare() }))
        .sheet(isPresented: $showsReport) { PerformanceReportSheet().slipRootEnvironment() }
    }
}
