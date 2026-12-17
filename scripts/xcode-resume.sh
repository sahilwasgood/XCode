#!/usr/bin/env bash
# xcode-resume: re-send the last user prompt into the xcode tmux session.
# Called automatically by zen-guard after a successful rotation; also runnable by hand.
set -u

DB="${OPENCODE_DB:-$HOME/.local/share/opencode-unlimited/lane/opencode.db}"
[ -f "$DB" ] || DB="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db"
SESS="${XCODE_TMUX_SESSION:-xcode}"

command -v tmux >/dev/null 2>&1 || exit 0
tmux has-session -t "$SESS" 2>/dev/null || exit 0

pane_is_opencode() {
  local c
  c=$(tmux list-panes -t "$SESS" -F '#{pane_current_command}' 2>/dev/null | head -1)
  case "$c" in
    *opencode*) return 0 ;;
    *) return 1 ;;
  esac
}
pane_is_opencode || exit 0

PANE_DIR=$(tmux display-message -t "$SESS" -p '#{pane_current_path}' 2>/dev/null || true)
PROMPT=$(python3 - "$DB" "$PANE_DIR" <<'PY' || true
import json, sqlite3, sys
db, pane_dir = sys.argv[1], sys.argv[2]
try:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=5)
    cur = con.cursor()
    row = None
    if pane_dir:
        row = cur.execute(
            "SELECT m.id FROM message m JOIN session s ON s.id=m.session_id "
            "WHERE json_extract(m.data,'$.role')='user' AND s.directory=? "
            "ORDER BY m.time_created DESC LIMIT 1", (pane_dir,)
        ).fetchone()
    if not row:
        row = cur.execute(
            "SELECT id FROM message WHERE json_extract(data,'$.role')='user' ORDER BY time_created DESC LIMIT 1"
        ).fetchone()
    if not row:
        sys.exit(0)
    parts = cur.execute(
        "SELECT data FROM part WHERE message_id=? ORDER BY time_created ASC, id ASC", (row[0],)
    ).fetchall()
    texts = []
    for (d,) in parts:
        try:
            j = json.loads(d)
        except Exception:
            continue
        if j.get("type") == "text" and j.get("text"):
            texts.append(j["text"])
    sys.stdout.write("\n".join(texts))
except Exception as e:
    print(f"xcode-resume: prompt lookup failed: {e}", file=sys.stderr)
PY
)

if [ -z "$PROMPT" ]; then
  echo "$(date '+%m-%d %H:%M:%S') xcode-resume: no previous user prompt found; not sending"
  exit 0
fi
PROMPT=$(printf '%s' "$PROMPT" | python3 -c 'import sys; s=sys.stdin.buffer.read().decode("utf-8","replace"); sys.stdout.write(s[:8000])') || {
  echo "$(date '+%m-%d %H:%M:%S') xcode-resume: failed to truncate prompt; not sending"
  exit 1
}
[ -n "$PROMPT" ] || exit 0

pane_is_opencode || { echo "$(date '+%m-%d %H:%M:%S') xcode-resume: pane is no longer opencode; not sending"; exit 0; }
tmux send-keys -t "$SESS" -l -- "$PROMPT" || exit 1
sleep 1
tmux send-keys -t "$SESS" Enter || exit 1
echo "$(date '+%m-%d %H:%M:%S') auto-resent prompt (${#PROMPT} chars) into tmux session $SESS"
