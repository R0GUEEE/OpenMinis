//
//  TerminalKeyboardAccessory.swift
//  MinisApp
//
//  The terminal's control deck: key modifiers in a compact first row, app
//  actions in a second row. The old one-row strip made the user's most-used
//  controls (Enter, Ctrl, arrows) fight Files, Rootfs, Insert and every nav
//  key for the same horizontal scroll position.
//

import SwiftUI

struct TerminalKeyboardAccessory: View {
    var onInput: (Data) -> Void
    @Binding var ctrlActive: Bool
    @Binding var altActive: Bool
    var onShowFileBrowser: () -> Void
    var onShowRootfsManagement: () -> Void
    var onShowPalette: (() -> Void)? = nil
    @Binding var keyboardActive: Bool
    var softwareKeyboardVisible: Bool = false
    var onPaste: () -> Void = {}

    var body: some View {
        VStack(spacing: 7) {
            keyRow
            actionRow
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 7)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 0.5)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// Keys that behave like physical keys. Kept together and always visible
    /// as a single rail; the less frequent navigation/control sequences are
    /// in More, not hidden by an arbitrary scroll position.
    private var keyRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                key("Esc", symbol: "escape") { send([0x1B]) }
                key("Tab", symbol: "arrow.right.to.line") { send([0x09]) }
                key("Enter", symbol: "return") { send([0x0D]) }

                Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 24)
                    .padding(.horizontal, 2)

                key("Ctrl", symbol: "control", active: ctrlActive) { ctrlActive.toggle() }
                key("Alt", symbol: "option", active: altActive) { altActive.toggle() }

                Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 24)
                    .padding(.horizontal, 2)

                key("↑", symbol: "chevron.up") { arrow(0x41) }
                key("↓", symbol: "chevron.down") { arrow(0x42) }
                key("←", symbol: "chevron.left") { arrow(0x44) }
                key("→", symbol: "chevron.right") { arrow(0x43) }
            }
            .padding(.horizontal, 1)
        }
        .accessibilityLabel(AppLocalized("Terminal keys"))
    }

    /// App actions have icons and labels — no guessing whether the folder
    /// means Files or a filesystem. Fixed-width cells make the row scanable.
    private var actionRow: some View {
        HStack(spacing: 0) {
            action(
                softwareKeyboardVisible ? AppLocalized("Hide") : AppLocalized("Keyboard"),
                symbol: softwareKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard",
                accessibility: softwareKeyboardVisible ? AppLocalized("Hide keyboard") : AppLocalized("Show keyboard"),
                action: toggleKeyboard
            )
            action(AppLocalized("Paste"), symbol: "doc.on.clipboard", action: onPaste)
            if let onShowPalette {
                action(AppLocalized("Insert"), symbol: "text.insert", action: onShowPalette)
            }
            action(AppLocalized("Files"), symbol: "folder", action: onShowFileBrowser)

            Menu {
                Section(AppLocalized("Navigation")) {
                    Button { send([0x1B, 0x5B, 0x48]) } label: {
                        Label(AppLocalized("Home"), systemImage: "arrow.up.to.line")
                    }
                    Button { send([0x1B, 0x5B, 0x46]) } label: {
                        Label(AppLocalized("End"), systemImage: "arrow.down.to.line")
                    }
                    Button { send([0x1B, 0x5B, 0x35, 0x7E]) } label: {
                        Label(AppLocalized("Page Up"), systemImage: "chevron.up.2")
                    }
                    Button { send([0x1B, 0x5B, 0x36, 0x7E]) } label: {
                        Label(AppLocalized("Page Down"), systemImage: "chevron.down.2")
                    }
                }
                Section(AppLocalized("Control")) {
                    Button { send([0x03]) } label: {
                        Label(AppLocalized("Interrupt (Ctrl-C)"), systemImage: "xmark.circle")
                    }
                    Button { send([0x04]) } label: {
                        Label(AppLocalized("End of Input (Ctrl-D)"), systemImage: "eject")
                    }
                    Button { send([0x1A]) } label: {
                        Label(AppLocalized("Suspend (Ctrl-Z)"), systemImage: "pause.circle")
                    }
                }
                Section(AppLocalized("Environment")) {
                    Button(action: onShowRootfsManagement) {
                        Label(AppLocalized("Rootfs Management"), systemImage: "externaldrive")
                    }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 17, weight: .medium))
                    Text(AppLocalized("More"))
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(AppLocalized("More terminal actions"))
        }
    }

    private func key(_ title: String, symbol: String, active: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(active ? Color.white : Color.primary)
            .frame(minWidth: title.count == 1 ? 34 : 44, minHeight: 34)
            .padding(.horizontal, title.count == 1 ? 0 : 4)
            .background(active ? Color.accentColor : Color.primary.opacity(0.075))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(active ? 0 : 0.07), lineWidth: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func action(_ title: String, symbol: String,
                        accessibility: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibility ?? title)
    }

    private func toggleKeyboard() {
        if softwareKeyboardVisible {
            keyboardActive = false
        } else if keyboardActive {
            // The input view is first responder but the software keyboard was
            // dismissed externally; toggle so UIKit asks it to show again.
            keyboardActive = false
            DispatchQueue.main.async { keyboardActive = true }
        } else {
            keyboardActive = true
        }
    }

    private func arrow(_ code: UInt8) { send([0x1B, 0x5B, code]) }
    private func send(_ bytes: [UInt8]) { onInput(Data(bytes)) }
}
