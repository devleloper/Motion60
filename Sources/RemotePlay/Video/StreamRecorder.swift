// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization

package enum VideoRecording {
    package static var root: URL { AppIdentity.recordings }

    package static func stored(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: DefaultsKey.recordVideo)
    }
}

package final class StreamRecorder: @unchecked Sendable {
    private static let maxSeconds: Double = 300
    private static let maxBytes = 1200 << 20
    /// Units waiting for the disk. A raw stream with a hole in it no longer decodes, so a full backlog ends
    /// the recording instead of dropping units or delaying the decoder.
    static let maxPending = 30

    private let directory: URL
    private let pending = Atomic<Int>(0)
    /// Set when the backlog overflowed: the recording is over, so later units are not even queued.
    private let fellBehind = Atomic<Bool>(false)
    /// Owns the files and every field below.
    private let queue: DispatchQueue
    private var file: FileHandle?
    private var times: FileHandle?
    private var started: UInt64 = 0
    private var bytes = 0
    private var done = false

    package init(directory: URL, queue: DispatchQueue = DispatchQueue(label: "framelift.stream-recording", qos: .utility)) {
        self.directory = directory
        self.queue = queue
    }

    /// Call for every unit handed to the decoder (any thread). Never touches the disk on the caller's thread.
    package func append(_ unit: EncodedVideoUnit) {
        guard !fellBehind.load(ordering: .relaxed) else { return }
        guard pending.add(1, ordering: .relaxed).newValue <= Self.maxPending else {
            pending.subtract(1, ordering: .relaxed)
            guard !fellBehind.exchange(true, ordering: .relaxed) else { return }
            queue.async { [self] in stop("the disk fell behind the stream") }
            return
        }
        queue.async { [self] in
            defer { pending.subtract(1, ordering: .relaxed) }
            write(unit)
        }
    }

    /// Writes everything already appended, then closes the files. Blocks: call off the main thread.
    package func finish() {
        queue.sync {
            done = true
            close()
        }
    }

    private func write(_ unit: EncodedVideoUnit) {
        guard !done else { return }
        if file == nil {
            // Start at parameter sets so the file decodes from its first byte.
            guard Self.hasParameterSets(unit) else { return }
            let url = directory.appendingPathComponent(unit.codec == .h264 ? "stream.h264" : "stream.h265")
            let timesURL = directory.appendingPathComponent("stream.times.csv")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data().write(to: url, options: .withoutOverwriting)
                try Data().write(to: timesURL, options: .withoutOverwriting)
                file = try FileHandle(forWritingTo: url)
                times = try FileHandle(forWritingTo: timesURL)
                try times?.write(contentsOf: Data("arrival_ms,bytes\n".utf8))
            } catch {
                stop(error.localizedDescription)
                return
            }
            started = unit.arrivalHostTime
            bytes = 0
            Diagnostics.shared.event("stream recording to \(url.lastPathComponent)")
        }
        guard let file else { return }
        let ms = HostClock.milliseconds(from: started, to: unit.arrivalHostTime)
        guard ms / 1000 <= Self.maxSeconds, unit.data.count <= Self.maxBytes - bytes else {
            stop(String(format: "reached the limit at %.0f s, %d MB", ms / 1000, bytes >> 20))
            return
        }
        do {
            try file.write(contentsOf: unit.data)
            try times?.write(contentsOf: Data(String(format: "%.2f,%d\n", ms, unit.data.count).utf8))
            bytes += unit.data.count
        } catch {
            stop(error.localizedDescription)
        }
    }

    /// Whether the Annex-B unit carries a VPS/SPS (HEVC 32/33, H.264 7).
    private static func hasParameterSets(_ unit: EncodedVideoUnit) -> Bool {
        unit.data.withUnsafeBytes { bytes in
            var i = 0
            while i + 3 < bytes.count {
                if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                    let header = bytes[i + 3]
                    if unit.codec == .h264 ? (header & 0x1f) == 7 : [32, 33].contains((header >> 1) & 0x3f) { return true }
                    i += 3
                } else {
                    i += 1
                }
            }
            return false
        }
    }

    private func close() {
        try? file?.close(); try? times?.close()
        file = nil; times = nil
    }

    private func stop(_ reason: String) {
        guard !done else { return }
        Diagnostics.shared.event("stream recording stopped: \(reason)")
        close()
        done = true
    }
}
