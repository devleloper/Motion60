// SPDX-License-Identifier: AGPL-3.0-only
// Per-frame pipeline tracing to AppIdentity.logs/<session>/ (frames.csv, events.log) and os_signpost.
// Only with "Debug logs" on; otherwise every call returns after one bool check. Writes are batched every 500 ms.
import Foundation
import os
import Synchronization

/// The "Debug logs" setting (Settings > Debug), read when a stream starts.
package enum DebugLogs {
    #if DEBUG || FRAMELIFT_DEV_BUILD
    package static let enabledByDefault = true
    #else
    package static let enabledByDefault = false
    #endif

    package static func stored(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: DefaultsKey.debugLogs) as? Bool ?? enabledByDefault
    }
}

package final class Diagnostics: @unchecked Sendable {
    package static let shared = Diagnostics()

    package enum Stage: Int, CaseIterable {
        case arrival, decoded, interpStart, interpEnd, midPresented, realPresented
    }

    struct FrameRecord {
        var sequence: UInt64 = 0
        var stamps = [UInt64](repeating: 0, count: Stage.allCases.count)
        /// 0 none, 3 blend, 4 repeat, 6 Apple ML, 7 Metal Motion, 8 rescue (Metal Motion standing in for Apple ML).
        var backend: UInt8 = 0
        var discontinuity = false
        var complete: Bool { stamps[Stage.realPresented.rawValue] != 0 }
    }

    package static let signposter = OSSignposter(subsystem: AppIdentity.logSubsystem, category: "Pipeline")
    static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "Pipeline")

    private let lock = NSLock()
    private var open: [UInt64: FrameRecord] = [:]
    private var finished: [FrameRecord] = []
    /// Recently finished sequences: later marks for them must not open a second row.
    private var recentlyFinished: [UInt64] = []
    private var pendingEvents: [String] = []
    private let io = DispatchQueue(label: "framelift.diagnostics.io", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var framesHandle: FileHandle?
    private var eventsHandle: FileHandle?
    package private(set) var directory: URL?
    private var sessionStart: UInt64 = 0
    private let isEnabled = Atomic<Bool>(false)

    /// Set by StreamCoordinator from the "Debug logs" setting when a stream starts; read on every pipeline thread.
    package var enabled: Bool {
        get { isEnabled.load(ordering: .relaxed) }
        set { isEnabled.store(newValue, ordering: .relaxed) }
    }

    // MARK: lifecycle

    /// `header` (the system report) goes at the top of events.log, before the timestamped lines.
    package func beginSession(label: String, date: Date = Date(), header: String = "") {
        guard enabled else { return }
        let folder = LogFolders.root.appendingPathComponent(LogFolders.sessionName(label: label, date: date), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let frames = folder.appendingPathComponent("frames.csv"), events = folder.appendingPathComponent("events.log")
        FileManager.default.createFile(
            atPath: frames.path,
            contents: Data(
                "seq,arrival_ms,decode_ms,interp_wait_ms,interp_ms,arrival_to_mid_present_ms,arrival_to_real_present_ms,backend,discontinuity\n".utf8))
        FileManager.default.createFile(atPath: events.path, contents: header.isEmpty ? nil : Data((header + "\n").utf8))
        lock.lock()
        directory = folder; sessionStart = HostClock.now(); open = [:]; finished = []; recentlyFinished = []; pendingEvents = []
        framesHandle = try? FileHandle(forWritingTo: frames); framesHandle?.seekToEndOfFile()
        eventsHandle = try? FileHandle(forWritingTo: events); eventsHandle?.seekToEndOfFile()
        lock.unlock()
        let flushTimer = DispatchSource.makeTimerSource(queue: io)
        flushTimer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        flushTimer.setEventHandler { [weak self] in self?.flush() }
        flushTimer.resume(); timer = flushTimer
        io.async { LogFolders.prune() }
        event("session start \(label) os=\(ProcessInfo.processInfo.operatingSystemVersionString)")
    }

    /// Flushes synchronously: the app may quit right after a stream ends, and the last lines explain why it ended.
    package func endSession() {
        timer?.cancel(); timer = nil
        io.sync { flush(final: true) }
        lock.lock(); try? framesHandle?.close(); try? eventsHandle?.close(); framesHandle = nil; eventsHandle = nil; lock.unlock()
    }

    // MARK: marks (any thread)

    package func mark(_ stage: Stage, sequence: UInt64, at time: UInt64 = HostClock.now()) {
        guard enabled else { return }
        lock.lock()
        if open[sequence] == nil, recentlyFinished.contains(sequence) { lock.unlock(); return }
        var record = open[sequence] ?? FrameRecord(sequence: sequence)
        record.stamps[stage.rawValue] = time
        open[sequence] = record
        if record.complete { finish(sequence) }
        if open.count > 64 {  // frames that never reached the screen (dropped): finish oldest
            for key in open.keys.sorted().prefix(open.count - 32) { if let dropped = open.removeValue(forKey: key) { finished.append(dropped) } }
        }
        lock.unlock()
    }

    package func setBackend(_ backend: UInt8, discontinuity: Bool = false, sequence: UInt64) {
        guard enabled else { return }
        lock.lock()
        if open[sequence] == nil, recentlyFinished.contains(sequence) { lock.unlock(); return }
        var record = open[sequence] ?? FrameRecord(sequence: sequence)
        record.backend = backend; record.discontinuity = record.discontinuity || discontinuity
        open[sequence] = record
        if record.complete { finish(sequence) }
        lock.unlock()
    }

    /// Moves an open record to the output (lock held).
    private func finish(_ sequence: UInt64) {
        guard let done = open.removeValue(forKey: sequence) else { return }
        finished.append(done)
        recentlyFinished.append(sequence)
        if recentlyFinished.count > 16 { recentlyFinished.removeFirst() }
    }

    /// `message` is only built when enabled.
    package func event(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let text = message()
        let now = HostClock.now()
        let ms = lock.withLock { HostClock.milliseconds(from: sessionStart, to: now) }
        let line = String(format: "%10.1f ", ms) + text
        lock.withLock { pendingEvents.append(line) }
        // Private: anyone who can read the unified log would otherwise see the console's address and name,
        // which only the exported trace redacts.
        Self.log.info("\(text, privacy: .private)")
    }

    // MARK: output

    private func flush(final: Bool = false) {
        lock.lock()
        if final { finished.append(contentsOf: open.values); open = [:] }  // include frames never presented
        let rows = finished; finished = []
        let events = pendingEvents; pendingEvents = []
        let start = sessionStart, framesFile = framesHandle, eventsFile = eventsHandle
        lock.unlock()
        if !rows.isEmpty, let framesFile {
            var out = ""
            for row in rows.sorted(by: { $0.sequence < $1.sequence }) {
                func stamp(_ stage: Stage) -> UInt64 { row.stamps[stage.rawValue] }
                func interval(_ from: Stage, _ to: Stage) -> String {
                    stamp(from) == 0 || stamp(to) == 0 ? "" : String(format: "%.2f", HostClock.milliseconds(from: stamp(from), to: stamp(to)))
                }
                let arrival = stamp(.arrival) == 0 ? "" : String(format: "%.2f", HostClock.milliseconds(from: start, to: stamp(.arrival)))
                out += "\(row.sequence),\(arrival),\(interval(.arrival, .decoded)),\(interval(.decoded, .interpStart)),\(interval(.interpStart, .interpEnd)),"
                out += "\(interval(.arrival, .midPresented)),\(interval(.arrival, .realPresented)),\(row.backend),\(row.discontinuity ? 1 : 0)\n"
            }
            framesFile.write(Data(out.utf8))
        }
        let snap = Telemetry.shared.snapshot
        var lines = events
        lines.append(
            String(
                format:
                    "%10.1f stats src=%.1f disp=%.1f gen=%.1f hz=%.1f dec=%.2f interp=%.2f/%.2f a2p=%.1f drop=%llu rep=%llu fb=%llu lost=%llu kbps=%.0f be=%@ %@",
                HostClock.milliseconds(from: start, to: HostClock.now()), snap.sourceFPS, snap.displayedFPS, snap.generatedFPS, snap.linkHz,
                snap.decodeMsP50, snap.interpolateMsP50, snap.interpolateMsP99, snap.arrivalToPresentMsP50,
                snap.droppedFrames, snap.repeatedFrames, snap.fallbackFrames, snap.packetsLost, snap.bitrateKbps, snap.interpolationBackend,
                GPUTiming.shared.summary))
        eventsFile?.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
