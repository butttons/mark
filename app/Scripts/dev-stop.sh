#!/bin/sh
# Stop the debug daemon.
pkill -9 -f '\.build/debug/markd' 2>/dev/null || true
sleep 1
pgrep -fl markd 2>/dev/null | grep -v grep | grep -v pkill || echo "dev markd stopped"
