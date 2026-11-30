import XCTest
@testable import Minis

/// [T-tool-policy] Rule matching, ordering, and persistence for ToolPolicy.
final class ToolPolicyTests: XCTestCase {

    func testEmptyPolicyAllowsEverything() {
        XCTAssertEqual(ToolPolicy.evaluate("shell_execute", rules: []), .allow)
    }

    func testExactNameDeny() {
        let rules = [ToolPolicyRule(tool: "shell_execute", decision: .deny)]
        XCTAssertEqual(ToolPolicy.evaluate("shell_execute", rules: rules), .deny)
        XCTAssertEqual(ToolPolicy.evaluate("file_write", rules: rules), .allow)
    }

    func testPrefixWildcard() {
        let rules = [ToolPolicyRule(tool: "file_*", decision: .deny)]
        XCTAssertEqual(ToolPolicy.evaluate("file_write", rules: rules), .deny)
        XCTAssertEqual(ToolPolicy.evaluate("file_edit", rules: rules), .deny)
        XCTAssertEqual(ToolPolicy.evaluate("shell_execute", rules: rules), .allow)
    }

    func testFirstMatchWins() {
        let rules = [
            ToolPolicyRule(tool: "file_read", decision: .allow),
            ToolPolicyRule(tool: "file_*", decision: .deny),
        ]
        XCTAssertEqual(ToolPolicy.evaluate("file_read", rules: rules), .allow)
        XCTAssertEqual(ToolPolicy.evaluate("file_write", rules: rules), .deny)
    }

    func testCatchAllDenyWithAllowException() {
        let rules = [
            ToolPolicyRule(tool: "memory_get", decision: .allow),
            ToolPolicyRule(tool: "*", decision: .deny),
        ]
        XCTAssertEqual(ToolPolicy.evaluate("memory_get", rules: rules), .allow)
        XCTAssertEqual(ToolPolicy.evaluate("browser_use", rules: rules), .deny)
    }

    func testRoundTripPersistence() throws {
        let rules = [
            ToolPolicyRule(tool: "shell_execute", decision: .deny),
            ToolPolicyRule(tool: "file_*", decision: .allow),
        ]
        let data = try XCTUnwrap(ToolPolicy.encode(rules))
        XCTAssertEqual(ToolPolicy.decode(data), rules)
    }

    func testCorruptStorageDecodesToEmptyPolicy() {
        XCTAssertEqual(ToolPolicy.decode(Data("not json".utf8)), [])
        XCTAssertEqual(ToolPolicy.decode(nil), [])
    }

    func testRefusalNamesTheTool() {
        XCTAssertTrue(ToolPolicy.refusalMessage(for: "shell_execute").contains("shell_execute"))
    }
}
