//
//  TerminalTools.swift
//  MinisApp
//
//  Lives under iSH/Terminal because that folder is a synchronized group in the
//  project, so a new file here needs no pbxproj entry (Agent/ is a classic
//  group and every file under it is listed by hand).
//
//  The agent's window onto the terminal the user is actually using.
//
//    terminal_screen — what the live screen says, plus recent scrollback
//
//  Why this and not shell_execute: the screen is a *result*, not a command.
//  Answering "what does it say now?" with another `cat` re-runs whatever
//  produced it, reads a different moment, and can change what the user is
//  watching. Reading the emulator's grid answers the question the user asked.
//
//  Scope: it only reads. Driving the shell is what shell_execute is for, and
//  a tool that typed into the user's prompt would fight their keyboard.
//

import Foundation

enum TerminalToolName {
    static let screen = "terminal_screen"
}

enum TerminalTools {
    static func definitions() -> [AgentToolDefinition] {
        [
            AgentToolDefinition(
                name: TerminalToolName.screen,
                description: "Read the terminal the user is looking at in the Minis shell, as plain text. `mode` = \"screen\" (default) returns the visible screen; \"scrollback\" adds recent history above it. Returns an error when no terminal is open. Use this to answer questions about what is on screen right now (a build's progress, a command that is waiting for input, an error the user is pointing at) without re-running the command — re-running can read a different moment and disturbs what the user is watching.",
                parameters: [
                    "tool_title": AgentToolParam(type: .string, description: "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. 'Read the open terminal')."),
                    "mode": AgentToolParam(type: .string, description: "screen (default): the visible screen. scrollback: recent history followed by the screen.", enumValues: ["screen", "scrollback"]),
                    "lines": AgentToolParam(type: .integer, description: "How many scrollback lines to include in scrollback mode (default 200, max 2000). Ignored in screen mode."),
                ],
                required: ["tool_title"],
                propertyOrdering: ["tool_title", "mode", "lines"]
            ),
        ]
    }

    static func owns(_ name: String) -> Bool {
        name == TerminalToolName.screen
    }

    @MainActor
    static func run(name: String, args: [String: Any]) async -> (output: String, success: Bool) {
        guard name == TerminalToolName.screen else {
            return ("Error: unknown terminal tool “\(name)”.", false)
        }
        guard let snapshot = MinisTerminalHost.shared.snapshot(
                mode: (args["mode"] as? String)?.lowercased() ?? "screen",
                lines: (args["lines"] as? NSNumber)?.intValue ?? 200) else {
            return ("No terminal is open right now. The Shell is a screen the user opens; "
                    + "if they want you to look at it, ask them to open the terminal "
                    + "(minis://open_terminal). For running commands yourself, use shell_execute.", false)
        }
        return (snapshot, true)
    }
}
