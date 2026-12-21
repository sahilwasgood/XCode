# XCode launcher (Windows). Counterpart of scripts/zen-lane.sh.
# Ensures the private WARP local-proxy lane is up, verifies real egress through
# it (refuses to launch into a dead tunnel, like the Linux lane), then runs a
# PRIVATE OpenCode server (`opencode --standalone`) whose own process env has
# the proxy vars — so only traffic from this new OpenCode instance goes through
# WARP. The already-running shared OpenCode service/session, the normal
# `opencode` command, WinHTTP, persistent env vars, and host routes/networking
# are never touched. Unlike the Linux lane this never kills other OpenCode
# processes/DB holders (per requirement: do not stop the running session).
. "$PSScriptRoot\xcode-common.ps1"

if ($env:XCODE_WIN_LANE -eq '1') {
    Write-Error "xcode: already inside the XCode Windows lane; refusing nested launch"
    exit 1
}

$real = Find-RealOpencode
if (-not $real) { Write-Error "xcode: opencode binary not found (expected 'opencode' on PATH)"; exit 1 }

if ($env:OUC_DIRECT -eq '1') { & $real @args; exit $LASTEXITCODE }

try {
    Ensure-WarpProxyMode
    Connect-WarpProxy

    $eg = Wait-WarpEgress -Tries 10 -DelaySec 3
    if (-not $eg.ip) {
        # Mirror of Linux preflight: reconnect once, then one full hop, then fail closed.
        Write-Host "xcode: egress probe failed, reconnecting tunnel once..." -ForegroundColor Yellow
        Disconnect-WarpProxy; Start-Sleep -Seconds 2; Connect-WarpProxy
        $eg = Wait-WarpEgress -Tries 10 -DelaySec 3
    }
    if (-not $eg.ip) {
        $hopScript = Join-Path $PSScriptRoot 'xcode-hop.ps1'
        if (Test-Path $hopScript) {
            Write-Host "xcode: still no egress, rotating tunnel once before launch..." -ForegroundColor Yellow
            & powershell -NoProfile -ExecutionPolicy Bypass -File $hopScript 2>&1 | ForEach-Object { Write-Host "  $_" }
            $eg = Wait-WarpEgress -Tries 10 -DelaySec 3
        }
    }
    if (-not $eg.ip -or $eg.warp -ne 'on') {
        Write-Error "xcode: still no WARP egress via proxy $script:ProxyUrl; refusing to launch (no direct-IP leak)"
        exit 1
    }
} catch {
    Write-Error "xcode: $($_.Exception.Message)"
    exit 1
}

# Lane context + guard (Linux: zen-lane writes net.env and setsid zen-guard).
# Guard auto-rotates on quota walls and auto-resends; opt out XCODE_GUARD=0.
$laneDir = (Get-Location).Path
foreach ($a in $args) {
    if ($a -and -not "$a".StartsWith('-') -and (Test-Path $a)) { $laneDir = (Resolve-Path $a).Path; break }
}
Write-LaneEnv $laneDir (($env:XCODE_NO_RESEND -eq '1') -or ($env:XCODE_NO_TMUX -eq '1'))
if ($env:XCODE_GUARD -ne '0') {
    if (-not (Start-XcodeGuard)) {
        Write-Host "xcode: guard did not start (continuing without auto-rotation; see xcode-doctor)" -ForegroundColor Yellow
    }
}

# Branding (mirror of Linux lane splash; in-process only, restored on exit).
$oldTitle = $null
try { $oldTitle = $Host.UI.RawUI.WindowTitle; $Host.UI.RawUI.WindowTitle = 'XCode - Made by @sahilwasgood' } catch {}
Write-Host ""
Write-Host "  XCode"
Write-Host "  Made by @sahilwasgood"
Write-Host "  egress (warp): $(Get-M64 $eg.ip)::/64  [$($eg.ip)]"
Write-Host ""

# Proxy env for THIS child process tree only. The standalone server inherits it
# (docs: '--standalone and serve use the environment of their own process'),
# which is exactly the surface that makes Zen/provider requests.
$env:HTTP_PROXY  = $script:ProxyUrl
$env:HTTPS_PROXY = $script:ProxyUrl
$env:http_proxy  = $script:ProxyUrl
$env:https_proxy = $script:ProxyUrl
$noProxy = @($env:NO_PROXY -split ',' | Where-Object { $_ }) + @('127.0.0.1', 'localhost', '::1') | Select-Object -Unique
$env:NO_PROXY = ($noProxy -join ',')
$env:no_proxy = $env:NO_PROXY
$env:XCODE_WIN_LANE = '1'
$env:OUC_WARP_PROXY = "127.0.0.1:$script:ProxyPort"

$laneArgs = @()
if ($args -notcontains '--standalone') { $laneArgs += '--standalone' }
$laneArgs += $args

try { & $real @laneArgs; $rc = $LASTEXITCODE }
finally { if ($null -ne $oldTitle) { try { $Host.UI.RawUI.WindowTitle = $oldTitle } catch {} } }
exit $rc
