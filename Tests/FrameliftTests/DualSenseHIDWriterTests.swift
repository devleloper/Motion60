// SPDX-License-Identifier: AGPL-3.0-only
// Queueing, coalescing and wire order of DualSenseHIDWriter against a fake pad.
import Foundation
import IOKit
import Testing
@testable import Controllers

@Suite struct DualSenseHIDWriterTests {
    private enum Event: Equatable {
        case write([UInt8])
        case close
    }

    /// Records each report when its write returns, which is when it has reached the pad.
    private final class FakePad: DualSenseReportSink, @unchecked Sendable {
        let firstWriteStarted = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        private let releaseFirstWrite: DispatchSemaphore?
        private let firstWriteSeconds: TimeInterval
        private let lock = NSLock()
        private var started = 0
        private var recorded: [Event] = []

        init(holdingFirstWrite: Bool = false, firstWriteSeconds: TimeInterval = 0) {
            releaseFirstWrite = holdingFirstWrite ? DispatchSemaphore(value: 0) : nil
            self.firstWriteSeconds = firstWriteSeconds
        }

        var events: [Event] { lock.withLock { recorded } }

        var writes: [[UInt8]] { events.compactMap { if case .write(let report) = $0 { report } else { nil } } }

        func releaseHeldWrite() { releaseFirstWrite?.signal() }

        func write(_ report: [UInt8]) -> IOReturn {
            let isFirst = lock.withLock { started += 1; return started == 1 }
            if isFirst {
                firstWriteStarted.signal()
                _ = releaseFirstWrite?.wait(timeout: .now() + 5)
                Thread.sleep(forTimeInterval: firstWriteSeconds)
            }
            lock.withLock { recorded.append(.write(report)) }
            return kIOReturnSuccess
        }

        func close() {
            lock.withLock { recorded.append(.close) }
            closed.signal()
        }
    }

    private static func haptics(_ marker: Int8) -> [UInt8] { DualSenseReports.hapticsReport([marker]) }

    private static func finish(_ writer: DualSenseHIDWriter, _ pad: FakePad) {
        writer.close(wait: 0)
        #expect(pad.closed.wait(timeout: .now() + 5) == .success)
    }

    @Test func bluetoothReportsReachThePadInSequenceOrderWhenAWriteStalls() {
        let pad = FakePad(firstWriteSeconds: 0.02)
        let writer = DualSenseHIDWriter(device: pad)
        for marker in 0..<DualSenseHIDWriter.maxPendingHaptics { writer.submit(.haptics, Self.haptics(Int8(marker))) }
        Self.finish(writer, pad)

        let written = pad.writes
        #expect(written.map { $0[DualSenseReports.hapticsOffset] } == [0, 1, 2, 3])
        #expect(written.map { $0[1] >> 4 } == [0, 1, 2, 3])
        #expect(written.map { $0[10] } == [0, 1, 2, 3])
    }

    @Test func stateReportsQueuedBehindABusyPipeKeepOnlyTheLatestPerKind() {
        let pad = FakePad(holdingFirstWrite: true)
        let writer = DualSenseHIDWriter(device: pad)
        writer.submit(.setup, [0x02, 1])
        #expect(pad.firstWriteStarted.wait(timeout: .now() + 5) == .success)
        writer.submit(.triggers, [0x02, 2])
        writer.submit(.rumble, [0x02, 3])
        writer.submit(.triggers, [0x02, 4])
        pad.releaseHeldWrite()
        Self.finish(writer, pad)

        #expect(pad.events == [.write([0x02, 1]), .write([0x02, 4]), .write([0x02, 3]), .close])
    }

    @Test func hapticsBacklogDropsTheOldestBlocks() {
        let pad = FakePad(holdingFirstWrite: true)
        let writer = DualSenseHIDWriter(device: pad, maxInFlight: 1)
        writer.submit(.setup, [0x02, 1])
        #expect(pad.firstWriteStarted.wait(timeout: .now() + 5) == .success)
        for marker in 0..<6 { writer.submit(.haptics, Self.haptics(Int8(marker))) }
        pad.releaseHeldWrite()
        Self.finish(writer, pad)

        #expect(pad.writes.dropFirst().map { $0[DualSenseReports.hapticsOffset] } == [2, 3, 4, 5])
        #expect(writer.takeStats().droppedHaptics == 2)
    }

    @Test func closeWritesQueuedReportsBeforeClosingAndIgnoresLaterOnes() {
        let pad = FakePad(holdingFirstWrite: true)
        let writer = DualSenseHIDWriter(device: pad)
        writer.submit(.setup, [0x02, 1])
        #expect(pad.firstWriteStarted.wait(timeout: .now() + 5) == .success)
        writer.submit(.triggers, [0x02, 2])
        writer.close(wait: 0)
        writer.submit(.rumble, [0x02, 3])
        pad.releaseHeldWrite()
        #expect(pad.closed.wait(timeout: .now() + 5) == .success)

        #expect(pad.events == [.write([0x02, 1]), .write([0x02, 2]), .close])
    }
}
