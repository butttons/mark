---
name: mark
description: Visible macOS computer use for coding agents via Mark (CLI or MCP). Observe any app through macOS Accessibility + screenshots, click/type/key/scroll with a live on-screen cursor and glass action capsule, verify UI outcomes, and respect instant human override (mouse move pause / double-Esc abort) and destructive-action guardrails.
---

# mark

`mark` gives coding agents real eyes and hands on macOS while keeping the human
in control. Every action renders a visible lime agent cursor, target highlight
box, click ripple, and floating bottom-center orb/capsule. Moving the physical
mouse pauses control immediately (`paused_by_user`); double-pressing `Esc`
hard-stops control (`aborted_by_user`).

## Core loop: observe → act → verify

Always follow this loop. Element IDs (`e1`, `e2`, …) belong only to the latest
`mark_see` snapshot — re-observe after any UI change instead of reusing stale
IDs, and prefer element IDs over raw screen coordinates.

| Step | Goal | Call |
| --- | --- | --- |
| Preflight | Check daemon + Accessibility + Screen Recording | `mark_status` |
| Observe | Read frontmost window AX tree (+ optional PNG) | `mark_see` (add `screenshot: true` / `--shot` when visual context helps) |
| Navigate | Launch or focus target app/window/URL | `mark_open` / `mark_focus` |
| Act | Click, type, send shortcuts, scroll | `mark_click`, `mark_type`, `mark_key`, `mark_scroll` |
| Verify | Confirm the UI reached the expected state | `mark_see` or `mark_verify` (if System-1 is enabled) |
| Safety | Pre-check risky actions or halt immediately | `mark_guard`, `mark_stop`, `mark_resume` |

## Two surfaces: use whichever is available

If the `mark` MCP server is connected, prefer its 13 tools (returns screenshot
PNGs directly as MCP image blocks):

`mark_see`, `mark_click`, `mark_type`, `mark_key`, `mark_scroll`, `mark_focus`,
`mark_open`, `mark_pick`, `mark_verify`, `mark_guard`, `mark_status`,
`mark_stop`, `mark_resume`

In a shell, use the CLI (`--json` is accepted anywhere):

```sh
mark status
mark see --shot
mark click e12 --label "Save"
mark type "hello world" --target e7 --clear --submit
mark key cmd+k
mark scroll down --amount 4
mark focus Safari --window "GitHub"
mark open Calculator
```

## Safety rules (non-negotiable)

1. **Human override (`paused_by_user` / `aborted_by_user` / `human_resume_required`)**:
   - The moment any tool returns `paused_by_user`, `aborted_by_user`, or
     `human_resume_required`, **STOP IMMEDIATELY**.
   - All Mark tools (including `mark_see`, `mark_pick`, `mark_verify`, and
     `mark_guard`) are blocked while halted, and MCP agents **cannot**
     self-resume a physical human stop (`mark_resume` will return
     `human_resume_required`).
   - Do **not** retry and do **not** fall back to raw AppleScript/CGEvent
     workarounds. Ask the user to resume from **Mark menu bar → Resume Agent
     Control** (or `mark resume` in their own terminal).
2. **Destructive guardrail (`destructive_action_blocked`)**:
   - When the optional System-1 decision model is enabled, `click` / `type` /
     `key` run a pre-flight check for irreversible, financial, or external-send
     actions.
   - If blocked, stop, explain the exact action to the user, wait for explicit
     confirmation, then call `mark_resume` and retry with `confirm: true`
     (`--confirm` in CLI).
3. **Label your actions**:
   - Pass a concise human-readable `label` (`--label "Click Save"`) when
     clicking/typing/pressing keys so the on-screen action capsule tells the
     user what you are doing.

## Common recipes

### Inspect screen & click safely

```sh
mark status                                # confirm daemon alive & accessibility: granted
mark open Calculator                       # brings app to front and waits until ready
mark see --app Calculator                  # returns [e1]..[eN]
mark click e9 --label "9"
mark click e12 --label "×"
mark click e8 --label "8"
mark click e16 --label "="
mark see --app Calculator --shot           # verify visually + via AX tree
```

### Type into a specific field without leaking focus

Always pass `--target <id>` (or `target` in `mark_type`) so `markd` activates
and raises the owning app/window before typing:

```sh
mark type "Release v0.2.3 notes" --target e4 --clear --submit --label "Post note"
```

### Observe across multiple visible windows

```sh
mark see --scope screen --shot
```

### System-1 decision layer (optional — Kev / TypeSafe Jev / Cloudflare Clef)

Disabled by default; check with `mark decision`. When enabled:

```sh
mark pick "Save button"                    # returns elementId + confidence
mark click --intent "Save button"          # pick + click in one call
mark verify "settings saved toast visible" # Noul check against live AX state
mark guard "Delete repository"             # pre-flight risk score
```

## Troubleshooting

- `daemon: not running` → `open -a Mark` (or launch `/Applications/Mark.app`).
- `ax_not_trusted` / `accessibility: MISSING` → grant **Accessibility** to
  **Mark** in **System Settings → Privacy & Security → Accessibility**.
- Missing screenshots (`screen capture: MISSING`) → grant **Screen Recording**
  to **Mark** (without it, screenshots are skipped rather than black).
