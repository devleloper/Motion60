// SPDX-License-Identifier: AGPL-3.0-only

/// The steps of waking and connecting, written once: the session layer reports them in English, and Home tells them
/// apart to choose its own words.
enum StatusText {
    static let waitingForVideo = "Waiting for video…"
    static let connectingToPlayStation = "Connecting to PlayStation…"

    private static let waking = "Waking ", waiting = "Waiting for ", connecting = "Connecting to "

    static func checking(_ console: String) -> String { "Checking \(console)…" }
    static func waking(_ console: String) -> String { waking + console + "…" }
    static func waitingForPower(_ console: String, seconds: Int) -> String { waiting + "\(console) to power on… (\(seconds) s)" }
    static func connecting(to console: String) -> String { connecting + console + "…" }

    static func isWakeRequest(_ message: String) -> Bool { message.hasPrefix(waking) }
    /// The wake request or the wait after it.
    static func isWaking(_ message: String) -> Bool { isWakeRequest(message) || message != waitingForVideo && message.hasPrefix(waiting) }
    static func isConnecting(_ message: String) -> Bool { message != connectingToPlayStation && message.hasPrefix(connecting) }
}
