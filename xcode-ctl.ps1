# XCode lane control (Windows). Counterpart of scripts/ouc-ctl.sh.
# start/stop act ONLY on the WARP local-proxy tunnel. They never touch the
# OpenCode shared background service, so a running normal `opencode` session
# is unaffected by stop/start.
. "$PSScriptRoot\xcode-common.ps1"

$cmd = if ($args.Count -ge 1) { $args[0] } else { 'status' }

switch ($cmd) {
    'start' {
        try { Ensure-WarpProxyMode; Connect-WarpProxy } catch { Write-Error "xcode-ctl: $($_.Exception.Message)"; exit 1 }
        $eg = Wait-WarpEgress -Tries 10 -DelaySec 3
        if ($eg.ip) { Write-Host "xcode lane up: egress $(Get-M64 $eg.ip)::/64 [$($eg.ip)] via $script:ProxyUrl" }
        else { Write-Host "xcode: connected but egress probe empty - run xcode-doctor" -ForegroundColor Yellow }
        if ($env:XCODE_GUARD -ne '0') {
            if (Start-XcodeGuard) { Write-Host "xcode-guard: running (auto-rotation + dead-tunnel watchdog)" }
            else { Write-Host "xcode-guard: did not start - run xcode-doctor" -ForegroundColor Yellow }
        }
    }
    'stop' {
        # Guard first (Linux ctl stop does the same), then proxy disconnect.
        # Neither touches the shared OpenCode service or normal `opencode`.
        if (Stop-XcodeGuard) { Write-Host "xcode-guard: stopped" }
        Disconnect-WarpProxy
        Write-Host "xcode lane stopped (WARP proxy disconnected)."
        Write-Host "Host networking, WinHTTP, persistent env, the shared OpenCode service and normal 'opencode' were not touched."
    }
    'restart' {
        & "$PSScriptRoot\xcode-ctl.ps1" stop
        & "$PSScriptRoot\xcode-ctl.ps1" start
    }
    'status' {
        $st = Get-WarpStatusText
        Write-Host $st
        $eg = Get-EgressViasProxy
        if ($eg.ip) { Write-Host "proxy egress: $(Get-M64 $eg.ip)::/64 [$($eg.ip)] warp=$($eg.warp)" }
        else { Write-Host "proxy egress: none (lane down - run 'xcode' or 'xcode-ctl start')" }
        $state = Get-XcodeState
        Write-Host "guard state: hops=$($state.hops) blacklisted=$(@($state.blacklist).Count) current=$($state.current)"
        if (Test-XcodeGuardRunning) { Write-Host "zen_guard=up (auto-rotation watchdog)" }
        else { Write-Host "zen_guard=down (auto-starts on 'xcode' launch or 'xcode-ctl start')" }
    }
    default {
        Write-Error "usage: xcode-ctl {start|stop|restart|status}"
        exit 2
    }
}
