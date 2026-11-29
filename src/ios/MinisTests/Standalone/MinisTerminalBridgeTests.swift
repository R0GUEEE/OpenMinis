// [T-terminal-bridge] The terminal command bus.
//
// The guest sends commands as OSC 1337 payloads from shell helpers
// (`minis-notify`, `minis-clipboard`, `minis-share`, `minis-ask`). A framing
// mistake is invisible: the sequence is stripped from the screen, so a
// mis-parsed payload either does nothing or does the wrong thing silently.
//
//   A. Every verb the helpers emit parses, in the exact field order they
//      produce, including percent-encoded UTF-8 and an empty body.
//   B. Framing cannot be escaped: a body holding a `;` or a newline travels
//      inside its field, and an unknown verb is dropped, never guessed at.
//   C. The legacy `MinisOpenURL=<url>` payload still routes to the preview.
//
// The bridge has no UIKit/SwiftUI dependency, so it is compiled alone here
// with the host compiler's Swift and the checks run against the real type.
//
// Standalone, from src/ios: `swift MinisTests/Standalone/MinisTerminalBridgeTests.swift`

import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    if ok { print("  ✅ \(label)") } else { print("  ❌ \(label)"); failures += 1 }
}

let bridge = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("iSH/Terminal/MinisTerminalBridge.swift")
guard FileManager.default.fileExists(atPath: bridge.path) else {
    print("run this from src/ios (MinisTerminalBridge.swift not found)")
    exit(1)
}

// `raw` is a Swift string literal body: the harness is one flat list of
// (label, expression) pairs so a failing line names itself.
let cases: [(String, String)] = [
    ("decode semicolon and space", #"MinisTerminalBridge.decode("a%3Bb%20c") == "a;b c""#),
    ("decode utf8", #"MinisTerminalBridge.decode("%E9%80%9A%E7%9F%A5") == "通知""#),
    ("decode keeps a bare percent", #"MinisTerminalBridge.decode("100%") == "100%""#),
    ("decode keeps a truncated escape", #"MinisTerminalBridge.decode("a%2") == "a%2""#),
    ("encode round-trips a choice", #"MinisTerminalBridge.decode(MinisTerminalBridge.encode("Two; words\n")) == "Two; words\n""#),

    ("notify", #"MinisTerminalBridge.parse("notify\tT\tb") == .notify(title: "T", body: "b")"#),
    ("notify with empty body", #"MinisTerminalBridge.parse("notify\tT\t") == .notify(title: "T", body: "")"#),
    ("notify body keeps a semicolon", #"MinisTerminalBridge.parse("notify\tT\ta%3Bb") == .notify(title: "T", body: "a;b")"#),
    ("notify body keeps a newline", #"MinisTerminalBridge.parse("notify\tT\ta%0Ab") == .notify(title: "T", body: "a\nb")"#),
    ("notify needs a field", #"MinisTerminalBridge.parse("notify") == nil"#),

    ("progress", #"MinisTerminalBridge.parse("progress\t0.5") == .progress(0.5)"#),
    ("progress clamps above 1", #"MinisTerminalBridge.parse("progress\t3") == .progress(1)"#),
    ("progress -1 clears", #"MinisTerminalBridge.parse("progress\t-1") == .progress(-1)"#),
    ("progress rejects text", #"MinisTerminalBridge.parse("progress\tabc") == nil"#),

    ("status", #"MinisTerminalBridge.parse("status\tBuilding") == .status("Building")"#),
    ("status empty clears", #"MinisTerminalBridge.parse("status\t") == .status("")"#),

    ("copy", #"MinisTerminalBridge.parse("copy\thello") == .copy("hello")"#),
    ("clipboard set", #"MinisTerminalBridge.parse("clipboard\t\tset\thello") == .copy("hello")"#),
    ("clipboard without set", #"MinisTerminalBridge.parse("clipboard\t\thello") == nil"#),

    ("share path", #"MinisTerminalBridge.parse("share\t/var/minis/shared/x.pdf") == .share("/var/minis/shared/x.pdf")"#),
    ("ask", #"MinisTerminalBridge.parse("ask\tDeploy?\tYes\tNo") == .ask(prompt: "Deploy?", choices: ["Yes", "No"])"#),
    ("ask with no choices", #"MinisTerminalBridge.parse("ask\tSure?") == .ask(prompt: "Sure?", choices: [])"#),
    ("ask needs a prompt", #"MinisTerminalBridge.parse("ask\t") == nil"#),

    ("bell", #"MinisTerminalBridge.parse("bell") == .bell"#),
    ("open-url", #"MinisTerminalBridge.parse("open-url\tmailto:a%40b") == .openSystem("mailto:a@b")"#),
    ("open", #"MinisTerminalBridge.parse("open\thttps://example.com") == .open(URL(string: "https://example.com")!)"#),

    ("legacy MinisOpenURL equals", #"MinisTerminalBridge.parse("MinisOpenURL=https://example.com") == .open(URL(string: "https://example.com")!)"#),
    ("legacy MinisOpenURL field", #"MinisTerminalBridge.parse("MinisOpenURL;minis://workspace/a.md") == .open(URL(string: "minis://workspace/a.md")!)"#),

    ("unknown verb dropped", #"MinisTerminalBridge.parse("SetUserVar\tx=1") == nil"#),
    ("empty payload dropped", #"MinisTerminalBridge.parse("") == nil"#),
    ("iTerm2 verb dropped", #"MinisTerminalBridge.parse("SetMark") == nil"#),
    // A `;` inside a body used to shift every field after it; a newline broke
    // the line the helper printed on. Neither can survive encoding.
    ("semicolon in a field stays in the field", #"MinisTerminalBridge.parse("notify\tT\ta%3Bb\tc") == .notify(title: "T", body: "a;b")"#),
    ("legacy semicolon spelling still opens", #"MinisTerminalBridge.parse("MinisOpenURL;https://example.com") == .open(URL(string: "https://example.com")!)"#),
]

let harness = """
import Foundation
var bad = 0
let checks: [(String, Bool)] = [
""" + cases.map { indent, expr in "    (\(swiftLiteral(indent)), \(expr))," }.joined(separator: "\n") + """
]
for (label, ok) in checks where !ok { print("FAIL: \\(label)"); bad += 1 }
print("RESULT \\(bad)/\\(checks.count)")
exit(Int32(bad))
"""

func swiftLiteral(_ value: String) -> String {
    "\"" + value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("bridge-test-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let harnessURL = dir.appendingPathComponent("main.swift")
try harness.write(to: harnessURL, encoding: .utf8)
let binary = dir.appendingPathComponent("bridge-test")

let compile = Process()
compile.executableURL = URL(fileURLWithPath: "/usr/bin/env")
compile.arguments = ["swiftc", "-O", bridge.path, harnessURL.path, "-o", binary.path]
let compileErrors = Pipe()
compile.standardError = compileErrors
try compile.run()
compile.waitUntilExit()
let compileLog = String(data: compileErrors.fileHandleForReading.readDataToEndOfFile(),
                        encoding: .utf8) ?? ""
check("bridge compiles without the app", compile.terminationStatus == 0)
if compile.terminationStatus != 0 {
    print(compileLog)
    exit(1)
}

let run = Process()
run.executableURL = binary
let output = Pipe()
run.standardOutput = output
try run.run()
let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
run.waitUntilExit()

var ranEveryCase = false
for line in text.split(separator: "\n") {
    if line.hasPrefix("FAIL: ") {
        print("  ❌ \(line.dropFirst(6))")
        failures += 1
    }
    if let count = text.range(of: "RESULT \\(\\d+)/\\(\\d+)", options: .regularExpression) {
        ranEveryCase = text[count].hasSuffix("/\(cases.count)")
    }
}
check("all \(cases.count) cases parsed", ranEveryCase)
check("no case failed", run.terminationStatus == 0)

try? FileManager.default.removeItem(at: dir)
print(failures == 0 ? "\nOK" : "\n\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
