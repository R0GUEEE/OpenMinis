import Foundation

// Per-tool permission policy. Evaluated before preflight in
// executeSingleToolUse, so a denied call never reaches its helper.
//
// Rules are ordered; the first rule whose `tool` matches wins. `tool` is an
// exact tool name, or a prefix followed by `*` (e.g. "file_*", "*").
// No matching rule means allow, so an empty policy changes nothing.

enum ToolPolicyDecision: String, Codable, CaseIterable, Sendable {
    case allow
    case deny
}

struct ToolPolicyRule: Codable, Equatable, Sendable {
    var tool: String
    var decision: ToolPolicyDecision

    func matches(_ toolName: String) -> Bool {
        if tool == "*" { return true }
        if tool.hasSuffix("*") {
            return toolName.hasPrefix(String(tool.dropLast()))
        }
        return tool == toolName
    }
}

enum ToolPolicy {
    static let storageKey = "agent.toolPolicy.v1"

    /// Ordered rules; empty means allow everything.
    static func evaluate(_ toolName: String, rules: [ToolPolicyRule]) -> ToolPolicyDecision {
        rules.first(where: { $0.matches(toolName) })?.decision ?? .allow
    }

    /// Refusal text returned to the model in place of executing the tool.
    static func refusalMessage(for toolName: String) -> String {
        "Error: Tool '\(toolName)' is denied by the user's tool policy (Settings › Agent Tools). Do not retry it; use another approach or tell the user it is blocked."
    }

    static func decode(_ data: Data?) -> [ToolPolicyRule] {
        guard let data, let rules = try? JSONDecoder().decode([ToolPolicyRule].self, from: data) else {
            return []
        }
        return rules
    }

    static func encode(_ rules: [ToolPolicyRule]) -> Data? {
        try? JSONEncoder().encode(rules)
    }

    /// Current rules from UserDefaults. Nonisolated so the dispatcher can read it.
    nonisolated static func currentRules() -> [ToolPolicyRule] {
        decode(UserDefaults.standard.data(forKey: storageKey))
    }

    nonisolated static func isDenied(_ toolName: String) -> Bool {
        evaluate(toolName, rules: currentRules()) == .deny
    }
}
