//
//  MinisTerminalAskSheet.swift
//  MinisApp
//
//  `minis-ask` from a script: a question with answers, shown while the script
//  waits. The answer is typed into the shell, so the caller reads it from
//  stdin and does not need to know this sheet exists.
//

import SwiftUI

struct MinisTerminalAskSheet: View {
    let ask: MinisTerminalAsk
    /// Called with the chosen answer, or nil when dismissed without one.
    let onAnswer: (String?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(ask.prompt)
                        .font(.body)
                }
                Section {
                    ForEach(ask.choices, id: \.self) { choice in
                        Button {
                            onAnswer(choice)
                        } label: {
                            Text(choice)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .navigationTitle(AppLocalized("Script Question"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { onAnswer(nil) }
                }
            }
        }
        // A script is blocked until this is answered; do not let a swipe
        // dismiss it silently and leave the caller waiting forever.
        .interactiveDismissDisabled()
    }
}
