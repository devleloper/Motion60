// SPDX-License-Identifier: AGPL-3.0-only
// App-wide state for the UI: persisted stream and controller settings, discovery results, displays, connect/wake flow.
import AppKit
import Combine
import Controllers
import Presentation
import RemotePlay

/// A failure the user has to read and dismiss, presented by the console list through `AppModel.errorAlert`.
/// In-stream problems use the stream's notices, form mistakes stay in their sheet, and a failed log export
/// is reported next to its save panel, which can be open while the main window is closed.
struct UserAlert: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    /// The active profile's stream settings. A stream takes them at connect; the ones that can change
    /// mid-stream reach it through `StreamCoordinator.applyLive`.
    @Published var settings: StreamSettings {
        didSet {
            guard settings != oldValue else { return }
            saved.remember(settings, for: activeProfile)
            store.save(saved)
            coordinator.applyLive(settings)
        }
    }
    @Published var inputSettings: InputSettings {
        didSet {
            guard inputSettings != oldValue else { return }
            saved.input = inputSettings
            store.save(saved)
            input.update(inputSettings)
        }
    }
    @Published private(set) var discovered: [DiscoveredConsole] = []
    @Published private(set) var isDiscovering = false
    @Published private(set) var displays: [DisplayInfo] = []
    /// Wake / wait-for-boot progress shown in the console list.
    @Published private(set) var busyMessage: String?
    @Published var errorAlert: UserAlert?
    @Published private(set) var profileSelection: ConnectionProfile
    @Published private(set) var activeProfile: ConnectionProfile = .wifi
    /// How this Mac reaches the console, refreshed with the connection profile: finding it takes
    /// configd and Wi-Fi IPC, too slow for every Settings render.
    @Published private(set) var localConnectionName = "Unknown"

    let consoles = ConsoleStore.shared
    let input: InputManager
    let psn = PSNAccountStore()
    let coordinator: StreamCoordinator
    private let store = SettingsStore()
    /// What `store` holds: `settings` and `inputSettings` are written into it as they change.
    /// Published because the console list shows "Restore Last Settings" from `hasLastSettings`.
    @Published private var saved: SavedSettings
    private var busyGeneration = 0
    private var screenObserver: NSObjectProtocol?
    private var coordinatorChanges: AnyCancellable?

    private init() {
        let saved = store.load()
        self.saved = saved
        inputSettings = saved.input
        input = InputManager(settings: saved.input)
        profileSelection = saved.selection
        let detected = ConsoleStore.shared.consoles.first.map {
            ConnectionProfile.detected(route: SystemReport.consoleLink(host: $0.host))
        } ?? .wifi
        let profile = saved.selection == .automatic ? detected : saved.selection
        activeProfile = profile
        settings = saved.settings(for: profile, preserving: saved.inUse)
        coordinator = StreamCoordinator(input: input)
        coordinator.onOverlayToggled = { [weak self] visible in self?.settings.showOverlay = visible }
        coordinator.onEnded = { [weak self] alert in
            if let alert { self?.errorAlert = alert }
            self?.refreshConnectionProfile()
        }
        // Menu commands and Settings read these through this model. The rest of the coordinator, such as
        // the once-a-second motion history, is observed only by the views that show it.
        coordinatorChanges = Publishers.Merge3(
            coordinator.$phase.removeDuplicates().map { _ in },
            coordinator.$isRecording.removeDuplicates().map { _ in },
            coordinator.$microphoneRequested.removeDuplicates().map { _ in }
        )
        .sink { [weak self] in self?.objectWillChange.send() }
        refreshDisplays()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisplays() }
        }
    }

    func appDidLaunch() {
        input.start()
        Task { await discover() }
        Task { await sealPlaintextPairingKeys() }
    }

    /// Pairing keys saved unencrypted by an earlier version are sealed at launch, not only when that
    /// console is next used.
    private func sealPlaintextPairingKeys() async {
        let store = consoles
        let sealed = await BridgeInterop.run { store.sealPlaintextKeys() }
        guard !sealed else { return }
        errorAlert = .init(
            title: "Pairing keys aren't encrypted",
            message: "Keys saved by an earlier version couldn't be sealed with this Mac's Secure Enclave and are still stored unencrypted. \(AppIdentity.displayName) tries again at the next launch.")
    }

    /// Cmd+Q while streaming: stop the session cleanly (so the PS5 sees a disconnect) before exiting.
    func appShouldTerminate() -> NSApplication.TerminateReply {
        guard coordinator.isActive else { return .terminateNow }
        var replied = false
        let reply = {
            guard !replied else { return }
            replied = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        let timeout: TimeInterval = coordinator.hasPendingRecordings ? 10 : 3
        coordinator.stop { reply() }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { reply() }
        return .terminateLater
    }

    func appWillTerminate() {
        input.stop()
    }

    /// The logs folder in Finder (per-stream traces from Diagnostics).
    func revealLogs() {
        let logs = LogFolders.root
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        if let latest = coordinator.traceDirectory, FileManager.default.fileExists(atPath: latest.path) {
            NSWorkspace.shared.activateFileViewerSelecting([latest])
        } else {
            NSWorkspace.shared.open(logs)
        }
    }

    func revealRecordings() {
        let folder = VideoRecording.root
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    /// The redacted log export, describing this Mac and the settings as they are now.
    func makeLogExporter() -> LogExporter {
        LogExporter(
            systemReport: SystemReport.make(
                settings: settings, input: inputSettings, controller: input.controllerName, controllerFeedback: input.feedbackSummary),
            context: RedactionContext.current(
                consoles: consoles.consoles, psnOnlineID: psn.onlineID, psnAccountID: consoles.psnAccountIDBase64)
        )
    }

    func refreshDisplays() {
        displays = DisplayCatalog.displays()
    }

    func selectProfile(_ selection: ConnectionProfile) {
        profileSelection = selection
        saved.selection = selection
        activate(selection == .automatic ? recommendedProfile : selection)
    }

    /// Keeps the settings in use under the profile they belong to, then switches to `profile`'s.
    private func activate(_ profile: ConnectionProfile) {
        saved.remember(settings, for: activeProfile)
        store.save(saved)
        activeProfile = profile
        settings = saved.settings(for: profile, preserving: settings)
    }

    var localConsoleRoute: ConsoleRoute {
        guard let console = consoles.consoles.first, let found = match(console) else { return .unknown }
        return SystemReport.consoleLink(host: found.address)
    }

    var recommendedProfile: ConnectionProfile {
        guard let console = consoles.consoles.first else { return .wifi }
        let host = match(console)?.address ?? console.host
        return .detected(route: SystemReport.consoleLink(host: host))
    }

    /// The Settings label for a console route.
    static func connectionName(route: ConsoleRoute) -> String {
        switch route {
        case .directCable: "Direct Ethernet connection"
        case .ethernet: "Ethernet"
        case let .wifi(band, _): band.map { "Wi-Fi · \($0)" } ?? "Wi-Fi"
        case .other, .routed, .unknown: "Unknown"
        }
    }

    func refreshConnectionProfile() {
        let name = Self.connectionName(route: localConsoleRoute)
        if name != localConnectionName { localConnectionName = name }
        guard profileSelection == .automatic, !coordinator.isActive else { return }
        let detected = recommendedProfile
        guard detected != activeProfile else { return }
        activate(detected)
    }

    func restoreProfileDefaults() {
        refreshConnectionProfile()
        settings = activeProfile.defaults(preserving: settings)
    }

    func hasLastSettings(_ console: PairedConsole) -> Bool { saved.lastUsed[console.id] != nil }

    func useLastSettings(_ console: PairedConsole) {
        guard let last = saved.lastSettings(for: console.id, preserving: settings) else { return }
        selectProfile(.custom)
        settings = last
    }

    func removeConsole(_ console: PairedConsole) {
        consoles.remove(console.id)
        saved.lastUsed[console.id] = nil
        store.save(saved)
    }

    /// The settings a stream from `console` starts with, kept for "Restore Last Settings".
    private func rememberLastSettings(_ console: PairedConsole) {
        saved.lastUsed[console.id] = SettingsStore.sanitized(settings)
        store.save(saved)
    }

    func connectOverInternet(_ console: PairedConsole, deviceID: String) {
        guard !coordinator.isActive else { return }
        guard let credentials = credentials(for: console) else { return }
        guard let deviceIDBytes = Self.deviceIDBytes(hex: deviceID) else {
            errorAlert = .init(title: "Choose a PS5", message: "Refresh the console list and choose your PS5 again.")
            return
        }
        var console = console
        console.psnDeviceID = deviceID
        if profileSelection == .automatic { activate(.internet) }
        consoles.update(console)
        rememberLastSettings(console)
        let account = psn
        coordinator.start(console, credentials: credentials, settings: effectiveSettings) {
            InternetConnection(accessToken: try await account.accessToken(for: credentials.accountID), deviceID: deviceIDBytes)
        }
    }

    /// The 32-byte PSN device id from its 64-digit hex form; nil for anything else.
    private static func deviceIDBytes(hex: String) -> Data? {
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    /// Name of the display the stream will use, for the console list footer.
    var targetDisplayLabel: String {
        if let id = effectiveSettings.targetDisplayID, let display = displays.first(where: { $0.id == id }) { return display.label }
        return "This window's screen"
    }

    // MARK: Discovery

    func discover() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        defer { isDiscovering = false }
        discovered = await ConsoleDiscovery.discover(timeout: 2)
        adoptDiscoveredAddresses()
        refreshConnectionProfile()
    }

    /// The PS5's DHCP address can change; follow it when the console's id matches a paired one.
    private func adoptDiscoveredAddresses() {
        for console in consoles.consoles {
            guard let found = match(console), found.address != console.host else { continue }
            var updated = console
            updated.host = found.address
            consoles.update(updated)
        }
    }

    func match(_ console: PairedConsole) -> DiscoveredConsole? {
        discovered.first { $0.id.caseInsensitiveCompare(console.id) == .orderedSame }
            ?? discovered.first { $0.address == console.host }
    }

    var unpairedDiscovered: [DiscoveredConsole] {
        discovered.filter { found in
            found.isPS5 && !consoles.consoles.contains { match($0)?.id == found.id }
        }
    }

    // MARK: Wake / connect

    func cancelPendingConnection() { busyGeneration += 1; busyMessage = nil }

    func wake(_ console: PairedConsole) async {
        guard busyMessage == nil, !coordinator.isActive else { return }
        busyGeneration += 1
        let attempt = busyGeneration
        guard let credentials = credentials(for: console) else { return }
        busyMessage = "Waking \(console.nickname)…"
        defer { if attempt == busyGeneration { busyMessage = nil } }
        let awake = await ConsoleDiscovery.wake(host: console.host, credentials: credentials)
        guard attempt == busyGeneration else { return }
        if !awake {
            errorAlert = .init(
                title: "Couldn't wake \(console.nickname)",
                message:
                    "The PS5 didn't answer at \(console.host). Check that it's in rest mode with \"Stay connected to the internet\" and \"Enable turning on PS5 from network\" on."
            )
        }
    }

    func connect(_ console: PairedConsole) async {
        guard !coordinator.isActive, busyMessage == nil else { return }
        busyGeneration += 1
        let attempt = busyGeneration
        guard let credentials = credentials(for: console) else { return }
        busyMessage = "Checking \(console.nickname)…"
        defer { if attempt == busyGeneration { busyMessage = nil } }
        let foundConsoles = await ConsoleDiscovery.discover(timeout: 2)
        guard attempt == busyGeneration else { return }
        discovered = foundConsoles
        adoptDiscoveredAddresses()
        var console = console
        console.host = match(console)?.address ?? console.host
        if profileSelection == .automatic {
            let detected = ConnectionProfile.detected(route: SystemReport.consoleLink(host: console.host))
            if detected != activeProfile { activate(detected) }
        }

        let standby = match(console)?.standby
        if standby != false {
            busyMessage = "Waking \(console.nickname)…"
            let sent = await ConsoleDiscovery.wake(host: console.host, credentials: credentials)
            guard attempt == busyGeneration else { return }
            guard sent else {
                errorAlert = .init(title: "Couldn't wake \(console.nickname)", message: "The wake request couldn't be sent to \(console.host). Check the network connection and try again.")
                return
            }
        }
        if standby == true {
            guard await waitUntilAwake(console, attempt: attempt) else {
                guard attempt == busyGeneration else { return }
                errorAlert = .init(title: "\(console.nickname) didn't wake up", message: "On the PS5, enable Stay Connected to the Internet and Enable Turning On PS5 from Network under Settings > System > Power Saving > Features Available in Rest Mode.")
                return
            }
        }
        guard attempt == busyGeneration else { return }
        console.host = match(console)?.address ?? console.host

        consoles.update(console)
        rememberLastSettings(console)
        coordinator.start(console, credentials: credentials, settings: effectiveSettings)
    }

    /// Settings with a stale target display (TV unplugged) mapped to "this window's display".
    var effectiveSettings: StreamSettings {
        var result = settings
        result.targetDisplayID = SettingsStore.resolvedDisplayID(settings.targetDisplayID, available: displays.map(\.id))
        return result
    }

    private func waitUntilAwake(_ console: PairedConsole, attempt: Int) async -> Bool {
        for poll in 1...15 {
            guard attempt == busyGeneration else { return false }
            busyMessage = "Waiting for \(console.nickname) to power on… (\(poll * 2) s)"
            let foundConsoles = await ConsoleDiscovery.discover(timeout: 2)
            guard attempt == busyGeneration else { return false }
            discovered = foundConsoles
            if let found = match(console), !found.standby { return true }
        }
        return false
    }

    /// The console's pairing keys, or nil after telling the user why there are none.
    private func credentials(for console: PairedConsole) -> ConsoleCredentials? {
        do {
            return try consoles.credentials(for: console.id)
        } catch {
            switch error {
            case .missing:
                errorAlert = .init(
                    title: "Pairing data missing", message: "The keys for \(console.nickname) are missing on this Mac. Remove the console and pair it again.")
            case .sealedOnAnotherMac:
                errorAlert = .init(
                    title: "Pair \(console.nickname) again",
                    message: "The keys for \(console.nickname) were saved on another Mac or restored from a backup, and only the Mac that saved them can read them. Remove the console and pair it again.")
            }
            return nil
        }
    }
}
