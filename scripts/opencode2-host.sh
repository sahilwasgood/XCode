#!/usr/bin/env bash
set -u

REAL="/home/mint/.bun/bin/opencode2"

if [ "$(ip netns identify "$$" 2>/dev/null || true)" != "ouc" ]; then
  # Stop the xcode lane, its guard/bridge, and stale tmux session so host
  # opencode2 has the shared DB to itself.
  timeout 45 bash "$HOME/.local/share/opencode-unlimited/scripts/ouc-ctl.sh" stop >/dev/null 2>&1 || true
  tmux kill-session -t xcode >/dev/null 2>&1 || true
  pkill -f 'python3 .*/scripts/xcode-bridge\.py' >/dev/null 2>&1 || true
fi

exec "$REAL" "$@"
