// SPDX-License-Identifier: AGPL-3.0-only
// Value types shared by pairing, discovery, the console store and the remote-play session.
import Foundation

/// Registration secrets for one console. Stored sealed in an owner-only file; never logged or printed.
package struct ConsoleCredentials: CustomStringConvertible, CustomDebugStringConvertible {
    /// PSN account id, 8 bytes (little endian, as chiaki expects).
    package var accountID: Data
    /// Registration key, 16 bytes (ASCII hex, not necessarily NUL terminated).
    var registKey: Data
    /// Session key ("morning"), 16 bytes.
    var morning: Data

    var isValid: Bool { accountID.count == 8 && registKey.count == 16 && morning.count == 16 }

    // Redacted so string interpolation or `print` can never leak the keys.
    package var description: String { "ConsoleCredentials(<redacted>)" }
    package var debugDescription: String { description }
}

package struct PairedConsole: Codable, Identifiable, Hashable {
    /// Console MAC as uppercase hex (same form as the discovery host id).
    package var id: String
    package var nickname: String
    package var host: String
    package var psnDeviceID: String? = nil
}

package struct DiscoveredConsole: Identifiable, Hashable {
    /// Uppercase hex host id (the console MAC); falls back to the address if the console sent none.
    package var id: String
    package var address: String
    package var name: String
    package var isPS5: Bool
    package var standby: Bool
}

package enum SessionEvent {
    case connectionProgress(Int32)
    case connected
    case loginPinRequired
    case microphoneResult(enabled: Bool, requestID: Int32, code: Int32)
    case quit(reason: Int32, message: String)
    case failed(code: Int32, message: String)
}

/// chiaki `ChiakiQuitReason` values (lib/include/chiaki/session.h).
package enum QuitReason: Int32 {
    case none = 0, stopped, sessionRequestUnknown, sessionRequestConnectionRefused, remotePlayInUse,
        remotePlayCrash, versionMismatch, ctrlUnknown, ctrlConnectFailed, ctrlConnectionRefused,
        streamConnectionUnknown, streamRemoteDisconnected, streamRemoteShutdown, psnRegistFailed
}

/// Readable text for chiaki quit reasons and bridge / Veyra / chiaki error codes.
package enum SessionMessages {
    package static func quitMessage(reason: Int32, internet: Bool = false) -> String {
        switch QuitReason(rawValue: reason) {
        case .none?: "The session ended."
        case .stopped: "The stream was stopped."
        case .sessionRequestUnknown: internet ? "The session request did not complete. Check that the PS5 is online, then try connecting again." : "The session request didn’t complete. Check that the PS5 is on and connected to the same network."
        case .sessionRequestConnectionRefused: "The PS5 refused the connection. Check that Remote Play is enabled, or pair the console again."
        case .remotePlayInUse: "Remote Play is already in use on another device."
        case .remotePlayCrash: "Remote Play crashed on the PS5. Try again in a moment."
        case .versionMismatch: "The PS5's Remote Play version isn't supported. Update the console."
        case .ctrlUnknown: "The control connection to the PS5 failed."
        case .ctrlConnectFailed: "Couldn't open the control connection to the PS5."
        case .ctrlConnectionRefused: "The PS5 refused the control connection. The pairing may no longer be valid."
        case .streamConnectionUnknown: "The stream connection failed."
        case .streamRemoteDisconnected: "The PS5 disconnected the stream."
        case .streamRemoteShutdown: "The PS5 ended the session (it may have entered rest mode or shut down)."
        case .psnRegistFailed: "PSN registration failed. Check the account id and pair again."
        case nil: "The session ended (reason \(reason))."
        }
    }

    static func errorMessage(code: Int32) -> String {
        knownErrorMessage(code: code) ?? "Error \(code)."
    }

    /// The error message with its code once, for an alert a user may quote in a report.
    package static func errorMessageWithCode(_ code: Int32) -> String {
        knownErrorMessage(code: code).map { "\($0) (error \(code))" } ?? "Error \(code)."
    }

    private static func knownErrorMessage(code: Int32) -> String? {
        switch code {
        // Bridge (Bridge.cpp)
        case -2001: "Invalid connection settings."
        case -2002: "Internal error in the remote-play core."
        case -2003: "No active session."
        case -2100: "Couldn't load your PS5 consoles from PlayStation. Sign in again, then retry."
        case -2101: "Couldn't connect over the internet. Check that the PS5 is online and Remote Play is enabled. A different network may be needed if the router blocks the connection."
        // Veyra backend / ingress
        case -1001: "The video stream couldn't be buffered."
        case -1002: "The audio stream couldn't be buffered."
        case -1003: "The PS5 sent an unsupported audio format."
        case -1004: "The PS5 sent an invalid audio frame."
        case -1100, -1101: "The stream settings or console address are invalid."
        case -1200: "Invalid pairing input. The PIN must be 8 digits and the account id 8 bytes."
        case -1201: "Pairing was canceled."
        case -1202: "The PS5 didn't answer the pairing request in time. Check the address and that the PIN screen is open."
        case -1203: "The PS5 rejected the pairing. Check the PIN and the PSN account id."
        case -1300: "Invalid console address."
        case -1301: "The stored pairing key is invalid. Pair the console again."
        case -1401: "No active network interface for discovery."
        // chiaki ChiakiErrorCode
        case 1: "Unknown error."
        case 2: "Couldn't parse the console address."
        case 3: "Couldn't start a worker thread."
        case 4: "Out of memory."
        case 6: "Network error."
        case 7: "The PS5 refused the connection."
        case 8: "The PS5 is unreachable (host down)."
        case 9: "The PS5 is unreachable."
        case 10: "The connection was closed."
        case 11: "The PS5 sent invalid data."
        case 14: "The operation was canceled."
        case 15: "The PS5 didn't respond in time."
        case 16: "The PS5 sent an invalid response."
        case 18: "The remote-play library isn't initialized."
        case 19: "Video error correction failed."
        case 20: "Remote Play version mismatch."
        case 21: "The PS5 rejected the request."
        default: nil
        }
    }
}
