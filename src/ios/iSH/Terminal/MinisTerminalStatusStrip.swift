//
//  MinisTerminalStatusStrip.swift
//  MinisApp
//
//  The line between the terminal and the keyboard, where the guest's own
//  status and progress go. It is deliberately not part of the scrollback:
//  text that scrolls away cannot show a build that is still running, and
//  clearing it must not write an escape sequence into the transcript.
//

import SwiftUI

struct MinisTerminalStatusStrip: View {
    @ObservedObject var host: MinisTerminalHost
    var scrollOffset: Int = 0
    var onJumpToBottom: (() -> Void)? = nil

    var body: some View {
        // Nothing to say is the common case: collapse completely so the
        // terminal keeps its full height.
        if host.state.status.isEmpty && host.state.progress < 0 && scrollOffset == 0 {
            EmptyView()
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if host.state.progress >= 0 {
                        ProgressView(value: host.state.progress)
                            .progressViewStyle(.linear)
                            .tint(.accentColor)
                    }
                    if !host.state.status.isEmpty {
                        Text(host.state.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if scrollOffset > 0, let onJumpToBottom {
                    Button(action: onJumpToBottom) {
                        Label(AppLocalized("Live"), systemImage: "arrow.down.to.line")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(AppLocalized("Jump to live terminal"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial)
            .accessibilityElement(children: .contain)
        }
    }
}
