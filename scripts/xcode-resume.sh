#!/usr/bin/env bash
# xcode-resume: re-send the last user prompt into the xcode tmux session.
# Called automatically by zen-guard after a successful rotation; also runnable by hand.
set -u

DB="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db"
SESS="${XCODE_TMUX_SESSION:-xcode}"

command -v tmux >/dev/null 2>&1 || exit 0
tmux has-session -t "$SESS" 2>/dev/null || exit 0

pane_cmd=$(tmux list-panes -t "$SESS" -F '#{pane_current_command}' 2>/dev/null | head -1)
case "$pane_cmd" in
  *opencode*) ;;
  *) exit 0 ;;
esac

PANE_DIR=$(tmux display-message -t "$SESS" -p '#{pane_current_path}' 2>/dev/null || true)
PROMPT=$(python3 - "$DB" "$PANE_DIR" <<'PY' 2>/dev/null || true
import json, sqlite3, sys
db, pane_dir = sys.argv[1], sys.argv[2]
try:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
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
except Exception:
    pass
PY
)

if [ -z "$PROMPT" ]; then
  PROMPT="continue the previous task"
fi
PROMPT=$(printf '%s' "$PROMPT" | head -c 8000)

tmux send-keys -t "$SESS" -l -- "$PROMPT" || exit 1
sleep 1
tmux send-keys -t "$SESS" Enter || exit 1
echo "$(date '+%m-%d %H:%M:%S') auto-resent prompt (${#PROMPT} chars) into tmux session $SESS"
