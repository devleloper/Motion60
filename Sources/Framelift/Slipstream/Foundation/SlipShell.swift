// SPDX-License-Identifier: AGPL-3.0-only
// The main window's frame: which screen is open, the sidebar and the page title.
import SwiftUI

enum MainScreen: String, CaseIterable, Identifiable {
    case home, graphics, performance, controller, profile, settings
    var id: String { rawValue }

    var icon: SlipIcon {
        switch self {
        case .home: .home
        case .graphics: .graphics
        case .performance: .performance
        case .controller: .controller
        case .profile: .profile
        case .settings: .settings
        }
    }

    var title: String {
        switch self {
        case .home: L("Home")
        case .graphics: L("Graphics")
        case .performance: L("Performance")
        case .controller: L("Controller")
        case .profile: L("PS profile")
        case .settings: L("Settings")
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .home: "1"
        case .graphics: "2"
        case .performance: "3"
        case .controller: "4"
        case .profile: "5"
        case .settings: ","
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, streaming, display, network, audio, diagnostics, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("General")
        case .streaming: L("Streaming")
        case .display: L("Display")
        case .network: L("Network")
        case .audio: L("Audio")
        case .diagnostics: L("Diagnostics")
        case .about: L("About")
        }
    }
}

/// Where pairing starts and for which address.
struct PairingRequest: Equatable {
    var host: String = ""
    /// False when a console is added or paired again: the flow ends after the code.
    var fullSetup = false
    /// Opened by itself on the first launch, not from Settings.
    var isFirstLaunch = false
}

/// The main window's navigation, held outside the views so menu commands can drive it.
@MainActor
final class AppNavigation: ObservableObject {
    static let setupDoneKey = "slipstream.setupDone.v1"

    @Published var screen: MainScreen = .home {
        // Asking for a screen, even the open one, leaves the page over Settings.
        didSet { if aboutPage != nil { aboutPage = nil } }
    }
    @Published var settingsSection: SettingsSection = .general
    /// What About opened in place of the whole of Settings.
    @Published var aboutPage: AboutPage?
    /// The setup flow covers the whole window while set.
    @Published var pairing: PairingRequest?
    /// "Optimize for Mac" covers the whole window while true.
    @Published var optimizing = false
    @Published var showsConsoles = false
    /// "Connect your controller" covers the whole window while true.
    @Published var pairingController = false
    /// The part the Controller screen shows, so Settings can open one directly.
    @Published var controllerSection: ControllerSection = .vibration

    /// A flow covers the screens.
    var covered: Bool { pairing != nil || optimizing || pairingController }

    /// Opens the screen before (-1) or after (1) the open one, in the sidebar's order; false when there is none.
    func step(_ step: Int) -> Bool {
        let all = MainScreen.allCases
        guard !covered, let index = all.firstIndex(of: screen), all.indices.contains(index + step) else { return false }
        screen = all[index + step]
        return true
    }

    func open(_ section: SettingsSection) {
        settingsSection = section
        screen = .settings
    }

    /// The first launch without a paired console starts the setup.
    func beginSetupIfNeeded(hasConsoles: Bool, defaults: UserDefaults = .standard) {
        guard !hasConsoles, !defaults.bool(forKey: Self.setupDoneKey) else { return }
        pairing = PairingRequest(fullSetup: true, isFirstLaunch: true)
    }

    func finishSetup(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: Self.setupDoneKey)
        pairing = nil
        screen = .home
    }
}

/// The sidebar: the brand, the screens, and the display the game opens on. A narrow window shows only its icons.
struct Sidebar: View {
    @Environment(\.pixelLength) private var pixel
    @Binding var screen: MainScreen
    let compact: Bool
    /// The output display's own name.
    let display: String
    let openDisplay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand
            VStack(spacing: 6) {
                ForEach(MainScreen.allCases) { target in
                    SidebarItem(target: target, selected: screen == target, compact: compact) { screen = target }
                }
            }
            .padding(.horizontal, 12)
            Spacer(minLength: 12)
            SidebarDisplayButton(name: display, compact: compact, action: openDisplay)
                .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(width: compact ? Slip.Size.iconRail : Slip.Size.sidebar, alignment: .leading)
        .frame(maxHeight: .infinity)
        // Attached to the window's edge, over its whole height.
        .background { SlipSidebarGlass() }
        .overlay(alignment: .trailing) { Rectangle().fill(Slip.Palette.line.opacity(0.7)).frame(width: pixel).accessibilityHidden(true) }
        .environment(\.padRole, .navigation)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Navigation"))
    }

    /// Below the window's own buttons.
    @ViewBuilder private var brand: some View {
        if compact {
            SlipIconView(.brand, size: 30).foregroundStyle(Slip.Palette.light)
                .frame(maxWidth: .infinity).padding(.top, 64).padding(.bottom, 26.5)
        } else {
            SlipBrand().padding(.leading, 24).padding(.top, 60).frame(height: 134.5, alignment: .top)
        }
    }
}

/// A screen beside the sidebar, in the main window and over a running game.
struct SidebarLayout<Screen: View>: View {
    @Binding var screen: MainScreen
    let display: String
    let openDisplay: () -> Void
    @ViewBuilder let content: Screen

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                Sidebar(screen: $screen, compact: proxy.size.width < Slip.Size.compactBelow, display: display, openDisplay: openDisplay)
                // The page behind it is the window's, or the glass over a game.
                ZStack { content }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct SidebarItem: View {
    let target: MainScreen
    let selected: Bool
    let compact: Bool
    let action: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Slip.Radius.control, style: .continuous) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SlipIconView(target.icon, size: 19).foregroundStyle(selected ? Slip.Palette.sky : Slip.Palette.sub)
                if !compact {
                    Text(target.title).slipText(14, selected ? .semibold : .medium, selected ? Slip.Palette.white : Slip.Palette.sub)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.leading, compact ? 0 : 14)
            .frame(maxWidth: .infinity, minHeight: 39, maxHeight: 39)
            .modifier(SlipSelection(selected: selected, shape: shape))
        }
        .buttonStyle(SlipPlainButtonStyle())
        .focusEffectDisabled()
        .help(target.title)
        .accessibilityLabel(target.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The display the game opens on, in line with the screens above it. It leads to Settings › Display.
private struct SidebarDisplayButton: View {
    let name: String
    let compact: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SlipIconView(.display, size: 19).foregroundStyle(Slip.Palette.sub)
                if !compact {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).slipText(14, .medium).truncationMode(.middle)
                        Text(L("Output display")).slipText(13, .medium, Slip.Palette.muted)
                    }
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    SlipIconView(.next, size: 12).foregroundStyle(Slip.Palette.muted)
                }
            }
            .padding(.leading, compact ? 0 : 14).padding(.trailing, compact ? 0 : 12)
            .frame(maxWidth: .infinity, minHeight: compact ? 39 : 54, maxHeight: compact ? 39 : 54)
        }
        .buttonStyle(SlipPlainButtonStyle())
        .focusEffectDisabled()
        .help(name + "\n" + L("Choose the display for the game"))
        .accessibilityLabel(L("Output display"))
        .accessibilityValue(name)
        .accessibilityHint(L("Opens display settings"))
    }
}

/// A screen's title (26 pt, 44 pt inset) with an optional line under it and a caption on the right. The content
/// starts 101 pt from the top, or 77 pt in a low window.
struct SlipPage<Accessory: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            let low = proxy.size.height < 620
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    Text(title).slipText(26, .semibold).lineLimit(1).accessibilityAddTraits(.isHeader)
                        .frame(height: 31)
                        // In the gap above the content, which stays where it is.
                        .overlay(alignment: .bottomLeading) {
                            if let subtitle {
                                Text(subtitle).slipText(15, .regular, Slip.Palette.sub).lineLimit(1).fixedSize()
                                    .frame(height: 17).offset(y: low ? 19 : 26)
                            }
                        }
                    Spacer(minLength: 0)
                    accessory
                }
                .frame(height: 31)
                .padding(.top, low ? 28 : 44).padding(.bottom, low ? 18 : 26)
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 44)
        }
    }
}
