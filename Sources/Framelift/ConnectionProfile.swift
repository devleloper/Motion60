// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

enum ConnectionProfile: String, Codable, CaseIterable, Identifiable {
    case automatic, wifi, ethernet, internet, custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "Auto (recommended)"
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .internet: "Away from home"
        case .custom: "Custom profile"
        }
    }

    var recommendedBitrate: UInt32 {
        switch self {
        case .ethernet: 100_000
        default: 15_000
        }
    }

    /// Ethernet only when the console sits on a wired local link; a routed console gets the Wi-Fi
    /// defaults. Away from home never comes from the route: connecting over the internet selects it.
    static func detected(route: ConsoleRoute) -> Self {
        switch route {
        case .directCable, .ethernet: .ethernet
        case .wifi, .other, .routed, .unknown: .wifi
        }
    }

    func defaults(preserving settings: StreamSettings = StreamSettings()) -> StreamSettings {
        var result = settings
        result.bitrateKbps = recommendedBitrate
        result.codec = .hevc
        result.protectSubtitles = true
        return result
    }
}

/// How this Mac reaches the console (`SystemReport.consoleLink`). The description is the log's wording.
enum ConsoleRoute: Equatable, CustomStringConvertible {
    /// A bridge interface: Internet Sharing or Thunderbolt Bridge, i.e. a cable to the Mac.
    case directCable(interface: String)
    case ethernet(interface: String)
    /// `band` ("2.4 GHz", "5 GHz", "6 GHz") when the Wi-Fi interface reports one.
    case wifi(band: String?, interface: String)
    /// A local interface of another type; nil when SystemConfiguration doesn't list it.
    case other(kind: String?, interface: String)
    /// The console isn't on a local subnet: it is reached through the Mac's primary interface.
    case routed(via: String)
    case unknown

    var description: String {
        switch self {
        case let .directCable(interface): "direct cable (Internet Sharing, \(interface))"
        case let .ethernet(interface): "Ethernet (\(interface))"
        case let .wifi(band, interface): "Wi-Fi\(band.map { " " + $0 } ?? "") (\(interface))"
        case let .other(kind, interface): kind.map { "\($0) (\(interface))" } ?? interface
        case let .routed(primary): "routed via \(primary)"
        case .unknown: "unknown"
        }
    }
}
