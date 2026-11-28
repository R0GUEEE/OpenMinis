//
//  OpenCodeTools.swift
//  MinisApp
//
//  [T-opencode-native-server] The agent's side of the local OpenCode server.
//
//  Two tools, both no-ops unless the server is installed and enabled:
//
//    opencode_status  — is it up, what version, start / stop / restart it
//    opencode_task    — hand a task to a persistent OpenCode session inside the
//                       container and return its answer
//
//  Sessions are kept between calls on purpose: OpenCode is an agent with its
//  own file context, so "keep working on that refactor" is the natural second
//  call. The session table lives in the server, not here.
//
//  Everything goes through the loopback HTTP API (see OpenCodeServerManager);
//  this file never touches the guest process directly.
//

import Foundation

enum OpenCodeToolName {
    static let status = "opencode_status"
    static let task = "opencode_task"
}

enum OpenCodeTools {

    /// Tool schemas. Registered only while the feature is enabled — a tool the
    /// model cannot use is worse than no tool at all, because it burns turns
    /// discovering the failure.
    static func definitions() -> [AgentToolDefinition] {
        [
            AgentToolDefinition(
                name: OpenCodeToolName.status,
                description: "Inspect or control the local OpenCode server running in the Shell Container. Returns whether it answers, its version, its port and the tail of its log. `action` can also start, stop or restart it. Use this when the user asks about OpenCode itself, or when opencode_task reports the server is down.",
                parameters: [
                    "tool_title": AgentToolParam(type: .string, description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Check OpenCode server status')."),
                    "action": AgentToolParam(type: .string, description: "status (default) reports; start boots the server; stop kills it; restart does both. start/stop persist the enabled flag, so the server follows the app from then on.", enumValues: ["status", "start", "stop", "restart"]),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title", "action"]
            ),
            AgentToolDefinition(
                name: OpenCodeToolName.task,
                description: "Delegate a coding task to the local OpenCode server (an autonomous coding agent running inside the Shell Container, with its own model and its own file tools). Returns OpenCode's final answer plus the session id, which you can pass as `session` to continue the same conversation. This is NOT a sub agent of this app: it has its own context, sees only the directory you name, and does not share this chat's memory. Prefer shell_execute and file tools for small, targeted work; use this when the user explicitly wants OpenCode, or for a long autonomous coding run.",
                parameters: [
                    "tool_title": AgentToolParam(type: .string, description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Ask OpenCode to refactor parser')."),
                    "task": AgentToolParam(type: .string, description: "The instruction for OpenCode, in full. It cannot see this conversation, so name the files, the goal and how to verify success."),
                    "directory": AgentToolParam(type: .string, description: "Absolute Linux directory OpenCode works in (default /root). It is the equivalent of a working directory: OpenCode reads and writes only under it."),
                    "session": AgentToolParam(type: .string, description: "Optional session id returned by a previous opencode_task call. Continue that session instead of starting a new one."),
                    "model": AgentToolParam(type: .string, description: "Optional model, as provider/model (e.g. anthropic/claude-sonnet-4). Omit to use OpenCode's own default."),
                    "timeout": AgentToolParam(type: .integer, description: "Seconds to wait for OpenCode to finish (default 600, max 3600). The task keeps running in the server if this expires; a later call with the session id can pick it up."),
                ],
                required: ["tool_title", "task"],
                propertyOrdering: ["tool_title", "task", "directory", "session", "model", "timeout"]
            ),
        ]
    }

    static func owns(_ name: String) -> Bool {
        name == OpenCodeToolName.status || name == OpenCodeToolName.task
    }

    /// Dispatch entry point. `args` is the model's raw argument dictionary.
    /// Never throws: a failure comes back as a readable string the model can
    /// act on.
    static func run(name: String, args: [String: Any]) async -> (output: String, success: Bool) {
        switch name {
        case OpenCodeToolName.status:
            return await runStatus(args: args)
        case OpenCodeToolName.task:
            return await runTask(args: args)
        default:
            return ("Error: unknown OpenCode tool “\(name)”.", false)
        }
    }

    // MARK: - Status

    private static func runStatus(args: [String: Any]) async -> (output: String, success: Bool) {
        let action = ((args["action"] as? String) ?? "status").lowercased()
        switch action {
        case "start":
            await MainActor.run { OpenCodeServerManager.shared.setEnabled(true) }
            let info = await waitForServer(seconds: 40)
            guard let info else {
                let log = await MainActor.run { OpenCodeServerManager.shared.logTail }
                return ("Error: the OpenCode server did not come up.\n\(log.isEmpty ? "" : log)", false)
            }
            return (render(info, prefix: "Started the OpenCode server."), true)
        case "stop":
            await MainActor.run { OpenCodeServerManager.shared.setEnabled(false) }
            return ("OpenCode server stopped. It stays stopped until it is enabled again.", true)
        case "restart":
            await MainActor.run { OpenCodeServerManager.shared.setEnabled(true) }
            await MainActor.run { OpenCodeServerManager.shared.restart(reason: "tool request") }
            if let info = await waitForServer(seconds: 45) {
                return (render(info, prefix: "Restarted the OpenCode server."), true)
            }
            let log = await MainActor.run { OpenCodeServerManager.shared.logTail }
            return ("Error: restart did not bring the server back.\n\(log)", false)
        default:
            var info = await waitForServer(seconds: 1)
            if info == nil {
                // One more chance: the manager may simply not have probed yet.
                await MainActor.run { OpenCodeServerManager.shared.refresh() }
                info = await waitForServer(seconds: 12)
            }
            guard let info else {
                let (enabled, installed) = await MainActor.run {
                    (OpenCodeServerManager.shared.isEnabled, OpenCodeServerManager.shared.binaryPath != nil)
                }
                let log = await MainActor.run { OpenCodeServerManager.shared.logTail }
                var lines = ["OpenCode server: NOT running.",
                             "Enabled: \(enabled ? "yes" : "no")",
                             "CLI installed: \(installed ? "yes" : "no")"]
                if !enabled { lines.append("Enable it in Settings → Developer → OpenCode Server, or call this tool with action=start.") }
                if !installed { lines.append("The CLI is not installed; the settings screen has an Install CLI button.") }
                if !log.isEmpty { lines.append("\nLast log lines:\n" + log) }
                return (lines.joined(separator: "\n"), !enabled ? true : false)
            }
            return (render(info, prefix: "OpenCode server is running."), true)
        }
    }

    private static func render(_ info: ServerSnapshot, prefix: String) -> String {
        var lines = [prefix,
                     "URL: http://127.0.0.1:\(info.port)/",
                     "Version: \(info.version ?? "unknown")"]
        if let pid = info.pid { lines.append("PID: \(pid)") }
        if let models = info.modelCount { lines.append("Models available: \(models)") }
        lines.append("")
        lines.append("Tools: `opencode_task` runs a task in this server; `session` continues an earlier one.")
        return lines.joined(separator: "\n")
    }

    // MARK: - Task

    private static func runTask(args: [String: Any]) async -> (output: String, success: Bool) {
        let task = ((args["task"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else {
            return ("Error: `task` is required and must not be empty.", false)
        }
        let directory = normalizeDirectory(args["directory"] as? String)
        let session = (args["session"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelSpec = (args["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = min(max(intArg(args["timeout"]) ?? 600, 30), 3_600)

        guard let snapshot = await waitForServer(seconds: 20) else {
            return ("Error: the local OpenCode server is not running. Call opencode_status with action=start, or enable it in Settings → Developer → OpenCode Server.", false)
        }

        let client = Client(port: snapshot.port, password: await MainActor.run { OpenCodeServerManager.password() })
        do {
            let sessionID: String
            if let session, !session.isEmpty {
                sessionID = session
            } else {
                sessionID = try await client.createSession(title: firstLine(of: task), directory: directory, model: modelSpec)
            }

            try await client.sendPrompt(sessionID: sessionID, text: task)
            let reply = try await client.waitForAnswer(sessionID: sessionID, timeout: TimeInterval(timeout))

            var output = "OpenCode session: \(sessionID)"
            if let models = snapshot.modelCount { output += " (server offers \(models) models)" }
            output += "\n---\n" + reply
            return (output, true)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return ("Error: \(message)", false)
        }
    }

    private static func normalizeDirectory(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/root" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    private static func intArg(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func firstLine(of text: String, limit: Int = 60) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    // MARK: - Server readiness

    struct ServerSnapshot {
        var port: Int
        var version: String?
        var pid: Int?
        var modelCount: Int?
    }

    /// Poll the manager until it reports a running server, or the deadline
    /// passes. Bounded and cheap: the manager's own probe does the work.
    private static func waitForServer(seconds: TimeInterval) async -> ServerSnapshot? {
        let deadline = Date().addingTimeInterval(seconds)
        let port = await MainActor.run { OpenCodeServerManager.shared.port }
        let password = await MainActor.run { OpenCodeServerManager.password() }
        repeat {
            if let info = try? await Client(port: port, password: password).info() {
                return ServerSnapshot(port: port, version: info.version, pid: info.pid,
                                      modelCount: info.modelCount)
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        } while Date() < deadline
        return nil
    }

    // MARK: - HTTP client

    /// Thin wrapper over the loopback API. One place for auth, timeouts and
    /// JSON error surfaces, so a change in the API shape is a one-file fix.
    struct Client {
        let port: Int
        let password: String

        struct Info {
            var version: String?
            var pid: Int?
            var modelCount: Int?
        }

        enum ClientError: LocalizedError {
            case notRunning
            case http(Int, String)
            case badPayload(String)
            case timedOut(String)

            var errorDescription: String? {
                switch self {
                case .notRunning: return "The OpenCode server is not reachable on 127.0.0.1."
                case .http(let code, let detail):
                    return "The OpenCode server answered HTTP \(code)\(detail.isEmpty ? "" : ": " + detail)"
                case .badPayload(let detail): return "Unexpected answer from the OpenCode server: \(detail)"
                case .timedOut(let detail): return detail
                }
            }
        }

        private var base: String { "http://127.0.0.1:\(port)" }

        private func request(_ path: String, method: String = "GET",
                             body: [String: Any]? = nil,
                             timeout: TimeInterval = 30) async throws -> (status: Int, data: Data) {
            guard let url = URL(string: base + path) else {
                throw ClientError.badPayload("invalid path \(path)")
            }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = timeout
            request.setValue(OpenCodeServerManager.basicAuth(password: password),
                             forHTTPHeaderField: "Authorization")
            request.setValue(MinisUserAgent.default, forHTTPHeaderField: "User-Agent")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw ClientError.notRunning
                }
                return (http.statusCode, data)
            } catch let error as ClientError {
                throw error
            } catch {
                throw ClientError.notRunning
            }
        }

        private func json(_ data: Data) -> Any? {
            try? JSONSerialization.jsonObject(with: data)
        }

        private func errorDetail(_ data: Data) -> String {
            if let object = json(data) as? [String: Any] {
                for key in ["message", "error", "detail"] {
                    if let text = object[key] as? String { return text }
                    if let nested = object[key] as? [String: Any], let text = nested["message"] as? String {
                        return text
                    }
                }
                if let error = object["error"] as? String { return error }
            }
            return String(data: data.prefix(400), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        func info() async throws -> Info {
            let (status, data) = try await request("/api/info", timeout: 6)
            guard (200..<300).contains(status) else {
                throw ClientError.http(status, errorDetail(data))
            }
            guard let object = json(data) as? [String: Any] else {
                throw ClientError.badPayload("/api/info did not return an object")
            }
            let nested = object["info"] as? [String: Any]
            let version = (object["version"] as? String) ?? (nested?["version"] as? String)
            return Info(version: version, pid: nil, modelCount: nil)
        }

        /// Create a session. The API takes `id` inside `model` (not `modelID`);
        /// both shapes have been seen across versions, so only the keys that
        /// are always present are sent, and the model is added when given.
        func createSession(title: String, directory: String, model: String?) async throws -> String {
            var body: [String: Any] = [
                "title": title,
                "location": ["directory": directory],
            ]
            if let model, !model.isEmpty {
                let parts = model.split(separator: "/", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    body["model"] = ["providerID": parts[0], "id": parts[1]]
                } else {
                    body["model"] = ["id": model]
                }
            }
            let (status, data) = try await request("/api/session", method: "POST", body: body, timeout: 45)
            guard (200..<300).contains(status) else {
                throw ClientError.http(status, errorDetail(data))
            }
            if let object = json(data) as? [String: Any] {
                if let id = object["id"] as? String { return id }
                if let nested = object["session"] as? [String: Any], let id = nested["id"] as? String {
                    return id
                }
            }
            throw ClientError.badPayload("POST /api/session returned no session id")
        }

        func sendPrompt(sessionID: String, text: String) async throws {
            let (status, data) = try await request("/api/session/\(sessionID)/prompt",
                                                   method: "POST",
                                                   body: ["text": text],
                                                   timeout: 60)
            guard (200..<300).contains(status) else {
                throw ClientError.http(status, errorDetail(data))
            }
        }

        /// Active session ids, or nil when the server does not expose them.
        private func activeSessions() async -> Set<String>? {
            guard let (status, data) = try? await request("/api/session/active", timeout: 8),
                  (200..<300).contains(status) else { return nil }
            guard let object = json(data) else { return nil }
            var ids = Set<String>()
            if let array = object as? [String] {
                ids.formUnion(array)
            } else if let array = object as? [[String: Any]] {
                for entry in array {
                    if let id = entry["id"] as? String { ids.insert(id) }
                }
            } else if let dict = object as? [String: Any] {
                if let array = dict["sessions"] as? [String] {
                    ids.formUnion(array)
                } else if let array = dict["active"] as? [String] {
                    ids.formUnion(array)
                } else if let id = dict["id"] as? String {
                    ids.insert(id)
                }
            }
            return ids.isEmpty && !(object is [String]) ? nil : ids
        }

        /// The newest assistant text in the session, and whether a user turn
        /// exists after it (i.e. the reply is still pending).
        private func latestAssistantText(sessionID: String) async throws -> (text: String, done: Bool) {
            let (status, data) = try await request(
                "/api/session/\(sessionID)/message?limit=20&order=desc", timeout: 20)
            guard (200..<300).contains(status) else {
                throw ClientError.http(status, errorDetail(data))
            }
            let object = json(data)
            let messages: [[String: Any]]
            if let array = object as? [[String: Any]] {
                messages = array
            } else if let dict = object as? [String: Any],
                      let array = dict["messages"] as? [[String: Any]] {
                messages = array
            } else {
                throw ClientError.badPayload("message list is not an array")
            }

            var newestAssistant = ""
            var sawUserAfterAssistant = false
            for message in messages {
                let type = (message["type"] as? String).map { $0.lowercased() }
                    ?? (message["role"] as? String)?.lowercased()
                if type == "assistant" {
                    let text = Self.assistantText(message)
                    if !text.isEmpty, newestAssistant.isEmpty { newestAssistant = text }
                    if !newestAssistant.isEmpty { break }
                } else if type == "user" {
                    sawUserAfterAssistant = true
                }
            }
            return (newestAssistant, !sawUserAfterAssistant && !newestAssistant.isEmpty)
        }

        /// Assistant text blocks: `content: [{type: "text", text: "…"}]`, with a
        /// plain `text` field as a fallback for older payloads.
        private static func assistantText(_ message: [String: Any]) -> String {
            if let blocks = message["content"] as? [[String: Any]] {
                let parts = blocks.compactMap { block -> String? in
                    guard (block["type"] as? String) == "text" else { return nil }
                    return block["text"] as? String
                }
                if !parts.isEmpty { return parts.joined(separator: "\n") }
            }
            if let text = message["text"] as? String { return text }
            return ""
        }

        /// Poll until OpenCode has produced an answer for our prompt.
        func waitForAnswer(sessionID: String, timeout: TimeInterval) async throws -> String {
            let deadline = Date().addingTimeInterval(timeout)
            var lastText = ""
            var stableRounds = 0
            var sawActive = false

            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let active = await activeSessions() {
                    if active.contains(sessionID) {
                        sawActive = true
                    } else if sawActive {
                        // It was running and now is not: one final read.
                        let (text, _) = try await latestAssistantText(sessionID: sessionID)
                        if !text.isEmpty { return String(text.prefix(60_000)) }
                    }
                }
                let (text, done) = try await latestAssistantText(sessionID: sessionID)
                if !text.isEmpty, text == lastText {
                    stableRounds += 1
                    if stableRounds >= 2 { return String(text.prefix(60_000)) }
                } else {
                    stableRounds = 0
                    lastText = text
                }
                if done, !text.isEmpty { return String(text.prefix(60_000)) }
            }
            if !lastText.isEmpty {
                return String(lastText.prefix(60_000))
                    + "\n\n[OpenCode is still working — the answer above may be incomplete. Call opencode_task again with session=\(sessionID) to continue.]"
            }
            throw ClientError.timedOut("OpenCode did not produce an answer within \(Int(timeout))s. The task may still be running: call opencode_task again with session=\(sessionID).")
        }
    }
}
