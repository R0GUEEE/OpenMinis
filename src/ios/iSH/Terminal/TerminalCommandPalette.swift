//
//  TerminalCommandPalette.swift
//  MinisApp
//
//  A list of commands worth not typing on a phone keyboard.
//
//  The point is not autocomplete — the shell has that — but reach: a path, a
//  package name and a flag combination are three separate keyboard layouts,
//  and the acceptance bar is "one tap, cursor where the variable goes".
//
//  Snippets are inserted into the prompt, never executed. A palette that runs
//  what it inserts turns a mis-tap into a `rm`. Commands that end in a value
//  the user must supply end with a space so typing continues the line.
//

import SwiftUI

struct TerminalSnippet: Identifiable, Equatable {
    let id = UUID()
    let title: String
    /// What lands in the prompt. A trailing space means "keep typing".
    let text: String
    let group: String

    static let catalogue: [TerminalSnippet] = [
        // Navigating the shared tree, which is where the app and the shell meet.
        TerminalSnippet(title: "workspace", text: "cd /var/minis/workspace", group: "Files"),
        TerminalSnippet(title: "shared", text: "cd /var/minis/shared", group: "Files"),
        TerminalSnippet(title: "list with sizes", text: "ls -lh ", group: "Files"),
        TerminalSnippet(title: "everything, hidden too", text: "ls -lah ", group: "Files"),
        TerminalSnippet(title: "find a file by name", text: "find . -name '", group: "Files"),
        TerminalSnippet(title: "disk usage, top", text: "du -sh * | sort -h | tail -20", group: "Files"),

        // Packages.
        TerminalSnippet(title: "install", text: "apk add ", group: "Packages"),
        TerminalSnippet(title: "search", text: "apk search ", group: "Packages"),
        TerminalSnippet(title: "installed", text: "apk info | sort", group: "Packages"),

        // Looking at the machine.
        TerminalSnippet(title: "memory", text: "free -m", group: "System"),
        TerminalSnippet(title: "disk", text: "df -h", group: "System"),
        TerminalSnippet(title: "processes", text: "ps aux | head -30", group: "System"),
        TerminalSnippet(title: "what is listening", text: "netstat -tlnp 2>/dev/null || ss -tlnp", group: "System"),

        // Talking back to the app — the helpers this shell ships with.
        TerminalSnippet(title: "notify when done", text: "minis-notify \"Done\" \"$(basename $PWD)\"", group: "Notify the app"),
        TerminalSnippet(title: "status line", text: "minis-notify --status \"Working…\"", group: "Notify the app"),
        TerminalSnippet(title: "progress", text: "minis-notify --progress 0.5", group: "Notify the app"),
        TerminalSnippet(title: "copy result", text: "minis-clipboard copy ", group: "Notify the app"),
        TerminalSnippet(title: "share a file", text: "minis-share /var/minis/shared/", group: "Notify the app"),
        TerminalSnippet(title: "ask a question", text: "minis-ask \"Continue?\" Yes No", group: "Notify the app"),
    ]

    static var groups: [String] {
        var seen: [String] = []
        for snippet in catalogue where !seen.contains(snippet.group) { seen.append(snippet.group) }
        return seen
    }
}

struct TerminalCommandPalette: View {
    /// Called with the text to insert. The view dismisses itself first so the
    /// keystrokes land in the terminal rather than in a sheet being torn down.
    let onInsert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var matches: [TerminalSnippet] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return TerminalSnippet.catalogue }
        return TerminalSnippet.catalogue.filter {
            $0.title.lowercased().contains(needle)
                || $0.text.lowercased().contains(needle)
                || $0.group.lowercased().contains(needle)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // Grouped only while unfiltered: a search result list is
                // shorter than the headings it would need.
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ForEach(TerminalSnippet.groups, id: \.self) { group in
                        Section(group) {
                            rows(for: TerminalSnippet.catalogue.filter { $0.group == group })
                        }
                    }
                } else if matches.isEmpty {
                    Text(AppLocalized("No matching command"))
                        .foregroundStyle(.secondary)
                } else {
                    Section { rows(for: matches) }
                }
            }
            .searchable(text: $query, prompt: Text(AppLocalized("Filter commands")))
            .navigationTitle(AppLocalized("Insert Command"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { dismiss() }
                }
            }
        }
    }

    private func rows(for snippets: [TerminalSnippet]) -> some View {
        ForEach(snippets) { snippet in
            Button {
                dismiss()
                // After the sheet's dismissal starts: sending input while the
                // sheet is still up would be swallowed by its text fields.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    onInsert(snippet.text)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snippet.title)
                        .foregroundStyle(.primary)
                    Text(snippet.text)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
    }
}
