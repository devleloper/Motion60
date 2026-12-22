// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Finds a file in a target's SwiftPM resource bundle where `Bundle.module` looks, but returns nil instead
/// of stopping the app when the bundle is missing.
package enum AppResources {
    /// `target` is the SwiftPM target that declares the resource. The bundle is in the app's Resources, or
    /// beside the executable or test bundle in a SwiftPM build folder.
    package static func url(
        forResource name: String, withExtension ext: String?, target: String, in host: Bundle = .main
    ) -> URL? {
        var locations = [host.resourceURL]
        if host.bundleURL.pathExtension != "app" {
            locations += [host.executableURL?.deletingLastPathComponent(), host.bundleURL.deletingLastPathComponent()]
        }
        for location in locations.compactMap({ $0 }) {
            let bundleURL = location.appendingPathComponent("Framelift_\(target).bundle", isDirectory: true)
            if let resource = Bundle(url: bundleURL)?.url(forResource: name, withExtension: ext) {
                return resource
            }
        }
        return nil
    }
}
