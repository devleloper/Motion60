// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import Presentation
import RemotePlay
import SwiftUI

/// The 478 pt panel above the toolbar: a title, an optional quiet action, a close button and rows.
struct OverlayPanel<Accessory: View, Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title).slipText(20, .semibold).monospacedDigit().lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                accessory
                Button(action: close) { SlipIconView(.close, size: 18) }
                    .buttonStyle(SlipIconButtonStyle(size: 32)).focusEffectDisabled()
                    .help(L("Close")).accessibilityLabel(L("Close")).padding(.trailing, -6)
            }
            .frame(height: 32).padding(.top, 17).padding(.bottom, 13)
            content
        }
        .padding(.horizontal, 24)
        .frame(width: 478, alignment: .leading)
        .overlayPlate()
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// The size of the picture on this Mac. The stream fixes it when it connects.
private struct OutputPicker: View {
    @Binding var output: OutputResolution

    var body: some View {
        SlipSegmented(label: L("Output size"), segments: [
            .init(value: .automatic, title: L("Screen"), help: L("The screen's own pixels: the sharpest picture")),
            .init(value: .fhd, title: "1080p"), .init(value: .qhd, title: "1440p"), .init(value: .uhd, title: "4K")
        ], selection: $output)
    }
}

/// Where and how large the next connection draws. The running stream keeps the display and size it started with.
struct DisplayPanel: View {
    @Binding var settings: StreamSettings
    let displays: [DisplayInfo]
    let close: () -> Void

    var body: some View {
        OverlayPanel(title: L("Display"), close: close) {} content: {
            SlipMenuRow(title: L("Stream display"), options: options, selection: display)
            SlipToggleRow(title: L("60 Hz sync"), isOn: $settings.lockSixtyHz).padding(.top, 3)
            Text(L("Changes apply after reconnecting.")).slipText(13, .regular, Slip.Palette.sub).padding(.top, 11).padding(.bottom, 7)
            OutputPicker(output: $settings.outputResolution).padding(.bottom, 24)
        }
    }

    private var options: [SlipMenuRow<UInt32?>.Option] {
        [.init(value: nil, title: L("The window's screen"))] + displays.map {
            .init(value: $0.id, title: $0.refreshHz > 0 ? $0.name + " · " + SlipFormat.hertz($0.refreshHz) : $0.name)
        }
    }

    /// A display that was unplugged reads as the window's screen, which is what a connection would use.
    private var display: Binding<UInt32?> {
        Binding(get: { SettingsStore.resolvedDisplayID(settings.targetDisplayID, available: displays.map(\.id)) },
                set: { settings.targetDisplayID = $0 })
    }
}

struct ConnectedControllerPanel: View {
    @EnvironmentObject private var input: InputManager
    @Binding var settings: InputSettings
    let close: () -> Void

    var body: some View { ControllerPanel(status: input.controllerStatus, settings: $settings, close: close) }
}

struct ControllerPanel: View {
    let status: ControllerStatus?
    @Binding var settings: InputSettings
    let close: () -> Void

    var body: some View {
        OverlayPanel(title: title, close: close) {} content: {
            SlipToggleRow(title: L("Haptics"), isOn: $settings.vibrationOn)
            SlipToggleRow(title: L("Adaptive triggers"), isOn: $settings.triggersOn)
                .disabled(pad != nil && pad?.kind != .dualSense).padding(.top, 3)
            Text(connection).slipText(16, .medium, pad == nil ? Slip.Palette.sub : Slip.Palette.ice)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 20).padding(.top, 27).padding(.bottom, 35)
        }
    }

    private var pad: ControllerIdentity? { status?.connected }

    private var title: String {
        guard let pad else { return L("No controller") }
        return status?.battery.map { pad.shortName + "   ·   " + SlipFormat.percent($0.level) } ?? pad.shortName
    }

    private var connection: String {
        guard pad != nil else { return L("Connect one over USB or Bluetooth.") }
        return status?.transport ?? "—"
    }
}

/// The Mac's sound: where it plays, how loud, and the two switches that act on this session only.
struct SoundPanel: View {
    let output: String?
    let volume: Binding<Double>?
    @Binding var muted: Bool
    @Binding var microphoneMuted: Bool
    var streaming = true
    let close: () -> Void

    var body: some View {
        OverlayPanel(title: L("Sound"), close: close) {} content: {
            SlipValueRow(title: L("Audio output"), value: output ?? "—")
            VolumeRow(volume: volume)
            SlipToggleRow(title: L("Mute sound"), isOn: $muted).help("⇧⌘M")
            SlipToggleRow(title: L("Mute microphone"), isOn: $microphoneMuted).disabled(!streaming && microphoneMuted).padding(.bottom, 16)
        }
    }
}

/// Asked before the session ends from the toolbar. Esc and Return keep playing.
struct LeaveDialog: View {
    let console: String
    let recording: Bool
    let resume: () -> Void
    let leave: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(L("Disconnect from %@?", console)).slipText(20, .semibold).accessibilityAddTraits(.isHeader)
                .lineLimit(1).truncationMode(.middle).frame(height: 24).padding(.top, 34)
            Text(recording ? L("Your game will keep running on the console. The recording will be saved.") : L("Your game will keep running on the console."))
                .slipText(15, .regular, Slip.Palette.sub).multilineTextAlignment(.center).lineLimit(2)
                .frame(height: 40, alignment: .top).padding(.top, 26)
            Spacer(minLength: 0)
            HStack(spacing: 27) {
                Button(L("Cancel"), action: resume)
                    .buttonStyle(SlipSecondaryButtonStyle(minWidth: 178)).keyboardShortcut(.defaultAction)
                Button(action: leave) { HStack(spacing: 8) { SlipIconView(.power, size: 17); Text(L("Disconnect")) } }
                    .buttonStyle(SlipSecondaryButtonStyle(role: .danger, minWidth: 178))
            }
            .focusEffectDisabled().padding(.bottom, 37)
        }
        .padding(.horizontal, 24)
        .frame(width: 432, height: 222)
        .overlayPlate()
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }
}
