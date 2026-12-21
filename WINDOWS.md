# XCode on Windows (native PowerShell)

Added alongside the Linux files — **no Linux script was changed** (verified by
SHA256). Windows has no network namespaces, so the lane is built from the two
native primitives with the same user-visible effect: only the `xcode`-launched
OpenCode uses WARP; host networking, the phone/remote session, WinHTTP, and
the shared background OpenCode service never change.

1. **WARP local-proxy mode.** Correct order (learned live): `registration new`
   first (`mode proxy` fails with "Missing registration" until one exists),
   then `warp-cli mode proxy`, `warp-cli proxy port 40000`, verified via
   `settings list` (`Mode: WarpProxy`) **before** any `connect`. The connect
   helper hard-refuses non-proxy modes — a tunnel-mode connect routes the
   whole host and once cut a phone's live view. A pre-existing connected
   tunnel-mode WARP this install did not set up is never flipped.
2. **Private OpenCode server.** `xcode` runs `opencode --standalone` (this PC
   launches OpenCode as `opencode`, not `opencode2`) with
   `HTTP_PROXY`/`HTTPS_PROXY` in that child process only. Per OpenCode docs,
   `--standalone` uses its own process environment, so its provider requests
   egress via the WARP proxy with a fresh IPv6 `/64` per registration. The
   shared service behind normal `opencode` is never contacted/restarted, no
   persistent env vars are set, and other OpenCode processes are never killed
   (the Linux DB-exclusive step is deliberately **not** ported).

## Install

```powershell
cd C:\Users\Pankaj\xcode
powershell -ExecutionPolicy Bypass -File .\install.ps1
xcode
```

Installs only what's missing (signed WARP MSI if absent; existing WARP/OpenCode
reused as-is, `opencode` never overwritten), puts shims in the first PATH dir
(`%USERPROFILE%\.bun\bin` here): `xcode`, `xcode-ctl`, `xcode-doctor`,
`xcode-hop`, `xcode-send`, `xcode-resume`. Scripts/state live under
`%USERPROFILE%\.local\share\opencode-unlimited\` — same layout and same
`guard/state.json` schema as Linux.

## Feature parity (Linux → Windows)

| Linux feature | Windows |
|---|---|
| Isolated netns + private warp-svc | WARP local-proxy lane + private `--standalone` server (host never tunnelled) |
| IPv6 `/64` rotation, blacklist, daily decay | ✅ `xcode-hop` + guard; blacklist decays at UTC midnight |
| Kill-switch / fail-closed launch | ✅ Proxy-forced provider traffic fails closed (dead proxy = refused, not direct); launcher probes egress and refuses dead-tunnel launches (reconnect → one hop → refuse) |
| zen-guard auto-hop (20s tail, 75s cooldown, 8 tries, burned/same-/64 rejection, recycle) | ✅ `xcode-guard.ps1` same logic/patterns (+ `Free usage limit`) |
| Bloated-session alert (3+ hops/30min → alert.txt) | ✅ same `guard/alert.txt` |
| Keeper dead-tunnel watchdog (2 probe fails → re-register) | ✅ merged into guard (also handles expired/dead registration — "login died" self-heals) |
| Auto prompt resend (DB last prompt → tmux) | ⚠️ Focus-checked: reads DB via Bun SQLite (`xcode-lastprompt.mjs`, V2 schema), pastes only when the XCode-titled terminal is foreground; otherwise logs "re-send manually". Opt out `XCODE_NO_RESEND=1` |
| `xcode-send` manual | ✅ `xcode-send` (activate XCode window if found; `-Force` manual-only) |
| Random `/etc/machine-id`, edge pinning | ❌ N/A on Windows: MachineGuid is PC-wide registry (never touched); WARP proxy resolves/sends hostnames itself |
| DB-exclusive (kill other runtimes), bridge | ❌ Deliberately not ported: must never stop the running session; standalone server shares the DB safely |
| Doctor / ctl start-stop-status | ✅ doctor adds guard/alert/registration/listener checks; ctl start/stop also starts/stops the guard |

## Environment variables

| Variable | Default |
|---|---|
| `OUC_DIRECT=1` | bypass lane, run `opencode` directly |
| `OUC_REAL_BIN` | detected `opencode` path |
| `OUC_WARP_BIN` | auto-detected `warp-cli` |
| `XCODE_WARP_PROXY_PORT` | `40000` (installer persists a free port if busy) |
| `XCODE_GUARD=0` | disable auto guard start |
| `XCODE_GUARD_DRYRUN=1` | guard logs only, never touches WARP/keys |
| `XCODE_NO_RESEND=1` (`XCODE_NO_TMUX=1` also honored) | disable auto-resend |
| `XCODE_FORCE_PROXY_MODE=1` | allow flipping an existing connected tunnel-mode WARP (not recommended) |

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1            # lane+guard+shims+state; WARP left installed
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1 -RemoveWarp
```
