// SPDX-License-Identifier: AGPL-3.0-only
// Input removal and residual composition follow PushFPS/Veyra's overlay hold.
import CoreVideo
import Foundation
import Metal

final class ReticleProtection: @unchecked Sendable {
    struct Pair: @unchecked Sendable {
        let previous: CVPixelBuffer
        let current: CVPixelBuffer
        let filledPrevious: CVPixelBuffer
        let filledCurrent: CVPixelBuffer
        let boxes: [SIMD4<Float>]
    }
    private let ctx: RenderContext
    private let fill: MTLComputePipelineState
    private let compose: MTLComputePipelineState
    private let outputs = FramePool(minimum: 6)

    init(context: RenderContext) throws {
        ctx = context
        fill = try context.compute("fill_reticle")
        compose = try context.compute("compose_reticle")
    }

    func prepare(previous: CVPixelBuffer, current: CVPixelBuffer, completion: @escaping (Pair?) -> Void) {
        let boxes = CrosshairDetector.regions(previous: previous, current: current)
        guard !boxes.isEmpty else { completion(nil); return }
        guard let filledPrevious = outputs.buffer(like: previous), let filledCurrent = outputs.buffer(like: current),
            let a = ctx.yuvTextures(previous), let b = ctx.yuvTextures(current),
            let fillA = ctx.writableYUVTextures(filledPrevious), let fillB = ctx.writableYUVTextures(filledCurrent),
            let cb = ctx.queue.makeCommandBuffer()
        else { completion(nil); return }
        for (source, target) in [(a, fillA), (b, fillB)] {
            guard let encoder = cb.makeComputeCommandEncoder() else { completion(nil); return }
            encoder.setComputePipelineState(fill)
            for (i, t) in [source.y, source.c, target.y, target.c].enumerated() { encoder.setTexture(t, index: i) }
            setBoxes(boxes, frame: current, on: encoder)
            encoder.dispatchGrid(fill, width: target.c.width, height: target.c.height)
            encoder.endEncoding()
        }
        CVBufferPropagateAttachments(previous, filledPrevious); CVBufferPropagateAttachments(current, filledCurrent)
        let pair = Pair(previous: previous, current: current, filledPrevious: filledPrevious, filledCurrent: filledCurrent, boxes: boxes)
        cb.addCompletedHandler { cb in
            withExtendedLifetime((a.keep, b.keep, fillA, fillB)) {}
            completion(cb.status == .completed ? pair : nil)
        }
        cb.commit()
    }

    func restore(_ pair: Pair, generated: CVPixelBuffer, completion: @escaping (CVPixelBuffer?) -> Void) {
        guard let out = outputs.buffer(like: generated), let target = ctx.writableYUVTextures(out),
            let a = ctx.yuvTextures(pair.previous), let b = ctx.yuvTextures(pair.current),
            let fillA = ctx.yuvTextures(pair.filledPrevious), let fillB = ctx.yuvTextures(pair.filledCurrent),
            let g = ctx.yuvTextures(generated), let cb = ctx.queue.makeCommandBuffer(),
            let encoder = cb.makeComputeCommandEncoder()
        else { completion(nil); return }
        encoder.setComputePipelineState(compose)
        for (i, t) in [a.y, b.y, fillA.y, fillB.y, g.y, a.c, b.c, fillA.c, fillB.c, g.c, target.y, target.c].enumerated() { encoder.setTexture(t, index: i) }
        setBoxes(pair.boxes, frame: generated, on: encoder)
        encoder.dispatchGrid(compose, width: target.c.width, height: target.c.height)
        encoder.endEncoding()
        CVBufferPropagateAttachments(generated, out)
        cb.addCompletedHandler { cb in
            withExtendedLifetime((pair, generated, a.keep, b.keep, fillA.keep, fillB.keep, g.keep, target)) {}
            completion(cb.status == .completed ? out : nil)
        }
        cb.commit()
    }

    /// Buffers 0 and 1 of both kernels: the box count and up to three boxes in `frame`'s luma pixels.
    private func setBoxes(_ regions: [SIMD4<Float>], frame: CVPixelBuffer, on encoder: MTLComputeCommandEncoder) {
        let w = Float(CVPixelBufferGetWidth(frame)), h = Float(CVPixelBufferGetHeight(frame))
        var boxes = regions.prefix(3).map { $0 * SIMD4(w, h, w, h) }
        var count = UInt32(boxes.count)
        encoder.setBytes(&count, length: 4, index: 0)
        boxes += Array(repeating: .zero, count: 3 - boxes.count)
        encoder.setBytes(&boxes, length: MemoryLayout<SIMD4<Float>>.stride * 3, index: 1)
    }
}
