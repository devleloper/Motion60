// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

/// What About opens in place of the whole of Settings.
enum AboutPage: String, CaseIterable { case update, credits, help }

struct AboutPane: View {
    let open: (AboutPage) -> Void

    var body: some View { AboutPaneContent(version: .current, open: open) }

    /// Present in the app bundle only, not in a development build.
    static var licenses: (() -> Void)? {
        let files = [Bundle.main.url(forResource: "LICENSE", withExtension: nil),
                     Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")].compactMap { $0 }
        return files.isEmpty ? nil : { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }
}

struct AppVersion: Equatable {
    var version: String?
    var build: String?

    /// Where README sends people for a new version.
    static let releases = URL(string: "https://github.com/devleloper/Slipstream/releases")!
    static let current = AppVersion(info: Bundle.main.infoDictionary ?? [:])

    init(info: [String: Any]) {
        version = info["CFBundleShortVersionString"] as? String
        build = info["CFBundleVersion"] as? String
    }

    var text: String {
        guard let version else { return L("Development build") }
        return [L("Version %@", version), build].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

struct AboutPaneContent: View {
    let version: AppVersion
    let open: (AboutPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SlipIconView(.brand, size: 72).foregroundStyle(Slip.Palette.light).padding(.leading, -2).padding(.top, 7)
            Text(verbatim: "Slipstream").slipText(32, .bold).frame(height: 39).padding(.top, 27).accessibilityAddTraits(.isHeader)
            Text(version.text).slipText(15, .medium, Slip.Palette.sub).textSelection(.enabled).frame(height: 17).padding(.top, 13)
            Button { open(.update) } label: { HStack(spacing: 8) { SlipIconView(.refresh, size: 17); Text(L("How to update")) } }
                .buttonStyle(SlipPrimaryButtonStyle(minWidth: 242)).focusEffectDisabled().padding(.top, 32).padding(.bottom, 40)
            SlipRows {
                SlipActionRow(title: L("Acknowledgements"), value: "") { open(.credits) }
                SlipActionRow(title: L("Help"), value: "") { open(.help) }
            }
            .slipCard()
        }
        .padding(.bottom, 32)
    }
}

/// The mark, a title and the page's text in the middle of Settings, with the button that leaves it.
struct AboutPageContent: View {
    let page: AboutPage
    let version: AppVersion
    var licenses: (() -> Void)?
    var openReleases: () -> Void = {}
    let done: () -> Void

    var body: some View {
        SlipPage(title: L("Settings")) {
            EmptyView()
        } content: {
            GeometryReader { proxy in
                switch page {
                case .update:
                    ScrollView {
                        VStack(spacing: 0) {
                            header(L("Update by hand"), low: proxy.size.height < 520)
                            Text(verbatim: "Slipstream   ·   " + (version.version ?? L("Development build")))
                                .slipText(15, .regular, Slip.Palette.sub).padding(.bottom, 10)
                            Text(L("Slipstream doesn't check for updates itself. Download a new version and replace the app; your consoles and settings stay."))
                                .slipText(15, .regular, Slip.Palette.sub).multilineTextAlignment(.center).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 480)
                            HStack(spacing: 20) {
                                Button(L("Done"), action: done).buttonStyle(SlipSecondaryButtonStyle(minWidth: 190)).keyboardShortcut(.cancelAction)
                                Button(L("Open the releases page"), action: openReleases).buttonStyle(SlipPrimaryButtonStyle(minWidth: 190))
                            }
                            .focusEffectDisabled().padding(.top, 38)
                        }
                        .frame(maxWidth: .infinity).padding(.bottom, 32)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                case .credits: reading(L("Acknowledgements"), low: proxy.size.height < 520) { CreditsList(showLicenses: licenses) }
                case .help: reading(L("Help"), low: proxy.size.height < 520) { HelpList() }
                }
            }
        }
    }

    /// A page longer than the window: it scrolls under a button that stays.
    private func reading(_ title: String, low: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    header(title, low: low)
                    content()
                }
                .frame(maxWidth: .infinity).padding(.bottom, slipFootFade)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The fade says there is more; a bar would push the page off its middle.
            .scrollIndicators(.never)
            .slipFadingFoot()
            Button(L("Done"), action: done).buttonStyle(SlipPrimaryButtonStyle(minWidth: 190)).focusEffectDisabled()
                .keyboardShortcut(.cancelAction).padding(.top, 12).padding(.bottom, low ? 24 : 36)
        }
    }

    private func header(_ title: String, low: Bool) -> some View {
        VStack(spacing: 0) {
            SlipIconView(.brand, size: 72).foregroundStyle(Slip.Palette.light)
            Text(title).slipText(26, .semibold).multilineTextAlignment(.center).frame(minHeight: 31).padding(.top, low ? 30 : 61)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, low ? 16 : 59).padding(.bottom, 28)
    }
}
