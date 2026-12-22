// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Presentation

/// The presentation engine owns an NSView, so its last reference must go on main: the render thread
/// must not be left holding it when the owner lets go.
struct RenderThreadTests {
    @Test func stopReturnsToMainOnlyAfterQueuedWorkHasLetGoOfWhatItCaptured() async {
        let thread = RenderThread()
        let ran = Flag(), releasedOnMain = Flag()
        let owner = Owner(ReleaseProbe { releasedOnMain.set($0) })
        thread.perform { @Sendable [owned = owner.probe] in
            Thread.sleep(forTimeInterval: 0.05)
            withExtendedLifetime(owned) { ran.set(true) }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            thread.stop { @Sendable in
                owner.release()
                done.resume()
            }
        }
        #expect(ran.value == true)
        #expect(releasedOnMain.value == true)
    }

    @Test func workQueuedAfterAStopIsDroppedAndEveryStopFinishes() async {
        let thread = RenderThread()
        let ran = Flag()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in thread.stop { @Sendable in done.resume() } }
        thread.perform { @Sendable in ran.set(true) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in thread.stop { @Sendable in done.resume() } }
        #expect(ran.value == nil)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?
    var value: Bool? { lock.withLock { stored } }
    func set(_ value: Bool) { lock.withLock { stored = value } }
}

/// Holds the probe until `release()`; the test drops its own reference before the stop finishes.
private final class Owner: @unchecked Sendable {
    private let lock = NSLock()
    private var held: ReleaseProbe?
    init(_ probe: ReleaseProbe) { held = probe }
    var probe: ReleaseProbe? { lock.withLock { held } }
    func release() { lock.withLock { held = nil } }
}

/// Reports whether its last reference went on the main thread.
private final class ReleaseProbe: @unchecked Sendable {
    private let released: @Sendable (Bool) -> Void
    init(released: @escaping @Sendable (Bool) -> Void) { self.released = released }
    deinit { released(Thread.isMainThread) }
}
