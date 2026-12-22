// SPDX-License-Identifier: AGPL-3.0-only
// App-wide state for the UI: persisted stream and controller settings, discovery results, displays, connect/wake flow.
import AppKit
import Combine
import Controllers
import Presentation
import RemotePlay

/// A failure the user has to read and dismiss. Home shows connection failures itself; the main window shows the rest
/// as an alert.
/// In-stream problems use the stream's notices, form mistakes stay in their sheet, and a failed log export
/// is reported next to its save panel, which can be open while the main window is closed.
struct UserAlert: Identifiable, Equatable {
    enum Kind: Equatable { case connection, notice }

    let id = UUID()
    var title: String
    var message: String
    var kind = Kind.connection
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
    /// Wake and wait-for-boot progress, shown on Home.
    @Published private(set) var busyMessage: String?
    @Published var errorAlert: UserAlert?
    @Published private(set) var profileSelection: ConnectionProfile
    @Published private(set) var activeProfile: ConnectionProfile = .wifi
    /// How this Mac reaches the console, refreshed with the connection profile: finding it takes
    /// configd and Wi-Fi IPC, too slow for every Settings render.
    @Published private(set) var localConnectionName = "Unknown"
    /// A search has finished since launch, so "not found" is an answer and not a guess.
    @Published private(set) var searchedOnce = false
    /// The console Home shows; the first paired one until another is chosen.
    @Published private(set) var selectedConsoleID: String? = RememberedConsole.load()
    /// The last connection asked for, for "Try again".
    private enum Route { case local, internet(deviceID: String), wake }
    private var lastAttempt: (console: PairedConsole, route: Route)?
    /// The current stream has shown a picture, so "connecting" now means reconnecting.
    private var streamShown = false

    let consoles = ConsoleStore.shared
    let input: InputManager
    let psn = PSNAccountStore()
    let coordinator: StreamCoordinator
    /// Brings the main window forward with a screen, and a section of Settings, open. The main window sets it, for the
    /// controls in the stream's window, which is outside SwiftUI's scenes.
    var showMainWindow: ((MainScreen, SettingsSection?) -> Void)?
    private let store = SettingsStore()
    /// What `store` holds: `settings` and `inputSettings` are written into it as they change.
    /// Published because the console list shows "Restore last picture settings" from `hasLastSettings`.
    @Published private var saved: SavedSettings
    private var busyGeneration = 0
    private var screenObserver: NSObjectProtocol?
    private var coordinatorChanges: AnyCancellable?
    private var streamShownChanges: AnyCancellable?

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
        // Only the main window shows why a stream failed, so it comes back before the stream's window goes.
        coordinator.onFailing = { [weak self] in
            let isOpen = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
            if !isOpen { self?.showMainWindow?(.home, nil) }
        }
        coordinator.onEnded = { [weak self] alert in
            self?.streamShown = false
            if let alert { self?.errorAlert = alert }
            self?.refreshConnectionProfile()
        }
        // Menu commands and Settings read these through this model. The rest of the coordinator, such as
        // the once-a-second motion history, is observed only by the views that show it.
        coordinatorChanges = Publishers.Merge4(
            coordinator.$phase.removeDuplicates().map { _ in },
            coordinator.$isRecording.removeDuplicates().map { _ in },
            coordinator.$microphoneRequested.removeDuplicates().map { _ in },
            coordinator.$isMuted.removeDuplicates().map { _ in }
        )
        .sink { [weak self] in self?.objectWillChange.send() }
        streamShownChanges = coordinator.$phase.sink { [weak self] phase in
            if phase == .streaming { self?.streamShown = true }
        }
        coordinator.makeControls = { [weak self] in
            guard let self else { return NSView() }
            return StreamOverlayView.hosted(model: self)
        }
        refreshDisplays()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisplays() }
        }
    }

    func appDidLaunch() {
        input.onPadCommand = { PadFocus.post($0) }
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
            message: "Keys saved by an earlier version couldn't be sealed with this Mac's Secure Enclave and are still stored unencrypted. \(AppIdentity.displayName) tries again at the next launch.",
            kind: .notice)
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
        guard let console = currentConsole, let found = match(console) else { return .unknown }
        return SystemReport.consoleLink(host: found.address)
    }

    var recommendedProfile: ConnectionProfile {
        guard let console = currentConsole else { return .wifi }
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

    /// The settings a stream from `console` starts with, kept for "Restore last picture settings".
    private func rememberLastSettings(_ console: PairedConsole) {
        saved.lastUsed[console.id] = SettingsStore.sanitized(settings)
        store.save(saved)
    }

    func connectOverInternet(_ console: PairedConsole, deviceID: String) {
        guard !coordinator.isActive else { return }
        errorAlert = nil
        lastAttempt = (console, .internet(deviceID: deviceID))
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

    // MARK: Discovery

    func discover() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        defer { isDiscovering = false }
        discovered = await ConsoleDiscovery.discover(timeout: 2)
        searchedOnce = true
        adoptDiscoveredAddresses()
        refreshConnectionProfile()
    }

    // MARK: Home

    var currentConsole: PairedConsole? {
        consoles.consoles.first { $0.id == selectedConsoleID } ?? consoles.consoles.first
    }

    func selectConsole(_ console: PairedConsole) {
        // A failure and its "Try again" belong to the console they happened with.
        if lastAttempt?.console.id != console.id {
            lastAttempt = nil
            clearFailure()
        }
        selectedConsoleID = console.id
        RememberedConsole.save(console.id)
        refreshConnectionProfile()
    }

    func clearFailure() {
        if errorAlert?.kind == .connection { errorAlert = nil }
    }

    var homeState: HomeState {
        let console = currentConsole
        return HomeState(.init(
            hasConsole: console != nil, standby: console.flatMap { match($0)?.standby }, searching: isDiscovering,
            searchedOnce: searchedOnce, busyMessage: busyMessage, phase: coordinator.phase, streamShown: streamShown, alert: errorAlert))
    }

    /// "Try again" repeats the attempt that failed, over the same route.
    func retryConnection() {
        errorAlert = nil
        if let attempt = lastAttempt, consoles.consoles.contains(where: { $0.id == attempt.console.id }) {
            switch attempt.route {
            case .local: Task { await connect(attempt.console) }
            case .internet(let device): connectOverInternet(attempt.console, deviceID: device)
            case .wake: Task { await wake(attempt.console) }
            }
        } else if let console = currentConsole {
            Task { await connect(console) }
        }
    }

    /// Stops whatever is starting: the search and wake before a stream, or the stream itself.
    func cancelConnection() {
        cancelPendingConnection()
        coordinator.stop()
    }

    var isBusy: Bool { coordinator.isActive || busyMessage != nil }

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
        errorAlert = nil
        lastAttempt = (console, .wake)
        busyGeneration += 1
        let attempt = busyGeneration
        guard let credentials = credentials(for: console) else { return }
        busyMessage = StatusText.waking(console.nickname)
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
        errorAlert = nil
        lastAttempt = (console, .local)
        busyGeneration += 1
        let attempt = busyGeneration
        guard let credentials = credentials(for: console) else { return }
        busyMessage = StatusText.checking(console.nickname)
        defer { if attempt == busyGeneration { busyMessage = nil } }
        let foundConsoles = await ConsoleDiscovery.discover(timeout: 2)
        guard attempt == busyGeneration else { return }
        discovered = foundConsoles
        searchedOnce = true
        adoptDiscoveredAddresses()
        var console = console
        console.host = match(console)?.address ?? console.host
        if profileSelection == .automatic {
            let detected = ConnectionProfile.detected(route: SystemReport.consoleLink(host: console.host))
            if detected != activeProfile { activate(detected) }
        }

        let standby = match(console)?.standby
        if standby != false {
            busyMessage = StatusText.waking(console.nickname)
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
            busyMessage = StatusText.waitingForPower(console.nickname, seconds: poll * 2)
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
