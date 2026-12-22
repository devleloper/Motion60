// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

/// The setup's pages. The first three pair a console and are the whole first launch. The rest prepare this Mac; the
/// setup started again from Settings opens on them when a console is already paired.
enum SetupStep: Int, CaseIterable, Identifiable {
    case discover, signIn, code, controller, display, optimize, ready
    var id: Int { rawValue }

    static let pairing: [SetupStep] = [.discover, .signIn, .code]
    static let mac: [SetupStep] = [.controller, .display, .optimize, .ready]

    /// The page's place in the dots on top, from 0. The Mac's pages come after four that connected the console.
    var progress: (index: Int, count: Int) {
        if let index = Self.pairing.firstIndex(of: self) { return (index, Self.pairing.count) }
        return (4 + (Self.mac.firstIndex(of: self) ?? 0), 8)
    }
}

/// The eight digits the PS5 shows under Link Device.
enum PairingCode {
    static let length = 8

    /// The code after the field's text changed from `old` to `raw`. Anything but digits is dropped, a pasted code may
    /// contain spaces, and a full code replaces what was typed before it.
    /// `replacing`: the PS5 refused `old`, so the next digit starts a new code.
    static func edited(from old: String, to raw: String, replacing: Bool = false) -> String {
        let digits = digits(in: raw)
        let added = digits.hasPrefix(old) ? String(digits.dropFirst(old.count)) : digits
        if added.count >= length || (replacing && old.count == length && !added.isEmpty) { return String(added.prefix(length)) }
        return String(digits.prefix(length))
    }

    private static func digits(in text: String) -> String { text.filter { $0.isASCII && $0.isNumber } }
}

/// Why a code didn't pair the console, in words that say what to do next.
enum SetupFailure: Equatable {
    /// The PS5 shows the code for another PlayStation account.
    case wrongAccount
    /// Mistyped or expired: the console gives the same answer for both.
    case codeRejected
    case noAnswer
    case other(String)

    init(_ error: Error) {
        guard let error = error as? PairingError else {
            self = .other(error.localizedDescription)
            return
        }
        if error.isWrongAccount {
            self = .wrongAccount
        } else {
            switch error.code {
            case -1203, 21: self = .codeRejected
            // No reply in time, refused, host down, unreachable.
            case -1202, 7, 8, 9, 15: self = .noAnswer
            // Without the console's own words, which are for the log.
            default: self = .other(SessionMessages.errorMessageWithCode(error.code))
            }
        }
    }

    var message: String {
        switch self {
        case .wrongAccount: L("Sign in with the PlayStation account that opened Link Device.")
        case .codeRejected: L("Wrong or expired code. Request a new code on PS5.")
        case .noAnswer: L("The PS5 didn't answer. Keep the code open on its screen and try again.")
        case .other(let text): SlipMessages.localized(text)
        }
    }

    /// The code never reached the console, so it can be sent again.
    var keepsCode: Bool { self == .noAnswer }
}
