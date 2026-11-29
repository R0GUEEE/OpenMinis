//
//  MinisTerminalRelay.swift
//  MinisApp
//
//  Applies the terminal command bus when no terminal is on screen.
//
//  A command the agent runs through `shell_execute` is not rendered by the
//  terminal emulator: its output goes through `ISHShellExecutor`'s line
//  callback and into the tool result. That means `minis-notify` — the whole
//  point of which is "tell me when the long build finishes" — used to print
//  an escape sequence into the transcript and do nothing.
//
//  This reads the same OSC 1337 payloads out of that stream and hands them to
//  the same host, so a helper behaves the same whether the user is watching a
//  terminal or reading a tool result. The sequence itself is removed from the
//  text: it is control data for the app, never something the model should
//  have to look at.
//

import Foundation

enum MinisTerminalRelay {
    /// Strips every command sequence from `text` without acting on it.
    ///
    /// Used for the final tool result, whose text already passed through
    /// `consume(_:)` line by line — dispatching here as well would run every
    /// command twice.
    static func strip(_ text: String) -> String {
        scan(text, dispatch: false).text
    }

    /// Strips the sequences and dispatches each one.
    ///
    /// `dropped` counts payloads that were not addressed to this app (an OSC
    /// 1337 from some other tool); they are removed from the text as well,
    /// because they are control data either way.
    static func consume(_ text: String) -> String {
        let result = scan(text, dispatch: true)
        if result.dispatched > 0 {
            TerminalRelayLog.log("dispatched \(result.dispatched) command(s) from shell output")
        }
        return result.text
    }

    private struct ScanResult {
        var text: String
        var dispatched: Int = 0
    }

    private static func scan(_ text: String, dispatch: Bool) -> ScanResult {
        guard text.contains("\u{1B}]") else { return ScanResult(text: text) }

        var out = ""
        var rest = Substring(text)
        var dispatched = 0
        while let introducer = rest.range(of: "\u{1B}]") {
            out += rest[rest.startIndex..<introducer.lowerBound]
            let afterIntroducer = rest[introducer.upperBound...]
            // Terminated by BEL or by ST (ESC \); whichever comes first.
            let bel = afterIntroducer.range(of: "\u{07}")
            let st = afterIntroducer.range(of: "\u{1B}\\")
            guard let end = [bel, st].compactMap({ $0 }).min(by: { $0.lowerBound < $1.lowerBound }) else {
                // Unterminated: keep the remainder verbatim rather than
                // swallowing output that never completed a sequence. `rest`
                // still starts at the introducer, so the append after the
                // loop is what puts it back — appending here would duplicate.
                break
            }
            let body = afterIntroducer[afterIntroducer.startIndex..<end.lowerBound]
            rest = afterIntroducer[end.upperBound...]

            guard body.hasPrefix("1337;") else {
                // Some other OSC — drop the envelope, keep nothing: it is
                // control data that must not reach the transcript.
                continue
            }
            if dispatch, let command = MinisTerminalBridge.parse(String(body.dropFirst("1337;".count))) {
                dispatched += 1
                Task { @MainActor in
                    MinisTerminalHost.shared.handle(command)
                }
            }
        }
        out += rest
        return ScanResult(text: out, dispatched: dispatched)
    }
}

enum TerminalRelayLog {
    static func log(_ message: String) {
        AppLogger(category: "TerminalRelay").info(message)
    }
}
