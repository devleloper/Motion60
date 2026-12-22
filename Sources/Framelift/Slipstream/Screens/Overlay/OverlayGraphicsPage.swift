// SPDX-License-Identifier: AGPL-3.0-only
import Presentation
import SwiftUI

/// Graphics over the running game, beside the main window's sidebar. The sidebar's other items open their screen in the
/// main window, like the menu's ⌘1 to ⌘5.
struct OverlayGraphicsPage<Content: View>: View {
    @State private var display: UInt32?
    let displays: [DisplayInfo]
    /// Leaves the page for a screen of the main window.
    let open: (MainScreen, SettingsSection?) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        SidebarLayout(screen: Binding(get: { .graphics }, set: { if $0 != .graphics { open($0, nil) } }),
                      display: name, openDisplay: { open(.settings, .display) }) { content }
            // The game is only a hint of colour behind the page, and no click may reach it.
            .slipGlass(Rectangle(), wash: Slip.Palette.ink, opacity: 0.82)
            .contentShape(Rectangle())
            .background { WindowDisplayReader(display: $display) }
            .accessibilityElement(children: .contain).accessibilityLabel(L("Graphics")).accessibilityAddTraits(.isModal)
    }

    /// The display the game is on now.
    private var name: String { HomeDisplay.label(displays.first { $0.id == display }) }
}
