// SPDX-License-Identifier: AGPL-3.0-only
// The pages about this Mac: the controller, the screen, the optional check and the summary.
import Controllers
import Presentation
import RemotePlay
import SwiftUI

struct ControllerPage: View {
    let chrome: SetupChrome
    let status: ControllerStatus?
    let pair: () -> Void
    let next: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("Connect your DualSense"), text: L("Hold PS and Create until the controller light starts blinking."),
                  primary: controller == nil ? SetupAction(title: L("Connect (controller)"), perform: pair) : SetupAction(title: L("Continue"), perform: next),
                  links: [controller == nil ? SetupLink(title: L("Set up later"), perform: next) : SetupLink(title: L("Pair another controller"), perform: pair)],
                  space: SetupSpace.control) {
            SetupArtwork(path: SetupArtwork.controller)
        } detail: {
            Group {
                if let controller {
                    SlipAvailability(facts: [controller.shortName, status?.transport ?? L("Connected")])
                } else if let last = status?.lastConnected {
                    SlipAvailability(facts: [last.shortName, L("Not connected")], color: Slip.Palette.muted)
                } else {
                    SlipAvailability(facts: [L("No controller connected")], color: Slip.Palette.muted)
                }
            }
            .frame(maxWidth: 480).padding(.top, 32)
        }
    }

    private var controller: ControllerIdentity? { status?.connected }
}

struct DisplayPage: View {
    let chrome: SetupChrome
    let displays: [DisplayInfo]
    /// The screen this window is on.
    let current: UInt32?
    /// nil: whichever screen the main window is on.
    @Binding var selection: UInt32?
    let next: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("Choose a display"), text: L("Your game will open here. You can change this later in Settings."),
                  primary: SetupAction(title: L("Continue"), perform: next),
                  more: [SetupLink(title: L("This window's screen"), isOn: chosen == nil) { selection = nil }], space: SetupSpace.control) {
            SetupMonitor()
        } detail: { choice.padding(.top, 32) }
    }

    /// Two screens fit side by side with their whole names; more go into a menu.
    @ViewBuilder private var choice: some View {
        if displays.count <= 2 {
            SlipSegmented(label: L("Display"), segments: displays.map { .init(value: $0.id, title: name($0), help: detail($0)) }, selection: shown)
                .frame(width: 380)
        } else {
            Menu {
                Picker(L("Display"), selection: shown) { ForEach(displays) { Text(detail($0)).tag($0.id) } }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Text(displays.first { $0.id == shown.wrappedValue }.map(name) ?? "—").truncationMode(.middle)
                    SlipIconView(.down, size: 14).foregroundStyle(Slip.Palette.sub)
                }
            }
            .menuStyle(.button).buttonStyle(SlipSecondaryButtonStyle(minWidth: 380, height: 36)).menuIndicator(.hidden).focusEffectDisabled()
            .fixedSize().accessibilityLabel(L("Display")).accessibilityValue(displays.first { $0.id == shown.wrappedValue }.map(name) ?? "")
        }
    }

    private func name(_ display: DisplayInfo) -> String { display.isBuiltIn ? L("Built-in display") : display.name }
    private func detail(_ display: DisplayInfo) -> String {
        display.refreshHz > 0 ? "\(display.name)  ·  \(SlipFormat.hertz(display.refreshHz))" : display.name
    }

    /// A remembered screen that isn't connected now counts as this window's.
    private var chosen: UInt32? { displays.contains { $0.id == selection } ? selection : nil }

    private var shown: Binding<UInt32> { Binding(get: { chosen ?? current ?? 0 }, set: { selection = $0 }) }
}

struct OptimizePage: View {
    let chrome: SetupChrome
    let run: () -> Void
    let skip: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("Optimize for your Mac"), text: L("Test frame delivery and find a resolution that suits your display."),
                  primary: SetupAction(title: L("Run optimization"), icon: .optimize, perform: run),
                  links: [SetupLink(title: L("Set up later"), perform: skip)], space: SetupSpace.control) {
            SetupArtwork(path: SetupArtwork.frames)
        } detail: { EmptyView() }
    }
}

struct ReadyPage: View {
    let chrome: SetupChrome
    let consoleName: String
    let controllerName: String?
    let settings: StreamSettings
    let finish: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("You're ready to play"), text: text, primary: SetupAction(title: L("Go to Home"), perform: finish),
                  space: SetupSpace.control) {
            SetupArtwork(path: SetupArtwork.console)
        } detail: {
            // What the settings ask for: nothing has been measured yet.
            SlipAvailability(facts: Self.target(settings)).padding(.top, 32)
                .help(L("Target: %@", Self.target(settings).joined(separator: "  ·  ")))
        }
    }

    private var text: String {
        if let controllerName { return L("%@ and %@ are connected. You can still change the profile.", consoleName, controllerName) }
        return L("%@ is connected. You can still change the profile.", consoleName)
    }

    static func target(_ settings: StreamSettings) -> [String] {
        let height = settings.outputResolution == .automatic ? Int(settings.height) : settings.outputResolution.rawValue
        return ["\(height)p", SlipFormat.fps(Double(settings.generateFrames ? max(60, settings.streamFPS) : settings.streamFPS)),
                PictureLabels.upscaler(settings.upscaler)]
    }
}
