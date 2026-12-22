// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import RemotePlay

final class StreamRecorderTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    /// An H.264 SPS, which a recording must start with, and a slice.
    private let config = StreamRecorderTests.unit([0, 0, 0, 1, 0x67, 1])
    private let picture = StreamRecorderTests.unit([0, 0, 0, 1, 0x65, 2])

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test func recordsWithoutDiagnosticsAndStopsCleanly() throws {
        let recorder = StreamRecorder(directory: root)
        recorder.append(picture)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        recorder.append(config)
        recorder.append(picture)
        recorder.finish()
        recorder.append(picture)

        #expect(try Data(contentsOf: root.appendingPathComponent("stream.h264")) == config.data + picture.data)
        let timing = try String(contentsOf: root.appendingPathComponent("stream.times.csv"), encoding: .utf8)
        #expect(timing.split(separator: "\n").count == 3)
    }

    @Test func appendLeavesTheDiskToTheRecordingQueue() throws {
        let disk = DispatchQueue(label: "stream-recorder-test")
        let recorder = StreamRecorder(directory: root, queue: disk)
        disk.suspend()
        recorder.append(config)
        recorder.append(picture)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        disk.resume()
        recorder.finish()

        #expect(try Data(contentsOf: root.appendingPathComponent("stream.h264")) == config.data + picture.data)
    }

    @Test func fullBacklogEndsTheRecordingWithoutAHole() throws {
        let disk = DispatchQueue(label: "stream-recorder-test")
        let recorder = StreamRecorder(directory: root, queue: disk)
        disk.suspend()
        recorder.append(config)
        for _ in 0..<StreamRecorder.maxPending { recorder.append(picture) }
        disk.resume()
        recorder.append(picture)
        recorder.finish()

        let expected = config.data + (1..<StreamRecorder.maxPending).reduce(Data()) { data, _ in data + picture.data }
        #expect(try Data(contentsOf: root.appendingPathComponent("stream.h264")) == expected)
    }

    private static func unit(_ bytes: [UInt8]) -> EncodedVideoUnit {
        EncodedVideoUnit(data: Data(bytes), codec: .h264, framesLost: 0, recovered: false, arrivalHostTime: HostClock.now())
    }
}
