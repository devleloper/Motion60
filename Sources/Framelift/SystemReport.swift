// SPDX-License-Identifier: AGPL-3.0-only
// Plain-text system report (app, macOS, Mac, displays, network, controller, settings) for events.log and exports.
import AppKit
import Controllers
import CoreAudio
import CoreGraphics
import Darwin
import Foundation
import CoreWLAN
import Presentation
import RemotePlay
import SystemConfiguration

enum SystemReport {
    /// Main thread (NSScreen). The stream target is the chosen display, else the main window's screen.
    @MainActor
    static func make(settings: StreamSettings, input: InputSettings, controller: String?, controllerFeedback: String) -> String {
        let target =
            SettingsStore.resolvedDisplayID(settings.targetDisplayID, available: DisplayCatalog.displays().map(\.id))
            ?? (NSApp.mainWindow?.screen ?? NSScreen.main).flatMap(DisplayCatalog.displayID(of:))
        var lines = ["==== \(AppIdentity.displayName) system report ===="]
        lines += environmentLines()
        lines.append("Displays:")
        lines += NSScreen.screens.map { "  " + displayLine($0, target: target) }
        lines.append("Mac internet: \(primaryInterface())")
        lines.append("Controller: \(controller ?? "none")")
        lines.append("Controller feedback: \(controllerFeedback) (setting: \(input.feedback.title))")
        lines.append("Settings:")
        lines += settingsLines(settings, input: input, debugLogs: DebugLogs.stored()).map { "  " + $0 }
        lines.append("==== end of system report ====")
        return lines.joined(separator: "\n") + "\n"
    }

    static func environmentLines() -> [String] {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        let app = version.map { "\($0) (\(build ?? "?"))" } ?? "development build (no bundle version)"
        let process = ProcessInfo.processInfo
        return [
            "App: \(AppIdentity.displayName) \(app)",
            "macOS: \(process.operatingSystemVersionString)",
            "Mac model: \(sysctlString("hw.model") ?? "unknown")",
            "Chip: \(sysctlString("machdep.cpu.brand_string") ?? "unknown")",
            String(format: "Memory: %.0f GB", Double(process.physicalMemory) / 1_073_741_824),
            "Thermal state: \(process.thermalState.label)",
            "Low Power Mode: \(process.isLowPowerModeEnabled ? "on" : "off")",
        ]
    }

    /// Every user-facing setting; none of them is secret.
    static func settingsLines(_ s: StreamSettings, input: InputSettings, debugLogs: Bool) -> [String] {
        [
            "stream \(s.width)x\(s.height)@\(s.streamFPS) bitrate=\(s.bitrateKbps)kbps codec=\(s.codec.label)",
            "display target=\(s.targetDisplayID.map(String.init) ?? "window's screen") fullscreen=\(s.fullscreen)",
            "frame generation enabled=\(s.generateFrames) interpolator=\(s.interpolator.rawValue) subtitles=\(s.protectSubtitles) sceneCutFallback=\(s.sceneCutFallback) buffers=\(s.displayBuffering.drawableCount)",
            "protection reticleInput=\(s.reticleInputProtection) hudRegions=\(s.hudRegions.count)",
            "output \(s.outputResolution.label) upscaler=\(s.upscaler.rawValue) sharpness=\(s.sharpness) colour=\(s.colourMode.rawValue) lockSixtyHz=\(s.lockSixtyHz)",
            "audioOffset=\(s.audioOffsetMs)ms touchpad=\(input.touchpad.rawValue) mapping=\(input.mapping.enabled) overlay=\(s.showOverlay) debugLogs=\(debugLogs)",
        ]
    }

    @MainActor
    static func displayLine(_ screen: NSScreen, target: UInt32?) -> String {
        guard let id = DisplayCatalog.displayID(of: screen) else { return screen.localizedName }
        var size = "\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id)) px"
        if let mode = CGDisplayCopyDisplayMode(id) { size = "\(mode.pixelWidth)x\(mode.pixelHeight) px (\(mode.width)x\(mode.height) pt)" }
        let kind = CGDisplayIsBuiltin(id) != 0 ? "built-in" : "external"
        let marker = id == target ? " [stream target]" : ""
        return "\(screen.localizedName) id=\(id) \(kind) \(size) refresh \(RefreshCapability.of(screen).summary)\(marker)"
    }

    /// How this Mac reaches the console: the local interface whose IPv4 subnet holds `host`.
    static func consoleLink(host: String) -> ConsoleRoute {
        var target = in_addr()
        guard inet_pton(AF_INET, host, &target) == 1 else { return .unknown }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return .unknown }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = entry.pointee
            guard ifa.ifa_flags & UInt32(IFF_UP) != 0, let addr = ifa.ifa_addr, let mask = ifa.ifa_netmask,
                addr.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            guard netmask != 0, ip & netmask == target.s_addr & netmask else { continue }
            let bsd = String(cString: ifa.ifa_name)
            if bsd.hasPrefix("bridge") { return .directCable(interface: bsd) }
            return route(through: bsd)
        }
        return .routed(via: primaryInterface())
    }

    private static func networkInterface(bsdName: String) -> SCNetworkInterface? {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return all.first { SCNetworkInterfaceGetBSDName($0) as String? == bsdName }
    }

    private static func route(through bsd: String) -> ConsoleRoute {
        guard let interface = networkInterface(bsdName: bsd) else { return .other(kind: nil, interface: bsd) }
        switch kind(of: interface) {
        case "Wi-Fi":
            let band: String? =
                switch CWWiFiClient.shared().interface(withName: bsd)?.wlanChannel()?.channelBand {
                case .band2GHz: "2.4 GHz"
                case .band5GHz: "5 GHz"
                case .band6GHz: "6 GHz"
                default: nil
                }
            return .wifi(band: band, interface: bsd)
        case "Ethernet": return .ethernet(interface: bsd)
        case let kind: return .other(kind: kind, interface: bsd)
        }
    }

    /// "Wi-Fi", "Ethernet", else SystemConfiguration's interface type.
    private static func kind(of interface: SCNetworkInterface) -> String {
        let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
        if type == kSCNetworkInterfaceTypeIEEE80211 as String { return "Wi-Fi" }
        if type == kSCNetworkInterfaceTypeEthernet as String { return "Ethernet" }
        return type ?? "unknown"
    }

    /// Kind of the interface carrying the default IPv4 route ("Wi-Fi (en0)"). Never the SSID or BSSID.
    static func primaryInterface() -> String {
        guard let store = SCDynamicStoreCreate(nil, "Framelift" as CFString, nil, nil),
            let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
            let bsd = global["PrimaryInterface"] as? String
        else { return "no default route" }
        guard let interface = networkInterface(bsdName: bsd) else { return bsd }
        let kind = kind(of: interface)
        let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? ?? kind
        return name == kind ? "\(kind) (\(bsd))" : "\(kind): \(name) (\(bsd))"
    }

    static func defaultAudioOutputName() -> String? {
        var name: Unmanaged<CFString>?
        guard let device = defaultAudioOutput(), read(kAudioObjectPropertyName, of: device, into: &name), let name else { return nil }
        return name.takeRetainedValue() as String
    }

    /// How the default output is connected, without its name.
    static func defaultAudioOutputKind() -> String {
        var transport: UInt32 = 0
        guard let device = defaultAudioOutput(), read(kAudioDevicePropertyTransportType, of: device, into: &transport) else { return "unknown" }
        return switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
        case kAudioDeviceTransportTypeHDMI: "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: "DisplayPort"
        case kAudioDeviceTransportTypeUSB: "USB"
        case kAudioDeviceTransportTypeAirPlay: "AirPlay"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: "virtual"
        default: "other"
        }
    }

    private static func defaultAudioOutput() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        return read(kAudioHardwarePropertyDefaultOutputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &device) ? device : nil
    }

    private static func read<Value>(_ property: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout Value) -> Bool {
        var size = UInt32(MemoryLayout<Value>.size)
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) } == noErr
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}
