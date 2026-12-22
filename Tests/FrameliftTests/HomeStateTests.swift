// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import Foundation
import Testing
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

/// `.serialized`: the wording depends on the language, which is one for the whole process.
@Suite(.serialized)
struct HomeStateTests {
    private static let failure = UserAlert(title: "Connection failed", message: "The PS5 is unreachable. (error 9)")

    init() { Localizer.current = .english }

    private func state(console: Bool = true, standby: Bool? = nil, searching: Bool = false, searchedOnce: Bool = true, busy: String? = nil,
                       phase: StreamLifecycle.Phase = .idle, shown: Bool = false, alert: UserAlert? = nil) -> HomeState {
        HomeState(.init(hasConsole: console, standby: standby, searching: searching, searchedOnce: searchedOnce, busyMessage: busy,
                        phase: phase, streamShown: shown, alert: alert))
    }

    @Test func anIdleConsole() {
        #expect(state(standby: false) == .ready)
        #expect(state(standby: true) == .rest)
        #expect(state(searching: true, searchedOnce: false) == .searching)
        #expect(state(searching: true) == .offline)
        #expect(state() == .offline)
        #expect(state(searchedOnce: false) == .offline)
        #expect(state(console: false) == .empty)
        #expect(state(console: false, searching: true, searchedOnce: false) == .empty)
    }

    @Test func startingAndRunning() {
        #expect(state(standby: true, busy: "Waking Den…") == .preparing("Waking Den…"))
        #expect(state(phase: .connecting("a")) == .connecting("a"))
        #expect(state(phase: .connecting("a"), shown: true) == .reconnecting("a"))
        #expect(state(phase: .streaming, shown: true) == .playing)
        #expect(state(phase: .stopping, shown: true) == .stopping)
    }

    /// What is happening now outranks an older failure, and a failure outranks what the search found.
    @Test func precedence() {
        #expect(state(standby: false, alert: Self.failure) == .failed(Self.failure))
        #expect(state(standby: false, busy: "Checking Den…", alert: Self.failure) == .preparing("Checking Den…"))
        #expect(state(standby: false, phase: .streaming, alert: Self.failure) == .playing)
        #expect(state(standby: false, busy: "Checking Den…", phase: .stopping) == .stopping)
        var notice = Self.failure
        notice.kind = .notice
        #expect(state(standby: false, alert: notice) == .ready)
    }

    @Test(arguments: [
        (HomeState.empty, HomeState.Action.addConsole, HomeState.SecondaryAction?.none, PlayButtonKind.play, HomeState.Status.unknown),
        (.searching, .play, nil, .play, .unknown), (.ready, .play, nil, .play, .online), (.rest, .play, nil, .wake, .rest),
        (.offline, .play, nil, .failed, .offline), (.preparing("x"), .none, .cancel, .connecting, .busy),
        (.connecting("x"), .none, .cancel, .connecting, .busy), (.connecting("Waiting for video…"), .none, .cancel, .connected, .online),
        (.reconnecting("x"), .none, .cancel, .connecting, .busy),
        (.playing, .returnToGame, .disconnect, .resume, .online), (.stopping, .none, nil, .connecting, .busy),
        (.failed(failure), .retry, .dismissFailure, .failed, .failed),
    ])
    func controls(_ state: HomeState, action: HomeState.Action, secondary: HomeState.SecondaryAction?, button: PlayButtonKind, status: HomeState.Status) {
        #expect(state.action == action)
        #expect(state.secondaryAction == secondary)
        #expect(state.button == button)
        #expect(state.status == status)
        #expect(!state.title.isEmpty && !state.buttonTitle.isEmpty)
    }

    @Test func escapeNeverEndsAGame() {
        #expect(HomeState.SecondaryAction.cancel.answersEscape)
        #expect(HomeState.SecondaryAction.dismissFailure.answersEscape)
        #expect(!HomeState.SecondaryAction.disconnect.answersEscape)
    }

    @Test func consolesAreChosenOnlyBetweenSessions() {
        for state in [HomeState.empty, .searching, .ready, .rest, .offline, .failed(Self.failure)] { #expect(state.canChooseConsole) }
        for state in [HomeState.preparing("x"), .connecting("x"), .reconnecting("x"), .playing, .stopping] { #expect(!state.canChooseConsole) }
    }

    @Test func theModelRestsOnlyDuringASession() {
        for state in [HomeState.playing, .reconnecting("x"), .stopping] { #expect(state.isInSession) }
        for state in [HomeState.empty, .searching, .ready, .rest, .offline, .preparing("x"), .connecting("x"), .failed(Self.failure)] {
            #expect(!state.isInSession)
        }
    }

    @Test func onlyWhatNeedsExplainingHasAMessage() {
        for state in [HomeState.searching, .ready, .rest, .playing] { #expect(state.message == nil) }
        for state in [HomeState.empty, .offline, .preparing("x"), .connecting("x"), .reconnecting("x"), .stopping, .failed(Self.failure)] {
            #expect(state.message?.isEmpty == false)
        }
    }

    @Test func wakingHasItsOwnWords() {
        let sending = HomeState.preparing("Waking Den…")
        #expect(sending.title == "Waking your PS5…")
        #expect(sending.message == "Sending a wake request")
        #expect(sending.buttonTitle == "Waking…")
        let waiting = HomeState.preparing("Waiting for Den to power on… (4 s)")
        #expect(waiting.title == "Waking your PS5…")
        #expect(waiting.message == "Waiting for Den to power on… (4 s)")
        let checking = HomeState.preparing("Checking Den…")
        #expect(checking.title == "Connecting")
        #expect(checking.buttonTitle == "Connecting")
    }

    /// The steps are recognized by the lifecycle's own messages, so a new wording there fails here.
    @Test func connectingStepsMatchTheLifecycle() {
        var lifecycle = StreamLifecycle()
        _ = lifecycle.begin(title: "Den")
        guard case .connecting(let first) = lifecycle.phase else { Issue.record("not connecting"); return }
        #expect(HomeState.connecting(first).message == "Securing your Remote Play session…")
        let attempt = lifecycle.beginAttempt()
        _ = lifecycle.connected(generation: attempt)
        guard case .connecting(let second) = lifecycle.phase else { Issue.record("not connecting"); return }
        #expect(HomeState.connecting(second).buttonTitle == "Connected")
        #expect(HomeState.connecting(second).message == nil)
        #expect(HomeState.connecting("Connecting to PlayStation…").message == "Connecting to PlayStation…")
    }

    @Test func theFailureIsTheRealOne() {
        #expect(HomeState.failed(Self.failure).title == "Connection failed")
        #expect(HomeState.failed(Self.failure).message == "The PS5 is unreachable. (error 9)")
    }

    // MARK: The values beside it

    @Test func controllerName() {
        let pad = ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense)
        #expect(HomeController(ControllerStatus(connected: pad))?.name == "DualSense")
        #expect(HomeController(ControllerStatus(connected: .init(name: "DualSense Edge Wireless Controller", kind: .dualSense)))?.name == "DualSense Edge")
        #expect(HomeController(ControllerStatus(lastConnected: pad)) == nil)
        #expect(HomeController(nil) == nil)
    }

    @Test func displayFollowsTheChoiceThenTheWindow() {
        let displays = [DisplayInfo(id: 1, name: "One", refreshHz: 60, isBuiltIn: true), DisplayInfo(id: 2, name: "Two", refreshHz: 0, isBuiltIn: false)]
        var settings = StreamSettings()
        settings.targetDisplayID = nil
        #expect(HomeDisplay.target(settings, displays: displays, windowDisplay: 1)?.name == "One")
        settings.targetDisplayID = 2
        #expect(HomeDisplay.target(settings, displays: displays, windowDisplay: 1)?.name == "Two")
        #expect(HomeDisplay.label(displays[0]) == "One")
        #expect(HomeDisplay.label(displays[1]) == "Two")
        #expect(HomeDisplay.label(nil) == "This window’s screen")
    }

    @Test func networkIsShownOnlyWhenKnown() {
        #expect(HomeNetwork(.wifi(band: "5 GHz", interface: "en0"))?.label == "5 GHz")
        #expect(HomeNetwork(.wifi(band: nil, interface: "en0"))?.label == "Wi‑Fi")
        #expect(HomeNetwork(.ethernet(interface: "en5")) == .ethernet)
        #expect(HomeNetwork(.directCable(interface: "bridge0")) == .ethernet)
        for route in [ConsoleRoute.unknown, .routed(via: "en0"), .other(kind: nil, interface: "utun3")] { #expect(HomeNetwork(route) == nil) }
    }

    @Test func anOfflineConsoleOnWiFiSuggestsWiFi() {
        var facts = HomeFacts(state: .offline, picture: .init(profile: "Auto", output: "1440p", fps: "60 FPS"), network: .wifi(band: nil))
        #expect(facts.message == "Check your Wi-Fi connection.")
        facts.network = .ethernet
        #expect(facts.message == "Check that your Mac and PS5 are on the same network.")
        facts.state = .ready
        #expect(facts.message == nil)
    }

    @Test func automaticResolutionShowsTheScreensOwn() {
        var settings = StreamSettings()
        PictureMode.auto.apply(to: &settings)
        settings.outputResolution = .automatic
        #expect(HomePicture(settings, screenPixels: CGSize(width: 2560, height: 1440)).values == ["1440p", "60 FPS"])
        #expect(HomePicture(settings, screenPixels: CGSize(width: 1920, height: 1080)).values == ["1080p", "60 FPS"])
    }

    @Test func consoleListStatus() {
        #expect(ConsolesFacts.Status(standby: false, searchedOnce: true) == .on)
        #expect(ConsolesFacts.Status(standby: true, searchedOnce: true) == .rest)
        #expect(ConsolesFacts.Status(standby: nil, searchedOnce: true) == .notFound)
        #expect(ConsolesFacts.Status(standby: nil, searchedOnce: false) == .searching)
    }

    @Test func internetConsoleIsNeverGuessed() {
        let devices = [InternetFacts.Device(id: "a", name: "Den", enabled: true), .init(id: "b", name: "Hall", enabled: false),
                       .init(id: "c", name: "Twin", enabled: true), .init(id: "d", name: "Twin", enabled: true)]
        #expect(InternetFacts.choice(current: nil, saved: "b", name: "Den", devices: devices) == "b")
        #expect(InternetFacts.choice(current: "a", saved: "b", name: "Hall", devices: devices) == "a")
        #expect(InternetFacts.choice(current: "gone", saved: nil, name: "Den", devices: devices) == "a")
        #expect(InternetFacts.choice(current: nil, saved: nil, name: "Twin", devices: devices) == nil)
        var facts = InternetFacts(console: "Den", signedIn: true, devices: devices)
        #expect(facts.canConnect("a"))
        #expect(!facts.canConnect("b") && !facts.canConnect(nil))
        facts.busy = true
        #expect(!facts.canConnect("a"))
    }
}
