// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

struct StreamingPane: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(DefaultsKey.recordVideo) private var recordVideo = false

    var body: some View {
        StreamingPaneContent(settings: $model.settings, recordVideo: $recordVideo, showRecordings: model.revealRecordings)
    }
}

struct StreamingPaneContent: View {
    @Binding var settings: StreamSettings
    @Binding var recordVideo: Bool
    var showRecordings: () -> Void = {}

    var body: some View {
        SettingsPane(section: .streaming, caption: SettingsApply.reconnect) {
            SlipMenuRow(title: L("Stream quality"), options: [1080, 720].map { .init(value: $0, title: "\($0)p") }, selection: stream(\.height))
            SlipMenuRow(title: L("Source frame rate"), options: [30, 60].map { .init(value: $0, title: "\($0) FPS") }, selection: stream(\.fps))
            SlipMenuRow(title: L("Video codec"), help: SlipHelp(title: L("Video codec"), text: L("HEVC is sharper at the same bitrate.")),
                        options: VideoCodecKind.allCases.reversed().map { .init(value: $0, title: $0.label) }, selection: $settings.codec)
            SlipToggleRow(title: L("Save source video"), help: SlipHelp(title: L("Save source video"), text: L(
                "Up to 5 minutes from the start of each connection, without sound.")), isOn: $recordVideo)
            SlipActionRow(title: L("Recordings"), value: L("Show in Finder"), action: showRecordings)
        }
    }

    /// One half of the stream's mode; the other stays as it is.
    private func stream(_ part: WritableKeyPath<StreamMode, Int>) -> Binding<Int> {
        Binding {
            StreamMode(settings)[keyPath: part]
        } set: { value in
            var mode = StreamMode(settings)
            mode[keyPath: part] = value
            mode.preset.apply(to: &settings)
        }
    }
}

/// What is asked of the PS5, as the two choices the pane shows.
struct StreamMode: Equatable {
    var height: Int
    var fps: Int

    init(_ settings: StreamSettings) {
        var stored = StreamSettings()
        (StreamPreset(settings: settings) ?? .p1080fps30).apply(to: &stored)
        height = Int(stored.height)
        fps = Int(stored.streamFPS)
    }

    var preset: StreamPreset {
        switch (height, fps) {
        case (720, 30): .p720fps30
        case (720, _): .p720fps60
        case (_, 60): .p1080fps60
        default: .p1080fps30
        }
    }
}
