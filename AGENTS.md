# AGENTS.md — Mark

## Quick install & agent setup (for users and colleagues)

If a user asks you to install or wire up Mark on macOS 14+:

1. **Install signed & notarized `Mark.app` + CLI** (from latest release or `https://mark.butttons.dev/mark.dmg`):
   ```sh
   curl -fsSLO https://mark.butttons.dev/mark.dmg
   hdiutil attach mark.dmg -nobrowse -quiet
   cp -R /Volumes/Mark/Mark.app /Applications/Mark.app
   hdiutil detach /Volumes/Mark -quiet
   open -a Mark
   /Applications/Mark.app/Contents/MacOS/mark install
   ```
2. **Install the agent skill** (`skills/mark/SKILL.md`):
   ```sh
   mkdir -p ~/.agents/skills/mark
   curl -fsSL https://raw.githubusercontent.com/butttons/mark/main/skills/mark/SKILL.md \
     -o ~/.agents/skills/mark/SKILL.md
   ```
3. **Wire MCP into installed coding agents**:
   ```sh
   npx add-mcp "$(which mark) mcp" --name mark -g -y
   # or manually: {"mcpServers": {"mark": {"command": "mark", "args": ["mcp"]}}}
   # Claude Code: claude mcp add mark -- mark mcp
   ```
   For **Pi**: `pi install git:github.com/butttons/mark`.
4. **Verify**: run `mark status` — confirm `daemon: vX.Y.Z alive`, `accessibility: granted`, and `screenCapture: granted`. If either permission is missing, ask the user to grant it to **Mark** in **System Settings → Privacy & Security**.

---

## Developing on Mark — Feedback loop (follow every change)

1. Bump `MARK_VERSION` (`./bump.sh X.Y.Z` or edit `app/Sources/MarkCore/Version.swift`).
2. `app/Scripts/dev.sh` — builds, runs smoke tests, restarts daemon, prints status.
3. Confirm the **running** version, not the built one:
   `mark status` → `daemon: vX.Y.Z alive`, plus menu-bar footer shows `vX.Y.Z`.
   If stale, an old daemon is still alive — run `app/Scripts/dev-stop.sh` then `app/Scripts/dev.sh`.
4. Exercise the changed surface (`mark see`, `mark see --shot`, `mark click`/`type`/`key`/`scroll`, `mark stop`/`resume`, `mark mcp`).
5. On any hang/crash: `tail /tmp/markd-live.log`, then
   `~/Library/Logs/DiagnosticReports/markd-*.ips` (symbol frames name the file+line).
6. Never report "done" from a green build alone — only from a live verified binary.

## Version discipline

- `MARK_VERSION` in `app/Sources/MarkCore/Version.swift` is hand-bumped on **every
  behavior or UI change**. Use `./bump.sh X.Y.Z` to keep `Version.swift`,
  root `package.json`, and `workers/mark-site/package.json` in sync.
- Verify after restart: menu-bar footer, `mark status`, and `~/.mark/state.json`
  must all show the new version.
- Dev loop is `app/Scripts/dev.sh` (build + smoke tests + restart + status).
  `app/Scripts/dev-stop.sh` kills it. Never double-click Finder binaries.

## AppKit landmines (learned from crashes)

1. **No `.borderless` NSPanel with interactive subviews.** It silently kills
   `NSTextField` input and breaks subview interaction — `canBecomeKey` does
   NOT fix it. Use `.titled + .fullSizeContentView` with
   `titleVisibility = .hidden` + `titlebarAppearsTransparent = true`.
2. **No width constraints between a view and its NSStackView.** The stack
   sizes arranged subviews itself; explicit anchors crash the daemon with
   "no common ancestor" (`SIGABRT`).
3. **Tag synthetic `CGEvent`s.** `markd`'s passive `CGEventTap` watches physical
   mouse movement and double-`Esc` for instant human override. Every synthetic
   `CGEvent` posted by `ActionEngine` must carry `SafetyGate.syntheticUserData`
   (`0x4D41524B`) and call `safetyGate.noteSyntheticEvent(at:)` so Mark never
   pauses on its own input.
4. **SF Symbol names must exist.** A wrong name renders as nil (invisible
   icon, no error). Verify with a `swiftc` probe before shipping.
5. **Window teardown = pool-pop zombies.** `isReleasedWhenClosed = true`
   combined with dropping the ARC reference in `onClose`, calling
   `close()` inside a teardown call stack, or swapping `contentView`
   all over-release AppKit window internals at the next autorelease
   pool pop (`SIGSEGV` in `_NSWindowTransformAnimation dealloc` /
   `objc_release`). Rule: set `isReleasedWhenClosed = false`, tear down
   with `orderOut` only, and drop references on a LATER runloop tick
   (`DispatchQueue.main.asyncAfter`).
6. **`.formStyle(.grouped)` embeds a ScrollView** — fixed-height Settings
   windows should keep `hosting.sizingOptions = []` so tall tabs scroll
   cleanly inside the window instead of pushing off-screen.

## Architecture (one line each)

- Mark is visible, Skydive-style macOS computer use for Claude, Antigravity, Pi,
  and any MCP client.
- `mark` ↔ `markd` communicate via distributed notifications + atomic RPC files
  under `~/.mark/rpc/{req,res}/` and heartbeat `~/.mark/state.json`. No sockets.
- `markd` owns TCC permissions (Accessibility + Screen Recording), live
  `AXUIElement` snapshot cache (`e1`..`eN`), serialized `ActionEngine`,
  Skydive overlays (`AgentOverlay` + persistent orb/capsule `ActionPill`), and
  passive human-override `CGEventTap` (mouse move → pause, double-`Esc` → abort).
- Shared UI lives in `app/Sources/MarkUI` (smoke-tested via `swift test`).
  Core models/AX/RPC/SafetyGate live in `app/Sources/MarkCore`.
  CLI + stdio MCP server live in `app/Sources/mark`.
- `app/Scripts/build.sh` runs smoke tests before every build. Keep them green.
- Agent skill lives in `skills/mark/SKILL.md`.
- Pi extension lives in `.pi/extensions/mark.ts` (exposed via root
  `package.json` `@butttons/pi-mark` for `pi install git:github.com/butttons/mark`).
- Static website lives in `workers/mark-site/src` (deploy with
  `cf --profile personal deploy ./src` from `workers/mark-site`).

## Git & releases

- Single unified `main` branch on `github.com/butttons/mark`.
- Build signed + notarized DMG:
  `BUNDLE_ID=app.mark.butttons app/Scripts/package-app.sh`
  (signs app + DMG, notarizes with keychain profile `mark`, staples, runs
  `spctl`, and copies the DMG to `workers/mark-site/src/mark.dmg`).
- Generate `SHA256SUMS` and publish a GitHub Release with `gh release create`.

## Apple HIG alignment

Canonical refs: Settings, Onboarding, Menu bar, Popovers, Text fields.
Prefer native components (`NSBox`, `.popover`/`.hudWindow`/glass materials,
SF Symbols) over custom chrome.
