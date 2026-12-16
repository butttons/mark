// Single source of truth for the Mark version. Bump by hand.
// Every binary (mark, markd), the DMG name, Info.plist, state.json,
// and `mark --version` all read this — so "what's running" is never
// ambiguous between human and agent.
public let MARK_VERSION = "0.2.4"
