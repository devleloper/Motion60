// SPDX-License-Identifier: AGPL-3.0-only
// Status and error text comes from the session layer in English, part of it with names and numbers filled in.
// It is translated where it is shown, so logs and the lifecycle's tests keep one wording.
import Foundation

enum SlipMessages {
    /// Messages with parts filled in. The keys are the same ones as in Localizable.strings.
    static let templates = [
        "Connecting to %@…", "Checking %@…", "Waking %@…", "Waiting for %@ to power on… (%@ s)",
        "Retrying connection (%@)…", "PS5 still in use. Retrying in %@ s (%@)…", "Connection lost. Retrying in %@ s (%@)…",
        "Couldn't wake %@", "%@ didn't wake up", "Pair %@ again",
        "The PS5 didn't answer at %@. Check that it's in rest mode with \"Stay connected to the internet\" and \"Enable turning on PS5 from network\" on.",
        "The wake request couldn't be sent to %@. Check the network connection and try again.",
        "The keys for %@ are missing on this Mac. Remove the console and pair it again.",
        "The keys for %@ were saved on another Mac or restored from a backup, and only the Mac that saved them can read them. Remove the console and pair it again.",
        "Couldn't create the zip file. %@", "Pairing failed. %@", "The session ended (reason %@).", "Error %@.", "Saved %@",
        "Couldn't protect the saved PlayStation sign-in. Check the permissions of the %@ folder in Application Support.",
        "Sony's server answered with error %@. Please try again.",
        "%@ (error %@)", "%@ (PS5: %@)",
    ]

    private static let patterns: [(template: String, regex: NSRegularExpression)] = templates.compactMap { template in
        let body = template.components(separatedBy: "%@").map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.+?)")
        return (try? NSRegularExpression(pattern: "^\(body)$", options: [.dotMatchesLineSeparators])).map { (template, $0) }
    }

    static func localized(_ message: String, language: AppLanguage = Localizer.current) -> String {
        let exact = Localizer.string(message, language: language)
        guard exact == message, language != .english else { return exact }
        let range = NSRange(message.startIndex..., in: message)
        for (template, regex) in patterns {
            guard let match = regex.firstMatch(in: message, range: range) else { continue }
            let parts = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: message) }
                .map { localized(String(message[$0]), language: language) }
            return Localizer.string(template, language: language, arguments: parts)
        }
        return message
    }
}
