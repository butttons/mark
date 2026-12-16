#!/bin/sh
# Dev loop: build, replace the running debug daemon, verify it answers.
# One binary, one place, no Finder hunting.
# Usage: Scripts/dev.sh
set -e
cd "$(dirname "$0")/.."
Scripts/build.sh "$@"
pkill -9 -f '.build/debug/markd' 2>/dev/null || true
pkill -x markd 2>/dev/null || true
sleep 1
python3 - <<'PYTHON'
import subprocess
with open("/tmp/markd-live.log", "a") as log:
    subprocess.Popen(["./.build/debug/markd"], stdin=subprocess.DEVNULL,
                     stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
PYTHON
sleep 2
.build/debug/mark status | head -4
PID=$(pgrep -f '\./\.build/debug/markd' | head -1)
echo "dev markd: pid $PID — $(md5 -q .build/debug/markd)"
echo "quit it any time: Scripts/dev-stop.sh"
