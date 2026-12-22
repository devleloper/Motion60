// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Framelift
@testable import RemotePlay

struct StreamLifecycleTests {
    private let inUse = QuitReason.remotePlayInUse.rawValue
    private let disconnected = QuitReason.streamRemoteDisconnected.rawValue
    private let shutdown = QuitReason.streamRemoteShutdown.rawValue

    private static func at(_ seconds: Double) -> UInt64 { HostClock.ticks(seconds: 1000 + seconds) }

    /// A lifecycle in its first attempt, connecting.
    private static func connecting() -> (StreamLifecycle, Int) {
        var lifecycle = StreamLifecycle()
        _ = lifecycle.begin(title: "PS5")
        let generation = lifecycle.beginAttempt()
        return (lifecycle, generation)
    }

    private static func streaming() -> (StreamLifecycle, Int) {
        var (lifecycle, generation) = connecting()
        _ = lifecycle.firstFrame(generation: generation)
        _ = lifecycle.connected(generation: generation)
        return (lifecycle, generation)
    }

    /// A stream from this Mac that ended at `endedAt`, then a new first attempt.
    private static func restarted(endedAt: Double) -> (StreamLifecycle, Int) {
        var (lifecycle, _) = streaming()
        _ = lifecycle.beginStopping(now: at(endedAt), completion: nil)
        _ = lifecycle.finishStopping()
        _ = lifecycle.begin(title: "PS5")
        let generation = lifecycle.beginAttempt()
        return (lifecycle, generation)
    }

    private static func scheduledRetry(_ decision: StreamLifecycle.EndDecision) -> StreamLifecycle.Retry? {
        if case .retry(let retry) = decision { return retry }
        return nil
    }

    @Test func beginIsRefusedWhileAStreamIsActive() {
        var (lifecycle, _) = Self.connecting()
        #expect(lifecycle.phase == .connecting("Connecting to PS5…"))
        let accepted = lifecycle.begin(title: "Other")
        #expect(!accepted)
        #expect(lifecycle.phase == .connecting("Connecting to PS5…"))
    }

    @Test func connectBeforeTheFirstFrameWaitsForVideo() {
        var (lifecycle, generation) = Self.connecting()
        let firstConnect = lifecycle.connected(generation: generation)
        #expect(firstConnect == .waitForVideo)
        #expect(lifecycle.phase == .connecting("Waiting for video…"))
        #expect(lifecycle.isConnecting(generation))
        let repeatedConnect = lifecycle.connected(generation: generation)
        #expect(repeatedConnect == .none)

        let firstFrame = lifecycle.firstFrame(generation: generation)
        #expect(firstFrame == .showStream)
        #expect(lifecycle.phase == .streaming)
        #expect(!lifecycle.isConnecting(generation))
        #expect(lifecycle.attemptIsPlaying)
    }

    @Test func firstFrameBeforeTheConnectShowsTheStreamOnConnect() {
        var (lifecycle, generation) = Self.connecting()
        let firstFrame = lifecycle.firstFrame(generation: generation)
        #expect(firstFrame == .none)
        let connect = lifecycle.connected(generation: generation)
        #expect(connect == .showStream)
        #expect(lifecycle.phase == .streaming)
    }

    @Test func progressUpdatesTheConnectingMessage() {
        var (lifecycle, generation) = Self.connecting()
        lifecycle.progress("Contacting your PS5…", generation: generation)
        #expect(lifecycle.phase == .connecting("Contacting your PS5…"))
    }

    @Test func transientFailureRetriesWithBackoffUntilRetriesRunOut() throws {
        var (lifecycle, generation) = Self.connecting()
        for (number, delay) in [(1, 1.0), (2, 2.0), (3, 4.0)] {
            let decision = lifecycle.sessionEnded(.failed(code: -1), generation: generation, now: Self.at(0))
            let retry = try #require(Self.scheduledRetry(decision), "expected a retry, got \(decision)")
            #expect(retry.number == number && retry.wait == .start && retry.delay == delay)
            #expect(lifecycle.phase == .connecting(retry.status))
            #expect(lifecycle.isConnecting(retry.generation))
            generation = lifecycle.beginAttempt()
        }
        let last = lifecycle.sessionEnded(.failed(code: -1), generation: generation, now: Self.at(0))
        #expect(last == .stop)
    }

    @Test func configurationErrorsStopWithoutRetrying() {
        var (lifecycle, generation) = Self.connecting()
        let decision = lifecycle.sessionEnded(.failed(code: -2001), generation: generation, now: Self.at(0))
        #expect(decision == .stop)
        #expect(lifecycle.retriesLeft == SessionRetryPolicy.maxRetries)
    }

    @Test func aBrokenLiveStreamWaitsForTheConsoleToLetGo() throws {
        var (lifecycle, generation) = Self.streaming()
        let decision = lifecycle.sessionEnded(.quit(reason: disconnected), generation: generation, now: Self.at(0))
        let retry = try #require(Self.scheduledRetry(decision), "expected a retry, got \(decision)")
        #expect(retry.wait == .afterLive && retry.delay == 20)
        #expect(retry.status == "Connection lost. Retrying in 20 s (1/3)…")
    }

    @Test func aDecoderStallReconnectsWithoutWaitingForTheConsoleToLetGo() throws {
        var (lifecycle, generation) = Self.streaming()
        let decision = lifecycle.sessionEnded(.decoderStalled, generation: generation, now: Self.at(0))
        let retry = try #require(Self.scheduledRetry(decision), "expected a retry, got \(decision)")
        #expect(retry.wait == .start && retry.delay == 1)
    }

    @Test func consoleInUseOnAFreshConnectIsAnotherDevice() {
        var (lifecycle, generation) = Self.connecting()
        let decision = lifecycle.sessionEnded(.quit(reason: inUse), generation: generation, now: Self.at(0))
        #expect(decision == .stop)
    }

    @Test func consoleInUseRightAfterOurStreamEndedIsRetried() throws {
        var (lifecycle, generation) = Self.restarted(endedAt: 0)
        let decision = lifecycle.sessionEnded(.quit(reason: inUse), generation: generation, now: Self.at(10))
        let retry = try #require(Self.scheduledRetry(decision), "expected a retry, got \(decision)")
        #expect(retry.wait == .inUse && retry.delay == 10)
    }

    @Test func consoleInUseLongAfterOurStreamEndedIsAnotherDevice() {
        var (lifecycle, generation) = Self.restarted(endedAt: 0)
        let decision = lifecycle.sessionEnded(.quit(reason: inUse), generation: generation, now: Self.at(StreamLifecycle.recentEnd + 1))
        #expect(decision == .stop)
    }

    @Test func consoleShutdownStopsAndTheStopReturnsToIdle() {
        var (lifecycle, generation) = Self.streaming()
        let decision = lifecycle.sessionEnded(.quit(reason: shutdown), generation: generation, now: Self.at(0))
        #expect(decision == .stop)
        let tearDown = lifecycle.beginStopping(now: Self.at(0), completion: nil)
        #expect(tearDown)
        #expect(lifecycle.phase == .stopping)
        let completions = lifecycle.finishStopping()
        #expect(completions.isEmpty)
        #expect(lifecycle.phase == .idle)
        #expect(!lifecycle.isActive)
    }

    @Test func userStopTearsDownOnceAndCallsItsCompletionAtTheEnd() {
        var (lifecycle, _) = Self.streaming()
        var stopped = false
        let tearDown = lifecycle.beginStopping(now: Self.at(0)) { stopped = true }
        #expect(tearDown)
        #expect(!stopped)
        lifecycle.finishStopping().forEach { $0() }
        #expect(stopped)
    }

    @Test func stopWhenIdleIsNotATeardown() {
        var lifecycle = StreamLifecycle()
        var called = false
        let tearDown = lifecycle.beginStopping(now: Self.at(0)) { called = true }
        #expect(!tearDown)
        #expect(lifecycle.finishStopping().isEmpty)
        #expect(!called)
    }

    @Test func quitWhileStoppingWaitsForTheRunningTeardown() {
        var (lifecycle, _) = Self.streaming()
        var calls: [String] = []
        let firstStop = lifecycle.beginStopping(now: Self.at(0)) { calls.append("disconnect") }
        let quit = lifecycle.beginStopping(now: Self.at(1)) { calls.append("quit") }
        #expect(firstStop && !quit)
        #expect(lifecycle.phase == .stopping)
        #expect(calls.isEmpty)

        lifecycle.finishStopping().forEach { $0() }
        #expect(calls == ["disconnect", "quit"])
        #expect(lifecycle.finishStopping().isEmpty)
    }

    @Test func timeoutsApplyOnlyWhileTheAttemptIsStillConnecting() {
        var (lifecycle, generation) = Self.connecting()
        #expect(lifecycle.isConnecting(generation))
        _ = lifecycle.firstFrame(generation: generation)
        _ = lifecycle.connected(generation: generation)
        #expect(!lifecycle.isConnecting(generation))

        var (stopped, stoppedGeneration) = Self.connecting()
        _ = stopped.beginStopping(now: Self.at(0), completion: nil)
        #expect(!stopped.isConnecting(stoppedGeneration))
    }

    @Test func eventsFromAReplacedSessionAreIgnored() throws {
        var (lifecycle, old) = Self.streaming()
        let decision = lifecycle.sessionEnded(.lost, generation: old, now: Self.at(0))
        let retry = try #require(Self.scheduledRetry(decision), "expected a retry, got \(decision)")
        let retriesLeft = lifecycle.retriesLeft
        let lateEnd = lifecycle.sessionEnded(.lost, generation: old, now: Self.at(0))
        let lateConnect = lifecycle.connected(generation: old)
        let lateFrame = lifecycle.firstFrame(generation: old)
        lifecycle.progress("stale", generation: old)
        #expect(lateEnd == .ignore && lateConnect == .none && lateFrame == .none)
        #expect(lifecycle.phase == .connecting(retry.status))
        #expect(lifecycle.retriesLeft == retriesLeft)

        let next = lifecycle.beginAttempt()
        #expect(!lifecycle.isConnecting(retry.generation))
        #expect(lifecycle.isConnecting(next))
    }

    @Test func eventsAfterAStopAreIgnored() {
        var (lifecycle, generation) = Self.streaming()
        _ = lifecycle.beginStopping(now: Self.at(0), completion: nil)
        let lateEnd = lifecycle.sessionEnded(.lost, generation: generation, now: Self.at(0))
        #expect(lateEnd == .ignore)
        _ = lifecycle.finishStopping()
        #expect(!lifecycle.isCurrent(generation))
    }

    @Test func aStableStreamEarnsItsRetriesBack() {
        var (lifecycle, generation) = Self.streaming()
        _ = lifecycle.sessionEnded(.lost, generation: generation, now: Self.at(0))
        #expect(lifecycle.retriesLeft == SessionRetryPolicy.maxRetries - 1)
        lifecycle.restoreRetries()
        #expect(lifecycle.retriesLeft == SessionRetryPolicy.maxRetries)
    }
}
