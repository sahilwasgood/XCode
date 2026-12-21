# XCode (Windows) shared helpers. Windows counterpart of scripts/ouc-common.sh.
# Linux scripts are untouched; this file only adds the native-Windows lane:
# Cloudflare WARP local-proxy mode (only proxy-configured apps use the tunnel)
# + a private `opencode --standalone` server whose own process env carries the
# proxy vars. Host networking, the shared OpenCode service, and the normal
# `opencode` command are never modified.

$script:XcodeBrand      = 'opencode-unlimited'
$script:OucUserData     = Join-Path $HOME '.local\share\opencode-unlimited'
$script:GuardDir        = Join-Path $script:OucUserData 'guard'
$script:StateFile       = Join-Path $script:GuardDir 'state.json'
$script:PortFile        = Join-Path $script:OucUserData 'warp-proxy-port.txt'
$script:MarkerFile      = Join-Path $script:OucUserData 'installed-by-xcode.txt'
$script:OpencodeLogFile = Join-Path $HOME '.local\share\opencode\log\opencode.log'
$script:GuardLogFile = Join-Path $script:GuardDir 'guard.log'
$script:AlertFile    = Join-Path $script:GuardDir 'alert.txt'
$script:GuardPidFile = Join-Path $script:GuardDir 'guard.pid'
$script:LaneEnvFile  = Join-Path $script:GuardDir 'lane.env'

function Get-XcodeProxyPort {
    if ($env:XCODE_WARP_PROXY_PORT) { return [int]$env:XCODE_WARP_PROXY_PORT }
    if (Test-Path $script:PortFile) {
        $p = (Get-Content $script:PortFile -Raw).Trim()
        if ($p -match '^\d+$') { return [int]$p }
    }
    return 40000
}
$script:ProxyPort = Get-XcodeProxyPort
$script:ProxyUrl  = "http://127.0.0.1:$script:ProxyPort"

function Find-WarpCli {
    if ($env:OUC_WARP_BIN -and (Test-Path $env:OUC_WARP_BIN)) { return $env:OUC_WARP_BIN }
    $c = Get-Command warp-cli -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @(
        "$env:ProgramFiles\Cloudflare\Cloudflare WARP\warp-cli.exe",
        "${env:ProgramFiles(x86)}\Cloudflare\Cloudflare WARP\warp-cli.exe",
        "$env:LOCALAPPDATA\Cloudflare\Cloudflare WARP\warp-cli.exe")) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return $null
}

function Find-RealOpencode {
    # This PC launches OpenCode as `opencode` (not opencode2); prefer it.
    if ($env:OUC_REAL_BIN -and (Test-Path $env:OUC_REAL_BIN)) { return $env:OUC_REAL_BIN }
    foreach ($n in @('opencode', 'opencode2')) {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c -and $c.Source -notlike '*\xcode*') { return $c.Source }
    }
    foreach ($p in @("$HOME\.bun\bin\opencode.exe", "$HOME\.opencode\bin\opencode.exe")) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

function Invoke-WarpCli([string[]]$WarpArgs) {
    $wb = Find-WarpCli
    if (-not $wb) { return @() }
    try { return @(& $wb --accept-tos @WarpArgs 2>&1 | ForEach-Object { "$_" }) } catch { return @() }
}

function Invoke-WarpCliRaw([string[]]$WarpArgs) {
    $wb = Find-WarpCli
    if (-not $wb) { return @{ output = @(); exit = 1 } }
    $out = @(& $wb --accept-tos @WarpArgs 2>&1 | ForEach-Object { "$_" })
    return @{ output = $out; exit = $LASTEXITCODE }
}

function Get-WarpStatusText { (Invoke-WarpCli @('status')) -join "`n" }

function Get-WarpMode {
    # `warp-cli status` has no Mode line on Windows; `settings list` does,
    # e.g. "(default)  Mode: Warp". Parse that (verified live).
    $lines = @(Invoke-WarpCli @('settings', 'list'))
    $line = $lines | Where-Object { $_ -match '^\s*\([^)]*\)\s*Mode:' } | Select-Object -First 1
    if (-not $line) { $line = $lines | Where-Object { $_ -match 'Mode:' } | Select-Object -First 1 }
    if ($line -and $line -match '(?i)Mode:\s*(\S+)') {
        $tok = $Matches[1]
        # Live Windows client encodes local-proxy mode as a single token:
        # "(consumer overrides)  Mode: WarpProxy on port 40000" (vs "Mode: Warp").
        if ($tok -ieq 'WarpProxy') { return 'Proxy' }
        return $tok
    }
    return $null
}

function Test-WarpConnected([string]$StatusText) {
    # Anchored so "Disconnected" does not match (it contains "connected").
    return $StatusText -match 'Status update:\s*Connected\b'
}

function Test-WarpRegistered {
    $r = Invoke-WarpCliRaw @('registration', 'show')
    return ($r.exit -eq 0 -and (($r.output -join "`n") -match 'Account type|Device ID'))
}

# Sets WARP to local-proxy mode (never tunnel/warp mode) and VERIFIES it via
# settings before returning. Order matters (learned live): `mode proxy` FAILS
# with "Missing registration" until a registration exists, so register first
# (registration alone never connects), then set + verify proxy mode, then set
# the port. Callers must only connect after this returns without throwing.
# Refuses to flip an already-connected tunnel-mode WARP that predates this
# install, because that would change host networking for somebody else's setup.
function Ensure-WarpProxyMode([switch]$AllowFlip) {
    $wb = Find-WarpCli
    if (-not $wb) { throw "warp-cli not found. Run .\install.ps1 first (it installs Cloudflare WARP)." }
    $mode = Get-WarpMode
    if ($mode -ieq 'proxy') {
        Invoke-WarpCli @('proxy', 'port', [string]$script:ProxyPort) | Out-Null
        return
    }
    $st = Get-WarpStatusText
    $connected = Test-WarpConnected $st
    $owned = Test-Path $script:MarkerFile
    if ($connected -and -not $AllowFlip -and -not $owned -and $env:XCODE_FORCE_PROXY_MODE -ne '1') {
        throw "WARP is connected in mode '$mode' and was not installed/configured by XCode. Refusing to flip it to proxy mode (that would change host networking). Re-run install.ps1 -ForceProxyMode only if you intend that."
    }
    if (-not (Test-WarpRegistered)) {
        Invoke-WarpCli @('registration', 'new') | Out-Null
        if (-not (Test-WarpRegistered)) { throw "WARP registration failed; refusing to proceed (no tunnel-mode connect)" }
    }
    Invoke-WarpCli @('mode', 'proxy') | Out-Null
    $after = Get-WarpMode
    if ($after -ine 'proxy') {
        throw "setting WARP mode to proxy did not take (mode='$after'); refusing to connect in non-proxy mode (that would tunnel host traffic)"
    }
    Invoke-WarpCli @('proxy', 'port', [string]$script:ProxyPort) | Out-Null
}

function Connect-WarpProxy {
    # Hard guard: never `warp-cli connect` unless verified proxy mode. A
    # tunnel-mode connect routes ALL host traffic (this sat behind a live
    # session once — see WINDOWS.md) and must be impossible from XCode.
    $mode = Get-WarpMode
    if ($mode -ine 'proxy') {
        throw "refusing to connect WARP in mode '$mode' (expected proxy). Run install.ps1 / xcode-ctl start to configure the proxy lane first."
    }
    $st = Get-WarpStatusText
    if (-not (Test-WarpConnected $st)) { Invoke-WarpCli @('connect') | Out-Null }
    for ($i = 0; $i -lt 12; $i++) {
        $st = Get-WarpStatusText
        if (Test-WarpConnected $st) { break }
        Start-Sleep -Seconds 2
    }
}

function Disconnect-WarpProxy { Invoke-WarpCli @('disconnect') | Out-Null }

function Get-EgressViasProxy {
    # Returns @{ ip; warp } from cloudflare trace through the local WARP proxy.
    try {
        $raw = & curl.exe -s -m 25 --proxy $script:ProxyUrl 'https://www.cloudflare.com/cdn-cgi/trace' 2>$null
        $o = @{}
        foreach ($line in $raw) { if ($line -match '^(\w+)=(.*)$') { $o[$Matches[1]] = $Matches[2].Trim() } }
        return $o
    } catch { return @{} }
}

function Get-EgressDirect {
    # Host egress without any proxy (env cleared for this call only).
    $save = @{}
    foreach ($k in @('http_proxy','https_proxy','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','all_proxy')) {
        $save[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, $null, 'Process')
    }
    try {
        $raw = & curl.exe -s -m 15 'https://www.cloudflare.com/cdn-cgi/trace' 2>$null
        $o = @{}
        foreach ($line in $raw) { if ($line -match '^(\w+)=(.*)$') { $o[$Matches[1]] = $Matches[2].Trim() } }
        return $o
    } catch { return @{} }
    finally { foreach ($k in $save.Keys) { [Environment]::SetEnvironmentVariable($k, $save[$k], 'Process') } }
}

function Get-M64([string]$Addr) {
    if (-not $Addr) { return '' }
    $Addr = $Addr.Trim()
    if ($Addr -notmatch ':') { return $Addr }   # IPv4: /32 is the bucket
    $parts = ($Addr -split ':')
    return ($parts[0..([Math]::Min(3, $parts.Count - 1))] -join ':')
}

function Get-XcodeState {
    $d = @{ blacklist = @(); offset = 0; last_hop = 0; hops = 0; current = ''; day = ''; hop_times = @(); inode = '' }
    if (Test-Path $script:StateFile) {
        try {
            $j = Get-Content $script:StateFile -Raw | ConvertFrom-Json
            # Fixed key list: assigning into a hashtable while enumerating its
            # Keys throws in .NET (caught -> defaults), a live bug we hit.
            foreach ($k in @('blacklist', 'offset', 'last_hop', 'hops', 'current', 'day', 'hop_times', 'inode')) {
                if ($null -ne $j.$k) { $d[$k] = $j.$k }
            }
            $d.blacklist = @($d.blacklist | Where-Object { $_ })
            $d.hop_times = @($d.hop_times | Where-Object { $_ -ne $null } | ForEach-Object { [int]$_ })
        } catch {}
    }
    # Daily decay (Linux guard): quota buckets reset at UTC midnight, so a
    # blacklist from a previous UTC day is dropped. In-memory here; the next
    # Save-XcodeState by hop/guard persists it.
    $today = [DateTime]::UtcNow.ToString('yyyyMMdd')
    if ($d.day -and $d.day -ne $today) { $d.blacklist = @(); $d.day = $today }
    if (-not $d.day) { $d.day = $today }
    return $d
}

function Test-Burnt([string]$Addr) {
    $m = Get-M64 $Addr
    if (-not $m) { return $false }
    $s = Get-XcodeState
    return (@($s.blacklist | Where-Object { (Get-M64 $_) -eq $m }).Count -gt 0)
}

function Save-XcodeState($State) {
    New-Item -ItemType Directory -Force -Path $script:GuardDir | Out-Null
    $tmp = "$script:StateFile.tmp.$PID"
    # Manual JSON: PS 5.1 ConvertTo-Json flattens single-element arrays to a
    # scalar, which the Linux guard's python reader would misparse. Values
    # here are IPs/prefixes/ints only; strip quotes/backslashes defensively.
    $bl = (@($State.blacklist) | Where-Object { $_ } | ForEach-Object { '"' + ("$_" -replace '["\\]', '') + '"' }) -join ', '
    $ht = (@($State.hop_times) | Where-Object { $_ -ne $null } | ForEach-Object { [int]$_ }) -join ', '
    $cur = ("$($State.current)" -replace '["\\]', '')
    $day = ("$($State.day)" -replace '["\\]', '')
    $ino = ("$($State.inode)" -replace '["\\]', '')
    $json = "{`n  `"blacklist`": [$bl],`n  `"offset`": $([int]$State.offset),`n  `"last_hop`": $([int]$State.last_hop),`n  `"hops`": $([int]$State.hops),`n  `"current`": `"$cur`",`n  `"day`": `"$day`",`n  `"hop_times`": [$ht],`n  `"inode`": `"$ino`"`n}"
    $json | Set-Content $tmp -Encoding ASCII
    Move-Item -Force $tmp $script:StateFile
}

function Add-ToBlacklist($State, [string]$Addr) {
    $m = Get-M64 $Addr
    if (-not $m) { return $State }
    $list = @(@($State.blacklist) | Where-Object { $_ -and (Get-M64 $_) -ne $m })
    $State.blacklist = @($list + $m) | Select-Object -Last 200
    return $State
}

function Wait-WarpEgress([int]$Tries = 12, [int]$DelaySec = 3) {
    # Poll proxy egress; returns trace table (may be empty if tunnel down).
    for ($i = 0; $i -lt $Tries; $i++) {
        $t = Get-EgressViasProxy
        if ($t.ip -and $t.warp -eq 'on') { return $t }
        Start-Sleep -Seconds $DelaySec
    }
    return @{}
}

# --- Guard (zen-guard) lifecycle. Linux uses flock+pidfile; Windows uses a
# pidfile whose pid is verified by command line before trusting/killing it. ---
function Test-XcodeGuardRunning {
    if (-not (Test-Path $script:GuardPidFile)) { return $false }
    try {
        $gpid = [int]((Get-Content $script:GuardPidFile -Raw).Trim())
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$gpid" -ErrorAction Stop
        return ($null -ne $p -and $p.CommandLine -match 'xcode-guard\.ps1')
    } catch { return $false }
}

function Start-XcodeGuard {
    if (Test-XcodeGuardRunning) { return $true }
    $guard = Join-Path $script:OucUserData 'scripts\xcode-guard.ps1'
    if (-not (Test-Path $guard)) { $guard = Join-Path $PSScriptRoot 'xcode-guard.ps1' }
    if (-not (Test-Path $guard)) { return $false }
    try {
        Start-Process powershell -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$guard`"") -WindowStyle Hidden | Out-Null
        # Guard startup (dot-source + Add-Type compile) can take a few seconds.
        for ($i = 0; $i -lt 12; $i++) {
            if (Test-XcodeGuardRunning) { return $true }
            Start-Sleep -Milliseconds 500
        }
        return (Test-XcodeGuardRunning)
    } catch { return $false }
}

function Stop-XcodeGuard {
    if (-not (Test-Path $script:GuardPidFile)) { return $false }
    try {
        $gpid = [int]((Get-Content $script:GuardPidFile -Raw).Trim())
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$gpid" -ErrorAction Stop
        if ($p -and $p.CommandLine -match 'xcode-guard\.ps1') {
            Stop-Process -Id $gpid -Force -ErrorAction Stop
        }
    } catch {}
    Remove-Item $script:GuardPidFile -Force -ErrorAction SilentlyContinue
    return $true
}

# Lane context written by the launcher each run (Linux: tmux pane path).
# Guard/resume read CWD (for DB prompt lookup) and NO_RESEND from here.
function Write-LaneEnv([string]$Cwd, [bool]$NoResend) {
    try {
        New-Item -ItemType Directory -Force -Path $script:GuardDir | Out-Null
        @("CWD=$Cwd", "NO_RESEND=$(if ($NoResend) { '1' } else { '0' })") | Set-Content $script:LaneEnvFile -Encoding ASCII
    } catch {}
}

function Get-LaneEnv {
    $h = @{}
    if (Test-Path $script:LaneEnvFile) {
        foreach ($line in (Get-Content $script:LaneEnvFile)) {
            if ($line -match '^([^=]+)=(.*)$') { $h[$Matches[1].Trim()] = $Matches[2].Trim() }
        }
    }
    return $h
}

# --- Focus-checked send (Windows counterpart of tmux send-keys). There is no
# tmux pane to target on Windows; keystrokes only go to the foreground window.
# We therefore require (a) a terminal-like foreground process AND (b) our
# XCode window title, unless -Force (manual xcode-send only, never the guard).
# Text goes via the clipboard (no SendKeys escaping issues with prompt text).
if (-not ([System.Management.Automation.PSTypeName]'XcodeWin32').Type) {
    Add-Type -Namespace XcodeWin -Name Win32 -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid);
'@
}

function Get-ForegroundWindowInfo {
    try {
        $hwnd = [XcodeWin32]::GetForegroundWindow()
        if ($hwnd -eq [System.IntPtr]::Zero) { return @{ title = ''; process = ''; pid = 0 } }
        $sb = New-Object System.Text.StringBuilder 512
        [void][XcodeWin32]::GetWindowText($hwnd, $sb, 512)
        [uint32]$wpid = 0
        [void][XcodeWin32]::GetWindowThreadProcessId($hwnd, [ref]$wpid)
        $proc = ''
        if ($wpid) { try { $proc = (Get-Process -Id $wpid -ErrorAction Stop).ProcessName } catch {} }
        return @{ title = $sb.ToString(); process = $proc; pid = [int]$wpid }
    } catch { return @{ title = ''; process = ''; pid = 0 } }
}

function Send-TextToTerminal([string]$Text, [switch]$Force, [switch]$DryRun) {
    $fg = Get-ForegroundWindowInfo
    $termProcs = @('WindowsTerminal', 'OpenConsole', 'powershell', 'pwsh', 'conhost', 'cmd',
                   'mintty', 'Alacritty', 'wezterm-gui', 'ghostty', 'kitty', 'Hyper')
    $isTerm = $termProcs -contains $fg.process
    $titleOk = ($fg.title -match '(?i)xcode\s*[-——]|^xcode$|made by @sahilwasgood')
    if ($DryRun) {
        Write-Host "[dry-run] would send $($Text.Length) chars to foreground process='$($fg.process)' pid=$($fg.pid) title='$($fg.title)' term=$isTerm titleOk=$titleOk force=$($Force.IsPresent)"
        if ($Text.Length -gt 200) { Write-Host "[dry-run] text starts: $($Text.Substring(0,200))" } else { Write-Host "[dry-run] text: $Text" }
        return 0
    }
    if (-not $Force -and -not ($isTerm -and $titleOk)) {
        Write-Host "xcode-send: refusing to type (foreground process='$($fg.process)' title='$($fg.title)'). Focus the XCode terminal window first, or pass -Force (manual send only)." -ForegroundColor Yellow
        return 2
    }
    if ($Force -and -not ($isTerm -and $titleOk)) {
        Write-Host "xcode-send: -Force: sending to foreground process='$($fg.process)' title='$($fg.title)'" -ForegroundColor Yellow
    }
    $oldClip = $null; $hadClip = $false
    try { $oldClip = Get-Clipboard -Raw -ErrorAction Stop; $hadClip = $null -ne $oldClip } catch {}
    try {
        Set-Clipboard -Value $Text
        Start-Sleep -Milliseconds 200
        $ws = New-Object -ComObject WScript.Shell
        $ws.SendKeys('^v')
        Start-Sleep -Milliseconds 800
        $ws.SendKeys('{ENTER}')
        Start-Sleep -Milliseconds 300
        return 0
    } catch {
        Write-Host "xcode-send: SendKeys failed: $($_.Exception.Message)" -ForegroundColor Red
        return 1
    } finally {
        if ($hadClip) { try { Set-Clipboard -Value $oldClip } catch {} }
    }
}
