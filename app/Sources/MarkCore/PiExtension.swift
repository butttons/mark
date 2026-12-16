import Foundation

// Pi extension install: one canonical source —
// `pi install git:github.com/butttons/mark` — which writes a git entry
// into ~/.pi/agent/settings.json. The extension itself lives in the repo's
// .pi/extensions/ (auto-loaded for sessions inside the repo, never bundled
// in the DMG). Detection matches the git source only: stale local-path
// entries (e.g. a relative .build path) must NOT count, or the Settings UI
// claims "registered" with nothing live.
public enum PiExtension {
    /// True when pi's user settings already reference the package at `packageURL`.
    /// Local-path sources are stored as plain path strings (possibly relative or
    /// file:-prefixed), so compare standardized paths on a "source resolves to or
    /// lives under the package dir" basis.
    public static func isInstalled(packageURL: URL) -> Bool {
        guard let data = FileManager.default.contents(atPath: settingsPath().path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packages = root["packages"] as? [[String: Any]]
        else { return false }
        let target = packageURL.standardizedFileURL.path
        for pkg in packages {
            guard let source = pkg["source"] as? String else { continue }
            let paths = candidatePaths(source)
            if paths.contains(where: { $0 == target || $0.hasPrefix(target + "/") }) {
                return true
            }
        }
        return false
    }

    /// Shell command that registers the package with pi (user settings).
    /// Canonical source — keep in sync with isGitInstalled() and the README.
    public static func installCommand() -> String {
        "pi install git:github.com/butttons/mark"
    }

    /// True when pi settings reference the package by its canonical git/npm
    /// source. Deliberately NOT a "mark-cli" substring match: that also hits
    /// stale local-path entries (e.g. "../../Work/mark-cli/.build/…"), which
    /// made Settings report "registered" with no live extension.
    public static func isGitInstalled() -> Bool {
        guard let data = FileManager.default.contents(atPath: settingsPath().path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packages = root["packages"] as? [Any] else { return false }
        return packages.contains {
            if let s = $0 as? String { return isCanonicalSource(s) }
            if let d = $0 as? [String: Any], let s = d["source"] as? String {
                return isCanonicalSource(s)
            }
            return false
        }
    }

    private static func isCanonicalSource(_ s: String) -> Bool {
        if s.contains("pi-mark") { return true } // npm: @butttons/pi-mark
        // Repo is github.com/butttons/mark — the pre-rename mark-cli slug
        // is stale and must NOT count (its tail after "butttons/mark"
        // starts with "-cli", anything live ends there or continues
        // with . / # : ? for .git, subpaths, refs).
        guard let r = s.range(of: "butttons/mark") else { return false }
        let tail = s[r.upperBound...]
        return tail.isEmpty || tail.hasPrefix(".") || tail.hasPrefix("/")
            || tail.hasPrefix("#") || tail.hasPrefix(":") || tail.hasPrefix("?")
    }

    static func settingsPath() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pi/agent/settings.json")
    }

    /// Turn a settings `source` string into absolute path candidates.
    static func candidatePaths(_ source: String) -> [String] {
        var raw = source
        for prefix in ["file://", "file:"] where raw.hasPrefix(prefix) {
            raw = String(raw.dropFirst(prefix.count))
        }
        guard raw.hasPrefix("/") || raw.hasPrefix("~") || !raw.contains(":") else {
            return [] // npm:/git:/http sources aren't local
        }
        let expanded = raw.hasPrefix("~")
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(String(raw.dropFirst(2))).path
            : raw
        var paths = [URL(fileURLWithPath: expanded).standardizedFileURL.path]
        // Relative sources resolve against the settings file they appear in.
        let settingsDir = settingsPath().deletingLastPathComponent()
        paths.append(settingsDir.appendingPathComponent(raw).standardizedFileURL.path)
        return paths
    }
}
