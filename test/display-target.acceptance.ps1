#Requires -Version 5.1
<#
.SYNOPSIS
Opens Chrome on each screen with the launcher's arguments and window move, and reports where it landed and stayed.

.DESCRIPTION
Not part of CI: it opens visible windows. For each screen Windows lists (or the ones named
with -Screen) it starts Chrome on one throwaway profile with the launcher's arguments for
that screen, runs Move-VisualsWindow to place it fullscreen in physical pixels (including
when screens have different scale factors and launch omits geometry), checks both Win32
visible bounds/monitor and DevTools windowState, then forces Chrome out of fullscreen (and
onto another screen when one exists) to verify the continuing move restores fullscreen on
the target screen and holds it across -HoldSeconds. The throwaway profile is deleted at the
end; the dedicated visuals profile and every other Chrome are left alone.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File test\display-target.acceptance.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File test\display-target.acceptance.ps1 -Screen '\\.\DISPLAY2'
#>
[CmdletBinding()]
param(
    [string] $ChromeExe = "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    [string[]] $Screen = @(),
    [ValidateRange(1, 60)]
    [int] $HoldSeconds = 4
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$chrome = $ChromeExe
# Dot-sourcing sets the launcher's parameters to their defaults here.
. (Join-Path $PSScriptRoot '..\install\Start-PartyVisualsBrowser.ps1')
$ChromeExe = $chrome
Initialize-BrowserNative

function Wait-For([int] $Seconds, [scriptblock] $Probe) {
    $end = [datetime]::UtcNow.AddSeconds($Seconds)
    while ([datetime]::UtcNow -lt $end) {
        $value = try { & $Probe } catch { $null }
        if ($null -ne $value) { return $value }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Read-CdpWindow([Net.WebSockets.ClientWebSocket] $Socket, [string] $TargetId) {
    $cts = [Threading.CancellationTokenSource]::new(3000)
    try { return (Invoke-BrowserCdp $Socket (++$script:cdpId) 'Browser.getWindowForTarget' @{ targetId = $TargetId } $cts.Token) }
    finally { $cts.Dispose() }
}

function Test-ScreenPlacement($Target, $Screens) {
    $placement = Add-VisualsGeometry ([pscustomobject]@{ Screen = $Target; PreferredListed = $true; Reason = 'acceptance'; Position = $null; Size = $null }) $Screens
    $name = '{0} ({1})' -f $Target.Device, (@($Target.Monitors) -join ' + ')
    $portFile = Join-Path $BrowserProfile 'DevToolsActivePort'
    if (Test-Path -LiteralPath $portFile) { Remove-Item -LiteralPath $portFile }
    $launch = ((Get-BrowserArguments $placement | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
    $browser = Start-Process -FilePath $ChromeExe -WorkingDirectory (Split-Path -Parent $ChromeExe) -ArgumentList $launch -PassThru
    $socket = $null
    try {
        $moved = Move-VisualsWindow $browser $placement
        $lines = Wait-For 20 { $l = @(Get-Content -LiteralPath $portFile -ErrorAction SilentlyContinue); if ($l.Count -ge 2 -and $l[0] -match '^\d+$' -and $l[1].StartsWith('/')) { $l } }
        if ($null -eq $lines) { return "FAIL $name`: Chrome wrote no DevTools port" }
        $socket = [Net.WebSockets.ClientWebSocket]::new()
        $cts = [Threading.CancellationTokenSource]::new(5000)
        try { [void]$socket.ConnectAsync([uri]('ws://127.0.0.1:' + $lines[0] + $lines[1]), $cts.Token).GetAwaiter().GetResult() } finally { $cts.Dispose() }
        $script:cdpId = 0
        $page = Wait-For 20 {
            $c = [Threading.CancellationTokenSource]::new(3000)
            try {
                $t = (Invoke-BrowserCdp $socket (++$script:cdpId) 'Target.getTargets' @{} $c.Token).targetInfos
                $p = @($t | Where-Object { $_.type -in @('page', 'app') })
                if ($p.Count -gt 0) { $p[0] }
            } finally { $c.Dispose() }
        }
        if ($null -eq $page) { return "FAIL $name`: Chrome showed no page" }
        $hwnd = [PartyBrowserNative]::FindBrowserWindow($browser.Id)
        $state = if ($hwnd -ne [IntPtr]::Zero) { [PartyBrowserNative]::InspectWindow($hwnd) } else { $null }
        $win = Read-CdpWindow $socket $page.targetId
        $bounds = $win.bounds
        $initialOk = $moved -and (Test-VisualsWindowFullscreenOnScreen $state $Target) -and $bounds.windowState -eq 'fullscreen'
        if ($initialOk -and $placement.Position) {
            $initialOk = ('{0},{1}' -f $bounds.left, $bounds.top) -eq $placement.Position -and ('{0},{1}' -f $bounds.width, $bounds.height) -eq $placement.Size
        }

        # Drift recovery: exit fullscreen (and move to another screen if present), then confirm Move-VisualsWindow restores it.
        $c = [Threading.CancellationTokenSource]::new(3000)
        try { [void](Invoke-BrowserCdp $socket (++$script:cdpId) 'Browser.setWindowBounds' @{ windowId = $win.windowId; bounds = @{ windowState = 'normal' } } $c.Token) } finally { $c.Dispose() }
        Start-Sleep -Milliseconds 300
        $other = @($Screens | Where-Object { $_.Device -ine $Target.Device })
        if ($other.Count -gt 0 -and $hwnd -ne [IntPtr]::Zero) {
            [void][PartyBrowserNative]::PlaceWindow($hwnd, $other[0].X + 40, $other[0].Y + 40, 800, 600)
            Start-Sleep -Milliseconds 300
        }
        $recovered = Move-VisualsWindow $browser $placement
        Start-Sleep -Seconds $HoldSeconds
        $hwndAfter = [PartyBrowserNative]::FindBrowserWindow($browser.Id)
        $stateAfter = if ($hwndAfter -ne [IntPtr]::Zero) { [PartyBrowserNative]::InspectWindow($hwndAfter) } else { $null }
        $boundsAfter = (Read-CdpWindow $socket $page.targetId).bounds
        $heldOk = $recovered -and (Test-VisualsWindowFullscreenOnScreen $stateAfter $Target) -and $boundsAfter.windowState -eq 'fullscreen'
        if ($heldOk -and $placement.Position) {
            $heldOk = ('{0},{1}' -f $boundsAfter.left, $boundsAfter.top) -eq $placement.Position -and ('{0},{1}' -f $boundsAfter.width, $boundsAfter.height) -eq $placement.Size
        }

        $winText = if ($null -ne $stateAfter) { '{0},{1} {2}x{3} on {4}' -f $stateAfter.X, $stateAfter.Y, $stateAfter.Width, $stateAfter.Height, $stateAfter.Device } else { 'no browser window' }
        $expected = 'fullscreen {0},{1} {2}x{3} on {4}' -f $Target.X, $Target.Y, $Target.Width, $Target.Height, $Target.Device
        $ok = $initialOk -and $heldOk
        return ('{0} {1}: initial={2} recovered={3} cdp={4} win32=({5}) (expected {6})' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $name, $initialOk, $heldOk, $boundsAfter.windowState, $winText, $expected)
    } finally {
        if ($null -ne $socket) { $socket.Dispose() }
        Close-VisualsBrowser $browser
    }
}

if (-not (Test-Path -LiteralPath $ChromeExe -PathType Leaf)) { throw "Chrome is missing: $ChromeExe" }
$BrowserProfile = Join-Path ([IO.Path]::GetTempPath()) ('party-visuals-display-acceptance-' + [guid]::NewGuid().ToString('N'))
$VisualizerUrl = 'data:text/html,<body style="background:%23103;color:%23fff;font:10vw sans-serif">Party Visuals placement test</body>'
New-Item -ItemType Directory -Path $BrowserProfile | Out-Null
$failed = 0
try {
    $screens = @(Get-VisualsScreens)
    $targets = @($screens | Where-Object { $Screen.Count -eq 0 -or $Screen -contains $_.Device })
    if ($targets.Count -eq 0) { throw "No listed screen matches: $($Screen -join ', ')" }
    foreach ($target in $targets) {
        $line = Test-ScreenPlacement $target $screens
        Write-Host $line
        if ($line.StartsWith('FAIL')) { $failed++ }
    }
} finally {
    Start-Sleep -Seconds 2
    Remove-Item -LiteralPath $BrowserProfile -Recurse -Force -ErrorAction SilentlyContinue
}
exit ([int]($failed -gt 0))
