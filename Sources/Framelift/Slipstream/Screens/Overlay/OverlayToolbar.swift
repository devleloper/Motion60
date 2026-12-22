// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

enum OverlayTool: String, CaseIterable, Identifiable {
    case frames, graphics, display, performance, controller, audio, microphone, capture, record, window, leave
    var id: String { rawValue }

    static let groups: [[OverlayTool]] = [
        [.frames, .graphics, .display], [.performance, .controller], [.audio, .microphone, .capture, .record], [.window, .leave]
    ]

    var icon: SlipIcon {
        switch self {
        case .frames: .frames
        case .graphics: .graphics
        case .display: .display
        case .performance: .performance
        case .controller: .controller
        case .audio: .sound
        case .microphone: .mic
        case .capture: .camera
        case .record: .record
        case .window: .upscale
        case .leave: .power
        }
    }

    func title(_ state: OverlayState) -> String {
        switch self {
        case .frames: L("Frame generation")
        case .graphics: L("Graphics")
        case .display: L("Display")
        case .performance: L("Performance")
        case .controller: L("Controller")
        case .audio: L("Sound")
        case .microphone: L("Microphone")
        case .capture: L("Screenshot")
        case .record: state.recording ? L("Stop Recording") : L("Record")
        case .window: state.fullscreen ? L("Windowed mode") : L("Full screen")
        case .leave: L("Disconnect")
        }
    }

    /// The same shortcuts as in the Stream menu. ⇧⌘D disconnects at once, without the question.
    var shortcut: String? {
        switch self {
        case .frames: "⇧⌘G"
        case .audio: "⇧⌘M"
        case .capture: "⇧⌘S"
        case .record: "⇧⌘R"
        case .leave: "⇧⌘D"
        case .graphics, .display, .performance, .controller, .microphone, .window: nil
        }
    }

    /// Spoken state of the buttons that switch something; the others open a panel or act once.
    func value(_ state: OverlayState) -> String {
        switch self {
        case .frames: state.generating ? L("On") : L("Off")
        case .audio: state.muted ? L("Off") : L("On")
        case .microphone: state.microphone ? L("On") : L("Off")
        default: ""
        }
    }
}

struct OverlayToolbar: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: OverlayTool?
    @State private var hovered: OverlayTool?
    let state: OverlayState
    /// A hint would cover an open panel or a notice.
    let showsHints: Bool
    let perform: (OverlayTool) -> Void
    @Binding var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            ForEach(OverlayTool.groups, id: \.self) { group in
                if group != OverlayTool.groups.first { SlipSeparator(height: 21) }
                ForEach(group) { button($0) }
            }
        }
        .frame(width: 698, height: 62)
        .overlayPlate(radius: Slip.Radius.toolbar)
        .onMoveCommand(perform: move)
        .onChange(of: focus) { _, target in focused = target != nil }
        .onChange(of: state.visible) { _, visible in if !visible { focus = nil; hovered = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Stream controls"))
    }

    private func button(_ tool: OverlayTool) -> some View {
        let selected = state.selected(tool), enabled = state.enabled(tool)
        let title = tool.title(state), hint = [title, tool.shortcut].compactMap { $0 }.joined(separator: "  ")
        return Button {
            // A click must not leave the focus behind: it would keep the controls up.
            focus = nil
            perform(tool)
        } label: { SlipIconView(tool.icon, size: 21) }
            .buttonStyle(SlipIconButtonStyle(selected: selected || framedWhileOn(tool), height: 42, tint: tint(tool), selectedTint: selectedTint(tool)))
            // Tab reaches the toolbar whether or not the Mac's "Keyboard navigation" setting is on. With it on, the
            // button would be a second stop inside this one.
            .focusable(false)
            .focusable(enabled, interactions: .edit)
            .focused($focus, equals: tool)
            .focusEffectDisabled()
            .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                perform(tool)
                return .handled
            }
            .disabled(!enabled)
            .overlay {
                // The focus sits around the button, so the button style's own ring doesn't see it.
                if focus == tool {
                    RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous).strokeBorder(Slip.Palette.sky, lineWidth: 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                if showsHints, (hovered ?? focus) == tool { OverlayHint(title: title, shortcut: tool.shortcut).offset(y: -61) }
            }
            .onHover { inside in
                if inside { hovered = tool } else if hovered == tool { hovered = nil }
            }
            .help(showsHints ? "" : hint)
            .accessibilityLabel(title)
            .accessibilityValue(tool.value(state))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// What is on differs only by its tint, which isn't enough for everyone.
    private func framedWhileOn(_ tool: OverlayTool) -> Bool {
        guard differentiate || contrast == .increased else { return false }
        return tool == .frames && state.generating || tool == .microphone && state.microphone
    }

    private func tint(_ tool: OverlayTool) -> Color {
        switch tool {
        case .leave: Slip.Palette.red
        case .record: state.recording ? Slip.Palette.red : Slip.Palette.white
        // What works all the time is lit, not framed.
        case .frames: state.generating ? Slip.Palette.ice : Slip.Palette.white
        case .microphone: state.microphone ? Slip.Palette.ice : Slip.Palette.white
        default: Slip.Palette.white
        }
    }

    private func selectedTint(_ tool: OverlayTool) -> Color { tool == .leave || tool == .record ? tint(tool) : Slip.Palette.white }

    private func move(_ direction: MoveCommandDirection) {
        let tools = OverlayTool.allCases.filter(state.enabled)
        guard let focus, let index = tools.firstIndex(of: focus) else { return }
        switch direction {
        case .left: self.focus = tools[max(0, index - 1)]
        case .right: self.focus = tools[min(tools.count - 1, index + 1)]
        default: break
        }
    }
}

/// The name of a button and its shortcut, above the toolbar.
struct OverlayHint: View {
    let title: String
    let shortcut: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(title).slipText(14, .medium)
            if let shortcut { Text(shortcut).slipText(13, .regular, Slip.Palette.sub) }
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 16).frame(height: 34)
        .overlayPlate(radius: Slip.Radius.control)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
