//
//  TerminalSearch.swift
//  MinisApp
//
//  Pure search over terminal text. No UIKit, no emulator state: callers pass
//  the lines in, get match positions back, and decide how to show them.
//

import Foundation

/// One match in the terminal text. `line` indexes the array passed to
/// `TerminalSearch.find`, oldest first. `range` is in UTF-16 code units of
/// that line, so it can be used with NSString / NSRange.
struct TerminalSearchMatch: Equatable {
    let line: Int
    let range: NSRange
}

enum TerminalSearch {
    /// All case-insensitive occurrences of `query`, in reading order.
    /// Empty or whitespace-only queries return no matches. Overlapping
    /// occurrences are not reported twice: the scan resumes after each hit.
    static func find(_ query: String, in lines: [String], limit: Int = 5000) -> [TerminalSearchMatch] {
        let needle = query
        guard !needle.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }

        var matches: [TerminalSearchMatch] = []
        for (index, line) in lines.enumerated() {
            let ns = line as NSString
            var start = 0
            while start < ns.length {
                let found = ns.range(
                    of: needle,
                    options: [.caseInsensitive],
                    range: NSRange(location: start, length: ns.length - start)
                )
                guard found.location != NSNotFound else { break }
                matches.append(TerminalSearchMatch(line: index, range: found))
                if matches.count >= limit { return matches }
                start = found.location + max(found.length, 1)
            }
        }
        return matches
    }

    /// Index of the next match after `current`, wrapping to the first.
    /// `current` nil means "no match selected yet": returns 0 (or nil if empty).
    static func next(from current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return 0 }
        return (current + 1) % count
    }

    /// Index of the previous match before `current`, wrapping to the last.
    static func previous(from current: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return count - 1 }
        return (current - 1 + count) % count
    }
}
