#!/bin/sh
# Bump the version everywhere together:
#   app/Sources/MarkCore/Version.swift   (app, CLI, daemon)
#   package.json                         (Pi package)
#   workers/mark-site/package.json       (docs site)
# Usage: ./bump.sh 0.2.4
set -e
cd "$(dirname "$0")"
NEW="$1"
[ -n "$NEW" ] || { echo "usage: ./bump.sh <version>  (e.g. ./bump.sh 0.2.4)"; exit 1; }

# MARK_VERSION
sed -i '' "s/^public let MARK_VERSION = \".*\"/public let MARK_VERSION = \"$NEW\"/" app/Sources/MarkCore/Version.swift
grep -q "MARK_VERSION = \"$NEW\"" app/Sources/MarkCore/Version.swift || { echo "MARK_VERSION bump failed"; exit 1; }

# package.jsons
for p in package.json workers/mark-site/package.json; do
  python3 - "$p" "$NEW" <<'PY'
import json, sys
path, version = sys.argv[1], sys.argv[2]
d = json.load(open(path))
d["version"] = version
json.dump(d, open(path, "w"), indent=2)
with open(path, "a") as f:
    f.write("\n")
PY
  grep -q "\"version\": \"$NEW\"" "$p" || { echo "$p bump failed"; exit 1; }
done

echo "bumped everything to $NEW"
echo "next: run (cd app && swift test), commit, tag v$NEW, and push"
