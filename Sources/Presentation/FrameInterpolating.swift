// SPDX-License-Identifier: AGPL-3.0-only
// The contract between the presentation engine and the generators of mid frames.
import CoreVideo
import Foundation
import RemotePlay

/// A generator of the frame half-way between two real ones. Implementations take 4:2:0 IOSurface
/// buffers and give back one of the same format; one request in flight at a time.
package protocol FrameInterpolating: AnyObject, Sendable {
    /// Which generator this is: event log, HUD and the frames.csv backend column.
    var kind: InterpolatorKind { get }
    /// Pixel formats it can generate from, whatever size it is prepared for.
    func accepts(_ buffer: CVPixelBuffer) -> Bool
    func isReady(for buffer: CVPixelBuffer) -> Bool
    func prepare(width: Int, height: Int)
    /// Preparing this size failed for good (the engine reports the generator unavailable).
    func failed(width: Int, height: Int) -> Bool
    /// A pair is in flight: a request now fails with `.busy`.
    var isBusy: Bool { get }
    /// Asynchronous; `completion` runs on an arbitrary thread, exactly once.
    func interpolate(previous: CVPixelBuffer, current: CVPixelBuffer, completion: @escaping (InterpolationResult) -> Void)
    /// Forget motion history (scene cut, seek, new stream).
    func reset()
}

/// Why a generator gave back no frame.
enum InterpolationFailure: Equatable, CustomStringConvertible {
    /// The previous pair is still in flight.
    case busy
    /// Not prepared for this size or pixel format.
    case notReady
    /// No output buffer, texture or command buffer could be made.
    case noResources
    /// The request ran and VideoToolbox or the GPU reported this error.
    case error(String)

    var description: String {
        switch self {
        case .busy: "busy"
        case .notReady: "not ready"
        case .noResources: "no resources"
        case let .error(text): text
        }
    }
}

package struct InterpolationResult: @unchecked Sendable {
    /// The generated mid frame (t = 0.5), retaining the input bit depth; nil on failure.
    package var frame: CVPixelBuffer?
    /// Wall time from the call to the completion, ms.
    package var wallMs: Double
    var failure: InterpolationFailure?
    /// GPU execution time (ms) when the generator runs on Metal, else 0.
    package var gpuMs: Double = 0

    static func failed(_ failure: InterpolationFailure, wallMs: Double = 0) -> InterpolationResult {
        InterpolationResult(frame: nil, wallMs: wallMs, failure: failure)
    }
}
