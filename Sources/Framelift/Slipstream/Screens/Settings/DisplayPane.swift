// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Presentation
import RemotePlay
import SwiftUI

struct DisplayPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        DisplayPaneContent(
            settings: $model.settings,
            displays: SettingsDisplay.choices(model.displays, target: model.settings.targetDisplayID) { id in
                CGDisplayCopyDisplayMode(id).map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
            })
        .onAppear { model.refreshDisplays() }
    }
}

/// A screen the game can open on.
struct SettingsDisplay: Identifiable, Equatable {
    /// nil: whichever screen the main window is on.
    var id: UInt32?
    var name: String
    var mode: String
    var selected: Bool
    /// In the menu, with the mode the display is in.
    var title: String { mode.isEmpty ? name : name + " · " + mode }

    /// Every connected screen, then "This window's display". A chosen screen that is unplugged stays listed: it is used
    /// again when it returns, and the game opens on the window's screen until then.
    static func choices(_ displays: [DisplayInfo], target: UInt32?, pixels: (UInt32) -> CGSize?) -> [SettingsDisplay] {
        var result = displays.map { display in
            SettingsDisplay(id: display.id, name: display.name, mode: mode(pixels(display.id), hz: display.refreshHz), selected: display.id == target)
        }
        if let target, !displays.contains(where: { $0.id == target }) {
            result.append(SettingsDisplay(id: target, name: L("Disconnected display"), mode: "", selected: true))
        }
        result.append(SettingsDisplay(id: nil, name: L("This window's display"), mode: "", selected: target == nil))
        return result
    }

    /// "4K · 60 Hz", with the pixel size where a screen has no common name.
    static func mode(_ pixels: CGSize?, hz: Double) -> String {
        [pixels.map(sizeName), hz > 0 ? SlipFormat.hertz(hz) : nil].compactMap { $0 }.joined(separator: " · ")
    }

    private static func sizeName(_ size: CGSize) -> String {
        guard abs(size.width / size.height - 16.0 / 9) < 0.02 else { return SlipFormat.size(Int(size.width), Int(size.height)) }
        return switch Int(size.height) {
        case 2160: "4K"
        case 2880: "5K"
        case 3384: "6K"
        case 4320: "8K"
        case let height: "\(height)p"
        }
    }
}

struct DisplayPaneContent: View {
    @Binding var settings: StreamSettings
    let displays: [SettingsDisplay]

    var body: some View {
        SettingsPane(section: .display, caption: SettingsApply.reconnect) {
            SlipMenuRow(title: L("Current display"), value: displays.first(where: \.selected)?.name,
                        options: displays.map { .init(value: $0.id, title: $0.title) }, selection: $settings.targetDisplayID)
            SlipMenuRow(title: L("Resolution"), options: OutputResolution.allCases.map { .init(value: $0, title: SettingsLabels.output($0)) },
                        selection: $settings.outputResolution)
                .help(L("Screen size is the sharpest: macOS doesn't rescale the picture."))
            SlipToggleRow(title: L("Start fullscreen"), isOn: $settings.fullscreen)
            SlipToggleRow(title: L("60 Hz sync"), help: SlipHelp(title: L("60 Hz sync"), text: L(
                "Shows the picture 60 times a second on a 120 Hz display. It's experimental: turn it off if motion gets worse. Vertical sync is always on.")),
                          isOn: $settings.lockSixtyHz)
        }
    }
}
