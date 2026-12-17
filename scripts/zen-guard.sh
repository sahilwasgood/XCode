#!/usr/bin/env bash
set -u

SCRIPT_DIR=$(cd "$(dirname "$(readlink -f "$0")")" 2>/dev/null && pwd)
. "$SCRIPT_DIR/ouc-common.sh"

if ouc_in_target_ns; then
  echo "zen-guard: refusing to run inside isolated netns '$OUC_NS'" >&2
  exit 1
fi

LOGF="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/log/opencode.log"
STATE_DIR="$OUC_USER_DATA/guard"
STATE="$STATE_DIR/state.json"
GUARD_LOG="$STATE_DIR/guard.log"
COOLDOWN=75
MAX_HOP_TRIES=8

mkdir -p "$STATE_DIR"
exec 7>"$STATE_DIR/guard.lock"
flock -n 7 || exit 0
echo $$ > "$STATE_DIR/guard.pid"

glog() {
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$GUARD_LOG"
  ouc_trim_log "$GUARD_LOG"
}

state_get() {
  python3 - "$STATE" "$1" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except Exception:
    d = {"blacklist": [], "offset": 0, "last_hop": 0, "hops": 0, "current": ""}
print(d.get(sys.argv[2], ""))
PY
}

state_set() {
  (
    flock 8
    python3 - "$STATE" "$1" "$2" <<'PY' 2>/dev/null
import json, os, sys
p, k, v = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(p) as f:
        d = json.load(f)
except Exception:
    d = {"blacklist": [], "offset": 0, "last_hop": 0, "hops": 0, "current": ""}
if k in ("offset", "last_hop", "hops"):
    try:
        v = int(v)
    except Exception:
        pass
d[k] = v
tmp = f"{p}.tmp.{os.getpid()}"
with open(tmp, "w") as f:
    json.dump(d, f)
os.replace(tmp, p)
PY
  ) 8>"$STATE.lock" || glog "state update failed ($1)"
}

is_burnt() {
  python3 - "$STATE" "$1" <<'PY' 2>/dev/null
import json, sys
def m64(a):
    a = (a or "").strip()
    if ":" not in a:
        return a
    try:
        import ipaddress
        return ":".join(ipaddress.ip_address(a).exploded.split(":")[:4])
    except Exception:
        return ":".join(a.split(":")[:4])
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
except Exception:
    raise SystemExit(1)
m = m64(sys.argv[2])
raise SystemExit(0 if m and any(x and m64(x) == m for x in d.get("blacklist", [])) else 1)
PY
}

if [ ! -f "$STATE" ]; then
  OFF=0
  [ -f "$LOGF" ] && OFF=$(wc -c < "$LOGF" 2>/dev/null || echo 0)
  INO0=$(stat -c %i "$LOGF" 2>/dev/null || echo 0)
  (
    flock 8
    [ -f "$STATE" ] || printf '{"blacklist":[],"offset":%s,"last_hop":0,"hops":0,"current":"","inode":"%s"}\n' "$OFF" "$INO0" > "$STATE"
  ) 8>"$STATE.lock"
fi

glog "zen-guard up (cooldown ${COOLDOWN}s, isolated netns mode)"

while true; do
  sleep 20 7>&-
  [ -f "$OUC_RUN_DIR/net.env" ] || continue
  [ -f "$LOGF" ] || continue

  SIZE=$(wc -c < "$LOGF" 2>/dev/null || echo 0)
  OFF=$(state_get offset)
  OFF=${OFF:-0}
  INODE=$(stat -c %i "$LOGF" 2>/dev/null || echo "")
  SINODE=$(state_get inode)
  if [ -n "$INODE" ] && [ -n "$SINODE" ] && [ "$INODE" != "$SINODE" ]; then
    OFF=0
    glog "log inode changed - rescanning from start"
  fi
  [ -n "$INODE" ] && state_set inode "$INODE"
  [ "$SIZE" -lt "$OFF" ] && OFF=0
  NEWBYTES=$((SIZE - OFF))
  WALL=0
  if [ "$NEWBYTES" -gt 0 ]; then
    PAT='QuotaExceeded|FreeUsageLimitError|FreeUsageLimit|rate_limit_exceeded|RateLimitExceeded'
    if [ "$NEWBYTES" -lt 50000000 ]; then
      if tail -c +"$((OFF + 1))" "$LOGF" 2>/dev/null | grep -aqE "$PAT"; then
        WALL=1
      fi
    else
      glog "log grew $NEWBYTES bytes since last tick - scanning last 10MB"
      if tail -c 10485760 "$LOGF" 2>/dev/null | grep -aqE "$PAT"; then
        WALL=1
      fi
    fi
  fi
  state_set offset "$SIZE"

  TODAY=$(date -u +%Y%m%d)
  STORED_DAY=$(state_get day)
  if [ "$STORED_DAY" != "$TODAY" ]; then
    if [ -n "$STORED_DAY" ]; then
      (
        flock 8
        python3 - "$STATE" <<'PYEOF' 2>/dev/null || true
import json, os, sys
p = sys.argv[1]
try:
    with open(p) as f: d = json.load(f)
except Exception: d = {}
if d.get("blacklist"):
    d["blacklist"] = []
    tmp = f"{p}.tmp.{os.getpid()}"
    with open(tmp, "w") as f: json.dump(d, f)
    os.replace(tmp, p)
PYEOF
      ) 8>"$STATE.lock"
      glog "new UTC day - blacklist cleared (quota buckets reset daily)"
    fi
    state_set day "$TODAY"
  fi

  NOW=$(date +%s)
  LASTHOP=$(state_get last_hop)
  LASTHOP=${LASTHOP:-0}
  AGE=$((NOW - LASTHOP))

  if [ "$WALL" = 1 ] && [ "$AGE" -ge "$COOLDOWN" ]; then
    OLD=$(sudo -n "$OUC_ROOT_BIN" v6 7>&- 2>/dev/null || true)
    glog "wall detected - rotating (was: ${OLD:-unknown})"
    [ -n "$OLD" ] && ouc_blacklist_add "$STATE" "$OLD"
    NEW=""
    TRY=0
    while [ "$TRY" -lt "$MAX_HOP_TRIES" ]; do
      TRY=$((TRY + 1))
      V=$(sudo -n "$OUC_ROOT_BIN" hop 7>&- 2>/dev/null || true)
      if [ -z "$V" ]; then
        glog "try $TRY: tunnel repair failed"
        continue
      fi
      if is_burnt "$V"; then
        glog "try $TRY: cloudflare returned a blacklisted /64 ($V) - retrying"
        continue
      fi
      if [ -n "$OLD" ] && python3 -c "
import ipaddress,sys
def m64(a):
    a=(a or '').strip()
    if ':' not in a: return a
    try: return ':'.join(ipaddress.ip_address(a).exploded.split(':')[:4])
    except Exception: return ':'.join(a.split(':')[:4])
sys.exit(0 if m64(sys.argv[1])==m64(sys.argv[2]) else 1)
" "$V" "$OLD"; then
        glog "try $TRY: returned same /64 as before ($V) - retrying"
        continue
      fi
      NEW="$V"
      break
    done
    if [ -z "$NEW" ]; then
      glog "everything blacklisted - recycling oldest block"
      V=$(sudo -n "$OUC_ROOT_BIN" hop 7>&- 2>/dev/null || true)
      if [ -n "$V" ] && ! is_burnt "$V"; then NEW="$V"; fi
    fi
    if [ -n "$NEW" ]; then
      NOW=$(date +%s)
      state_set last_hop "$NOW"
      state_set current "$NEW"
      HN=$(
        (
          flock 8
          python3 - "$STATE" "$NOW" <<'PYEOF' 2>/dev/null
import json, os, sys
p, now = sys.argv[1], int(sys.argv[2])
try:
    with open(p) as f: d = json.load(f)
except Exception: d = {}
hops = [x for x in d.get("hop_times", []) if now - int(x) < 1800] + [now]
d["hop_times"] = hops[-10:]
tmp = f"{p}.tmp.{os.getpid()}"
with open(tmp, "w") as f: json.dump(d, f)
os.replace(tmp, p)
print(len(hops))
PYEOF
        ) 8>"$STATE.lock" || echo 0
      )
      if [ "${HN:-0}" -ge 3 ] 2>/dev/null; then
        printf 'BLOATED SESSION SUSPECTED\n%s: %s rotations in 30 min; quota still hitting after rotation.\nAction: open a FRESH xcode session (new chat) and continue there; a long session keeps burning calls even on a fresh IP.\n' "$(date '+%m-%d %H:%M:%S')" "$HN" > "$STATE_DIR/alert.txt"
        glog "ALERT: $HN rotations in 30 min - session may be bloated; see guard/alert.txt"
      fi
      H=$(state_get hops)
      H=${H:-0}
      H=$((H + 1))
      state_set hops "$H"
      glog "rotated #$H: ${OLD:-?} -> $NEW"
      if [ -x "$SCRIPT_DIR/xcode-resume.sh" ]; then
        ( sleep 5; bash "$SCRIPT_DIR/xcode-resume.sh" >> "$GUARD_LOG" 2>&1 ) &
      fi
    else
      glog "rotation failed - keeper will keep tunnel alive, retrying next tick"
    fi
  elif [ "$WALL" = 1 ]; then
    glog "wall seen but in cooldown (${AGE}s < ${COOLDOWN}s)"
  fi
done
