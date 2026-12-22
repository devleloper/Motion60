// SPDX-License-Identifier: AGPL-3.0-only
// Names of the stored choices in the app's language. The lower layers keep their English titles for logs and reports.
import Controllers
import Foundation
import Presentation
import RemotePlay

enum SettingsLabels {
    static func profile(_ profile: ConnectionProfile) -> String {
        switch profile {
        case .automatic: L("Auto")
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .internet: L("Away from home")
        case .custom: L("Custom")
        }
    }

    /// `AppModel.localConnectionName`: "Wi-Fi 5 GHz" and "Ethernet" read the same in both languages.
    static func connection(_ name: String) -> String { L(name).replacingOccurrences(of: " · ", with: " ") }

    static func interpolator(_ kind: InterpolatorKind) -> String {
        switch kind {
        case .metalMotion: "Metal Motion"
        case .appleML: "Apple ML"
        }
    }

    static func output(_ output: OutputResolution) -> String {
        switch output {
        case .automatic: L("Screen size")
        case .uhd: "4K"
        default: "\(output.rawValue)p"
        }
    }

    static func buffering(_ buffering: DisplayBuffering) -> String {
        buffering == .triple ? L("%@ (standard)", "3") : "2"
    }
}

/// "Automatic bitrate" is the network profile's recommended value; choosing one by hand turns it off.
enum SettingsBitrate {
    static func isAutomatic(kbps: UInt32, recommended: UInt32, manual: Bool) -> Bool { !manual && kbps == recommended }

    static var megabits: ClosedRange<Double> {
        let limits = StreamSettingsLimits.bitrateRangeKbps
        return Double(limits.lowerBound) / 1000...Double(limits.upperBound) / 1000
    }

    static func kbps(megabits: Double) -> UInt32 {
        let limits = StreamSettingsLimits.bitrateRangeKbps
        return UInt32(min(max(megabits * 1000, Double(limits.lowerBound)), Double(limits.upperBound)).rounded())
    }
}
