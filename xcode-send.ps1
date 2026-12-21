# XCode send (Windows). Counterpart of scripts/xcode-send.sh.
# Usage:
#   xcode-send "your text"
#   xcode-send -Text "your text"
#   xcode-send -File prompt.txt
#   echo "your text" | xcode-send
# Sends text + Enter into the XCode terminal. Windows has no tmux pane to
# target, so this activates the XCode-titled window when found and otherwise
# requires it to be the focused terminal (see Send-TextToTerminal). -Force
# sends to whatever terminal is foreground (manual only; guard never forces).
param(
    [string]$Text = '',
    [string]$File = '',
    [switch]$Force,
    [switch]$DryRun
)
. "$PSScriptRoot\xcode-common.ps1"

if ($File) {
    if (-not (Test-Path $File)) { Write-Error "xcode-send: file not found: $File"; exit 2 }
    $Text = Get-Content $File -Raw
} elseif (-not $Text -and [Console]::IsInputRedirected) {
    $Text = [Console]::In.ReadToEnd()
}
if (-not $Text) { Write-Error "usage: xcode-send [-Text text | -File file] (or pipe text)"; exit 2 }
if ($Text.Length -gt 8000) { $Text = $Text.Substring(0, 8000) }

if (-not $DryRun) {
    # Best effort: bring our XCode window forward if one is titled as such.
    try {
        $cand = Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -match '(?i)xcode\s*[-——]|^xcode$|made by @sahilwasgood' } |
            Select-Object -First 1
        if ($cand) {
            $ws = New-Object -ComObject WScript.Shell
            [void]$ws.AppActivate($cand.MainWindowTitle)
            Start-Sleep -Milliseconds 300
        }
    } catch {}
}

$rc = Send-TextToTerminal $Text -Force:$Force -DryRun:$DryRun
if ($rc -eq 0 -and -not $DryRun) { Write-Host "xcode-send: sent $($Text.Length) chars" }
exit $rc
