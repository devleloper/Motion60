// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The keys the app really handles (SlipCommands, the stream window and PadNavigator) and what to try when something goes wrong.
struct HelpList: View {
    struct Entry: Identifiable {
        let title: String
        let text: String
        var id: String { title }
    }

    static var gameKeys: [Entry] {
        [
            Entry(title: L("Show or hide the controls"), text: "Esc"), Entry(title: L("Disconnect"), text: "⇧⌘D"),
            Entry(title: L("Performance overlay"), text: "⇧⌘O"), Entry(title: L("Frame generation"), text: "⇧⌘G"),
            Entry(title: L("Switch Sharp and MetalFX"), text: "⇧⌘U"), Entry(title: L("Compare before and after"), text: "⇧⌘B"),
            Entry(title: L("Record video"), text: "⇧⌘R"), Entry(title: L("Save a screenshot"), text: "⇧⌘S"),
            Entry(title: L("Mute the sound"), text: "⇧⌘M"),
        ]
    }

    static var appKeys: [Entry] {
        [Entry(title: L("Switch screens"), text: "⌘1 – ⌘5"), Entry(title: L("Settings"), text: "⌘,"), Entry(title: L("Find consoles"), text: "⌘R")]
    }

    static var padKeys: [Entry] {
        [
            Entry(title: L("Move the selection"), text: L("D-pad or left stick")), Entry(title: L("Select"), text: "✕"),
            Entry(title: L("Back"), text: "○"), Entry(title: L("Switch screens"), text: "L1 / R1"),
        ]
    }

    static var problems: [Entry] {
        [
            Entry(title: L("The PS5 isn't found"), text: L(
                "Connect the Mac and PS5 to the same network, turn on Remote Play on the PS5, and allow Slipstream in System Settings › Privacy & Security › Local Network.")),
            Entry(title: L("The PS5 doesn't wake up"), text: L(
                "On the PS5, open Settings › System › Power Saving › Features Available in Rest Mode. Turn on Stay Connected to the Internet and Enable Turning On PS5 from Network.")),
            Entry(title: L("The picture stutters"), text: L(
                "Use a cable for the PS5 if you can, lower the bitrate in Network, and set the display to 60 or 120 Hz. The 720p mode is easier on the Mac.")),
            Entry(title: L("Controls feel slow"), text: L("Choose the Low latency profile, play in full screen and connect the controller over USB.")),
            Entry(title: L("Something else"), text: L("Turn on the debug log, connect again, then export the logs. Both are in Diagnostics.")),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            keys(L("During a game"), Self.gameKeys)
            keys(L("In the main window"), Self.appKeys)
            keys(L("With a controller, outside a game"), Self.padKeys)
            VStack(alignment: .leading, spacing: 16) {
                caption(L("If something goes wrong"))
                ForEach(Self.problems) { problem in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(problem.title).slipText(15)
                        Text(problem.text).slipText(15, .regular, Slip.Palette.sub).lineSpacing(3).textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: 502, alignment: .leading)
    }

    private func caption(_ text: String) -> some View { SlipCaption(text: text).accessibilityAddTraits(.isHeader) }

    private func keys(_ title: String, _ entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(title)
            ForEach(entries) { SlipValueRow(title: $0.title, height: 42, value: $0.text) }
        }
    }
}
