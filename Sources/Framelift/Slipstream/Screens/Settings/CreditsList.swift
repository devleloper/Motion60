// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The projects in THIRD_PARTY_NOTICES.md; the full texts are in the app bundle.
struct CreditsList: View {
    struct Credit: Identifiable {
        let name: String
        let license: String
        var id: String { name }
    }

    static let projects = [
        Credit(name: "Framelift — talha90a1", license: "AGPL-3.0"), Credit(name: "chiaki-ng, Chiaki — Florian Märkl", license: "AGPL-3.0 + OpenSSL"),
        Credit(name: "Veyra — Likely7", license: "GPL-3.0"), Credit(name: "PushFPS — DosukaSOL", license: "GPL-3.0"),
        Credit(name: "P5M — beecrepaldi-afk", license: "AGPL-3.0"), Credit(name: "ps5-mac-companion — Cestercian", license: "MIT"),
        Credit(name: "dsfm — Alexandru Bracau", license: "MIT"), Credit(name: "ExtendInput — John Klein", license: "MIT"),
    ]
    static let libraries = [
        Credit(name: "OpenSSL", license: "Apache-2.0"), Credit(name: "Opus", license: "BSD-3-Clause"), Credit(name: "curl", license: "curl"),
        Credit(name: "json-c", license: "MIT"), Credit(name: "miniupnpc", license: "BSD-3-Clause"), Credit(name: "libevent", license: "BSD-3-Clause"),
        Credit(name: "nanopb", license: "zlib"), Credit(name: "Jerasure, GF-Complete", license: "BSD-3-Clause"),
    ]

    /// nil when the license files aren't beside the app.
    let showLicenses: (() -> Void)?

    var body: some View {
        VStack(spacing: 28) {
            note(L("Slipstream is free software under the GNU AGPL-3.0, based on Framelift by talha90a1. The picture is made with Apple Metal."))
            group(L("Source code"), Self.projects)
            group(L("Libraries"), Self.libraries)
            if let showLicenses {
                Button(L("Show license texts in Finder"), action: showLicenses).buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled()
            }
            note(L("PlayStation, PS5 and DualSense are trademarks of Sony Interactive Entertainment. This project isn't affiliated with Sony."))
        }
        .frame(maxWidth: 480)
    }

    private func note(_ text: String) -> some View {
        Text(text).slipText(15, .regular, Slip.Palette.sub).multilineTextAlignment(.center).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func group(_ title: String, _ credits: [Credit]) -> some View {
        VStack(spacing: 9) {
            SlipCaption(text: title).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
            ForEach(credits) { note("\($0.name) · \($0.license)") }
        }
    }
}
