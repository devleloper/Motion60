// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Presentation
@testable import RemotePlay

final class AppResourcesTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    /// The script stops after a full release build when a file it asks for is missing.
    @Test func theBundleScriptAsksOnlyForResourcesThatExist() throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: repository.appendingPathComponent("scripts/bundle_app.sh"), encoding: .utf8)
        let paths = script.matches(of: /\$SLIPSTREAM\/([\w.\/]+)/).map { String($0.output.1) }
        #expect(paths.count >= 6)
        for path in paths {
            let file = repository.appendingPathComponent("Sources/Framelift/SlipstreamAssets/" + path)
            #expect(FileManager.default.fileExists(atPath: file.path), "\(path)")
        }
    }

    @Test func resolvesEachTargetsBundleInsideAStandaloneApp() throws {
        let app = root.appendingPathComponent("Framelift.app")
        let appResources = try makeBundle(app, id: "com.framelift.resources-test", type: "APPL")
        let presentation = try makeBundle(
            appResources.appendingPathComponent("Framelift_Presentation.bundle"), id: "com.framelift.resources-test.presentation", type: "BNDL")
        let framelift = try makeBundle(
            appResources.appendingPathComponent("Framelift_Framelift.bundle"), id: "com.framelift.resources-test.framelift", type: "BNDL")
        let shaders = presentation.appendingPathComponent("Shaders")
        let demo = framelift.appendingPathComponent("Sample.usdz")
        try FileManager.default.createDirectory(at: shaders, withIntermediateDirectories: false)
        try "bundled shader".write(to: shaders.appendingPathComponent("test.metal"), atomically: true, encoding: .utf8)
        try Data().write(to: demo)

        let host = try #require(Bundle(url: app))
        let (source, origin) = ShaderLibrary.source(in: host)
        #expect(source == "bundled shader")
        #expect(URL(fileURLWithPath: origin).resolvingSymlinksInPath() == shaders.resolvingSymlinksInPath())
        #expect(
            AppResources.url(forResource: "Sample", withExtension: "usdz", target: "Framelift", in: host)?.resolvingSymlinksInPath()
                == demo.resolvingSymlinksInPath())
        #expect(AppResources.url(forResource: "Sample", withExtension: "usdz", target: "Presentation", in: host) == nil)
    }

    @Test func fallsBackWhenAStandaloneAppHasNoResourceBundle() throws {
        let app = root.appendingPathComponent("Framelift.app")
        _ = try makeBundle(app, id: "com.framelift.resources-test.empty", type: "APPL")

        let host = try #require(Bundle(url: app))
        #expect(ShaderLibrary.source(in: host).1 == "inline")
        #expect(AppResources.url(forResource: "Sample", withExtension: "usdz", target: "Framelift", in: host) == nil)
    }

    @Test func resolvesTheSwiftPMBundleBesideTheTestHost() throws {
        let testHost = root.appendingPathComponent("Fixture.xctest")
        _ = try makeBundle(testHost, id: "com.framelift.resources-test.host", type: "BNDL")
        let sibling = root.appendingPathComponent("Framelift_Framelift.bundle")
        let resources = try makeBundle(sibling, id: "com.framelift.resources-test.sibling", type: "BNDL")
        let demo = resources.appendingPathComponent("Sample.usdz")
        try Data().write(to: demo)

        let host = try #require(Bundle(url: testHost))
        #expect(
            AppResources.url(forResource: "Sample", withExtension: "usdz", target: "Framelift", in: host)?.resolvingSymlinksInPath()
                == demo.resolvingSymlinksInPath())
    }

    private func makeBundle(_ bundle: URL, id: String, type: String) throws -> URL {
        let contents = bundle.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundlePackageType": type]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return resources
    }
}
