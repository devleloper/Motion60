// SPDX-License-Identifier: AGPL-3.0-only
// The frame every setup page shares: the step dots on top, a picture, a title with one line of help, a slot for the
// page's own control, the primary button and quiet links. Positions are the design's at 1040×680; the picture gives
// up or takes the height a different window has.
import SwiftUI

struct SetupAction {
    let title: String
    var icon: SlipIcon?
    var enabled = true
    var busy = false
    let perform: () -> Void
}

struct SetupLink: Identifiable {
    let title: String
    /// Shown with a check mark in the menu while true.
    var isOn = false
    let perform: () -> Void
    var id: String { title }
}

/// The parts of the frame around a page.
struct SetupChrome {
    /// The page's place in the dots, from 0; nil shows none.
    var progress: (index: Int, count: Int)?
    /// Esc does the same. nil on the first launch's first page, which only its menu leaves.
    var back: (() -> Void)?
    /// "Skip setup" or "Close", the last item of the menu; nil on the last page, where the primary button does the same.
    var leave: SetupLink?
    /// The other language, on the first page.
    var language: SetupLink?
}

/// A line under the page's control.
struct SetupNote {
    let text: String
    var isError = false
}

/// The room between the help text and the primary button.
enum SetupSpace {
    static let none: CGFloat = 42
    /// For one status line.
    static let line: CGFloat = 74
    /// For a control, a status line or a field with a note under it.
    static let control: CGFloat = 106
}

struct SetupPage<Artwork: View, Detail: View>: View {
    let chrome: SetupChrome
    let title: String
    let text: String
    /// nil: the detail has its own buttons.
    var primary: SetupAction?
    var secondary: SetupAction?
    var links: [SetupLink] = []
    /// Rarely needed ways through the page, behind "More".
    var more: [SetupLink] = []
    var note: SetupNote?
    var space = SetupSpace.none
    /// Drawn at 526×349.
    @ViewBuilder let artwork: Artwork
    /// Starts right below the help text.
    @ViewBuilder let detail: Detail

    private static var art: CGSize { CGSize(width: 526, height: 349) }

    var body: some View {
        GeometryReader { proxy in
            let extra = proxy.size.height - Slip.Size.window.height
            let height = min(520, max(120, Self.art.height + extra)), scale = height / Self.art.height
            // What the picture can't take is shared above and below.
            let top = 52 + max(0, extra - (height - Self.art.height)) / 2
            ZStack(alignment: .top) {
                artwork.frame(width: Self.art.width, height: Self.art.height).scaleEffect(scale)
                    .frame(width: Self.art.width * scale, height: height).padding(.top, top)
                content.padding(.top, top + height - 9)
                SetupHeader(chrome: chrome, more: more)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Text(title).slipText(32, .bold).lineLimit(1).minimumScaleFactor(0.7)
                .frame(height: 39).accessibilityAddTraits(.isHeader)
            Text(text).slipText(15, .regular, Slip.Palette.sub).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 720, minHeight: 17).padding(.top, 12)
            ZStack(alignment: .top) {
                detail
                if let note {
                    Text(note.text).slipText(13, .regular, note.isError ? Slip.Palette.red : Slip.Palette.muted)
                        .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: 640).padding(.top, 74)
                        .help(note.text)
                }
            }
            .frame(height: space, alignment: .top)
            buttons
            if !links.isEmpty {
                HStack(spacing: 14) {
                    ForEach(links) { link in
                        Button(link.title, action: link.perform).buttonStyle(SlipLinkButtonStyle(size: wide ? 13 : 14)).focusEffectDisabled()
                    }
                }
                .frame(height: 26).padding(.top, wide ? 12 : 19.5)
            }
        }
        .padding(.horizontal, 40)
    }

    private var wide: Bool { space >= SetupSpace.control }

    @ViewBuilder private var buttons: some View {
        if let primary {
            HStack(spacing: 12) {
                button(primary).buttonStyle(SlipPrimaryButtonStyle(minWidth: 248)).keyboardShortcut(.defaultAction)
                if let secondary { button(secondary).buttonStyle(SlipSecondaryButtonStyle()) }
            }
            .focusEffectDisabled()
        } else if let secondary {
            button(secondary).buttonStyle(SlipSecondaryButtonStyle(minWidth: 248)).focusEffectDisabled()
        }
    }

    private func button(_ action: SetupAction) -> some View {
        Button(action: action.perform) {
            HStack(spacing: 8) {
                if let icon = action.icon { SlipIconView(icon, size: 17) }
                if action.busy { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Text(action.title)
            }
        }
        .disabled(!action.enabled || action.busy)
    }
}

private struct SetupHeader: View {
    let chrome: SetupChrome
    let more: [SetupLink]

    var body: some View {
        ZStack(alignment: .top) {
            if let progress = chrome.progress { SlipProgressDots(index: progress.index, count: progress.count).padding(.top, 37) }
            HStack(alignment: .top, spacing: 12) {
                if let back = chrome.back {
                    Button(action: back) { SlipIconView(.back, size: 22).foregroundStyle(Slip.Palette.sub).frame(width: 34, height: 34) }
                        .buttonStyle(SlipPlainButtonStyle()).focusEffectDisabled()
                        .keyboardShortcut(.cancelAction)
                        .help(L("Back")).accessibilityLabel(L("Back"))
                        .padding(.top, 52)
                }
                Spacer()
                HStack(spacing: 12) {
                    if !more.isEmpty || chrome.leave != nil { menu }
                    if let language = chrome.language {
                        Button(language.title, action: language.perform).buttonStyle(SlipLinkButtonStyle())
                    }
                }
                .focusEffectDisabled()
                .frame(height: 26).padding(.top, 27)
            }
            .padding(.leading, 28).padding(.trailing, 49)
        }
        .frame(maxWidth: .infinity)
    }

    private var menu: some View {
        Menu {
            ForEach(more) { item($0) }
            if let leave = chrome.leave {
                if !more.isEmpty { Divider() }
                item(leave)
            }
        } label: { SlipMenuLabel(title: L("More")) }
            .menuStyle(.button).buttonStyle(SlipLinkButtonStyle()).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private func item(_ link: SetupLink) -> some View {
        if link.isOn {
            Toggle(link.title, isOn: Binding(get: { true }, set: { _ in link.perform() }))
        } else {
            Button(link.title, action: link.perform)
        }
    }
}

// MARK: Pieces of the pages

/// The label of a menu that looks like a link.
struct SlipMenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1).truncationMode(.middle)
            SlipIconView(.down, size: 12)
        }
    }
}

/// A dot and what is known: "● DualSense · Bluetooth".
struct SlipAvailability: View {
    let facts: [String]
    var color = Slip.Palette.green
    var size: CGFloat = 13
    /// A spinner takes the dot's place.
    var busy = false

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            Text(facts.joined(separator: "   ·   ")).slipText(size, .medium, Slip.Palette.sub).monospacedDigit()
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(facts.joined(separator: ", "))
    }
}

/// A one-line text field in the panel colours.
struct SetupField: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let label: String
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Slip.Radius.control, style: .continuous)
        TextField(label, text: $text, prompt: Text(prompt).foregroundStyle(Slip.Palette.muted))
            .textFieldStyle(.plain).labelsHidden().autocorrectionDisabled()
            .slipText(15).multilineTextAlignment(.center)
            .focused($focused)
            .padding(.horizontal, 16).frame(width: 380, height: 36)
            .modifier(SlipControlFill(shape: shape, fill: Slip.Palette.raised, interactive: false))
            .overlay {
                if focused || contrast == .increased {
                    shape.strokeBorder(focused ? Slip.Palette.light : Slip.Palette.sub, lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .accessibilityLabel(label)
            .onAppear { focused = true }
    }
}

/// A picture with the round icon of the sign-in and code pages over it.
struct SetupArtwork: View {
    static let console = "Models/Console.jpg", controller = "Images/pad.jpg", frames = "Images/phase.jpg"

    let path: String
    var icon: SlipIcon?

    var body: some View {
        SlipArtwork(path: path).overlay { if let icon { SlipTile(icon: icon).offset(y: -2.5) } }
    }
}

/// The screen the game will be on.
struct SetupMonitor: View {
    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Slip.Palette.track).frame(width: 364, height: 215)
            if let image = SlipAssets.image("Images/coast.jpg") {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: 352, height: 203).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous)).padding(.top, 6)
            }
            RoundedRectangle(cornerRadius: 2).fill(Slip.Palette.muted).frame(width: 48, height: 24).padding(.top, 215)
            Capsule().fill(Slip.Palette.sub).frame(width: 100, height: 5).padding(.top, 238)
        }
        .padding(.top, 58).frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}
