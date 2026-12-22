// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

/// Resources/Info.plist is the only place the version is set; the scripts read it, the docs repeat it.
struct ReleaseVersionTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test func readmeAndChangelogNameTheInfoPlistVersion() throws {
        let plist = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        let version = try #require(info["CFBundleShortVersionString"] as? String)

        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.hasPrefix("# Slipstream · \(version)\n"))
        let namedInReadme = readme.matches(of: /Slipstream-(\d+\.\d+\.\d+)/).map { String($0.1) }
        #expect(!namedInReadme.isEmpty)
        #expect(namedInReadme.allSatisfy { $0 == version })

        let changelog = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        let latest = try #require(changelog.firstMatch(of: /\n## Slipstream (\d+\.\d+\.\d+) -/))
        #expect(String(latest.1) == version)
    }
}
