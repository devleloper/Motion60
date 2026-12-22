// SPDX-License-Identifier: AGPL-3.0-only
// What Home says and offers, worked out from the app's real state. No view code, so every state is testable.
import Foundation
import RemotePlay

enum HomeState: Equatable {
    /// No console is paired.
    case empty
    /// The first search after launch hasn't answered yet.
    case searching
    case ready
    case rest
    /// Paired, but no answer on this network. Connecting still tries to wake it.
    case offline
    /// Finding or waking the console before the stream starts; can be cancelled.
    case preparing(String)
    case connecting(String)
    /// The stream dropped and is being restarted; the picture is still up.
    case reconnecting(String)
    /// The stream runs in its own window.
    case playing
    case stopping
    case failed(UserAlert)

    struct Input: Equatable {
        var hasConsole: Bool
        /// nil: not seen on the network.
        var standby: Bool?
        var searching: Bool
        var searchedOnce: Bool
        var busyMessage: String?
        var phase: StreamLifecycle.Phase
        /// The stream has shown a picture in this session.
        var streamShown: Bool
        var alert: UserAlert?
    }

    init(_ input: Input) {
        switch input.phase {
        case .connecting(let text): self = input.streamShown ? .reconnecting(text) : .connecting(text)
        case .streaming: self = .playing
        case .stopping: self = .stopping
        case .idle:
            if let busy = input.busyMessage {
                self = .preparing(busy)
            } else if let alert = input.alert, alert.kind == .connection {
                self = .failed(alert)
            } else if !input.hasConsole {
                self = .empty
            } else if let standby = input.standby {
                self = standby ? .rest : .ready
            } else {
                self = input.searching && !input.searchedOnce ? .searching : .offline
            }
        }
    }

    /// What the large button does. While something starts it does nothing: the second click of a double click must
    /// not cancel what the first one began, so cancelling has its own control.
    enum Action: Equatable { case addConsole, play, returnToGame, retry, none }

    var action: Action {
        switch self {
        case .empty: .addConsole
        case .searching, .ready, .rest, .offline: .play
        case .preparing, .connecting, .reconnecting, .stopping: .none
        case .playing: .returnToGame
        case .failed: .retry
        }
    }

    /// The small round button beside the large one.
    enum SecondaryAction: Equatable {
        case cancel, dismissFailure, disconnect

        var title: String {
            switch self {
            case .cancel: L("Cancel")
            case .dismissFailure: L("Dismiss")
            case .disconnect: L("Disconnect")
            }
        }

        var icon: SlipIcon { self == .disconnect ? .power : .close }

        /// Escape leaves what is starting or failed, but never ends a game.
        var answersEscape: Bool { self != .disconnect }
    }

    var secondaryAction: SecondaryAction? {
        switch self {
        case .preparing, .connecting, .reconnecting: .cancel
        case .failed: .dismissFailure
        case .playing: .disconnect
        case .empty, .searching, .ready, .rest, .offline, .stopping: nil
        }
    }

    /// The picture is up in the stream window, or was a moment ago.
    var isInSession: Bool {
        switch self {
        case .playing, .reconnecting, .stopping: true
        default: false
        }
    }

    /// Another console can be chosen: nothing is starting, running or ending.
    var canChooseConsole: Bool {
        switch self {
        case .empty, .searching, .ready, .rest, .offline, .failed: true
        case .preparing, .connecting, .reconnecting, .playing, .stopping: false
        }
    }

    var button: PlayButtonKind {
        switch self {
        case .empty, .searching, .ready: .play
        case .rest: .wake
        case .connecting(let text) where Self.isConnected(text): .connected
        case .preparing, .connecting, .reconnecting, .stopping: .connecting
        case .playing: .resume
        case .offline, .failed: .failed
        }
    }

    /// The line at the top of the page.
    var title: String {
        switch self {
        case .empty: L("No console")
        case .searching: L("Looking for your PS5…")
        case .ready: L("Ready to play")
        case .rest: L("In rest mode##home")
        case .offline: L("Offline")
        case .preparing(let text): StatusText.isWaking(text) ? L("Waking your PS5…") : L("Connecting")
        case .connecting(let text): Self.isConnected(text) ? L("Ready to play") : L("Connecting")
        case .reconnecting: L("Reconnecting…")
        case .playing: L("Connected##home")
        case .stopping: L("Ending the session…")
        case .failed(let alert): SlipMessages.localized(alert.title)
        }
    }

    /// The line under the button.
    var message: String? {
        switch self {
        case .empty: L("Pair a console on your home network to start playing.")
        case .offline: L("Check that your Mac and PS5 are on the same network.")
        case .connecting(let text) where Self.isConnected(text): nil
        case .preparing(let text), .connecting(let text), .reconnecting(let text): Self.progress(text)
        case .failed(let alert): SlipMessages.localized(alert.message)
        case .stopping: L("Closing the connection and finishing any recording.")
        case .searching, .ready, .rest, .playing: nil
        }
    }

    var buttonTitle: String {
        switch self {
        case .empty: L("Set up")
        case .searching, .ready: L("Play")
        case .rest: L("Wake & Play")
        case .preparing(let text): StatusText.isWaking(text) ? L("Waking…") : L("Connecting")
        case .connecting(let text): Self.isConnected(text) ? L("Connected##home") : L("Connecting")
        case .reconnecting: L("Connecting")
        case .playing: L("Resume")
        case .stopping: L("Ending…")
        case .offline, .failed: L("Try again")
        }
    }

    /// The session is up and its first picture is on the way.
    private static func isConnected(_ message: String) -> Bool { message == StatusText.waitingForVideo }

    /// The step in the design's words. The first messages of a wake and a connection only repeat the title.
    private static func progress(_ message: String) -> String {
        if StatusText.isWakeRequest(message) { return L("Sending a wake request") }
        if StatusText.isConnecting(message) { return L("Securing your Remote Play session…") }
        return SlipMessages.localized(message)
    }

    enum Status: Equatable { case online, rest, offline, failed, busy, unknown }

    /// The dot at the top and the 3D console's lights.
    var status: Status {
        switch self {
        case .ready, .playing: .online
        case .connecting(let text) where Self.isConnected(text): .online
        case .rest: .rest
        case .offline: .offline
        case .empty, .searching: .unknown
        case .preparing, .connecting, .reconnecting, .stopping: .busy
        case .failed: .failed
        }
    }
}
