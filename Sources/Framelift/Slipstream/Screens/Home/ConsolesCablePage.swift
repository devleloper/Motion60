// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import RemotePlay
import SwiftUI

/// How to connect the PS5 to the Mac with a cable.
struct ConsolesCablePage: View {
    let back: () -> Void
    let close: () -> Void

    private static let sharingSettings = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: L("Connect by cable"), back: back, close: close) {}
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    steps(L("Connection"), [
                        L("Connect the PS5 and the Mac with an Ethernet cable. A MacBook needs a USB-C adapter."),
                        L("On the PS5, open Settings › Network › Settings › Set Up Internet Connection and choose the wired network."),
                        L("In %@, search the network, then add or choose the console.", AppIdentity.displayName),
                    ])
                    steps(L("Share the Mac’s internet connection (optional)"), [
                        L("On the Mac, open System Settings › General › Sharing."),
                        L("Click ⓘ next to Internet Sharing and share from Wi-Fi to Ethernet."),
                        L("Turn on Internet Sharing."),
                    ])
                    Button(L("Open Sharing settings")) { NSWorkspace.shared.open(Self.sharingSettings) }
                        .buttonStyle(SlipSecondaryButtonStyle(height: 36)).focusEffectDisabled()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            .frame(height: 395)
        }
    }

    private func steps(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).slipText(15, .semibold).accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(index + 1).").monospacedDigit()
                    Text(line).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                .slipText(14, .regular, Slip.Palette.sub)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
