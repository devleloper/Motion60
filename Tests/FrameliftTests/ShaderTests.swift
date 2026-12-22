// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Metal
import Testing
@testable import Presentation

/// The Swift side of the shaders: parameter structs passed with setBytes, the inline fallback
/// copy of the sources, and the threadgroup sizes the kernels are written for.
struct ShaderTests {
    @Test(arguments: ["mc_search", "mc_search_coarse"])
    func searchParamsMatchTheShaderLayout(kernel: String) throws {
        typealias Params = MetalMotionInterpolator.SearchParams
        let fields: [(String, PartialKeyPath<Params>)] = [
            ("fieldSize", \.fieldSize), ("coarseSize", \.coarseSize), ("temporalSize", \.temporalSize),
            ("temporalScale", \.temporalScale), ("temporalMap", \.temporalMap), ("block", \.block), ("lambda", \.lambda),
            ("exhaustive", \.exhaustive), ("refine", \.refine), ("subpixel", \.subpixel),
        ]
        try expectLayout(Params.self, fields, kernel: kernel, buffer: 0)
    }

    @Test func composeParamsMatchTheShaderLayout() throws {
        typealias Params = MetalMotionInterpolator.ComposeParams
        let fields: [(String, PartialKeyPath<Params>)] = [
            ("fieldSize", \.fieldSize), ("fieldBlock", \.fieldBlock), ("fieldScale", \.fieldScale),
            ("occlusion", \.occlusion), ("distancePenalty", \.distancePenalty), ("cross", \.cross),
        ]
        try expectLayout(Params.self, fields, kernel: "mc_compose", buffer: 0)
    }

    @Test func sceneCutParamsMatchTheShaderLayout() throws {
        let fields: [(String, PartialKeyPath<SceneCutParams>)] = [
            ("width", \.width), ("height", \.height), ("compare", \.compare), ("videoRange", \.videoRange),
            ("cutSad", \.cutSad), ("cutHistogram", \.cutHistogram), ("replacementSad", \.replacementSad),
            ("replacementHistogram", \.replacementHistogram), ("flashSad", \.flashSad), ("flashHistogram", \.flashHistogram),
            ("pad1", \.pad1), ("pad2", \.pad2),
        ]
        try expectLayout(SceneCutParams.self, fields, kernel: "scene_cut", buffer: 1)
    }

    /// The fallback is only used when the Shaders folder is missing from a build, where a stale
    /// copy would be hardest to notice.
    @Test func inlineShadersMatchTheShaderFiles() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Presentation/Shaders")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "metal" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(!files.isEmpty)
        #expect(InlineShaderSources.files.map(\.name) == files.map(\.lastPathComponent))
        for (inline, file) in zip(InlineShaderSources.files, files) {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(inline.source + "\n" == text, "\(inline.name) is stale: run scripts/gen_inline_shaders.sh")
        }
    }

    @Test func fixedThreadgroupKernelsRunTheirFullThreadgroup() throws {
        let context = try RenderContext.shared()
        #expect(try context.compute("mc_search_coarse").maxTotalThreadsPerThreadgroup >= MetalMotionInterpolator.coarseThreads)
        #expect(try context.compute("scene_cut").maxTotalThreadsPerThreadgroup >= SceneCutDetector.threads)
        #expect(throws: RenderError.self) { try context.compute("mc_reduce", threadsPerThreadgroup: 1 << 20) }
    }

    private func expectLayout<Params>(
        _ type: Params.Type, _ fields: [(String, PartialKeyPath<Params>)], kernel: String, buffer index: Int
    ) throws {
        let context = try RenderContext.shared()
        let function = try #require(context.library.makeFunction(name: kernel))
        var reflection: MTLComputePipelineReflection?
        _ = try context.device.makeComputePipelineState(function: function, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
        let binding = try #require(reflection?.bindings.first { $0.type == .buffer && $0.index == index } as? MTLBufferBinding)
        let members = try #require(binding.bufferStructType?.members)
        #expect(members.map(\.name) == fields.map(\.0))
        #expect(members.map(\.offset) == fields.compactMap { MemoryLayout<Params>.offset(of: $0.1) })
        #expect(binding.bufferDataSize == MemoryLayout<Params>.stride)
    }
}
