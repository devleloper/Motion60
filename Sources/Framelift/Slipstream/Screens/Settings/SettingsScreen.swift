// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Settings: the categories and the open one's pane, or a page opened from About. Each pane reads the app's state
/// itself, so a change in one never redraws the others.
struct SettingsScreen: View {
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        Group {
            if let page = navigation.aboutPage {
                AboutPageContent(page: page, version: .current, licenses: AboutPane.licenses, openReleases: { NSWorkspace.shared.open(AppVersion.releases) }) {
                    navigation.aboutPage = nil
                }
            } else {
                SettingsLayout(section: $navigation.settingsSection) { pane }
            }
        }
    }

    @ViewBuilder private var pane: some View {
        switch navigation.settingsSection {
        case .general: GeneralPane()
        case .streaming: StreamingPane()
        case .display: DisplayPane()
        case .network: NetworkPane()
        case .audio: AudioPane()
        case .diagnostics: DiagnosticsPane()
        case .about: AboutPane { navigation.aboutPage = $0 }
        }
    }
}
