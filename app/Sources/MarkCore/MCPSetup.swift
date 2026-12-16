import Foundation

// MCP wiring via add-mcp (https://add-mcp.com) — one command writes the
// right config shape into every detected coding agent. Mark only owns
// its entry (`--name mark` local).
public enum MCPSetup {
    /// The `mark` binary that lives beside the running daemon
    /// (Contents/MacOS/mark in the app bundle, .build/debug/mark in dev).
    public static var cliPath: String {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("mark")
        return FileManager.default.fileExists(atPath: exe.path) ? exe.path : "mark"
    }

    /// `npx add-mcp "<cliPath> mcp" --name mark -g -y`
    public static var localAddCommand: String {
        "npx add-mcp \"\(cliPath) mcp\" --name mark -g -y"
    }

    /// Standalone JSON for apps configured by hand.
    public static func jsonSnippet(command: String) -> String {
        let wrap = ["mcpServers": ["mark": ["command": command, "args": ["mcp"]]]]
        guard JSONSerialization.isValidJSONObject(wrap),
              let data = try? JSONSerialization.data(withJSONObject: wrap, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
