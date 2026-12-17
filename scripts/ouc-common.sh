#!/usr/bin/env bash

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$HOME/.local/bin:$HOME/.opencode/bin:${PATH:-}"

OUC_BRAND="opencode-unlimited"
OUC_NS="ouc"
OUC_VETH_H="veth-ouc-h"
OUC_VETH_N="veth-ouc-n"
OUC_RUN_DIR="/run/$OUC_BRAND"
OUC_WARP_RUN="$OUC_RUN_DIR/warp"
OUC_WARP_STATE="/var/lib/$OUC_BRAND/warp"
OUC_LOG_DIR="/var/log/$OUC_BRAND"
OUC_LIBEXEC="/usr/local/libexec/$OUC_BRAND"
OUC_ROOT_BIN="/usr/local/bin/ouc-root"
OUC_USER_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/$OUC_BRAND"

ouc_find_bin() {
  local name="$1" p
  shift
  for p in "$@"; do
    [ -n "$p" ] && [ -x "$p" ] && { printf '%s\n' "$p"; return 0; }
  done
  command -v "$name" 2>/dev/null && return 0
  for p in "/opt/$OUC_BRAND/bin/$name" "/usr/local/bin/$name" "/usr/bin/$name" "/usr/sbin/$name" "$HOME/.local/bin/$name"; do
    [ -x "$p" ] && { printf '%s\n' "$p"; return 0; }
  done
  return 1
}

ouc_warp_bin() {
  ouc_find_bin warp-cli "${OUC_WARP_BIN:-}"
}

ouc_warp_svc_bin() {
  ouc_find_bin warp-svc "${OUC_WARP_SVC:-}"
}

ouc_w() {
  local wb
  wb=$(ouc_warp_bin) || return 1
  STATE_DIRECTORY="$OUC_WARP_STATE" RUNTIME_DIRECTORY="$OUC_WARP_RUN" timeout 15 "$wb" --accept-tos "$@" >/dev/null 2>&1 && return 0
  STATE_DIRECTORY="$OUC_WARP_STATE" RUNTIME_DIRECTORY="$OUC_WARP_RUN" timeout 15 "$wb" "$@" >/dev/null 2>&1
}

ouc_wo() {
  local wb
  wb=$(ouc_warp_bin) || return 1
  STATE_DIRECTORY="$OUC_WARP_STATE" RUNTIME_DIRECTORY="$OUC_WARP_RUN" timeout 15 "$wb" --accept-tos "$@" 2>/dev/null && return 0
  STATE_DIRECTORY="$OUC_WARP_STATE" RUNTIME_DIRECTORY="$OUC_WARP_RUN" timeout 15 "$wb" "$@" 2>/dev/null
}

ouc_in_target_ns() {
  [ "$(ip netns identify "$$" 2>/dev/null || true)" = "$OUC_NS" ]
}

ouc_same64() {
  python3 - "$1" "$2" <<'PY'
import ipaddress, sys
def m64(a):
    a = (a or "").strip()
    if ":" not in a:
        return a
    try:
        return ":".join(ipaddress.ip_address(a).exploded.split(":")[:4])
    except Exception:
        return ":".join(a.split(":")[:4])
a, b = m64(sys.argv[1]), m64(sys.argv[2])
raise SystemExit(0 if a and a == b else 1)
PY
}

ouc_trim_log() {
  local f="$1" max="${2:-1048576}" sz tmp
  [ -f "$f" ] || return 0
  sz=$(wc -c < "$f" 2>/dev/null || echo 0)
  [ "${sz:-0}" -gt "$max" ] || return 0
  tmp=$(mktemp "${f}.tmp.XXXXXX" 2>/dev/null) || return 0
  if tail -c 262144 "$f" > "$tmp" 2>/dev/null; then
    cat "$tmp" > "$f" 2>/dev/null || true
  fi
  rm -f "$tmp" 2>/dev/null || true
}

ouc_blacklist_add() {
  local state_file="$1" addr="$2"
  [ -n "$addr" ] || return 0
  mkdir -p "$(dirname "$state_file")"
  (
    flock 8
    python3 - "$state_file" "$addr" <<'PY' 2>/dev/null
import json, os, sys
def m64(a):
    a = (a or "").strip()
    if ":" not in a:
        return a
    try:
        import ipaddress
        return ":".join(ipaddress.ip_address(a).exploded.split(":")[:4])
    except Exception:
        return ":".join(a.split(":")[:4])
p, addr = sys.argv[1], sys.argv[2]
try:
    with open(p) as f:
        d = json.load(f)
except Exception:
    d = {"blacklist": [], "offset": 0, "last_hop": 0, "hops": 0, "current": ""}
m = m64(addr)
if m:
    d["blacklist"] = [x for x in d.get("blacklist", []) if x and m64(x) != m] + [m]
    d["blacklist"] = d["blacklist"][-200:]
tmp = f"{p}.tmp.{os.getpid()}"
with open(tmp, "w") as f:
    json.dump(d, f)
os.replace(tmp, p)
PY
  ) 8>"$state_file.lock"
}
