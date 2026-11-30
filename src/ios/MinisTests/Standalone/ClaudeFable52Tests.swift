#!/usr/bin/env swift
// [T-anthropic-fable52] Catalog entry for Claude Fable 5.2 (claude-fable-5-2):
// Anthropic                1M ctx / 128k out, adaptive-thinking only.
//
// Same situation Opus 5.5 was in before its own snapshot caught up: the id is
// not in models-dev-api.json (fable-5 and fable-5-1 are), so
// `selectableThinkingLevels` is empty for it and the `.max` ceiling has to
// come from a `ThinkingLevelCatalog` rule or Max silently vanishes from the
// picker with no error anywhere — the hazard GPT6SolLunaOpus55CatalogTests
// pins for claude-opus-5-5.
//
// Also checks that `AnthropicProvider`'s version gates need NO change for
// this id: parseClaudeVersion/offThinking are keyed on the parsed
// (major, minor) pair, so (5, 2) already takes the same `.lowEffort`
// "thinking off" path as Fable 5.1 / Opus 5.5.
//
// Run: swift ClaudeFable52Tests.swift
import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

let types = codeOnly(source("Providers/LLMTypes.swift"))
let catalog = codeOnly(source("Providers/ThinkingLevelCatalog.swift"))
let anthropicUA = codeOnly(source("Providers/Anthropic/OAuthHTTPClient.swift"))
let anthropic = codeOnly(source("Providers/Anthropic/AnthropicProvider.swift"))
guard !types.isEmpty, !catalog.isEmpty, !anthropicUA.isEmpty, !anthropic.isEmpty else {
    print("  ⏭  sources not readable from \(#filePath)")
    exit(0)
}

func atLeast(_ v: String, _ floor: String) -> Bool {
    let a = v.split(separator: ".").map { Int($0) ?? 0 }
    let b = floor.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return true
}

print("▶️  1. the catalog entry ships")
do {
    check("claude-fable-5-2 is defined",
          types.contains("static let claudeFable52 = LLMModel(")
          && types.contains("id: \"claude-fable-5-2\""))
    check("…with 1M context and 128k output",
          types.range(of: "static let claudeFable52 = LLMModel(").map {
              let tail = types[$0.upperBound...].prefix(300)
              return tail.contains("contextWindow: 1_000_000") && tail.contains("maxOutputTokens: 128_000")
          } ?? false)
    check("no manual thinking budget fields — adaptive-only, like Fable 5.1",
          types.range(of: "static let claudeFable52 = LLMModel(").map {
              let tail = types[$0.upperBound...].prefix(300)
              return !tail.contains("Budget")
          } ?? false)
}

print("\n▶️  2. it is reachable from the picker")
do {
    let anthropicList: String = {
        guard let s = types.range(of: "static let allAnthropic: [LLMModel] = ["),
              let e = types.range(of: "]", range: s.upperBound..<types.endIndex) else { return "" }
        return String(types[s.upperBound..<e.lowerBound])
    }()
    check("the Anthropic list was located", !anthropicList.isEmpty)
    check("allAnthropic carries claudeFable52", anthropicList.contains(".claudeFable52"))
    check("…and Fable 5.1 / Fable 5 are still there", anthropicList.contains(".claudeFable51") && anthropicList.contains(".claudeFable5,"))
}

print("\n▶️  3. thinking ceiling: claude-fable-5-2 reaches Max")
do {
    check("a rule covers claude-fable-5-2",
          catalog.contains("{ Self.normalizedHasPrefix($0, \"claude-fable-5-2\") }, .max)"))

    // Behavioural, not textual: port the matcher + fallback and run real ids
    // through them, same shape as GPT6SolLunaOpus55CatalogTests section 4b.
    func normalizedHasPrefix(_ id: String, _ prefix: String) -> Bool {
        id.replacingOccurrences(of: ".", with: "-").hasPrefix(prefix)
    }
    func declaredMaxLevel(for id: String) -> String? {
        if normalizedHasPrefix(id, "claude-fable-5-2") { return "max" }
        return nil
    }
    checkEq("declaredMaxLevel(claude-fable-5-2) == max", declaredMaxLevel(for: "claude-fable-5-2"), "max")
    // A proxy may return dots; the dot lands inside the prefix span here.
    checkEq("…and a dotted id that genuinely needs normalising",
            declaredMaxLevel(for: "claude-fable.5-2"), "max")
    check("the rule does not leak onto claude-fable-5-1",
          declaredMaxLevel(for: "claude-fable-5-1") == nil)
    check("…or onto claude-fable-5",
          declaredMaxLevel(for: "claude-fable-5") == nil)

    // The catalog really is missing claude-fable-5-2 — if a future snapshot
    // adds it, the rule becomes belt-and-braces rather than load-bearing.
    let catalogJSON = (try? String(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/models-dev-api.json"), encoding: .utf8)) ?? ""
    if catalogJSON.isEmpty {
        print("  ⏭  models-dev-api.json not readable")
    } else {
        check("models-dev-api.json still lacks claude-fable-5-2",
              !catalogJSON.contains("\"claude-fable-5-2\""))
        check("…while carrying claude-fable-5-1 (so the comparison is meaningful)",
              catalogJSON.contains("\"claude-fable-5-1\""))
    }
}

print("\n▶️  4. version gates need no change for (5, 2)")
do {
    func parseClaudeVersion(_ modelId: String) -> (major: Int, minor: Int)? {
        let lower = modelId.lowercased()
        guard let claudeRange = lower.range(of: "claude") else { return nil }
        let pattern = #"[-/]?(\d+)(?:[-.](\d{1,2}))?(?:\b|[^0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(claudeRange.upperBound..<lower.endIndex, in: lower)
        guard let m = regex.firstMatch(in: lower, range: range), m.numberOfRanges >= 3,
              let majorRange = Range(m.range(at: 1), in: lower),
              let major = Int(lower[majorRange]) else { return nil }
        let minor = Range(m.range(at: 2), in: lower).flatMap { Int(lower[$0]) } ?? 0
        return (major, minor)
    }
    // [T-claude5-thinking-off] Ported AnthropicProvider.offThinking(for:).
    enum OffThinking: Equatable { case omit, disabled, betweenTools, lowEffort }
    func offThinking(_ id: String) -> OffThinking {
        guard let v = parseClaudeVersion(id) else { return .omit }
        if v.major < 4 || (v.major == 4 && v.minor < 6) { return .omit }
        if v.major == 4 { return .disabled }
        if v.major == 5, id.lowercased().contains("sonnet") {
            if v.minor == 0 { return .disabled }
            if v.minor == 5 { return .betweenTools }
        }
        return .lowEffort
    }

    let v = parseClaudeVersion("claude-fable-5-2")
    checkEq("claude-fable-5-2 parses as major 5", v?.major, 5)
    checkEq("…minor 2", v?.minor, 2)
    checkEq("thinking off → lowEffort, same bucket as Fable 5.1 / Opus 5.5",
            offThinking("claude-fable-5-2"), .lowEffort)
    checkEq("Fable 5.1 unaffected", offThinking("claude-fable-5-1"), .lowEffort)
    checkEq("Opus 5.5 unaffected", offThinking("claude-opus-5-5"), .lowEffort)

    // The shipping offThinking must still be the one ported above (same
    // guard GPT6SolLunaOpus55CatalogTests uses for the disabled-gate).
    check("the shipping offThinking gate is unchanged",
          anthropic.contains("        if v.major == 5, modelId.lowercased().contains(\"sonnet\") {\n            if v.minor == 0 { return .disabled }\n            if v.minor == 5 { return .betweenTools }\n        }\n        return .lowEffort"))
}

print("\n▶️  5. claude-cli UA floor still clears")
do {
    // Fable 5.2 ships no evidence of needing a floor above Opus 5.5's
    // 2.1.280 — see the doc comment on claudeFable52 in LLMTypes.swift. This
    // just pins today's value so a future bump is a deliberate, reviewed
    // decision rather than an accidental downgrade.
    let ua: String? = {
        guard let r = anthropicUA.range(of: "\"User-Agent\": \"claude-cli/") else { return nil }
        return String(anthropicUA[r.upperBound...].prefix { $0 != " " })
    }()
    check("the claude-cli User-Agent was found", ua != nil)
    if let v = ua {
        check("…>= 2.1.280 (Opus 5.5 / Fable 5.2's floor)", atLeast(v, "2.1.280"))
        check("…>= 2.1.251 (claude-fable-5-1 still clears)", atLeast(v, "2.1.251"))
    }
}

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
