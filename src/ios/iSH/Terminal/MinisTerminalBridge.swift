//
//  MinisTerminalBridge.swift
//  MinisApp
//
//  The terminal ↔ app command bus.
//
//  The guest talks to the host through OSC 1337, the same channel
//  `/usr/local/bin/minis-open` has always used:
//
//      ESC ] 1337 ; <verb> [ ; <arg> ]* BEL     (or ESC \ for ST)
//
//  Every verb name is deliberately unique compared with iTerm2's — a payload
//  that the host does not recognise is dropped, never guessed at, because the
//  sequence is stripped from the screen and a wrong guess would act on the
//  user's behalf without them seeing why.
//
//  Encoding rules, shared with `scripts/minis-terminal-send` style helpers:
//    * arguments are percent-encoded UTF-8, so a newline, a `;` or a BEL in a
//      notification body cannot break framing;
//    * an absent trailing argument is simply not written;
//    * one sequence carries one command; the helper scripts emit one line each.
//

import Foundation

// MARK: - Verb

/// A command a guest program can send to the app.
enum MinisTerminalCommand: Equatable {
    /// `notify title body` — a local notification (or in-app banner when the
    /// app is in the foreground and the user has not allowed notifications).
    case notify(title: String, body: String)
    /// `progress value` — 0…1, or -1 to clear the determinate bar.
    case progress(Double)
    /// `status text` — a persistent one-line status; empty clears it.
    case status(String)
    /// `open url` — the existing preview/route channel.
    case open(URL)
    /// `clipboard set` / `copy value` — write the pasteboard.
    case copy(String)
    /// `share path-or-url` — present the share sheet for a file or URL.
    case share(String)
    /// `ask prompt [choices…]` — put a question on screen.
    ///
    /// The answer comes back as OSC 1338 on the reply channel (see
    /// `MinisTerminalHost.answer`). That is safe only while the guest is in
    /// non-canonical mode with no prompt on screen — i.e. inside the helper
    /// that is blocked on `read`. If the user is sitting at a prompt, the
    /// reply lands in their line buffer, which is why the host refuses the
    /// verb unless a script is waiting for it.
    case ask(prompt: String, choices: [String])
    /// `open-url url` — the user's system application for a URL scheme.
    case openSystem(String)
    /// `bell` — attention without text.
    case bell

    /// Verbs that change something outside the terminal. A build that has not
    /// enabled them ignores them, and the helper reports failure.
    var affectsAnythingOutsideTheScreen: Bool {
        switch self {
        case .share, .openSystem, .open: return true
        case .notify, .progress, .status, .copy, .ask, .bell: return false
        }
    }
}

// MARK: - Parser

enum MinisTerminalBridge {
    /// The OSC number the helpers emit.
    static let commandOSC = 1337
    /// OSC number for the host→guest answer to `ask`.
    static let replyOSC = 1338

    /// Delimiter that cannot occur inside an ENCODED argument and cannot be
    /// produced by `printf` on this shell: a bare `;` or newline in a body
    /// used to shift every field after it. `\t` from `printf` is emitted as
    /// `\` + `t`, so a literal tab only ever arrives from a deliberate marker.
    static let fieldSeparator: Character = "\t"

    /// Parses an OSC 1337 payload. `nil` means "not ours, leave it alone".
    ///
    /// Legacy payloads are accepted as-is: `MinisOpenURL=<url>` predates this
    /// bus and is still emitted by the shipped `minis-open` script.
    static func parse(_ payload: String) -> MinisTerminalCommand? {
        let pieces = payload.split(separator: fieldSeparator, omittingEmptySubsequences: false)
        guard let verb = pieces.first?.trimmingCharacters(in: .whitespaces), !verb.isEmpty else {
            return nil
        }
        let args = pieces.dropFirst().map { decode(String($0)) }

        // Legacy `MinisOpenURL=<url>` has no separator after the verb, so the
        // whole payload is the first field; match the prefix, not the field.
        if verb.hasPrefix("MinisOpenURL") {
            // Three spellings have shipped: `MinisOpenURL=<url>` from
            // minis-open, `MinisOpenURL;<url>` from its older form, and the
            // same after a tab became the field separator.
            let raw = payload.dropFirst("MinisOpenURL".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: "=;\t"))
            guard !raw.isEmpty, let url = URL(string: decode(raw)) else { return nil }
            return .open(url)
        }

        switch verb {
        case "notify":
            let title = args.first ?? ""
            let body = args.dropFirst().first ?? ""
            guard !title.isEmpty || !body.isEmpty else { return nil }
            return .notify(title: title, body: body)

        case "progress":
            guard let raw = args.first, let value = Double(raw) else { return nil }
            // -1 clears the bar; everything else is a 0…1 fraction, clamped
            // rather than rejected so a helper need not police its own maths.
            return .progress(value < 0 ? -1 : min(1, value))

        case "status":
            return .status(args.first ?? "")

        case "open":
            guard let raw = args.first, !raw.isEmpty, let url = URL(string: raw) else { return nil }
            return .open(url)

        case "clipboard":
            // `clipboard set` with the value in the next field keeps a body
            // that begins with a verb name unambiguous.
            guard args.first == "set", args.count > 1 else { return nil }
            return .copy(args[1])

        case "copy":
            guard let value = args.first else { return nil }
            return .copy(value)

        case "share":
            guard let raw = args.first, !raw.isEmpty else { return nil }
            return .share(raw)

        case "ask":
            guard let prompt = args.first, !prompt.isEmpty else { return nil }
            return .ask(prompt: prompt, choices: Array(args.dropFirst()))

        case "open-url":
            guard let raw = args.first, !raw.isEmpty else { return nil }
            return .openSystem(raw)

        case "bell":
            return .bell

        default:
            return nil
        }
    }

    /// A reply a waiting helper reads from its stdin: `ESC ] 1338 ; key=value BEL`.
    static func reply(_ fields: [(String, String)]) -> String {
        "\u{1B}]" + String(replyOSC) + ";" + fields.map { "\($0.0)=\($0.1)" }.joined(separator: ";")
            + "\u{07}"
    }

    /// Percent-encodes an argument the way the helpers do (RFC 3986
    /// unreserved characters pass through). Used for the answers the app
    /// sends back, so a choice containing `;`, `=` or a newline cannot break
    /// the reply's fields.
    static func encode(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// Percent-decoding that never fails: malformed escapes stay literal so a
    /// hand-typed sequence still reads the way the author wrote it.
    static func decode(_ text: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var iterator = Array(text.utf8)[...]
        while let byte = iterator.popFirst() {
            guard byte == UInt8(ascii: "%"), iterator.count >= 2,
                  let high = hexValue(iterator.first!), 
                  let low = hexValue(Array(iterator.dropFirst())[0]) else {
                bytes.append(byte)
                continue
            }
            bytes.append(high << 4 | low)
            iterator.removeFirst(2)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

}

// MARK: - What the bridge offers

/// The verbs this build understands, printed by helpers that document
/// themselves. There is deliberately no handshake: the TTY carries host→guest
/// bytes only as answers to terminal queries (DECRQM, DA, DSR), and any other
/// reply the app wrote back would appear at the prompt as typed text — which
/// the line editor then bills to the next command.
enum MinisTerminalCapabilities {
    static let summary = "notify progress status copy share ask open open-url bell"
}
