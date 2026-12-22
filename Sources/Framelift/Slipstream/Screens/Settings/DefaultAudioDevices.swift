// SPDX-License-Identifier: AGPL-3.0-only
// The Mac's sound output and input as chosen in macOS, and the output's volume. The stream's own audio isn't touched.
import AudioToolbox
import CoreAudio
import SwiftUI

/// Followed only between `start` and `stop`, while something shows it.
@MainActor
final class DefaultAudioDevices: ObservableObject {
    @Published private(set) var output: String?
    @Published private(set) var input: String?
    /// 0…1, or nil when the output has no volume control.
    @Published private(set) var volume: Double?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var deviceListeners: [AudioPropertyListener] = []
    private var volumeListener: AudioPropertyListener?

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let defaultOutput = address(kAudioHardwarePropertyDefaultOutputDevice)
    private static let defaultInput = address(kAudioHardwarePropertyDefaultInputDevice)
    /// The volume macOS itself shows, whatever channels the device has.
    private static let mainVolume = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)

    func start() {
        guard deviceListeners.isEmpty else { return }
        deviceListeners = [Self.defaultOutput, Self.defaultInput].compactMap { address in
            AudioPropertyListener(Self.system, address) { [weak self] in self?.refresh() }
        }
        refresh()
    }

    func stop() {
        deviceListeners = []
        volumeListener = nil
    }

    func setVolume(_ value: Double) {
        var address = Self.mainVolume
        var scalar = Float32(min(1, max(0, value)))
        guard AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr else { return }
        volume = Double(scalar)
    }

    private func refresh() {
        let current = Self.device(Self.defaultOutput) ?? AudioObjectID(kAudioObjectUnknown)
        if current != device || volumeListener == nil {
            device = current
            volumeListener = AudioPropertyListener(current, Self.mainVolume) { [weak self] in self?.readVolume() }
        }
        output = Self.name(device)
        input = Self.device(Self.defaultInput).flatMap(Self.name)
        readVolume()
    }

    private func readVolume() {
        var address = Self.mainVolume
        var settable = DarwinBoolean(false), scalar = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue,
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &scalar) == noErr
        else { volume = nil; return }
        volume = Double(scalar)
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func device(_ address: AudioObjectPropertyAddress) -> AudioObjectID? {
        var address = address, device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func name(_ device: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
}

/// Follows one CoreAudio property on the main thread for as long as it exists. A plain C callback, because a Swift block
/// becomes a new one for every call and CoreAudio then never finds the one to remove.
@MainActor
final class AudioPropertyListener {
    /// By the number CoreAudio passes back. A change reported before a removal finds nothing here.
    private static var active: [Int: @MainActor () -> Void] = [:]
    private static var lastID = 0

    private let object: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let id: Int

    /// CoreAudio's own thread calls it.
    nonisolated private static let callback: AudioObjectPropertyListenerProc = { _, _, _, data in
        let id = Int(bitPattern: data)
        DispatchQueue.main.async { MainActor.assumeIsolated { AudioPropertyListener.active[id]?() } }
        return noErr
    }

    /// nil when the object doesn't have the property.
    init?(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, changed: @escaping @MainActor () -> Void) {
        Self.lastID += 1
        (self.object, self.address, id) = (object, address, Self.lastID)
        var address = address
        guard AudioObjectAddPropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: id)) == noErr else { return nil }
        Self.active[id] = changed
    }

    isolated deinit {
        // Also reached when `init` failed; then there is nothing to remove.
        guard Self.active.removeValue(forKey: id) != nil else { return }
        var address = address
        AudioObjectRemovePropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: id))
    }
}
