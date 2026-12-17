# XCode

Linux wrapper that runs `opencode2` inside an isolated network namespace fronted by a private Cloudflare WARP tunnel, rotating IPv6 `/64` egress per session so OpenCode's per-IP free-tier bucket resets without touching host networking, DNS, or firewall rules. Based on [ignicat/opencode-unlimited-usage](https://github.com/ignicat/opencode-unlimited-usage) (MIT), adapted for machines where the real binary is `opencode2` and the normal `opencode` command must stay untouched.

## Why IPv6

OpenCode's free-tier limiter keys IPv6 traffic by `/64` prefix and IPv4 by `/32` (upstream `handler.ts` / `ipRateLimiter.ts`). A fresh `/64` gets a fresh daily bucket (with a new-IP bonus early on), while WARP IPv4 egress is shared NAT that is often pre-exhausted by other users. XCode therefore prefers IPv6: the isolated namespace gets a ULA `/64` + NAT66 underlay so `warp-svc` assigns a real IPv6 tunnel address, `opencode.ai` is pinned to a random AAAA edge inside the namespace, and each rotation re-registers WARP for a fresh `/64`. If a machine genuinely has no IPv6 path, pinning falls back to IPv4 automatically.

## Requirements

- Linux (`x86_64` or `aarch64`), glibc, `/dev/net/tun`
- `sudo` access for namespace/`veth`/`warp-svc` management
- `bash`, `python3`, `curl`, `iproute2`, `util-linux` (`unshare`, `nsenter`, `flock`), `iptables` or `nftables`
- Cloudflare WARP one client **already installed** is reused as-is (`warp-cli`/`warp-svc` on PATH). Nothing is reinstalled when present; the `.deb`-extract fallback to `/opt/` only runs if no system WARP exists.
- `opencode2` on PATH (or `opencode`). The installer never overwrites an existing `~/.local/bin/opencode`.

## Install

```bash
git clone https://github.com/sahilwasgood/XCode.git
cd XCode
./install.sh
```

`install.sh` installs only missing base tools, reuses the system WARP client when present, configures `/etc/sudoers.d/opencode-unlimited` (passwordless `ouc-root` only), and creates these commands:

| Command | Description |
|---|---|
| `xcode` | Starts the isolated `ouc` namespace + `zen-guard` if inactive, then launches `opencode2` with a random IPv6 edge and `/etc/machine-id` |
| `opencode` / `opencode2` | Normal OpenCode, untouched |
| `xcode-doctor` | Verifies namespace, isolated `warp-svc`, leakguard, WARP egress (v6 preferred), `zen-guard`, and that host networking is untouched |
| `xcode-hop` | Blacklists the current `/64` (decays daily) and forces WARP re-registration for a fresh `/64` |
| `xcode-ctl <cmd>` | `start` / `stop` / `restart` / `status` for the lane |

`opencode-unlimited`, `opencode-unlimited-doctor`, `opencode-unlimited-hop`, and `opencode-unlimited-ctl` are kept as aliases.

## After a reboot

Just run `xcode`. The namespace is recreated on demand, an isolated `warp-svc` registers inside it (separate state from the host client), `zen-guard` auto-starts, and host networking is never modified. The host WARP client keeps running independently; XCode does not stop or reconfigure it.

## Architecture

- **Namespace isolation:** `ouc-root` creates netns `ouc` + a `veth` pair on a picked `/30`, enables scoped host NAT/forwarding (v4 NAT + v6 NAT66 on a derived ULA `/64`), and runs `warp-svc` inside `ouc` with isolated state dirs, blocked `/run/dbus`, and a private `/etc` overlay. Host routes, `/etc/resolv.conf`, and OUTPUT rules stay untouched.
- **Kill-switch:** `OUC_LEAKGUARD` inside `ouc` lets non-root processes exit only via `CloudflareWARP` or `lo`. No leak on tunnel drop.
- **Launch lane:** `zen-lane.sh` binds `1.1.1.1`/`2606:4700:4700::1111` DNS in-ns, pins `opencode.ai`/`www.opencode.ai`/`api.opencode.ai` to a random edge (AAAA when the tunnel has IPv6, else A), sets a random `/etc/machine-id`, drops privileges with the full environment preserved, and execs `opencode2`.
- **Quota rotation:** `zen-guard.sh` (flock singleton) tails `~/.local/share/opencode/log/opencode.log`, blacklists burned prefixes on `QuotaExceeded` (entries decay at UTC midnight, matching the daily bucket reset), and triggers `ouc-root hop` re-registration.

## Local fixes vs upstream

- Separate `xcode` command; the existing `~/.local/bin/opencode` wrapper is never deleted or replaced (upstream overwrites it).
- Real binary detection prefers `opencode2` (bun installs) and never reads an incoming `OUC_REAL_BIN` during install.
- System `warp-cli`/`warp-svc` are preferred over the `/opt/` extracted copy, so a pre-installed Cloudflare One client is reused.
- Flock fd inheritance fixed (`exec 7>&-` in keeper/warp-svc launchers): upstream could hang `stop` forever because daemons inherited the ctl lock fd.
- IPv6 underlay added (ULA `/64` + NAT66 + forwarding save/restore) with dynamic AAAA/A edge pinning; upstream's v6-disabled veth meant the tunnel often got no IPv6 address at all.
- Blacklist decays daily; `doctor` accepts the `xcode` entry point.

## Environment variables

| Variable | Default |
|---|---|
| `OUC_DIRECT=1` | bypass namespace, run `opencode2` directly |
| `OUC_REAL_BIN` | detected `opencode2` path (set by the `xcode` shim) |
| `OUC_WARP_BIN` / `OUC_WARP_SVC` | auto-detected |

## Uninstall

```bash
./uninstall.sh   # from upstream; restores scripts state (see repo history)
xcode-ctl stop   # tear down namespace, veth, host NAT rules
```

## License / credits

MIT (see `LICENSE`). Fork of [ignicat/opencode-unlimited-usage](https://github.com/ignicat/opencode-unlimited-usage); design lineage traces to the ElectronBreach/ShadowySphinX wartime scripts. Cloudflare WARP is a trademark of Cloudflare, Inc.; this tool is not affiliated with Cloudflare or OpenCode.
