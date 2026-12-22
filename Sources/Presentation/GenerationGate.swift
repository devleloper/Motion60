// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

/// Whether frames are being generated, and why not: event log, telemetry and HUD.
enum GenerationGate: Equatable {
    case starting
    /// Frame generation is off in the settings.
    case direct
    case internetPlay60
    case noMetal
    /// A 60 fps source needs no generated frames.
    case source60
    /// The panel cannot show 1.5x the source rate.
    case displayTooSlow
    case unsupportedFormat
    /// The generator (nil: none could be made) is still preparing this size.
    case loading(InterpolatorKind?)
    case unavailable(InterpolatorKind?)
    case generating(InterpolatorKind)

    /// Event log and telemetry text.
    var text: String {
        switch self {
        case .starting: "starting"
        case .direct: "real frames (direct)"
        case .internetPlay60: "real frames (60 fps Internet Play)"
        case .noMetal: "none (no Metal)"
        case .source60: "real frames (60 fps source)"
        case .displayTooSlow: "real frames (display too slow)"
        case .unsupportedFormat: "real frames (unsupported pixel format)"
        case let .loading(kind): "none (\(kind?.backendName ?? "frame generation") loading)"
        case let .unavailable(kind): "none (\(kind?.backendName ?? "frame generation") unavailable)"
        case let .generating(kind): kind.backendName
        }
    }

    /// The HUD's short name for what makes the shown frames (generation switched on).
    var hudBackend: String {
        switch self {
        case .generating(.appleML): "Apple ML"
        case .generating(.metalMotion): "Metal"
        case .source60: "real 60"
        default: "none"
        }
    }

    /// The HUD line explaining why nothing is generated, if a setting or the Mac is the reason.
    var hudStatus: String? {
        switch self {
        case .loading: "Frame generation is loading"
        case .unavailable, .noMetal: "Frame generation unavailable"
        case .displayTooSlow: "Display refresh too low for generation"
        case .unsupportedFormat: "Frame format cannot be interpolated"
        default: nil
        }
    }
}
