#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string] $ConfigPath, [ValidateSet('none', 'on', 'off', 'unknown')][string] $DisplayPower = 'none')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Console.In is a synchronized reader: its ReadLineAsync returns only once a line has arrived, which would hold
# the loop below until the stop. This reader's returns at once; one reader takes both lines.
$stdin = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Console]::InputEncoding, $false)
# The controller assigns this process to its Job before permitting any children.
if ($stdin.ReadLine() -ne 'start') { exit 0 }
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
if ($config.version -ne 1) { throw 'Unsupported worker configuration.' }
. (Join-Path $PSScriptRoot 'Start-PartyVisualsNodecg.ps1')
. (Join-Path $PSScriptRoot 'Start-PartyVisualsBrowser.ps1')
$NodeExe = $config.nodeExe
$ChromeExe = $config.chromeExe
$NodecgRoot = $config.nodecgRoot
$BrowserProfile = $config.browserProfile
$HelperPath = $config.helperPath
$VisualizerUrl = $config.visualizerUrl
$ControlsUrl = $config.controlsUrl
$NodecgConfig = $config.nodecgConfig
$TelemetryFile = $config.telemetryFile
$StatusFile = $config.statusFile
$Curtain = [bool]$config.curtain
$Room = [bool]$config.room
$Panels = [string]$config.panels
$Fixture = [int]$config.fixture
$Fps = [int]$config.fps
$PreferredDisplay = if ($config.PSObject.Properties['preferredDisplay']) { [string]$config.preferredDisplay } else { '' }
$nodecg = $null; $browser = $null; $helper = $null
$nodeOwned = $false; $browserOwned = $false
Initialize-NodecgNative
Initialize-BrowserNative
$log = New-Object PartyNodecgLog($config.logFile, 1MB)
$nodeMutex = New-Object Threading.Mutex($false, (Get-LauncherMutexName))
$browserMutex = New-Object Threading.Mutex($false, 'Local\PartyVisuals-Browser-Launch')
try {
    try { $nodeOwned = $nodeMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $nodeOwned = $true }
    try { $browserOwned = $browserMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $browserOwned = $true }
    if (-not $nodeOwned -or -not $browserOwned) { throw 'A previous launcher still owns visuals; finish controller cutover before Start.' }
    Assert-BrowserConfiguration
    $open = Get-ProfileBrowser
    if ($null -ne $open -and $open.RestoredAtSignIn) { throw 'A browser window restored by Windows at sign-in is open; close it before Start.' }
    if ($null -ne $open) { throw 'The dedicated browser is already open outside this session; close it before Start.' }
    $controls = [uri]$ControlsUrl
    $listeners = @(Get-NetTCPConnection -LocalPort $controls.Port -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count) { throw 'NodeCG port is already in use outside this controller; no second instance was started.' }
    $nodecg = Start-NodecgProcess $log
    $browser = Open-VisualsBrowser $DisplayPower
    # The controller logs and shows the newest display event's text; listing and power stay the session's.
    $sendDisplay = { param($text) [Console]::WriteLine((@{ event = 'display'; text = $text; preferredListed = $VisualsPlacement.PreferredListed; power = $VisualsPlacement.Power } | ConvertTo-Json -Compress)) }
    $windowWatch = if ($null -ne $VisualsPlacement -and $null -ne $VisualsPlacement.Screen) { New-VisualsWindowWatch $browser $VisualsPlacement -Report { param($text) & $sendDisplay ((Format-VisualsPlacement $VisualsPlacement) + '; ' + $text) } } else { $null }
    if ($null -ne $VisualsPlacement) { & $sendDisplay (Format-VisualsPlacement $VisualsPlacement) }
    $helper = Start-BrowserHelper
    [Console]::WriteLine('{"event":"ready"}')
    $inputLine = $stdin.ReadLineAsync()
    while ($true) {
        if ($inputLine.IsCompleted) { break }
        if ($browser.HasExited) { [Console]::WriteLine('{"event":"browser-ended"}'); break }
        if ($helper.HasExited) { throw 'Capture helper ended; inspect diagnostics before starting again.' }
        if ($nodecg.Process.HasExited) { throw 'NodeCG ended; inspect its local log before starting again.' }
        if ($null -ne $windowWatch) { [void](Sync-VisualsWindow $windowWatch) }
        Start-Sleep -Milliseconds 200
    }
} catch {
    [Console]::WriteLine((@{ event = 'error'; reason = $_.Exception.Message } | ConvertTo-Json -Compress))
    exit 1
} finally {
    Stop-BrowserHelper $helper
    Close-VisualsBrowser $browser
    Stop-NodecgProcess $nodecg $log
    if ($browserOwned) { $browserMutex.ReleaseMutex() }
    if ($nodeOwned) { $nodeMutex.ReleaseMutex() }
    $browserMutex.Dispose(); $nodeMutex.Dispose()
}
