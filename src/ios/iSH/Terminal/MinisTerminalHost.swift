//
//  MinisTerminalHost.swift
//  MinisApp
//
//  Receives commands from the terminal and performs them in the app.
//
//  One host per app process, because the guest has one TTY: whatever the shell
//  prints reaches whichever view is observing the emulator, and the terminal
//  view registers itself here while it is on screen. Commands that need no
//  presenter still work while the screen is closed (a background shell, an
//  agent's `executeCommand`); the two that must ask the user something — a
//  share sheet and a chooser — wait for the next attached view.
//

import Foundation
import SwiftUI
import UIKit

/// What the guest asked the terminal to show about itself, kept out of the
/// scrollback so it cannot be confused with command output.
struct MinisTerminalSessionState: Equatable {
    /// One line for the toolbar. Empty means nothing to show.
    var status: String = ""
    /// 0…1 for a determinate bar, -1 for none.
    var progress: Double = -1
    /// Incremented by `bell`; the view flashes or buzzes once per change.
    var attention: Int = 0
}

@MainActor
final class MinisTerminalHost: ObservableObject {
    static let shared = MinisTerminalHost()

    /// Observed by the terminal view.
    @Published private(set) var state = MinisTerminalSessionState()

    /// The emulator currently on screen. Weak: the view owns it, and closing
    /// the screen must not keep a terminal buffer alive.
    private weak var attached: TerminalEmulator?

    /// Requests that need a presenter on screen.
    @Published var pendingShare: URL?
    @Published var pendingAsk: MinisTerminalAsk?
    /// A URL for the user's system handler (`open-url`).
    @Published var pendingSystemURL: URL?

    /// Whether the guest is running as an interactive shell the user sees.
    ///
    /// The agent's `executeCommand` often runs concurrently with the user's
    /// own shell, and its output is tapped from the screen as well — so an
    /// answer to its `ask` could otherwise appear on the user's terminal, and
    /// a share sheet could take over their screen because a tool asked for it.
    /// With `false`, the passive verbs still apply (a notification from a
    /// long build is exactly what a notification is for) and the interactive
    /// ones are dropped.
    var isInteractive: Bool { attached != nil }

    private init() {}

    // MARK: - Attachment

    func attach(_ emulator: TerminalEmulator) {
        attached = emulator
        state = MinisTerminalSessionState()
    }

    func detach(_ emulator: TerminalEmulator) {
        guard attached === emulator else { return }
        attached = nil
        state = MinisTerminalSessionState()
    }

    // MARK: - Dispatch

    func handle(_ command: MinisTerminalCommand) {
        switch command {
        case .notify(let title, let body):
            MinisTerminalNotifier.post(title: title, body: body)

        case .progress(let value):
            state.progress = value

        case .status(let text):
            state.status = text

        case .bell:
            state.attention += 1

        case .open(let url):
            // A terminal URL is exactly what `minis-open` emits, so it keeps
            // the one destination that already handles every supported scheme.
            if MinisOpenURLBroker.isSupportedScheme(url.scheme) {
                MinisOpenURLBroker.shared.offer(url)
            }

        case .copy(let value):
            UIPasteboard.general.string = value

        case .share(let raw):
            guard isInteractive else { return }
            if let url = Self.resolveSharedPath(raw) {
                pendingShare = url
            }

        case .ask(let id, let prompt, let choices):
            guard isInteractive else {
                // Nothing to present to: answer "dismissed" so a polling
                // helper stops waiting instead of hanging forever.
                MinisTerminalAsk(id: id, prompt: prompt, choices: choices).deliver("")
                return
            }
            pendingAsk = MinisTerminalAsk(id: id, prompt: prompt, choices: choices)

        case .openSystem(let raw):
            guard isInteractive,
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return }
            if MinisOpenURLBroker.isWebScheme(scheme) {
                // Web links belong in the in-app preview; the system handler is
                // for everything else (tel:, maps:, settings, other apps).
                MinisOpenURLBroker.shared.offer(url)
            } else {
                pendingSystemURL = url
            }

        case .capabilities, .mint:
            // Both are answered by the helper itself, which knows the shape of
            // the bridge it shipped with: a reply on the TTY would race the
            // line editor that is about to be handed the same bytes.
            break
        }
    }

    /// Resolves a guest path into the host file the share sheet needs.
    ///
    /// Only the shared tree exists on both sides (`/var/minis/<folder>` →
    /// App Group `<folder>`), which is the same restriction `minis-open`
    /// documents. Symlinks and `..` are resolved before the containment check,
    /// so a helper cannot hand out a file outside the tree it was given.
    nonisolated static func resolveSharedPath(_ raw: String) -> URL? {
        if let url = URL(string: raw), let scheme = url.scheme, scheme.count > 1 {
            return url
        }
        let prefix = "/var/minis/"
        guard raw.hasPrefix(prefix) else { return nil }
        let relative = String(raw.dropFirst(prefix.count))
        guard !relative.isEmpty, !relative.contains("\0") else { return nil }

        let root = AIChatViewModel.minisAppGroupRoot.standardized
        let candidate = root.appendingPathComponent(relative).resolvingSymlinksInPath().standardized
        guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else {
            return nil
        }
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }
}

// MARK: - Ask

/// A question a script asked, waiting for the user to pick an answer.
struct MinisTerminalAsk: Identifiable, Equatable {
    /// The id the helper chose. The answer is written to a file named after
    /// it, which is the only channel that does not disturb the prompt.
    let id: String
    let prompt: String
    let choices: [String]

    /// Where the helper waits for the answer. A file per question rather than
    /// a line on the TTY: the shell's line editor owns stdin, and typing the
    /// answer there would either end up in the transcript or in whatever was
    /// already half-typed at the prompt.
    static var answerDirectory: URL {
        AIChatViewModel.minisAppGroupRoot.appendingPathComponent(".terminal-answers", isDirectory: true)
    }

    func deliver(_ answer: String) {
        let directory = Self.answerDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(id)
        try? Data(answer.utf8).write(to: file, options: .atomic)
    }
}
