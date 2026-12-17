#!/usr/bin/env bash
set -u

SCRIPT_DIR=$(cd "$(dirname "$(readlink -f "$0")")" 2>/dev/null && pwd)
. "$SCRIPT_DIR/ouc-common.sh"

ok()   { echo -e "  \e[32m✓\e[0m $*"; }
warn() { echo -e "  \e[33m!\e[0m $*"; }
bad()  { echo -e "  \e[31m✗\e[0m $*"; }

if [ -f "$OUC_USER_DATA/guard/alert.txt" ]; then
  warn "guard alert (see ~/.local/share/opencode-unlimited/guard/alert.txt):"
  sed 's/^/    /' "$OUC_USER_DATA/guard/alert.txt" 2>/dev/null | head -4
fi
LOGF="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/log/opencode.log"
if [ -f "$LOGF" ]; then
  LSZ=$(wc -c < "$LOGF" 2>/dev/null || echo 0)
  warn "opencode.log size: $((LSZ / 1048576)) MB (guard scans tail if it grows >50 MB between ticks)"
fi
MTU=$(sudo ip -n "$OUC_NS" link show CloudflareWARP 2>/dev/null | grep -oE "mtu [0-9]+" | awk '{print $2}')
GV6=$(sudo ip -n "$OUC_NS" -6 addr show dev CloudflareWARP 2>/dev/null | grep -c "inet6 2606:")
if [ -n "$MTU" ] && [ "$MTU" -lt 1361 ] 2>/dev/null; then
  warn "tunnel MTU $MTU < 1361: warp-svc may disable IPv6 on the tunnel (PMTU rule); egress check below shows the effective family"
fi
[ "${GV6:-0}" = "0" ] && warn "no global IPv6 on isolated tunnel; running IPv4 fallback pinning"

echo ""
echo "  ============================="
echo "  XCode - doctor"
echo "  ============================="
echo ""

if ! sudo -n "$OUC_ROOT_BIN" status >/dev/null 2>&1; then
  warn "sudo -n ouc-root status failed - zen-guard rotation (sudo -n hop) will silently fail"
fi
ST_RAW=$(sudo -n "$OUC_ROOT_BIN" status 2>/dev/null || true)
get_kv() { printf '%s\n' "$ST_RAW" | awk -F= -v k="$1" '$1==k {print substr($0, index($0,"=")+1)}'; }

NS=$(get_kv netns)
WSVC=$(get_kv warp_svc)
KEEP=$(get_kv keeper)
LG=$(get_kv leakguard)
WST=$(get_kv warp_status)
OUC_V6=$(get_kv ouc_v6)

[ "$NS" = up ]   && ok "isolated netns ($OUC_NS)" || bad "isolated netns down - run opencode-unlimited-ctl start"
[ "$WSVC" = up ] && ok "warp-svc (isolated)"    || bad "warp-svc down - run opencode-unlimited-ctl start"
[ "$KEEP" = up ] && ok "keeper daemon"          || bad "keeper down - run opencode-unlimited-ctl start"
[ "$LG" = up ]   && ok "kill-switch inside $OUC_NS" || bad "kill-switch missing inside $OUC_NS"

if echo "$WST" | grep -q Connected; then
  ok "warp tunnel: connected"
elif [ -n "$OUC_V6" ]; then
  warn "warp tunnel status '${WST:-unknown}' but egress works ($OUC_V6) - PMTU checks lagging, traffic is flowing"
else
  bad "warp tunnel: ${WST:-unknown}"
fi

if [ -n "$OUC_V6" ]; then
  FIRST=$(echo "$OUC_V6" | cut -d: -f1-4)
  case "$OUC_V6" in
    2606:*|2a09:*) ok "opencode egress (warp): ${FIRST}::/64" ;;
    *.*) ok "opencode egress (warp v4): $OUC_V6" ;;
    *) bad "opencode egress NOT warp ($OUC_V6)" ;;
  esac
else
  bad "no egress inside $OUC_NS (tunnel down or kill-switch blocking)"
fi

HOST_V4=$(curl -fsS -m 5 https://api.ipify.org 2>/dev/null || true)
HOST_V6=$(curl -fsS -m 5 https://api64.ipify.org 2>/dev/null || true)
if [ -n "$HOST_V4" ] && [ "$HOST_V4" = "$OUC_V6" ]; then
  warn "host v4 matches ouc egress (v4 fallback may be sharing host exit)"
fi
if [ -n "$HOST_V6" ] && [ "$HOST_V6" = "$OUC_V6" ]; then
  warn "host v6 matches ouc v6 (host may have another VPN/WARP active)"
else
  ok "host network untouched (v4=${HOST_V4:-n/a}, v6=${HOST_V6:-n/a})"
fi

if [ -f /etc/resolv.conf ] && grep -qi "cloudflare-warp" /etc/resolv.conf 2>/dev/null; then
  warn "host /etc/resolv.conf mentions cloudflare-warp"
else
  ok "host /etc/resolv.conf untouched"
fi

GUARD_LOCK="$OUC_USER_DATA/guard/guard.lock"
if [ -f "$GUARD_LOCK" ] && ! flock -n "$GUARD_LOCK" true 2>/dev/null; then
  ok "zen-guard watcher running"
else
  warn "zen-guard not running (auto-starts on opencode launch)"
fi

if [ -f "$OUC_USER_DATA/guard/state.json" ]; then
  python3 - "$OUC_USER_DATA/guard/state.json" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        d = json.load(f)
    bl = [x for x in d.get("blacklist", []) if x]
    print(f"    rotations: {d.get('hops', 0)} · blacklisted /64s: {len(bl)}")
except Exception as e:
    print(f"    guard state unreadable: {e}")
PY
fi

if { [ -f "$HOME/.local/bin/xcode" ] && grep -q "zen-lane" "$HOME/.local/bin/xcode" 2>/dev/null; } || { [ -f "$HOME/.local/bin/opencode-unlimited" ] && grep -q "zen-lane" "$HOME/.local/bin/opencode-unlimited" 2>/dev/null; }; then
  ok "xcode/opencode-unlimited entry -> zen-lane"
else
  warn "opencode-unlimited entry does not point at zen-lane"
fi

echo ""
