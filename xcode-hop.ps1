# XCode quota rotation (Windows). Counterpart of scripts/zen-hop.sh.
# Blacklists the current egress /64 in the same guard/state.json schema the
# Linux guard uses, then disconnect/reconnect — and full WARP re-registration
# if the same /64 comes back — until a fresh prefix is assigned.
. "$PSScriptRoot\xcode-common.ps1"

$wb = Find-WarpCli
if (-not $wb) { Write-Error "xcode-hop: warp-cli not found. Run .\install.ps1 first."; exit 1 }

try { Ensure-WarpProxyMode; Connect-WarpProxy } catch { Write-Error "xcode-hop: $($_.Exception.Message)"; exit 1 }

$state = Get-XcodeState
$oldEg = Get-EgressViasProxy
$oldIp = $oldEg.ip
Write-Host "old /64: $(if ($oldIp) { "$(Get-M64 $oldIp) [$oldIp]" } else { '?' })"
Write-Host "-- rotating WARP proxy lane --"

if ($oldIp) { $state = Add-ToBlacklist $state $oldIp }

function Invoke-HopAttempt {
    Disconnect-WarpProxy
    Start-Sleep -Seconds 2
    # Re-registration can reset mode to Warp; always re-apply + verify proxy
    # mode before reconnecting (Connect-WarpProxy also hard-refuses non-proxy).
    try { Ensure-WarpProxyMode } catch { Write-Host "hop: $($_.Exception.Message)" -ForegroundColor Yellow; return @{} }
    try { Connect-WarpProxy } catch { Write-Host "hop: $($_.Exception.Message)" -ForegroundColor Yellow; return @{} }
    return (Wait-WarpEgress -Tries 12 -DelaySec 3)
}

$newEg = Invoke-HopAttempt
$newIp = $newEg.ip

if ((-not $newIp) -or ($oldIp -and (Get-M64 $newIp) -eq (Get-M64 $oldIp))) {
    Write-Host "-- same/no egress, forcing full WARP re-registration --"
    Disconnect-WarpProxy
    Start-Sleep -Seconds 2
    Invoke-WarpCli @('registration', 'new') | Out-Null
    # If a registration already existed, `registration new` may need a delete first;
    # attempt reconnect either way before giving up.
    $newEg = Invoke-HopAttempt
    $newIp = $newEg.ip
    if ((-not $newIp) -or ($oldIp -and (Get-M64 $newIp) -eq (Get-M64 $oldIp))) {
        Invoke-WarpCli @('registration', 'delete') | Out-Null
        Invoke-WarpCli @('registration', 'new') | Out-Null
        $newEg = Invoke-HopAttempt
        $newIp = $newEg.ip
    }
}

Write-Host "new /64: $(if ($newIp) { "$(Get-M64 $newIp) [$newIp]" } else { '?' })"

if ($newIp -and ((-not $oldIp) -or (Get-M64 $newIp) -ne (Get-M64 $oldIp))) {
    $state.current = $newIp
    $state.hops = [int]$state.hops + 1
    $state.last_hop = [int]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    Save-XcodeState $state
    Write-Host "== FRESH /64 - re-send your message =="
    exit 0
}

Save-XcodeState $state
Write-Host "== rotation failed or same block returned - try again =="
exit 1
