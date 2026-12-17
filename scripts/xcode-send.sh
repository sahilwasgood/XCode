#!/usr/bin/env bash
# xcode-send: send text (arg, file, or stdin) into the running xcode tmux pane.
# Usage:
#   xcode-send "your text"
#   xcode-send -f prompt.txt
#   echo "your text" | xcode-send
set -u

SESS="${XCODE_TMUX_SESSION:-xcode}"
command -v tmux >/dev/null 2>&1 || { echo "xcode-send: tmux not found" >&2; exit 1; }
pane_is_opencode() {
  local c
  c=$(tmux list-panes -t "$SESS" -F '#{pane_current_command}' 2>/dev/null | head -1)
  case "$c" in
    *opencode*) return 0 ;;
    *) echo "xcode-send: pane is running '${c:-unknown}', not opencode - refusing" >&2; return 1 ;;
  esac
}

tmux has-session -t "$SESS" 2>/dev/null || { echo "xcode-send: tmux session '$SESS' not running (start it with: xcode)" >&2; exit 1; }
pane_is_opencode || exit 1

TEXT=""
if [ "${1:-}" = "-f" ]; then
  [ -n "${2:-}" ] && [ -f "$2" ] || { echo "usage: xcode-send [-f file | text]" >&2; exit 2; }
  TEXT=$(cat "$2")
elif [ -n "${1:-}" ]; then
  TEXT="$1"
else
  TEXT=$(cat)
fi
[ -n "$TEXT" ] || { echo "xcode-send: empty text" >&2; exit 1; }
TEXT=$(printf '%s' "$TEXT" | python3 -c 'import sys; s=sys.stdin.buffer.read().decode("utf-8","replace"); sys.stdout.write(s[:8000])') || {
  echo "xcode-send: failed to truncate text" >&2; exit 1;
}
[ -n "$TEXT" ] || { echo "xcode-send: empty text" >&2; exit 1; }

pane_is_opencode || exit 1
tmux send-keys -t "$SESS" -l -- "$TEXT" || exit 1
sleep 1
tmux send-keys -t "$SESS" Enter || exit 1
echo "xcode-send: sent ${#TEXT} chars into tmux session $SESS"
