// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

enum AppResourceFolder {
    private final class Token {}

    /// In the app's Resources, or beside the test bundle or executable in a SwiftPM build folder.
    static let url: URL? =
        AppResources.url(forResource: "SlipstreamAssets", withExtension: nil, target: "Framelift")
        ?? AppResources.url(forResource: "SlipstreamAssets", withExtension: nil, target: "Framelift", in: Bundle(for: Token.self))
}
