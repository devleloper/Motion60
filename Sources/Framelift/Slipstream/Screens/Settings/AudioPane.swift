// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

struct AudioPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator
    @StateObject private var devices = DefaultAudioDevices()

    var body: some View {
        AudioPaneContent(
            output: devices.output, input: devices.input, volume: devices.volume.map { volume in Binding(get: { volume }, set: devices.setVolume) },
            microphoneMuted: Binding(get: { !coordinator.microphoneRequested }, set: { muted in
                if muted == coordinator.microphoneRequested { coordinator.toggleMicrophone() }
            }),
            streaming: coordinator.phase == .streaming, offset: $model.settings.audioOffsetMs)
            .onAppear { devices.start() }
            .onDisappear { devices.stop() }
    }
}

struct AudioPaneContent: View {
    let output: String?
    let input: String?
    /// nil when the output has no volume control of its own, as with most HDMI displays.
    let volume: Binding<Double>?
    @Binding var microphoneMuted: Bool
    var streaming = false
    @Binding var offset: Double

    var body: some View {
        SettingsPane(section: .audio) {
            SlipValueRow(title: L("Audio output"), value: output ?? "—")
                .help(L("The game plays on the output chosen in macOS and follows it when it changes."))
            SlipValueRow(title: L("Input device"), value: input ?? "—")
                .help(L("The game hears the microphone chosen in macOS."))
            SlipToggleRow(title: L("Mute microphone"), isOn: $microphoneMuted).disabled(!streaming)
                .help(L("Each session starts with the microphone off. Turn it on here or in the stream controls while you play."))
            VolumeRow(volume: volume)
            SettingsSliderRow(title: L("Audio offset"), help: SlipHelp(title: L("Audio offset"), text: L("Negative values play sound earlier.")),
                              value: $offset, range: -250...250, step: 10, text: SlipFormat.milliseconds(offset))
            if offset != 0 { SlipActionRow(title: L("Audio offset adjusted by hand"), value: L("Reset")) { offset = 0 } }
        }
    }
}

/// The Mac's own volume, as in Control Center.
struct VolumeRow: View {
    let volume: Binding<Double>?

    var body: some View {
        SlipRow(title: L("Volume")) {
            if let volume {
                SlipSlider(label: L("Volume"), value: Binding(get: { volume.wrappedValue * 100 }, set: { volume.wrappedValue = $0 / 100 }),
                           range: 0...100, step: 1, text: SlipFormat.percent(volume.wrappedValue), width: SettingsSliderRow.width, valueWidth: SettingsSliderRow.valueWidth, valueColor: Slip.Palette.white)
            } else {
                Text(L("Set on the device")).slipText(15, .medium, Slip.Palette.sub)
            }
        }
        .help(L("The volume of this Mac's output."))
    }
}
