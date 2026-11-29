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

    var body: some View {
        // Nothing to say is the common case: collapse completely so the
        // terminal keeps its full height.
        if host.state.status.isEmpty && host.state.progress < 0 {
            EmptyView()
        } else {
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
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial)
            // The bar is informational; taps belong to the terminal below.
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(AppLocalized("Shell status"))
        }
    }
}
