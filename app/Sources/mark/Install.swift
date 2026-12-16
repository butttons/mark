import Foundation
import MarkCore

/// Install `mark` on PATH and print the Computer Use setup instructions
/// for MCP clients (Claude, AGY) and the Pi extension. Idempotent: safe
/// to re-run after every update.
func installCLI() {
    let message = MarkCLIInstall.perform()
    print(message)
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).standardized.path
    let cli: String
    if exe.contains("/Applications/Mark.app/") {
        let binDir = NSHomeDirectory() + "/.local/bin"
        cli = binDir + "/mark"
        print("Make sure \(binDir) is on PATH (e.g. export PATH=\"$HOME/.local/bin:$PATH\")")
    } else {
        cli = exe
        print("Dev build — point PATH tools at this binary if needed:")
        print("  sudo ln -sf \(exe) /usr/local/bin/mark")
    }

    print("""

    Mark \(MARK_VERSION) — visible macOS computer use

    MCP (stdio) for Claude / AGY:
      \(MCPSetup.localAddCommand)

    Or paste this into your MCP config:
    \(MCPSetup.jsonSnippet(command: cli))

    Pi extension:
      Auto-loaded inside the mark repo from .pi/extensions/mark.ts.
      Everywhere else: \(PiExtension.installCommand())

    Setup checklist:
      1. Keep Mark running (Mark.app in the menu bar, or run: markd &).
      2. Grant Accessibility and Screen Recording in
         System Settings → Privacy & Security.
      3. Verify: mark status
      4. Try it:  mark see
    """)
}
