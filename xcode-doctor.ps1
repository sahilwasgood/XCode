# XCode doctor (Windows). Counterpart of scripts/doctor.sh, adapted:
# netns/veth/leakguard checks become local-proxy-mode checks (Windows has no
# netns; only proxy-configured processes enter the tunnel). The shared
# OpenCode background service is never contacted for control here.
. "$PSScriptRoot\xcode-common.ps1"

function Ok([string]$m)   { Write-Host "  [ok] $m" }
function Warn([string]$m) { Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Bad([string]$m)  { Write-Host "  [x]  $m" -ForegroundColor Red }
$bad = 0

Write-Host ""
Write-Host "  ============================="
Write-Host "  XCode - doctor (Windows)"
Write-Host "  ============================="
Write-Host ""

$wb = Find-WarpCli
if ($wb) { Ok "warp-cli: $wb" } else { Bad "warp-cli not found - run .\install.ps1"; $bad++ }

$st = if ($wb) { Get-WarpStatusText } else { '' }
$mode = Get-WarpMode
if ($mode -ieq 'proxy') { Ok "WARP mode: local proxy (host traffic NOT tunnelled)" }
elseif ($mode) { Bad "WARP mode is '$mode', expected 'proxy' - run install.ps1 / xcode-ctl start"; $bad++ }
else { Warn "WARP mode unknown (not registered/connected yet)" }

if (Test-WarpConnected $st) { Ok "warp tunnel: connected" }
else { Warn "warp tunnel: not connected - run 'xcode' or 'xcode-ctl start'" }

$eg = if ($wb) { Get-EgressViasProxy } else { @{} }
if ($eg.ip -and $eg.warp -eq 'on') {
    if ($eg.ip -match ':') { Ok "opencode (xcode lane) egress: $(Get-M64 $eg.ip)::/64" }
    else { Ok "opencode (xcode lane) egress (warp v4): $($eg.ip)" }
} else { Bad "no WARP egress via proxy $script:ProxyUrl (tunnel down)"; $bad++ }

$hostEg = Get-EgressDirect
if ($hostEg.ip -and $eg.ip -and $hostEg.ip -eq $eg.ip) { Warn "host direct egress matches lane egress (host may have its own tunnel/VPN)" }
else { Ok "host network untouched (direct ip=$($hostEg.ip) warp=$($hostEg.warp))" }

$winhttp = (netsh winhttp show proxy 2>$null | Out-String)
if ($winhttp -match 'Direct access') { Ok "WinHTTP proxy: direct (unchanged)" }
else { Warn "WinHTTP proxy is set (xcode never sets it - pre-existing?): $winhttp" }

$persist = [Environment]::GetEnvironmentVariable('HTTPS_PROXY', 'User')
if (-not $persist) { Ok "no persistent user HTTPS_PROXY (xcode sets proxy env per-process only)" }
else { Warn "persistent user HTTPS_PROXY exists (not set by xcode): $persist" }

$real = Find-RealOpencode
if ($real) { Ok "real opencode: $real" } else { Bad "opencode not found on PATH"; $bad++ }

$shimDir = $null
foreach ($d in @("$HOME\.bun\bin", "$HOME\.local\bin")) { if (Test-Path "$d\xcode.cmd") { $shimDir = $d; break } }
if ($shimDir) { Ok "xcode entry: $shimDir\xcode.cmd" } else { Warn "xcode command shim not installed yet - run .\install.ps1" }

if (Test-Path $script:OpencodeLogFile) {
    $mb = [Math]::Round((Get-Item $script:OpencodeLogFile).Length / 1MB, 1)
    Warn "opencode.log size: $mb MB"
}
# Registration + listener owner (a dead/expired registration is the usual
# "login died" failure; Ensure/hop/guard re-register automatically).
if ($wb) {
    $reg = (Invoke-WarpCli @('registration', 'show')) -join ' '
    if ($reg -match 'Account type:\s*(\S+)') { Ok "warp registration: $($Matches[1]) (auto-renews on expiry via guard/hop)" }
    else { Warn "warp registration: not found (run xcode-ctl start to register)" }
    $conn = Get-NetTCPConnection -LocalPort $script:ProxyPort -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($conn) {
        $owner = (Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue).ProcessName
        if ($owner -match 'warp') { Ok "proxy listener 127.0.0.1:$($script:ProxyPort) owned by $owner" }
        else { Warn "proxy port $($script:ProxyPort) listener is '$owner', expected warp-svc" }
    }
}

# Guard + alert + blacklist (Linux doctor parity).
if (Test-XcodeGuardRunning) {
    $gpid = (Get-Content $script:GuardPidFile -Raw).Trim()
    Ok "xcode-guard watcher running (pid $gpid)"
} else {
    Warn "xcode-guard not running (auto-starts on 'xcode' launch or 'xcode-ctl start')"
}
if (Test-Path $script:AlertFile) {
    Warn "guard alert (see guard/alert.txt):"
    (Get-Content $script:AlertFile -TotalCount 4) | ForEach-Object { Write-Host "    $_" }
}
if (Test-Path $script:StateFile) {
    $state2 = Get-XcodeState
    Write-Host "    guard state: rotations=$($state2.hops) active blacklisted /64s=$(@($state2.blacklist).Count) current=$($state2.current) day=$($state2.day)"
}
$lane = Get-LaneEnv
if ($lane.CWD) { Write-Host "    lane cwd: $($lane.CWD) (auto-resend prompt lookup dir)" }

Ok "shared OpenCode background service: not contacted/stopped by doctor"
Write-Host ""
exit ([Math]::Min($bad, 1))
