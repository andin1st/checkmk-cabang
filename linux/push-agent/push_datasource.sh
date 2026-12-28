#!/usr/bin/env bash
# Data source program Checkmk: baca hasil push agent dari push-cache.
# Dipakai lewat rule "Individual program call instead of agent access".
# Argumen $1 = hostname. Data basi >300 detik dianggap host down (exit 1).
HOST="$1"
CACHE_DIR="${CMK_PUSH_CACHE:-/opt/cmkagent/push-cache}"
FILE="$CACHE_DIR/$HOST.agent"
[ -f "$FILE" ] || exit 1
age=$(( $(date +%s) - $(stat -c %Y "$FILE") ))
[ "$age" -gt 300 ] && exit 1
cat "$FILE"
