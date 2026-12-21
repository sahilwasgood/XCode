# XCode auto-resend (Windows). Counterpart of scripts/xcode-resume.sh.
# Reads the last user prompt for the lane directory from the OpenCode DB
# (read-only, via Bun SQLite + xcode-lastprompt.mjs; V2 schema) and re-sends
# it into the XCode terminal after a quota rotation. Unlike tmux send-keys
# (which targets a pane by name), Windows keystrokes go to the FOREGROUND
# window, so sending requires the XCode terminal to be focused and titled
# as ours (see Send-TextToTerminal in xcode-common.ps1); otherwise it skips
# safely and reports that you should re-send manually.
# Opt out: XCODE_NO_RESEND=1 (or XCODE_NO_TMUX=1, honored for parity).
param([switch]$DryRun)
. "$PSScriptRoot\xcode-common.ps1"

$lane = Get-LaneEnv
$dir = if ($lane.CWD) { $lane.CWD } else { (Get-Location).Path }
$db = if ($env:OPENCODE_DB) { $env:OPENCODE_DB } else { Join-Path $HOME '.local\share\opencode\opencode.db' }

$disabled = ($env:XCODE_NO_RESEND -eq '1' -or $env:XCODE_NO_TMUX -eq '1' -or $lane.NO_RESEND -eq '1')
if ($disabled -and -not $DryRun) {
    Write-Host "xcode-resume: auto-resend disabled (XCODE_NO_RESEND/lane.env); not sending"
    exit 0
}

$prompt = ''
$bun = Get-Command bun -ErrorAction SilentlyContinue
$lookup = Join-Path $PSScriptRoot 'xcode-lastprompt.mjs'
if ($bun -and (Test-Path $db) -and (Test-Path $lookup)) {
    try {
        $prompt = (& $bun.Source run $lookup $db $dir 2>$null | Out-String).Trim()
    } catch { $prompt = '' }
}
$source = 'DB'
if (-not $prompt) {
    # README behavior of the Linux tool when no prompt is found.
    $prompt = 'continue the previous task'
    $source = 'fallback (no prompt found in DB)'
}
if ($prompt.Length -gt 8000) { $prompt = $prompt.Substring(0, 8000) }

if ($disabled) {
    Write-Host "xcode-resume: disabled; would have re-sent ($source): $($prompt.Substring(0, [Math]::Min(120, $prompt.Length)))..."
    exit 0
}

$rc = Send-TextToTerminal $prompt -DryRun:$DryRun
if ($rc -eq 0) {
    if (-not $DryRun) { Write-Host "xcode-resume: auto-resent prompt ($($prompt.Length) chars, $source)" }
} elseif ($rc -eq 2) {
    Write-Host "xcode-resume: not sent - XCode terminal not in foreground; focus it and re-send your message"
}
exit $rc
