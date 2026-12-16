import Foundation

/// Symlinks the bundled/unbuilt `mark` CLI into ~/.local/bin so it's on
/// PATH. Idempotent. Used by both `mark install` and the Settings button.
public enum MarkCLIInstall {
    /// True when ~/.local/bin/mark exists (symlink target not verified —
    /// a stale link still counts; Install… re-points it).
    public static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.local/bin/mark")
    }

    public static func perform() -> String {
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).standardized.path
        if exe.contains("/Applications/Mark.app/") {
            let link = NSHomeDirectory() + "/.local/bin/mark"
            try? FileManager.default.createDirectory(
                atPath: NSHomeDirectory() + "/.local/bin", withIntermediateDirectories: true)
            try? FileManager.default.removeItem(atPath: link)
            do {
                try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: exe)
                return "linked \(link) → \(exe)"
            } catch {
                return "symlink failed (\(error.localizedDescription)); add \(exe) to PATH by hand"
            }
        }
        return "dev build: \(exe)"
    }
}
