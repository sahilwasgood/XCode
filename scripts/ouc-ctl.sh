#!/usr/bin/env bash
set -u

SCRIPT_DIR=$(cd "$(dirname "$(readlink -f "$0")")" 2>/dev/null && pwd)
. "$SCRIPT_DIR/ouc-common.sh"

case "${1:-status}" in
  start|stop|restart)
    if ouc_in_target_ns; then
      echo "xcode-ctl: already inside isolated netns '$OUC_NS'; refusing lane control" >&2
      exit 1
    fi
    ;;
esac

case "${1:-status}" in
  start)
    sudo "$OUC_ROOT_BIN" start || exit 1
    mkdir -p "$OUC_USER_DATA/guard"
    setsid bash "$SCRIPT_DIR/zen-guard.sh" </dev/null >/dev/null 2>&1 &
    ;;
  stop)
    if [ -f "$OUC_USER_DATA/guard/guard.pid" ]; then
      GP=$(cat "$OUC_USER_DATA/guard/guard.pid" 2>/dev/null || true)
      if [ -n "$GP" ] && [ -r "/proc/$GP/cmdline" ] && grep -qa "zen-guard" "/proc/$GP/cmdline" 2>/dev/null; then
        kill -TERM -- "-$GP" 2>/dev/null || kill -TERM "$GP" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
          kill -0 "$GP" 2>/dev/null || break
          sleep 1
        done
        if kill -0 "$GP" 2>/dev/null; then
          kill -KILL -- "-$GP" 2>/dev/null || kill -KILL "$GP" 2>/dev/null || true
        fi
      fi
      rm -f "$OUC_USER_DATA/guard/guard.pid"
    fi
    sudo "$OUC_ROOT_BIN" stop
    ;;
  restart)
    "$0" stop
    "$0" start
    ;;
  status)
    sudo "$OUC_ROOT_BIN" status
    if [ -f "$OUC_USER_DATA/guard/guard.lock" ] && ! flock -n "$OUC_USER_DATA/guard/guard.lock" true 2>/dev/null; then
      echo "zen_guard=up"
    else
      echo "zen_guard=down"
    fi
    ;;
  *)
    echo "usage: opencode-unlimited-ctl {start|stop|restart|status}" >&2
    exit 2
    ;;
esac
