// SPDX-License-Identifier: AGPL-3.0-only
import ServiceManagement
import SwiftUI

/// "Open at login". macOS owns the setting, so the switch shows what the system reports and nothing is stored here.
@MainActor
final class LoginItem: ObservableObject {
    enum State: Equatable {
        case off, on
        /// Registered, but switched off in System Settings.
        case needsApproval
    }

    /// The system calls, replaced in tests.
    struct Service {
        var status: () -> SMAppService.Status
        var register: () throws -> Void
        var unregister: () throws -> Void

        static let system = Service(status: { SMAppService.mainApp.status },
                                    register: { try SMAppService.mainApp.register() },
                                    unregister: { try SMAppService.mainApp.unregister() })
    }

    @Published private(set) var state = State.off
    @Published private(set) var error: String?
    private let service: Service

    init(service: Service = .system) { self.service = service }

    func refresh() {
        let next: State = switch service.status() {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered, .notFound: .off
        @unknown default: .off
        }
        if next != state { state = next }
    }

    func set(_ on: Bool) {
        error = nil
        var failure: String?
        do { try on ? service.register() : service.unregister() } catch { failure = error.localizedDescription }
        refresh()
        // Registering a login item the user switched off throws too, but the approval note already says what to do.
        if (state != .off) != on { error = failure ?? L("macOS didn't change the login item.") }
    }
}
