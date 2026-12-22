// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Measured numbers as text. One digit is always written, so the line keeps its width.
enum ReadingText {
    static func fps(_ value: Double?) -> String { value.map { SlipFormat.fps($0, digits: 1) } ?? "—" }
    static func milliseconds(_ value: Double?) -> String { value.map { SlipFormat.milliseconds($0) } ?? "—" }
    static func size(_ size: CGSize?) -> String { size.map { SlipFormat.size(Int($0.width), Int($0.height)) } ?? "—" }

    /// "00:12", or "1:00:12" after an hour.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds)), minutes = total / 60 % 60, hours = total / 3600
        return (hours > 0 ? "\(hours):" : "") + String(format: "%02d:%02d", minutes, total % 60)
    }

    static func shortSize(_ size: CGSize?) -> String { size.map { PictureLabels.height($0.height) } ?? "—" }
}
