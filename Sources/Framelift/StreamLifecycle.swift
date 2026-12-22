// SPDX-License-Identifier: AGPL-3.0-only
// The lifecycle of one stream: phase, session attempts, automatic retries and the stop handshake. Headless:
// StreamCoordinator runs the pipeline and the timers, tells this what happened and acts on the answer.
import Foundation
import RemotePlay

/// Main thread (owned by StreamCoordinator).
struct StreamLifecycle {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case streaming
        case stopping
    }

    /// How a session attempt ended.
    enum Ending {
        case quit(reason: Int32)
        case failed(code: Int32)
        /// The session couldn't start or its video stopped: a reconnect can fix these.
        case lost
        /// Video kept arriving but the decoder made no picture of it. This Mac ends the session itself, so
        /// the console has no broken session to let go of and the reconnect needn't wait for one.
        case decoderStalled
    }

    struct Retry: Equatable {
        /// 1 for the first retry of an episode.
        let number: Int
        let wait: SessionRetryPolicy.Wait
        let delay: TimeInterval
        /// The retry starts only while the lifecycle is still connecting in this generation.
        let generation: Int

        var countText: String { "\(number)/\(SessionRetryPolicy.maxRetries)" }

        var status: String {
            switch wait {
            case .start: "Retrying connection (\(countText))…"
            case .inUse: "PS5 still in use. Retrying in \(Int(delay)) s (\(countText))…"
            case .afterLive: "Connection lost. Retrying in \(Int(delay)) s (\(countText))…"
            }
        }
    }

    /// What the coordinator does after a connect or the first frame.
    enum Step: Equatable {
        case none
        /// Connected without a picture yet: the first-frame timeout applies.
        case waitForVideo
        case showStream
    }

    enum EndDecision: Equatable {
        /// A late event from a replaced or stopped session.
        case ignore
        case retry(Retry)
        case stop
    }

    static let firstFrameTimeout: TimeInterval = 12
    /// A stream that stays up this long earns its automatic retries back.
    static let stableAfter: TimeInterval = 30
    /// A PS5 "in use" this soon after a stream from this Mac ended most likely means that session.
    static let recentEnd: TimeInterval = 30

    static func connectTimeout(internet: Bool) -> TimeInterval { internet ? 90 : 30 }

    private(set) var phase: Phase = .idle
    /// Bumped per session attempt and on stop, so late events from a replaced or stopped session are ignored.
    private(set) var generation = 0
    private(set) var retriesLeft = SessionRetryPolicy.maxRetries
    private var attemptConnected = false
    private var attemptHasVideo = false
    private var lastStreamEnd: UInt64?
    /// Completions of stop requests made while a stop is already running; handed out when it finishes.
    private var stopCompletions: [() -> Void] = []

    var isActive: Bool { phase != .idle }

    /// Events of `generation` still apply: it is the latest attempt and the stream isn't stopping.
    func isCurrent(_ generation: Int) -> Bool {
        generation == self.generation && isActive && phase != .stopping
    }

    /// `generation` is the latest attempt and still coming up: timeouts, the first frame and a pending retry apply.
    func isConnecting(_ generation: Int) -> Bool {
        guard generation == self.generation, case .connecting = phase else { return false }
        return true
    }

    /// Returns false while another stream is active or stopping.
    mutating func begin(title: String) -> Bool {
        guard phase == .idle else { return false }
        retriesLeft = SessionRetryPolicy.maxRetries
        phase = .connecting(StatusText.connecting(to: title))
        return true
    }

    /// Starts a session attempt and returns its generation.
    mutating func beginAttempt() -> Int {
        generation += 1
        attemptConnected = false
        attemptHasVideo = false
        return generation
    }

    mutating func progress(_ message: String, generation: Int) {
        guard isCurrent(generation) else { return }
        phase = .connecting(message)
    }

    /// The session reports it is up. Repeated connects of one attempt are ignored.
    mutating func connected(generation: Int) -> Step {
        guard isCurrent(generation), !attemptConnected else { return .none }
        attemptConnected = true
        guard attemptHasVideo else {
            phase = .connecting(StatusText.waitingForVideo)
            return .waitForVideo
        }
        phase = .streaming
        return .showStream
    }

    /// The decoder delivered the attempt's first frame; it can come before or after the connect.
    mutating func firstFrame(generation: Int) -> Step {
        guard isConnecting(generation) else { return .none }
        attemptHasVideo = true
        guard attemptConnected else { return .none }
        phase = .streaming
        return .showStream
    }

    /// The current attempt connected and delivered a picture.
    var attemptIsPlaying: Bool { attemptConnected && attemptHasVideo }

    /// The stream stayed up for `stableAfter`.
    mutating func restoreRetries() {
        retriesLeft = SessionRetryPolicy.maxRetries
    }

    /// The session of `generation` ended on its own. On `.retry` the lifecycle is already connecting in the
    /// retry's generation, so events from the dying session are ignored.
    mutating func sessionEnded(_ ending: Ending, generation: Int, now: UInt64) -> EndDecision {
        guard isCurrent(generation) else { return .ignore }
        guard isTransient(ending, now: now), retriesLeft > 0 else { return .stop }
        let number = SessionRetryPolicy.maxRetries - retriesLeft + 1
        retriesLeft -= 1
        let wait: SessionRetryPolicy.Wait
        switch ending {
        case .quit(let reason):
            wait = SessionRetryPolicy.wait(
                consoleHoldsSession: SessionRetryPolicy.consoleHoldsSession(quitReason: reason), wasPlaying: attemptConnected)
        case .decoderStalled:
            wait = .start
        case .failed, .lost:
            wait = SessionRetryPolicy.wait(consoleHoldsSession: false, wasPlaying: attemptConnected)
        }
        self.generation += 1
        let retry = Retry(number: number, wait: wait, delay: SessionRetryPolicy.seconds(wait, retry: number), generation: self.generation)
        phase = .connecting(retry.status)
        return .retry(retry)
    }

    private func isTransient(_ ending: Ending, now: UInt64) -> Bool {
        switch ending {
        case .quit(let reason):
            let recentlyEnded = lastStreamEnd.map { now >= $0 && HostClock.seconds(now - $0) < Self.recentEnd } ?? false
            let ourSessionLikely = retriesLeft < SessionRetryPolicy.maxRetries || recentlyEnded
            return SessionRetryPolicy.isTransient(quitReason: reason, ourSessionLikely: ourSessionLikely)
        case .failed(let code):
            return SessionRetryPolicy.isTransient(failureCode: code)
        case .lost, .decoderStalled:
            return true
        }
    }

    /// A stop was requested while active. Returns true when the caller must tear the pipeline down now and
    /// call `finishStopping()` when that is done; false when a teardown is already running, in which case
    /// `completion` waits for it. Quitting during a teardown must wait, or a recording being finished is cut short.
    mutating func beginStopping(now: UInt64, completion: (() -> Void)?) -> Bool {
        guard isActive else { return false }
        if let completion { stopCompletions.append(completion) }
        guard phase != .stopping else { return false }
        phase = .stopping
        generation += 1
        lastStreamEnd = now
        return true
    }

    /// The teardown finished. Returns the stop completions to call.
    mutating func finishStopping() -> [() -> Void] {
        phase = .idle
        defer { stopCompletions = [] }
        return stopCompletions
    }
}

/// Media stopped arriving although the core may still report a connection.
enum StreamHealth {
    static func videoTimedOut(lastArrival: UInt64, now: UInt64) -> Bool {
        lastArrival > 0 && now >= lastArrival && HostClock.seconds(now - lastArrival) >= 5
    }
}
