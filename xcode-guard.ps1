# XCode guard (Windows). Counterpart of scripts/zen-guard.sh + warp-keeper.sh
# merged into one watcher process:
#  - tails the OpenCode log (offset/identity aware, like Linux) for quota walls
#    (QuotaExceeded|FreeUsageLimit|Free usage limit|rate_limit_exceeded|...)
#  - blacklists the burnt /64 (same guard/state.json schema as Linux, incl.
#    daily UTC decay), hops via xcode-hop.ps1 (up to 8 tries, same-/64 and
#    blacklisted-/64 rejection, 75s cooldown), tracks hop_times and writes
#    alert.txt on 3+ rotations/30min (bloated-session suspect)
#  - dead-tunnel watchdog: probes real proxy egress; 2 failures force repair
#    (reconnect, then full re-registration) even if warp says Connected
#  - after a successful rotation, auto-resends the last prompt (xcode-resume)
# Testability: -DryRun / XCODE_GUARD_DRYRUN=1 never touches WARP and never
# sends keys (resume runs in dry-run too). -LogFile/-StateDir (or env
# XCODE_GUARD_LOGFILE/XCODE_GUARD_STATEDIR) allow isolated tests.
param(
    [int]$TickSeconds = 20,
    [string]$LogFile = '',
    [string]$StateDir = '',
    [switch]$DryRun
)
. "$PSScriptRoot\xcode-common.ps1"

if (-not $LogFile) { $LogFile = if ($env:XCODE_GUARD_LOGFILE) { $env:XCODE_GUARD_LOGFILE } else { $script:OpencodeLogFile } }
if (-not $StateDir) { $StateDir = if ($env:XCODE_GUARD_STATEDIR) { $env:XCODE_GUARD_STATEDIR } else { $script:GuardDir } }
if ($env:XCODE_GUARD_DRYRUN -eq '1') { $DryRun = $true }
$script:GuardDir     = $StateDir
$script:StateFile    = Join-Path $StateDir 'state.json'
$script:GuardLogFile = Join-Path $StateDir 'guard.log'
$script:AlertFile    = Join-Path $StateDir 'alert.txt'
$script:GuardPidFile = Join-Path $StateDir 'guard.pid'
$script:LaneEnvFile  = Join-Path $StateDir 'lane.env'

$COOLDOWN = 75
$MAX_HOP_TRIES = 8
$PAT = 'QuotaExceeded|FreeUsageLimit|Free usage limit|rate_limit_exceeded|RateLimitExceeded'

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null

# Singleton via pidfile (pid verified by cmdline), like Linux flock.
if (Test-XcodeGuardRunning) {
    try { $other = [int]((Get-Content $script:GuardPidFile -Raw).Trim()) } catch { $other = 0 }
    if ($other -ne $PID) { exit 0 }
}
"$PID" | Set-Content $script:GuardPidFile -Encoding ASCII

function Glog([string]$Msg) {
    $line = "$(Get-Date -Format 'MM-dd HH:mm:ss') $Msg"
    try { Add-Content $script:GuardLogFile $line -Encoding ASCII } catch {}
    try {
        $gi = Get-Item $script:GuardLogFile -ErrorAction Stop
        if ($gi.Length -gt 1048576) {
            $fs = [System.IO.FileStream]::new($script:GuardLogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try {
                [void]$fs.Seek($fs.Length - 262144, [System.IO.SeekOrigin]::Begin)
                $buf = New-Object byte[] 262144
                $n = $fs.Read($buf, 0, $buf.Length)
                $tail = New-Object byte[] $n; [Array]::Copy($buf, $tail, $n)
            } finally { $fs.Dispose() }
            [System.IO.File]::WriteAllBytes($script:GuardLogFile, $tail)
        }
    } catch {}
}

function Get-LogIdentity {
    if (Test-Path $LogFile) { try { return (Get-Item $LogFile).CreationTimeUtc.Ticks.ToString() } catch { return '' } }
    return ''
}

function Read-LogChunk([long]$Start, [long]$End) {
    if ($End -le $Start) { return '' }
    $fs = [System.IO.FileStream]::new($LogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        [void]$fs.Seek($Start, [System.IO.SeekOrigin]::Begin)
        $len = [int]($End - $Start)
        $buf = New-Object byte[] $len
        $n = $fs.Read($buf, 0, $len)
        return [System.Text.Encoding]::UTF8.GetString($buf, 0, $n)
    } finally { $fs.Dispose() }
}

function EpochNow { return [int]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) }

function ResendDisabled {
    if ($env:XCODE_NO_RESEND -eq '1' -or $env:XCODE_NO_TMUX -eq '1') { return $true }
    $lane = Get-LaneEnv
    return ($lane.NO_RESEND -eq '1')
}

function Invoke-HopOnce {
    $hop = Join-Path $PSScriptRoot 'xcode-hop.ps1'
    if (-not (Test-Path $hop)) { return 1 }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $hop 2>&1 | ForEach-Object { Glog "hop: $_" }
    return $LASTEXITCODE
}

function Invoke-Resume([switch]$ResumeDryRun) {
    $resume = Join-Path $PSScriptRoot 'xcode-resume.ps1'
    if (-not (Test-Path $resume)) { return }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$resume`"")
    if ($ResumeDryRun) { $a += '-DryRun' }
    & powershell @a 2>&1 | ForEach-Object { Glog "resume: $_" }
}

# Initial state (Linux: offset starts at current EOF so old walls don't fire).
if (-not (Test-Path $script:StateFile)) {
    $init = Get-XcodeState
    $init.offset = if (Test-Path $LogFile) { (Get-Item $LogFile).Length } else { 0 }
    $init.inode = Get-LogIdentity
    $init.day = [DateTime]::UtcNow.ToString('yyyyMMdd')
    Save-XcodeState $init
} else {
    # Migration: pre-guard state files have offset=0/no inode; scanning from 0
    # would re-fire on historical quota lines. Jump to EOF once.
    $existing = Get-XcodeState
    if (-not $existing.inode -and [long]$existing.offset -eq 0 -and (Test-Path $LogFile)) {
        $existing.offset = (Get-Item $LogFile).Length
        $existing.inode = Get-LogIdentity
        Save-XcodeState $existing
        Glog "migrated pre-guard state: offset set to EOF (no historical rescan)"
    }
}

Glog "xcode-guard up (cooldown ${COOLDOWN}s, tick ${TickSeconds}s, dryrun=$($DryRun.IsPresent), log=$LogFile)"

$probeFail = 0
$lastRepair = 0

while ($true) {
    try {
        Start-Sleep -Seconds $TickSeconds
        if (-not (Test-Path $LogFile)) { continue }

        $state = Get-XcodeState
        $size = (Get-Item $LogFile).Length
        $identity = Get-LogIdentity
        $off = [long]$state.offset
        if ($identity -and $state.inode -and $identity -ne $state.inode) {
            $off = 0
            Glog "log identity changed - rescanning from start"
        }
        if ($identity) { $state.inode = $identity }
        if ($size -lt $off) { $off = 0 }
        $newBytes = $size - $off
        $wall = $false
        if ($newBytes -gt 0) {
            if ($newBytes -lt 50000000) {
                $chunk = Read-LogChunk $off $size
            } else {
                Glog "log grew $newBytes bytes since last tick - scanning last 10MB"
                $chunk = Read-LogChunk ($size - 10485760) $size
            }
            if ($chunk -match $PAT) { $wall = $true }
        }
        $state.offset = $size
        Save-XcodeState $state

        $now = EpochNow
        $rotated = $false

        # --- Quota wall -> rotation (Linux zen-guard) ---
        if ($wall) {
            $age = $now - [int]$state.last_hop
            if ($age -ge $COOLDOWN) {
                $oldIp = ''
                if (-not $DryRun) { $oldIp = (Get-EgressViasProxy).ip }
                if (-not $oldIp -and -not $DryRun) { $oldIp = $state.current }
                $oldDisp = if ($oldIp) { $oldIp } else { 'unknown' }
                Glog "wall detected - rotating (was: $oldDisp)"
                if ($oldIp -and -not $DryRun) { $state = Add-ToBlacklist $state $oldIp; Save-XcodeState $state }
                $newIp = $null
                if ($DryRun) {
                    Glog "dry-run: would run xcode-hop (up to $MAX_HOP_TRIES tries)"
                    $newIp = 'dry-run'
                } else {
                    for ($tryN = 1; $tryN -le $MAX_HOP_TRIES; $tryN++) {
                        $code = Invoke-HopOnce
                        $st2 = Get-XcodeState
                        $cand = $st2.current
                        if ($code -ne 0 -or -not $cand) { Glog "try ${tryN}: tunnel repair failed"; continue }
                        if (Test-Burnt $cand) { Glog "try ${tryN}: cloudflare returned a blacklisted /64 ($cand) - retrying"; continue }
                        if ($oldIp -and (Get-M64 $cand) -eq (Get-M64 $oldIp)) { Glog "try ${tryN}: returned same /64 as before ($cand) - retrying"; continue }
                        $newIp = $cand; break
                    }
                    if (-not $newIp) {
                        Glog "everything blacklisted - recycling oldest block"
                        $code = Invoke-HopOnce
                        $st2 = Get-XcodeState
                        if ($code -eq 0 -and $st2.current -and -not (Test-Burnt $st2.current)) { $newIp = $st2.current }
                    }
                }
                if ($newIp -eq 'dry-run') {
                    Glog "dry-run: rotation simulated - checking auto-resend (dry-run)"
                    if (ResendDisabled) { Glog "dry-run: auto-resend disabled - would skip" }
                    else { Invoke-Resume -ResumeDryRun; $rotated = $true }
                } elseif ($newIp) {
                    $now = EpochNow
                    $state = Get-XcodeState
                    $state.last_hop = $now
                    $state.current = $newIp
                    $state.hop_times = @(@($state.hop_times | Where-Object { ($now - [int]$_) -lt 1800 }) + $now) | Select-Object -Last 10
                    Save-XcodeState $state
                    $hn = @($state.hop_times).Count
                    if ($hn -ge 3) {
                        @('BLOATED SESSION SUSPECTED',
                          "$(Get-Date -Format 'MM-dd HH:mm:ss'): $hn rotations in 30 min; quota still hitting after rotation.",
                          'Action: open a FRESH xcode session (new chat) and continue there; a long session keeps burning calls even on a fresh IP.') |
                            Set-Content $script:AlertFile -Encoding ASCII
                        Glog "ALERT: $hn rotations in 30 min - session may be bloated; see guard/alert.txt"
                    }
                    Glog "rotated: $oldDisp -> $newIp (hops=$($state.hops))"
                    $rotated = $true
                    if (ResendDisabled) {
                        Glog "auto-resend skipped (disabled via XCODE_NO_RESEND/lane.env)"
                    } else {
                        Start-Sleep -Seconds 5
                        Invoke-Resume
                    }
                } else {
                    Glog "rotation failed - keeper will keep tunnel alive, retrying next tick"
                }
            } else {
                Glog "wall seen but in cooldown (${age}s < ${COOLDOWN}s)"
            }
        }

        # --- Dead-tunnel watchdog (Linux warp-keeper), only if no rotation ---
        if (-not $rotated -and -not $DryRun -and $env:XCODE_GUARD_NO_KEEPER -ne '1') {
            $eg = Get-EgressViasProxy
            if ($eg.ip -and $eg.warp -eq 'on') {
                $probeFail = 0
            } else {
                $probeFail++
                if ($probeFail -ge 2 -and ($now - $lastRepair) -ge 120) {
                    $lastRepair = $now
                    Glog "egress probe failed x$probeFail - forcing repair"
                    try {
                        Disconnect-WarpProxy; Start-Sleep -Seconds 2
                        Ensure-WarpProxyMode; Connect-WarpProxy
                        $eg2 = Wait-WarpEgress -Tries 6 -DelaySec 3
                        if (-not $eg2.ip) {
                            Glog "keeper: still no egress - full re-registration"
                            Disconnect-WarpProxy; Start-Sleep -Seconds 2
                            Invoke-WarpCli @('registration', 'delete') | Out-Null
                            Invoke-WarpCli @('registration', 'new') | Out-Null
                            Ensure-WarpProxyMode; Connect-WarpProxy
                            $eg2 = Wait-WarpEgress -Tries 8 -DelaySec 3
                        }
                        if ($eg2.ip) {
                            $st3 = Get-XcodeState; $st3.current = $eg2.ip; Save-XcodeState $st3
                            Glog "keeper: egress restored ($($eg2.ip))"
                        } else { Glog "keeper: repair failed - will retry" }
                    } catch { Glog "keeper repair error: $($_.Exception.Message)" }
                    $probeFail = 0
                }
            }
        }
    } catch {
        try { Glog "guard tick error: $($_.Exception.Message)" } catch {}
    }
}

