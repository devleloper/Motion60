// SPDX-License-Identifier: AGPL-3.0-only
// Restores subtitles, crosshairs and stable HUD pixels in generated frames.
import CoreVideo
import Foundation
import Metal

final class FrameBlender: @unchecked Sendable {
    /// Most boxes one protect_subtitles dispatch takes.
    private static let maxBoxes = 12

    private let ctx: RenderContext
    private let subtitlePSO: MTLComputePipelineState
    private let outputs = FramePool(minimum: 12)

    init(context: RenderContext) throws {
        ctx = context
        subtitlePSO = try context.compute("protect_subtitles")
    }

    func keepSubtitles(previous: CVPixelBuffer, current: CVPixelBuffer, generated: CVPixelBuffer,
                       regions: [SIMD4<Float>], hudRegions: [SIMD4<Float>] = [],
                       protectCrosshair: Bool = true, completion: @escaping (CVPixelBuffer?) -> Void) {
        let text = Array(regions.prefix(5))
        let glyphs = protectCrosshair ? CrosshairDetector.regions(previous: previous, current: current) : []
        let protected = text + glyphs + Array(hudRegions.prefix(4))
        guard !protected.isEmpty else { completion(generated); return }
        guard let g = ctx.yuvTextures(generated) else { completion(nil); return }
        blend(previous: previous, current: current, generated: g, regions: protected,
              textCount: text.count, reticleEnd: text.count + glyphs.count, completion: completion)
    }

    private func blend(previous: CVPixelBuffer, current: CVPixelBuffer,
                       generated: (y: MTLTexture, c: MTLTexture, keep: [CVMetalTexture]), regions: [SIMD4<Float>], textCount: Int, reticleEnd: Int,
                       completion: @escaping (CVPixelBuffer?) -> Void) {
        let w = CVPixelBufferGetWidth(current), h = CVPixelBufferGetHeight(current)
        guard CVPixelBufferGetPixelFormatType(previous) == CVPixelBufferGetPixelFormatType(current) else { completion(nil); return }
        guard let out = outputs.buffer(like: current), CVPixelBufferGetWidth(previous) == w, CVPixelBufferGetHeight(previous) == h,
              let a = ctx.yuvTextures(previous), let b = ctx.yuvTextures(current),
              let (yOut, cOut) = ctx.writableYUVTextures(out),
              let cb = ctx.queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { completion(nil); return }
        cb.label = "framelift.protectSubtitles"
        enc.setComputePipelineState(subtitlePSO)
        var count = UInt32(min(Self.maxBoxes, regions.count))
        enc.setBytes(&count, length: MemoryLayout<UInt32>.size, index: 0)
        var boxes = regions.prefix(Self.maxBoxes).map { box in
            SIMD4(Float(ceil(Double(box.x) * Double(w) - 0.5)), Float(ceil(Double(box.y) * Double(h) - 0.5)),
                  Float(floor(Double(box.z) * Double(w) - 0.5) + 1), Float(floor(Double(box.w) * Double(h) - 0.5) + 1))
        }
        boxes += Array(repeating: SIMD4<Float>.zero, count: Self.maxBoxes - boxes.count)
        enc.setBytes(&boxes, length: MemoryLayout<SIMD4<Float>>.stride * Self.maxBoxes, index: 1)
        var textCount = UInt32(textCount)
        enc.setBytes(&textCount, length: MemoryLayout<UInt32>.size, index: 2)
        var reticleEnd = UInt32(reticleEnd)
        enc.setBytes(&reticleEnd, length: MemoryLayout<UInt32>.size, index: 3)
        enc.setTexture(a.y, index: 0); enc.setTexture(b.y, index: 1)
        enc.setTexture(a.c, index: 2); enc.setTexture(b.c, index: 3)
        enc.setTexture(yOut, index: 5); enc.setTexture(cOut, index: 6)
        enc.setTexture(generated.y, index: 4); enc.setTexture(generated.c, index: 7)
        enc.dispatchGrid(subtitlePSO, width: cOut.width, height: cOut.height)
        enc.endEncoding()
        CVBufferPropagateAttachments(current, out)
        let keep: [AnyObject] = a.keep + b.keep + generated.keep + [yOut, cOut, previous, current]
        cb.addCompletedHandler { cb in
            withExtendedLifetime(keep) {}
            completion(cb.status == .completed ? out : nil)
        }
        cb.commit()
    }
}
