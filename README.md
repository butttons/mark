<p align="left">
  <img src="app/Resources/MarkIcon.svg" alt="Mark icon" width="64" height="64" />
</p>

# Mark

Visible, Skydive-style macOS computer use for coding agents — Claude Code,
Antigravity, Pi, Codex, Cursor, and any MCP client.

Mark lets an agent observe the screen through macOS Accessibility (plus optional
Retina screenshots) and act with real input while you watch every step: a
persistent bottom-center orb morphs into a frosted glass action capsule, a lime
arrow cursor glides smoothly between targets, elements highlight before clicks
ripple, and moving your physical mouse or double-pressing `Esc` pauses or stops
the agent immediately.

Apple frameworks only, zero runtime dependencies. macOS 14+.  
Website & live interactive demos: [mark.butttons.dev](https://mark.butttons.dev)

## Let your agent set it up

Paste this into your coding agent (or send it to a colleague):

```text
Install Mark from the public repo https://github.com/butttons/mark.

Download the signed & notarized DMG from
https://github.com/butttons/mark/releases/latest (verify against SHA256SUMS),
copy Mark.app into /Applications, launch it (`open -a Mark`), and symlink the
CLI onto PATH with `/Applications/Mark.app/Contents/MacOS/mark install`.

Put the skill at ~/.agents/skills/mark/SKILL.md, fetched from
https://raw.githubusercontent.com/butttons/mark/main/skills/mark/SKILL.md.

Add the Mark MCP server to every coding agent I have installed (Claude Code,
Antigravity, Codex, Cursor, etc.):
  {"command": "mark", "args": ["mcp"]}
(or run `npx add-mcp "$(which mark) mcp" --name mark -g -y`).
If Pi is installed, also run `pi install git:github.com/butttons/mark`.

Run `mark status` to verify the daemon is alive and walk me through granting
Accessibility and Screen Recording permissions in System Settings if either is
missing.
```

## Install

### Prebuilt macOS app (recommended — signed & Apple notarized)

Download directly from [mark.butttons.dev/mark.dmg](https://mark.butttons.dev/mark.dmg)
or grab the latest GitHub Release with `SHA256SUMS` verification:

```sh
VER="0.2.4"
curl -fsSLO "https://github.com/butttons/mark/releases/download/v${VER}/mark-${VER}-macos-arm64.dmg"
curl -fsSLO "https://github.com/butttons/mark/releases/download/v${VER}/SHA256SUMS"

# verify checksum before mounting
shasum -a 256 -c SHA256SUMS

# mount, copy Mark.app to /Applications, and unmount
hdiutil attach "mark-${VER}-macos-arm64.dmg" -nobrowse -quiet
cp -R "/Volumes/Mark/Mark.app" /Applications/Mark.app
hdiutil detach "/Volumes/Mark" -quiet

# launch menu-bar daemon and symlink `mark` into ~/.local/bin
open -a Mark
/Applications/Mark.app/Contents/MacOS/mark install
export PATH="$HOME/.local/bin:$PATH"          # add to ~/.zshrc if needed
mark status
```

### Build from source (Swift 5.10+, macOS 14+)

```sh
git clone https://github.com/butttons/mark
cd mark
(cd app && swift build -c release)
app/.build/release/markd &       # menu-bar daemon (prompts for permissions on first run)
app/.build/release/mark status   # check daemon, permissions, and safety state
app/.build/release/mark see      # observe the frontmost window
```

## Use with agents

### MCP (Claude Code, Antigravity, Codex, Cursor, any MCP client)

`mark mcp` speaks JSON-RPC 2.0 over stdio with 13 tools:

`mark_see`, `mark_click`, `mark_type`, `mark_key`, `mark_scroll`, `mark_focus`,
`mark_open`, `mark_pick`, `mark_verify`, `mark_guard`, `mark_status`,
`mark_stop`, `mark_resume`.

One-command install across detected coding agents:

```sh
npx add-mcp "$(which mark) mcp" --name mark -g -y
```

Or wire it manually:

```json
{
  "mcpServers": {
    "mark": { "command": "mark", "args": ["mcp"] }
  }
}
```

- **Claude Code:** `claude mcp add mark -- mark mcp`
- **Codex:** add `[mcp_servers.mark]` with `command = "mark"` and `args = ["mcp"]` to `~/.codex/config.toml`
- **Print resolved binary path snippet:** `mark install`

### Skill

`skills/mark/SKILL.md` teaches any coding agent the **observe → act → verify**
loop, how to prefer AX element IDs over coordinates, and how to obey human
override and destructive-action guardrails. Install it without a checkout:

```sh
mkdir -p ~/.agents/skills/mark
curl -fsSL https://raw.githubusercontent.com/butttons/mark/main/skills/mark/SKILL.md \
  -o ~/.agents/skills/mark/SKILL.md
# or from a checkout: ln -s "$(pwd)/skills/mark" ~/.agents/skills/mark
```

### Pi extension

`.pi/extensions/mark.ts` registers all 13 `mark_*` tools natively in Pi (with
image blocks for screenshots and built-in stop-on-override prompt guidance):

```sh
pi install git:github.com/butttons/mark
```

It resolves the CLI via `MARK_BIN`, then `PATH`, `~/.local/bin/mark`,
`/usr/local/bin/mark`, and `app/.build/debug/mark` in a dev checkout.

## How it works

| Piece | Role |
| --- | --- |
| `markd` | Menu-bar daemon: Accessibility observation, action execution, persistent floating orb/capsule, lime agent cursor + highlight + click ripple, and passive `CGEventTap` human-override safety gate. Serves the local file-based RPC inbox (`~/.mark/rpc/`). |
| `mark` | CLI and stdio MCP server (`mark mcp`): `see`, `click`, `type`, `key`, `scroll`, `focus`, `open`, `pick`, `verify`, `guard`, `decision`, `stop`, `resume`, `status`, `settings`, `install`. |

The agent loop is always **observe → act → verify**:

```sh
mark see                             # returns numbered elements e1, e2, …
mark click e12 --label "Save"        # act (prefer element IDs over coordinates)
mark see                             # verify the result
```

Element IDs come from the most recent `mark see` snapshot. Re-run `mark see`
after any UI change instead of reusing old IDs.

## Permissions

Grant both to **Mark** (and to your terminal if you run `markd` from a shell)
in **System Settings → Privacy & Security**:

- **Accessibility** — required to read the UI tree and perform actions. Without
  it, `mark see` / actions fail with `ax_not_trusted` and `mark status` reports
  `accessibility: MISSING`.
- **Screen Recording** — required for `--shot` / `screenshot: true` captures.
  Without it screenshots are skipped (never black), and `mark status` reports
  `screen capture: MISSING`.

`mark status` (or **Mark menu bar → Permissions**) is the quickest way to verify
both.

## Visible presence & human override

Every agent action is visible on screen:

- **Persistent floating orb & glass capsule** — wakes at bottom-center on the
  first Mark call, expands into a frosted status capsule while acting/observing
  (e.g. `Clicking "Save"`, `Typing …`), morphs into a calm breathing orb between
  steps, and tucks away after idle or stop.
- **Agent cursor** — a pointy lime arrow (`#c5f137`) with crisp white rim + dark
  hairline and contextual tag glides directly between targets without
  teleporting.
- **Target highlight & click ripple** — highlights the target AX bounding box
  before clicking and radiates a ripple at the click point.

The human override safety gate is always active:

- **Move the physical mouse** during an action → control pauses immediately
  (`paused_by_user`). Synthetic events carry `0x4D41524B` so Mark never pauses
  on itself.
- **Double-press `Esc`** within 650 ms → control hard-stops (`aborted_by_user`)
  and flushes any queued actions.
- **Human-only unlock** — MCP agents and non-interactive subprocesses cannot
  self-resume a physical stop (`human_resume_required`). Only clicking
  **Resume Agent Control** in the Mark menu bar or running `mark resume` in an
  interactive terminal unlocks control.
- **Menu bar → Emergency Stop** or `mark stop` stops immediately.

When interrupted, `mark` exits non-zero with `paused_by_user` /
`aborted_by_user`, and MCP / Pi tools return `isError: true` telling the model
to **stop now, not retry, and check in with the user**.

## System-1 decision layer (optional — Kev / TypeSafe Jev / Cloudflare Clef)

Mark can optionally call a fast System-1 decision model over
`POST <baseURL>/v1/systemone` (`noul`, `choice`, and `score` questions). Works
with local **Kev** (`http://localhost:8000`), **TypeSafe Jev**
(`https://api.typesafe.ai`), and **Cloudflare Clef**. **Disabled by default.**

```sh
mark decision --enable --url http://localhost:8000 --model jev-latest
mark pick "Save button"                 # element id + confidence + top candidates
mark click --intent "Save button"       # pick and click in one step
mark verify "dialog closed"             # post-action Noul check against live AX state
mark guard "Delete repository"          # pre-flight destructive-action check
```

- **Destructive-action guardrail** — when enabled (`--guard on`, default
  threshold `0.75`), `click` / `type` / `key` run `guard` first. Risky actions
  block with `destructive_action_blocked` until the user explicitly confirms and
  the agent runs `mark resume` + retries with `--confirm` (`confirm: true`).
- **Token resolution** — config `apiKey` > `MARK_DECISION_TOKEN` >
  `TYPESAFE_API_KEY` > `JEV_API_KEY`. `mark decision` never prints raw tokens.

## CLI reference

`--json` is accepted anywhere. Failures exit non-zero with structured error codes.

```sh
mark see [--app <name>] [--scope window|screen|app] [--shot] [--all] [--max <N>] [--json]
mark click [<id|x,y>] [--intent <text>] [--right] [--double] [--mods cmd,shift] [--cgevent] [--confirm] [--label "..."] [--json]
mark type <text> [--target <id>] [--clear] [--submit] [--confirm] [--label "..."] [--json]
mark key <combo> [--confirm] [--label "..."] [--json]
mark scroll <up|down|left|right> [--amount <N>] [--target <id|x,y>] [--dx <N>] [--dy <N>] [--json]
mark focus <app> [--window <title>] [--json]
mark open <url-or-app> [--json]
mark pick <intent> [--app <name>] [--refresh] [--json]
mark verify <expected> [--app <name>] [--json]
mark guard <action> [--app <name>] [--json]
mark decision [--enable|--disable] [--url <url>] [--model <model>] [--auth-header <name>] [--token <token>|--clear-token] [--guard on|off] [--threshold <0..1>] [--json]
mark stop [--json]
mark resume [--json]
mark status [--json]
mark settings
mark install
mark mcp
mark --version | -V
```

## MCP tools

| Tool | What it does |
| --- | --- |
| `mark_see` | Observe app/window/screen, optionally appending a PNG image block. |
| `mark_click` | Click element ID, coordinates, or System-1 `intent` (supports right/double/modifiers/`forceCGEvent`/`confirm`). |
| `mark_type` | Activate target window and type text (supports `target`, `clear`, `submit`, `confirm`). |
| `mark_key` | Press a key combo like `cmd+k`, `return`, `escape` (supports `confirm`). |
| `mark_scroll` | Scroll by direction/amount or explicit `dx`/`dy`. |
| `mark_focus` | Activate an app and optionally raise a window by title. |
| `mark_open` | Open a URL, file path, or app (waits until active). |
| `mark_pick` | Fast System-1 element picker (`choice` over observed elements). |
| `mark_verify` | Fast System-1 post-action verifier (`noul` against live AX state). |
| `mark_guard` | Pre-flight destructive-action check (`noul`). |
| `mark_status` | Daemon version, permissions, and safety override state. |
| `mark_stop` | Stop/abort agent control immediately. |
| `mark_resume` | Resume control after explicit user confirmation. |

## Files

```text
~/.config/mark/config.json   preferences: launchAtLogin, onboarded, showCursor,
                             showActionPill, pauseOnMouseMove, doubleEscAbort, maxElements,
                             decision (enabled, baseURL, model, authHeader, apiKey,
                             guardDestructive, destructiveThreshold, timeoutSeconds)
~/.mark/state.json           daemon liveness + control state
~/.mark/rpc/                 local file-based RPC inbox/outbox (no sockets/ports)
~/.mark/captures/            screenshots from `mark see --shot`
```

## Releasing

```sh
./bump.sh X.Y.Z
(cd app && swift test)
BUNDLE_ID=app.mark.butttons app/Scripts/package-app.sh
(cd app/dist && shasum -a 256 "mark-X.Y.Z-macos-arm64.dmg" > SHA256SUMS)
git add -A && git commit -m "release: vX.Y.Z"
git tag vX.Y.Z && git push origin main vX.Y.Z
gh release create vX.Y.Z app/dist/mark-X.Y.Z-macos-arm64.dmg app/dist/SHA256SUMS --title "Mark vX.Y.Z" --generate-notes
```

## License

[MIT](LICENSE)
