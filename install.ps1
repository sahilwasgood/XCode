# XCode installer (Windows). Counterpart of install.sh.
# - Reuses an existing `opencode` (this PC: `opencode`, not opencode2) and an
#   existing Cloudflare WARP client as-is; installs only what is missing.
# - Configures WARP in LOCAL PROXY mode only (never full tunnel), so host
#   networking and any already-running OpenCode session are unaffected. Only
#   the new OpenCode launched by `xcode` (proxy env + --standalone) uses it.
# - Never overwrites/replaces the `opencode` command, never sets persistent
#   proxy env vars or WinHTTP, never touches the OpenCode shared service.
param(
    [switch]$ForceProxyMode,
    [int]$ProxyPort = 0
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\xcode-common.ps1"
if ($ProxyPort) { $script:ProxyPort = $ProxyPort; $script:ProxyUrl = "http://127.0.0.1:$ProxyPort" }

function Say($m) { Write-Host "  $m" }
function Ok($m)  { Write-Host "  [ok] $m" }
function Die($m) { Write-Host "  [x] $m" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "  ============================="
Write-Host "  XCode (Windows, isolated lane)"
Write-Host "  ============================="
Write-Host ""

$real = Find-RealOpencode
if (-not $real) { Die "opencode CLI not found - install OpenCode first (it is never overwritten by XCode)" }
Ok "opencode found: $real"

# --- Cloudflare WARP (install only if missing, like install.sh) ---
$wb = Find-WarpCli
if (-not $wb) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Say "WARP MSI install needs elevation; relaunching elevated..."
        $fwd = @()
        if ($ForceProxyMode) { $fwd += '-ForceProxyMode' }
        if ($ProxyPort) { $fwd += '-ProxyPort', $ProxyPort }
        Start-Process powershell -Verb RunAs -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"") + $fwd) -Wait
        Ok "elevated installer finished - re-running shim setup below if needed"
        $wb = Find-WarpCli
        if (-not $wb) { Die "Cloudflare WARP install did not complete; re-run install.ps1 from an elevated PowerShell" }
    }
}
if (-not $wb) {
    Say "fetching Cloudflare WARP (official MSI, evergreen URL)"
    $msiDir = Join-Path $env:TEMP 'opencode'
    New-Item -ItemType Directory -Force -Path $msiDir | Out-Null
    $msi = Join-Path $msiDir 'Cloudflare_WARP_Release-x64.msi'
    if (-not ((Test-Path $msi) -and (Get-Item $msi).Length -gt 1MB)) {
        Invoke-WebRequest -Uri 'https://1111-releases.cloudflareclient.com/windows/Cloudflare_WARP_Release-x64.msi' -OutFile $msi -UseBasicParsing
    }
    $sig = Get-AuthenticodeSignature $msi
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Cloudflare') {
        Die "MSI signature check failed (status=$($sig.Status), signer=$($sig.SignerCertificate.Subject)); refusing to install"
    }
    Ok "MSI signature verified (Cloudflare)"
    $log = Join-Path $msiDir 'warp-install.log'
    $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/norestart', '/L*v', "`"$log`"") -Wait -PassThru
    if ($p.ExitCode -notin @(0, 3010, 1641)) { Die "msiexec failed (exit=$($p.ExitCode)); see $log" }
    for ($i = 0; $i -lt 20; $i++) {
        $wb = Find-WarpCli
        if ($wb -and (Get-Service CloudflareWARP -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Seconds 2
    }
    if (-not $wb) { Die "warp-cli still not found after MSI install; see $log" }
}
Ok "warp ready: $wb"

# --- Pick a free proxy port if the configured one is taken by another app ---
if (-not (Get-NetTCPConnection -LocalPort $script:ProxyPort -State Listen -ErrorAction SilentlyContinue)) {
    # free (or will be bound by warp-svc itself shortly) - keep it
} else {
    $conn = Get-NetTCPConnection -LocalPort $script:ProxyPort -State Listen | Select-Object -First 1
    $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match 'warp') {
        Ok "proxy port $($script:ProxyPort) already served by warp-svc"
    } else {
        $chosen = $null
        for ($cand = $script:ProxyPort + 1; $cand -le $script:ProxyPort + 20; $cand++) {
            if (-not (Get-NetTCPConnection -LocalPort $cand -State Listen -ErrorAction SilentlyContinue)) { $chosen = $cand; break }
        }
        if (-not $chosen) { Die "no free proxy port near $($script:ProxyPort)" }
        $script:ProxyPort = $chosen; $script:ProxyUrl = "http://127.0.0.1:$chosen"
        Say "port $($ProxyPort) busy ($($proc.ProcessName)); using $chosen"
    }
}

# --- Configure WARP local-proxy lane (proxy mode BEFORE connect) ---
New-Item -ItemType Directory -Force -Path $script:OucUserData | Out-Null
"port=$($script:ProxyPort) installed=$(Get-Date -Format o) opencode=$real" | Set-Content ($script:MarkerFile) -Encoding ASCII
$script:ProxyPort | Set-Content $script:PortFile -Encoding ASCII
try {
    if ($ForceProxyMode) { $env:XCODE_FORCE_PROXY_MODE = '1' }
    Ensure-WarpProxyMode -AllowFlip:($ForceProxyMode.IsPresent)
} catch { Die $_.Exception.Message }
Ok "WARP local proxy mode set (127.0.0.1:$($script:ProxyPort)) - host traffic stays direct"

# Ensure-WarpProxyMode registers (if needed) BEFORE setting proxy mode and
# verifies Mode: Proxy via settings — only then is connect allowed. (Live
# lesson: `mode proxy` fails pre-registration; connecting in default Warp
# mode would tunnel the whole host, so Connect-WarpProxy hard-refuses it.)
Connect-WarpProxy
$eg = Wait-WarpEgress -Tries 12 -DelaySec 3
if (-not $eg.ip) {
    Disconnect-WarpProxy; Start-Sleep -Seconds 2
    Invoke-WarpCli @('registration', 'new') | Out-Null
    try { Ensure-WarpProxyMode -AllowFlip:($ForceProxyMode.IsPresent) } catch { Die $_.Exception.Message }
    Connect-WarpProxy
    $eg = Wait-WarpEgress -Tries 12 -DelaySec 3
}
if ($eg.ip -and $eg.warp -eq 'on') { Ok "isolated egress: $(Get-M64 $eg.ip)::/64 [$($eg.ip)]" }
else { Say "egress not up yet - run xcode-doctor" }

# --- Install scripts + command shims (never overwrites `opencode`) ---
$destScripts = Join-Path $script:OucUserData 'scripts'
New-Item -ItemType Directory -Force -Path $destScripts, $script:GuardDir | Out-Null
foreach ($f in @('xcode-common.ps1','xcode.ps1','xcode-ctl.ps1','xcode-doctor.ps1','xcode-hop.ps1','xcode-guard.ps1','xcode-resume.ps1','xcode-send.ps1','xcode-lastprompt.mjs','install.ps1','uninstall.ps1')) {
    Copy-Item (Join-Path $PSScriptRoot $f) (Join-Path $destScripts $f) -Force
}
Ok "scripts installed: $destScripts"

$shimDirs = @()
if (Test-Path "$HOME\.bun\bin") { $shimDirs += "$HOME\.bun\bin" }
if (Test-Path "$HOME\.local\bin") { $shimDirs += "$HOME\.local\bin" }
if (-not $shimDirs) { $shimDirs += "$HOME\.local\bin"; New-Item -ItemType Directory -Force -Path "$HOME\.local\bin" | Out-Null }
$shimDir = $shimDirs[0]
foreach ($pair in @(@('xcode','xcode.ps1'), @('xcode-ctl','xcode-ctl.ps1'), @('xcode-doctor','xcode-doctor.ps1'), @('xcode-hop','xcode-hop.ps1'), @('xcode-send','xcode-send.ps1'), @('xcode-resume','xcode-resume.ps1'))) {
    $shim = Join-Path $shimDir ($pair[0] + '.cmd')
    if ((Test-Path $shim) -and ((Get-Content $shim -Raw) -notmatch 'xcode')) { Die "refusing to overwrite existing command: $shim" }
    @('@echo off',
      "powershell -NoProfile -ExecutionPolicy Bypass -File `"%USERPROFILE%\.local\share\opencode-unlimited\scripts\$($pair[1])`" %*") |
        Set-Content $shim -Encoding ASCII
}
Ok "commands installed in $shimDir (xcode, xcode-ctl, xcode-doctor, xcode-hop, xcode-send, xcode-resume)"
Say "guard (auto-rotation watchdog) auto-starts on first 'xcode' launch, or now via: xcode-ctl start"
if (($env:PATH -split ';') -notcontains $shimDir) { Say "note: $shimDir is not on PATH in this shell; add it or open a new terminal (bun installs usually add it)" }

$hostEg = Get-EgressDirect
Ok "host egress untouched (direct ip=$($hostEg.ip) warp=$($hostEg.warp))"

Write-Host ""
Ok "DONE. run: xcode  (normal opencode untouched)"
Say "controls: xcode-doctor - xcode-hop - xcode-ctl {start|stop|restart|status}"
Write-Host ""
