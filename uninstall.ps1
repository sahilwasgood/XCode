# XCode uninstaller (Windows). Removes only XCode artifacts: guard process,
# warp proxy disconnect, command shims, and the user-data dir (scripts/state).
# Cloudflare WARP itself is left installed by default (other apps may use it);
# pass -RemoveWarp to also uninstall it via the MSI product code.
param([switch]$RemoveWarp, [switch]$Yes)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\xcode-common.ps1"

if (-not $Yes) {
    $ans = Read-Host "Remove XCode lane, guard, shims and local state? [y/N]"
    if ($ans -notmatch '^(y|yes)$') { Write-Host "aborted"; exit 0 }
}

if (Stop-XcodeGuard) { Write-Host "[ok] xcode-guard stopped" }
try { Unregister-ScheduledTask -TaskName 'XcodeGhAutoLogout' -Confirm:$false -ErrorAction Stop; Write-Host "[ok] GitHub auto-logout task removed" } catch {}
Disconnect-WarpProxy
Write-Host "[ok] WARP proxy lane disconnected (host direct, as before)"

# Remove only shims that point at our scripts.
$shimDirs = @()
if (Test-Path "$HOME\.bun\bin") { $shimDirs += "$HOME\.bun\bin" }
if (Test-Path "$HOME\.local\bin") { $shimDirs += "$HOME\.local\bin" }
foreach ($d in $shimDirs) {
    foreach ($n in @('xcode', 'xcode-ctl', 'xcode-doctor', 'xcode-hop', 'xcode-send', 'xcode-resume')) {
        $shim = Join-Path $d ($n + '.cmd')
        if ((Test-Path $shim) -and ((Get-Content $shim -Raw) -match 'opencode-unlimited\\scripts\\xcode')) {
            Remove-Item $shim -Force
            Write-Host "[ok] removed $shim"
        }
    }
}

if (Test-Path $script:OucUserData) {
    Remove-Item $script:OucUserData -Recurse -Force
    Write-Host "[ok] removed $script:OucUserData"
}

if ($RemoveWarp) {
    $prod = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'Cloudflare WARP|Cloudflare One' } | Select-Object -First 1
    if ($prod -and $prod.PSChildName) {
        Write-Host "[*] uninstalling Cloudflare WARP (product $($prod.PSChildName))..."
        $p = Start-Process msiexec.exe -ArgumentList @('/x', $prod.PSChildName, '/qn', '/norestart') -Wait -PassThru
        Write-Host "[ok] WARP uninstall exit=$($p.ExitCode)"
    } else { Write-Host "[!] WARP product not found in registry; remove via Settings > Apps > Cloudflare WARP" }
} else {
    Write-Host "[*] Cloudflare WARP left installed (disconnected, proxy mode). To remove: Settings > Apps or 'winget uninstall Cloudflare.Warp'"
}

Write-Host "[ok] DONE. Normal 'opencode' was never touched."
