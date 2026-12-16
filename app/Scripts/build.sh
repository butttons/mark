#!/bin/sh
# Build wrapper: smoke tests first, then swift build.
# Version is hand-bumped in Sources/MarkCore/Version.swift (MARK_VERSION).
set -e
cd "$(dirname "$0")/.."
echo "== smoke tests =="
TEST_LOG=$(mktemp /tmp/mark-build-tests.XXXXXX)
if swift test > "$TEST_LOG" 2>&1; then
    tail -3 "$TEST_LOG"
    rm "$TEST_LOG"
else
    cat "$TEST_LOG"
    rm "$TEST_LOG"
    exit 1
fi
exec swift build "$@"
