// SPDX-License-Identifier: AGPL-3.0-only
// The values Home shows, apart from the app's objects, so the page can be drawn from fixtures.
import Controllers
import Presentation
import RemotePlay
import SwiftUI

struct HomeFacts: Equatable {
    var state: HomeState
    /// nil without a paired console.
    var consoleName: String?
    /// nil without a connected controller.
    var controller: HomeController?
    var picture: HomePicture
    /// nil when it isn't known how the Mac reaches the console.
    var network: HomeNetwork?
    /// The last recording or screenshot result, until it is dismissed.
    var recordingMessage: String?

    /// The line under the button. On Wi-Fi, that is the first thing to check for a console that doesn't answer.
    var message: String? {
        if case .offline = state, case .wifi = network { return L("Check your Wi-Fi connection.") }
        return state.message
    }
}

/// How the Mac reaches the console.
enum HomeNetwork: Equatable {
    /// `band` is "5 GHz" and the like, when the Mac's Wi-Fi reports one.
    case wifi(band: String?)
    case ethernet

    init?(_ route: ConsoleRoute) {
        switch route {
        case .wifi(let band, _): self = .wifi(band: band)
        case .ethernet, .directCable: self = .ethernet
        case .other, .routed, .unknown: return nil
        }
    }

    var label: String {
        switch self {
        case .wifi(let band): band ?? "Wi‑Fi"
        case .ethernet: "Ethernet"
        }
    }
}

struct HomeController: Equatable {
    var name: String
    var battery: ControllerBattery?

    init(name: String, battery: ControllerBattery? = nil) {
        self.name = name
        self.battery = battery
    }

    init?(_ status: ControllerStatus?) {
        guard let status, let connected = status.connected else { return nil }
        self.init(name: connected.shortName, battery: status.battery)
    }
}

/// The picture that is asked for. Performance shows what was measured.
struct HomePicture: Equatable {
    var profile: String
    var output: String
    var fps: String

    init(profile: String, output: String, fps: String) {
        self.profile = profile
        self.output = output
        self.fps = fps
    }

    init(_ settings: StreamSettings, screenPixels: CGSize?) {
        self.init(profile: GraphicsProfile.matching(settings).title, output: PictureLabels.output(settings, screenPixels: screenPixels),
                  fps: SlipFormat.fps(Double(PictureLabels.targetFPS(settings))))
    }

    var values: [String] { [output, fps] }
}

struct HomeActions {
    var primary: (HomeState.Action) -> Void = { _ in }
    var secondary: (HomeState.SecondaryAction) -> Void = { _ in }
    var openConsoles: () -> Void = {}
    var openController: () -> Void = {}
    var openGraphics: () -> Void = {}
    var openNetwork: () -> Void = {}
    var revealRecordings: () -> Void = {}
    var dismissRecordingMessage: () -> Void = {}
}

/// Which screen the stream will open on: the chosen display, or the one this window is on.
enum HomeDisplay {
    static func target(_ settings: StreamSettings, displays: [DisplayInfo], windowDisplay: UInt32?) -> DisplayInfo? {
        let id = settings.targetDisplayID ?? windowDisplay
        return displays.first { $0.id == id }
    }

    static func label(_ display: DisplayInfo?) -> String { display?.name ?? L("This window’s screen") }

    @MainActor static func pixels(of display: DisplayInfo?) -> CGSize? { display.flatMap { screen($0.id) }.map(pixels) }

    /// The chosen screen, or the one with this window.
    @MainActor static func screen(for id: UInt32?) -> NSScreen? { id.flatMap(screen) ?? NSApp.mainWindow?.screen ?? NSScreen.main }

    @MainActor static func pixels(of screen: NSScreen) -> CGSize { screen.convertRectToBacking(screen.frame).size }

    @MainActor private static func screen(_ id: UInt32) -> NSScreen? { NSScreen.screens.first { DisplayCatalog.displayID(of: $0) == id } }
}

/// Reports the display the window is on, and again when it moves to another one.
struct WindowDisplayReader: NSViewRepresentable {
    @Binding var display: UInt32?

    final class Probe: NSView {
        var changed: ((UInt32?) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            report()
        }

        deinit { observer.map(NotificationCenter.default.removeObserver) }

        /// Later, because SwiftUI's state can't change while it adds the view to the window.
        private func report() {
            let id = window?.screen.flatMap(DisplayCatalog.displayID(of:))
            DispatchQueue.main.async { [weak self] in self?.changed?(id) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        update(view)
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { update(view) }

    private func update(_ view: Probe) {
        view.changed = { if $0 != nil, $0 != display { display = $0 } }
    }
}
