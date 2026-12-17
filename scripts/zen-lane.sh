#!/usr/bin/env bash
set -u

SCRIPT_DIR=$(cd "$(dirname "$(readlink -f "$0")")" 2>/dev/null && pwd)
. "$SCRIPT_DIR/ouc-common.sh"

if ouc_in_target_ns; then
  echo "xcode: already inside isolated netns '$OUC_NS'; refusing nested lane launch" >&2
  exit 1
fi

REAL="${OUC_REAL_BIN:-$HOME/.opencode/bin/opencode}"
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
SHIM_PATH=$(readlink -f "$HOME/.local/bin/opencode" 2>/dev/null || true)

if [ ! -x "$REAL" ] || [ "$(readlink -f "$REAL" 2>/dev/null || true)" = "$SELF" ] || [ "$(readlink -f "$REAL" 2>/dev/null || true)" = "$SHIM_PATH" ]; then
  REAL=""
  for c in "$HOME/.opencode/bin/opencode" "$OUC_USER_DATA/real-opencode" "$HOME/.local/bin/opencode" /usr/local/bin/opencode /usr/bin/opencode /usr/sbin/opencode; do
    RC=$(readlink -f "$c" 2>/dev/null || echo "$c")
    if [ -x "$c" ] && [ "$RC" != "$SELF" ] && [ "$RC" != "$SHIM_PATH" ]; then
      REAL="$c"
      break
    fi
  done
fi
[ -x "$REAL" ] || { echo "opencode binary not found" >&2; exit 1; }

[ "${OUC_DIRECT:-0}" = 1 ] && exec "$REAL" "$@"

# Run inside a dedicated tmux session so zen-guard can auto-resend the last
# prompt after a rotation (tmux send-keys). Skipped inside tmux already,
# without a tty, or when XCODE_NO_TMUX=1.
if [ -z "${TMUX:-}" ] && [ "${XCODE_NO_TMUX:-0}" != 1 ] && [ -t 0 ] && [ -t 1 ] && command -v tmux >/dev/null 2>&1; then
  if tmux has-session -t xcode 2>/dev/null; then
    exec tmux attach-session -t xcode
  fi
  exec tmux new-session -s xcode -n XCode -- env OUC_REAL_BIN="$REAL" bash "$SCRIPT_DIR/zen-lane.sh" "$@"
fi

sudo "$OUC_ROOT_BIN" start >/dev/null 2>&1 || {
  echo "failed to start isolated warp lane" >&2
  exit 1
}

# Preflight: never launch into a dead tunnel (Connected status can lie while
# egress is broken). One automatic hop if the first probe fails.
# Tunnel may still be Connecting right after a hop/rotation: give the keeper
# a few cycles to finish instead of refusing the launch immediately.
for _try in 1 2 3 4 5 6 7 8 9 10 11 12; do
  sudo "$OUC_ROOT_BIN" status 2>/dev/null | grep -q "warp_status=Status update: Connected" && break
  [ -n "$(timeout 25 sudo "$OUC_ROOT_BIN" v6 2>/dev/null || true)" ] && break
  sleep 5
done

V6=$(timeout 25 sudo "$OUC_ROOT_BIN" v6 2>/dev/null || true)
if [ -z "$V6" ]; then
  echo "xcode: egress probe failed, rotating tunnel..." >&2
  timeout 180 sudo "$OUC_ROOT_BIN" hop >/dev/null 2>&1 || echo "xcode: tunnel rotation failed" >&2
  V6=$(timeout 25 sudo "$OUC_ROOT_BIN" v6 2>/dev/null || true)
  if [ -z "$V6" ]; then
    echo "xcode: still no egress in isolated lane; refusing to launch" >&2
    exit 1
  fi
fi

# The lane uses the single shared DB: kill all other opencode runtimes and
# DB holders first so only the lane uses the DB.
python3 "$SCRIPT_DIR/xcode-db-exclusive.py" "${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db" || {
  echo "xcode: failed to make lane the sole opencode DB user" >&2
  exit 1
}

GUARD_DIR="$OUC_USER_DATA/guard"
mkdir -p "$GUARD_DIR"
setsid bash "$SCRIPT_DIR/zen-guard.sh" </dev/null >/dev/null 2>&1 &
# Session Keeper bridge: expose the in-namespace opencode server on the host
# veth so the keeper can nudge xcode-lane sessions. Self-singleton via flock.
if [ -f "$SCRIPT_DIR/xcode-bridge.py" ]; then
  setsid python3 "$SCRIPT_DIR/xcode-bridge.py" </dev/null >/dev/null 2>&1 &
fi

ENVF=$(mktemp "${TMPDIR:-/tmp}/ouc-env.XXXXXX") || { echo "xcode: mktemp failed" >&2; exit 1; }
trap 'rm -f "$ENVF"' EXIT
chmod 0600 "$ENVF" || exit 1
env -0 > "$ENVF" || exit 1

if [ -n "${TMUX:-}" ]; then
  printf '\033]2;XCode \u2014 Made by @sahilwasgood\007'
  printf '\n  XCode\n  Made by @sahilwasgood\n\n'
  sleep 1
fi
sudo "$OUC_ROOT_BIN" enter "$ENVF" "$REAL" "$@"
rc=$?
rm -f "$ENVF"
trap - EXIT
# Release the shared DB if the lane server outlives the TUI.
python3 "$SCRIPT_DIR/xcode-db-exclusive.py" "${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db" --netns "/var/run/netns/$OUC_NS" >/dev/null 2>&1 || true
exit $rc
