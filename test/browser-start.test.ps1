#Requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:passed = 0
function Check([string] $Name, [bool] $Ok) {
    if (-not $Ok) { throw "FAIL $Name" }
    $script:passed++
    Write-Host "ok $Name"
}
function Throws([string] $Name, [scriptblock] $Action) {
    $failed = $false
    try { & $Action | Out-Null } catch { $failed = $true }
    Check $Name $failed
}
$launcherFile = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\install\Start-PartyVisualsBrowser.ps1'))
. $launcherFile
# A running visuals task polls the real stop file and owns the real task name; the tests must not reach either.
$StopFile = Join-Path ([IO.Path]::GetTempPath()) ('party-visuals-stop-' + [guid]::NewGuid().ToString('N'))
$TaskName = 'PartyVisuals Browser Test ' + [guid]::NewGuid().ToString('N')
Initialize-BrowserNative
$BrowserProfile = 'C:\Users\Test User\AppData\Local\PartyVisuals\browser-profile'
$VisualizerUrl = 'http://music-assistant.test:8095/#/now-playing?player=test-player&frameless=1'
foreach ($value in @('plain', 'C:\trailing space\', 'a"quoted"b', 'http://example.test/#/?a=1&b=2', '')) {
    $roundtrip = [PartyBrowserNative]::Arguments('program.exe ' + (ConvertTo-NativeArgument $value))
    Check ('native argument round trip: ' + $value) ($roundtrip.Count -eq 2 -and $roundtrip[1] -ceq $value)
}
Throws 'arguments reject line breaks' { ConvertTo-NativeArgument "a`nb" }
$browserArgs = @(Get-BrowserArguments)
Check 'Chrome debugging is ephemeral and explicitly loopback' ($browserArgs -contains '--remote-debugging-port=0' -and $browserArgs -contains '--remote-debugging-address=127.0.0.1')
Check 'dedicated visualizer keeps rendering and capture timers when unfocused' ($browserArgs -contains '--disable-backgrounding-occluded-windows' -and $browserArgs -contains '--disable-renderer-backgrounding' -and $browserArgs -contains '--disable-background-timer-throttling')
Check 'Chrome retains dedicated profile and normal auth storage' ($browserArgs -contains ('--user-data-dir=' + $BrowserProfile) -and -not ($browserArgs -match 'incognito|guest|disable-web-security'))
Check 'Chrome opens the visualizer app fullscreen' ($browserArgs -contains '--start-fullscreen' -and $browserArgs -contains ('--app=' + $VisualizerUrl))
Check 'no window geometry, so Chrome keeps the screen the operator chose' (-not ($browserArgs -match '^--window-(position|size)='))

function New-Screen([string] $Device, [string[]] $Monitors, [int] $X, [int] $Y, [int] $Width, [int] $Height, [bool] $Primary = $false, [int] $Dpi = 96) {
    [pscustomobject]@{ Device = $Device; Monitors = $Monitors; X = $X; Y = $Y; Width = $Width; Height = $Height; Primary = $Primary; Dpi = $Dpi }
}
$deskLeft = New-Screen '\\.\DISPLAY1' @('Desk Monitor') 0 0 3840 1600 $true
$deskRight = New-Screen '\\.\DISPLAY2' @('Desk Monitor') 3840 0 3840 1600
$tv = New-Screen '\\.\DISPLAY3' @('Big TV') 1920 -2160 3840 2160
$layout = @($deskLeft, $deskRight, $tv)
$pick = Select-VisualsScreen $layout 'Big TV' 'on'
Check 'the preferred display opens the visuals when it is connected and on' ($pick.Screen.Device -eq '\\.\DISPLAY3' -and $pick.PreferredListed -and $pick.Reason -eq 'the preferred display is connected and on')
$pick = Select-VisualsScreen $layout 'Big TV' 'none'
Check 'without a power entity a connected preferred display counts as on' ($pick.Screen.Device -eq '\\.\DISPLAY3' -and $pick.Reason -eq 'the preferred display is connected')
$pick = Select-VisualsScreen $layout 'Big TV' 'unknown'
Check 'an unknown power reading leaves the choice to the display list' ($pick.Screen.Device -eq '\\.\DISPLAY3' -and $pick.Reason -eq 'the preferred display is connected; its power is not known')
$pick = Select-VisualsScreen $layout 'Big TV' 'off'
Check 'a preferred display that is off gives way to a screen that is not the primary' ($pick.Screen.Device -eq '\\.\DISPLAY2' -and $pick.PreferredListed -and $pick.Reason -eq 'the preferred display is off; first screen other than the primary')
Check 'the placement records the power reading it was chosen with' ($pick.Power -eq 'off' -and (Select-VisualsScreen $layout 'Big TV' 'none').Power -eq 'none')
function New-WindowBrowser([IntPtr] $Window, [int] $Id = 77) {
    $fake = [pscustomobject]@{ Id = $Id; HasExited = $false; MainWindowHandle = $Window; Lookups = 0 }
    $fake
}
function New-WindowState([string] $Device, [int] $X, [int] $Y, [int] $Width, [int] $Height, [bool] $Fullscreen = $true, [bool] $HasCaption = $false, [bool] $Minimized = $false) {
    [pscustomobject]@{ Device = $Device; X = $X; Y = $Y; Width = $Width; Height = $Height; Fullscreen = $Fullscreen; HasCaption = $HasCaption; Minimized = $Minimized }
}
$onTv = Select-VisualsScreen $layout 'Big TV' 'on'
Check 'a non-fullscreen window clamped to the work area still counts as on the chosen screen' ((Test-VisualsWindowOnScreen (New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2120 $false $true) $tv) -and -not (Test-VisualsWindowFullscreenOnScreen (New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2120 $false $true) $tv))
Check 'a windowed frame inside the chosen screen counts as on it, but not fullscreen' ((Test-VisualsWindowOnScreen (New-WindowState '\\.\DISPLAY3' 2100 -2000 1280 720 $false $true) $tv) -and -not (Test-VisualsWindowFullscreenOnScreen (New-WindowState '\\.\DISPLAY3' 2100 -2000 1280 720 $false $true) $tv))
Check 'a window on another monitor or minimized does not count as on the chosen screen' (-not (Test-VisualsWindowOnScreen (New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false) $tv) -and -not (Test-VisualsWindowOnScreen (New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2160 $false $false $true) $tv))

$script:winState = New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false
$script:placed = @(); $script:fullscreenCalls = 0
$findMain = { param($browser) $browser.Lookups++; $browser.MainWindowHandle }
$inspect = { param($window) $script:winState }
$place = { param($window, $screen) $script:placed += ,@($window.ToInt64(), $screen.X, $screen.Y, $screen.Width, $screen.Height); $script:winState = New-WindowState $screen.Device $screen.X $screen.Y $screen.Width $screen.Height $true $false; $true }
$makeFullscreen = { $script:fullscreenCalls++; $script:winState = New-WindowState $script:winState.Device $tv.X $tv.Y $tv.Width $tv.Height $true $false; $true }
$script:screenList = $layout; $script:screenReads = 0
$listed = { $script:screenReads++; $script:screenList }
Check 'a window Chrome opened on another screen is put on the chosen screen' ((Move-VisualsWindow (New-WindowBrowser ([IntPtr]7)) $onTv $findMain $inspect $place $makeFullscreen { } -Screens $listed) -and $script:placed.Count -eq 1 -and ($script:placed[0] -join ',') -eq '7,1920,-2160,3840,2160')
$script:placed = @()
Check 'a window already fullscreen on the chosen screen is left alone' ((Move-VisualsWindow (New-WindowBrowser ([IntPtr]7)) $onTv $findMain $inspect $place $makeFullscreen { }) -and $script:placed.Count -eq 0)
$script:winState = New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false; $script:placed = @(); $script:readings = 0
$bounces = { param($window) $script:readings++; if ($script:readings -eq 3) { $script:winState = New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false }; $script:winState }
Check 'a window Chrome moves back after the first reading is put there again' ((Move-VisualsWindow (New-WindowBrowser ([IntPtr]7)) $onTv $findMain $bounces $place $makeFullscreen { } -Screens $listed) -and $script:placed.Count -eq 2)
$script:placed = @(); $late = New-WindowBrowser ([IntPtr]::Zero)
$lateFind = { param($browser) $browser.Lookups++; if ($browser.Lookups -ge 4) { $browser.MainWindowHandle = [IntPtr]9 }; $browser.MainWindowHandle }
$script:winState = New-WindowState '\\.\DISPLAY1' 0 0 3840 1600 $true $false
Check 'the move waits for the browser window to exist' ((Move-VisualsWindow $late $onTv $lateFind $inspect $place $makeFullscreen { } -Screens $listed) -and $late.Lookups -ge 4 -and $script:placed.Count -eq 1)
$mixedPick = Select-VisualsScreen @($deskLeft, (New-Screen '\\.\DISPLAY3' @('Big TV') 1920 -2160 3840 2160 $false 144)) 'Big TV' 'on'
$script:placed = @(); $script:winState = New-WindowState '\\.\DISPLAY1' 0 0 3840 1600 $true $false
Check 'with different scale factors the window is still moved in physical pixels' ($null -eq $mixedPick.Position -and (Move-VisualsWindow (New-WindowBrowser ([IntPtr]7)) $mixedPick $findMain $inspect $place $makeFullscreen { } -Screens $listed) -and $script:placed.Count -eq 1 -and ($script:placed[0] -join ',') -eq '7,1920,-2160,3840,2160')
$gone = New-WindowBrowser ([IntPtr]7); $gone.HasExited = $true
Check 'a browser that has exited is not waited for' (-not (Move-VisualsWindow $gone $onTv $findMain $inspect $place $makeFullscreen { }) -and $gone.Lookups -eq 0)

# Continuing session watch: steady-state throttle, later drift recovery, non-fullscreen recovery, and dialog rejection.
$script:clockNow = [datetime]'2026-12-27T18:00:00Z'
$script:inspectCalls = 0; $script:placed = @(); $script:fullscreenCalls = 0
$script:winState = New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2160 $true $false
$script:validWindow = [IntPtr]11
$watch = New-VisualsWindowWatch (New-WindowBrowser ([IntPtr]11)) $onTv `
    -Find { param($b) $script:validWindow } `
    -Validate { param($w, $b) $w -eq $script:validWindow } `
    -Inspect { param($w) $script:inspectCalls++; $script:winState } `
    -Place $place `
    -Fullscreen $makeFullscreen `
    -Clock { $script:clockNow } `
    -Screens $listed `
    -SteadySeconds 1 -FullscreenCooldownSeconds 2
[void](Sync-VisualsWindow $watch); [void](Sync-VisualsWindow $watch)
Check 'watch settles on the third consecutive fullscreen reading' ((Sync-VisualsWindow $watch) -and $watch.Settled -eq 3 -and $script:inspectCalls -eq 3)
$script:clockNow = $script:clockNow.AddMilliseconds(400)
Check 'settled watch skips Win32 checks inside its steady interval' ((Sync-VisualsWindow $watch) -and $script:inspectCalls -eq 3)
$script:clockNow = $script:clockNow.AddSeconds(5)
$script:winState = New-WindowState '\\.\DISPLAY1' 0 0 3840 1600 $true $false
Check 'a later move to another screen during the session is corrected on the next check' (-not (Sync-VisualsWindow $watch) -and $script:placed.Count -eq 1 -and ($script:placed[0] -join ',') -eq '11,1920,-2160,3840,2160')
[void](Sync-VisualsWindow $watch); [void](Sync-VisualsWindow $watch)
Check 'after correcting a mid-session drift the watch settles again' (Sync-VisualsWindow $watch)

$script:placed = @(); $script:fullscreenCalls = 0
$script:clockNow = $script:clockNow.AddSeconds(5)
$script:winState = New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2120 $false $true
$stayWindowed = { $script:fullscreenCalls++; $true }
$watch.Fullscreen = $stayWindowed
Check 'a non-fullscreen window already on the chosen screen requests fullscreen without spamming PlaceWindow' (-not (Sync-VisualsWindow $watch) -and $script:placed.Count -eq 0 -and $script:fullscreenCalls -eq 1)
$script:clockNow = $script:clockNow.AddMilliseconds(400)
[void](Sync-VisualsWindow $watch)
Check 'fullscreen restore respects its cooldown so Chrome is not hammered' ($script:fullscreenCalls -eq 1)
$script:clockNow = $script:clockNow.AddSeconds(3)
$watch.Fullscreen = $makeFullscreen
[void](Sync-VisualsWindow $watch)
Check 'once fullscreen is restored after cooldown the watch settles' ($script:fullscreenCalls -eq 2 -and (Sync-VisualsWindow $watch) -eq $false -and (Sync-VisualsWindow $watch) -eq $false -and (Sync-VisualsWindow $watch))

$script:placed = @(); $script:fullscreenCalls = 0
$script:clockNow = $script:clockNow.AddSeconds(5)
$script:winState = New-WindowState '\\.\DISPLAY1' 0 0 1280 720 $false $true
[void](Sync-VisualsWindow $watch)
Check 'a non-fullscreen window on another screen is moved first before requesting fullscreen' ($script:placed.Count -eq 1 -and $script:fullscreenCalls -eq 0)

# A move that does not take effect: paced retries, one report per unsettled episode, no move to a screen Windows no longer lists there.
$script:clockNow = [datetime]'2026-12-27T19:00:00Z'
$script:placed = @(); $script:reports = @(); $script:screenReads = 0
$script:winState = New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false
$stuck = { param($window, $screen) $script:placed += 1; $false }
$stuckWatch = New-VisualsWindowWatch (New-WindowBrowser ([IntPtr]7)) $onTv `
    -Find $findMain -Validate { param($w, $b) $true } -Inspect $inspect -Place $stuck -Fullscreen $makeFullscreen `
    -Clock { $script:clockNow } -Screens $listed -Report { param($text) $script:reports += $text }
[void](Sync-VisualsWindow $stuckWatch)
$script:clockNow = $script:clockNow.AddMilliseconds(200)
[void](Sync-VisualsWindow $stuckWatch)
Check 'two ticks 200 ms apart make one move and read the screen list once' ($script:placed.Count -eq 1 -and $script:screenReads -eq 1)
$script:clockNow = $script:clockNow.AddMilliseconds(800)
[void](Sync-VisualsWindow $stuckWatch)
Check 'a move that did not take effect is tried again a second later' ($script:placed.Count -eq 2)
$script:clockNow = $script:clockNow.AddMilliseconds(13800)
[void](Sync-VisualsWindow $stuckWatch)
$reportsBefore = $script:reports.Count
$script:clockNow = $script:clockNow.AddMilliseconds(200)
[void](Sync-VisualsWindow $stuckWatch)
$script:clockNow = $script:clockNow.AddSeconds(30)
[void](Sync-VisualsWindow $stuckWatch)
Check 'a window that has not settled for 15 seconds is reported once, and the move is still retried' ($reportsBefore -eq 0 -and ($script:reports -join '|') -eq 'its window did not stay on that screen' -and $script:placed.Count -eq 4)
$script:winState = New-WindowState '\\.\DISPLAY3' 1920 -2160 3840 2160 $true $false
$script:screenReads = 0
[void](Sync-VisualsWindow $stuckWatch); [void](Sync-VisualsWindow $stuckWatch)
$settledAgain = Sync-VisualsWindow $stuckWatch
Check 'a settled window does not read the screen list' ($settledAgain -and $script:screenReads -eq 0)
$script:winState = New-WindowState '\\.\DISPLAY2' 3840 0 3840 1600 $true $false
$script:clockNow = $script:clockNow.AddSeconds(14)
[void](Sync-VisualsWindow $stuckWatch)
$reportsBefore = $script:reports.Count
$script:clockNow = $script:clockNow.AddSeconds(1)
[void](Sync-VisualsWindow $stuckWatch)
Check 'the report comes again only after the window had settled in between' ($reportsBefore -eq 1 -and $script:reports.Count -eq 2)
$script:placed = @()
$script:screenList = @($deskLeft, $deskRight)
$script:clockNow = $script:clockNow.AddSeconds(2)
[void](Sync-VisualsWindow $stuckWatch)
$script:screenList = @($deskLeft, $deskRight, (New-Screen '\\.\DISPLAY3' @('Big TV') 7680 0 3840 2160))
$script:clockNow = $script:clockNow.AddSeconds(2)
[void](Sync-VisualsWindow $stuckWatch)
Check 'a window is not moved to a screen Windows no longer lists, or lists at another place' ($script:placed.Count -eq 0)
$script:screenList = $layout
$script:clockNow = $script:clockNow.AddSeconds(2)
[void](Sync-VisualsWindow $stuckWatch)
Check 'once the screen is listed again the move resumes' ($script:placed.Count -eq 1)

$script:placed = @()
$dialogWatch = New-VisualsWindowWatch (New-WindowBrowser ([IntPtr]99)) $onTv `
    -Find { param($b) [IntPtr]::Zero } `
    -Validate { param($w, $b) $false } `
    -Inspect $inspect -Place $place -Fullscreen $makeFullscreen -Clock { $script:clockNow }
$dialogWatch.Window = [IntPtr]99
Check 'a dialog or non-browser MainWindowHandle is rejected and never moved' (-not (Sync-VisualsWindow $dialogWatch) -and $dialogWatch.Window -eq [IntPtr]::Zero -and $script:placed.Count -eq 0)
Check 'no window has no bounds or state' (@([PartyBrowserNative]::WindowBounds([IntPtr]::Zero)).Count -eq 0 -and $null -eq [PartyBrowserNative]::InspectWindow([IntPtr]::Zero))
Check 'a non-Chrome process window is never mistaken for a Chrome browser window' (-not [PartyBrowserNative]::IsBrowserWindow([IntPtr]::Zero, $PID) -and [PartyBrowserNative]::FindBrowserWindow(0) -eq [IntPtr]::Zero -and [PartyBrowserNative]::FindBrowserWindow($PID) -eq [IntPtr]::Zero)
$pick = Select-VisualsScreen @($deskLeft, $deskRight) 'Big TV' 'on'
Check 'a preferred display Windows does not list gives way to a screen that is not the primary' ($pick.Screen.Device -eq '\\.\DISPLAY2' -and -not $pick.PreferredListed -and $pick.Reason -eq 'the preferred display is not connected; first screen other than the primary')
$farLeft = New-Screen '\\.\DISPLAY4' @('Side Monitor') -1920 0 1920 1080
$farLeftLow = New-Screen '\\.\DISPLAY5' @('Side Monitor') -1920 1080 1920 1080
$pick = Select-VisualsScreen @($farLeftLow, $deskLeft, $deskRight, $tv, $farLeft) 'Big TV' 'off'
Check 'of several other screens the leftmost is taken, the top one of two at the same left edge' ($pick.Screen.Device -eq '\\.\DISPLAY4')
$pick = Select-VisualsScreen @($deskLeft, $tv) 'Big TV' 'off'
Check 'with only the primary left the visuals open there' ($pick.Screen.Device -eq '\\.\DISPLAY1' -and $pick.Reason -eq 'the preferred display is off; no screen other than the primary')
$pick = Select-VisualsScreen @($deskLeft) 'Big TV' 'on'
Check 'a single screen takes the visuals' ($pick.Screen.Device -eq '\\.\DISPLAY1' -and $pick.Reason -eq 'the preferred display is not connected; no screen other than the primary')
$tvFirst = New-Screen '\\.\DISPLAY1' @('Big TV') 0 0 3840 2160 $true
$pick = Select-VisualsScreen @($tvFirst, (New-Screen '\\.\DISPLAY2' @('Desk Monitor') 3840 0 3840 1600)) 'Big TV' 'on'
Check 'a preferred display that is the primary is still the preferred display' ($pick.Screen.Device -eq '\\.\DISPLAY1' -and $pick.PreferredListed)
$pick = Select-VisualsScreen $layout 'big tv' 'on'
$part = Select-VisualsScreen $layout 'TV' 'on'
Check 'the display name matches whole, in any letter case' ($pick.Screen.Device -eq '\\.\DISPLAY3' -and $pick.PreferredListed -and -not $part.PreferredListed -and $part.Reason.StartsWith('the preferred display is not connected'))
$pick = Select-VisualsScreen $layout 'Desk Monitor' 'on'
Check 'of two screens with the preferred name the one that is not the primary is taken' ($pick.Screen.Device -eq '\\.\DISPLAY2')
$clone = New-Screen '\\.\DISPLAY2' @('Desk Monitor', 'Big TV') 3840 0 3840 1600
$pick = Select-VisualsScreen @($deskLeft, $clone) 'Big TV' 'on'
Check 'a preferred display mirroring another screen is found on that screen' ($pick.Screen.Device -eq '\\.\DISPLAY2' -and $pick.PreferredListed)
$pick = Select-VisualsScreen @() 'Big TV' 'on'
Check 'no listed screen leaves the window where Chrome last left it' ($null -eq $pick.Screen -and $null -eq $pick.Position -and $pick.Reason -eq 'Windows listed no screen')

$pick = Select-VisualsScreen $layout 'Big TV' 'on'
Check 'at 100 % the window covers the chosen screen in its own pixels' ($pick.Position -eq '1920,-2160' -and $pick.Size -eq '3840,2160')
$scaled = @($layout | ForEach-Object { $s = $_.PSObject.Copy(); $s.Dpi = 120; $s })
$pick = Select-VisualsScreen $scaled 'Big TV' 'on'
Check 'one shared scale factor converts to Chrome''s device-independent pixels' ($pick.Position -eq '1536,-1728' -and $pick.Size -eq '3072,1728')
$odd = @((New-Screen '\\.\DISPLAY1' @('Desk Monitor') 0 0 1000 1000 $true 144), (New-Screen '\\.\DISPLAY2' @('Big TV') 1000 1 1001 999 $false 144))
$pick = Select-VisualsScreen $odd 'Big TV' 'on'
Check 'fractional device-independent edges enclose the screen' ($pick.Position -eq '666,0' -and $pick.Size -eq '668,667')
$mixed = @($deskLeft, $deskRight, (New-Screen '\\.\DISPLAY3' @('Big TV') 1920 -2160 3840 2160 $false 144))
$pick = Select-VisualsScreen $mixed 'Big TV' 'on'
Check 'screens with different scale factors omit launch geometry and say the window moves after launch' ($pick.Screen.Device -eq '\\.\DISPLAY3' -and $null -eq $pick.Position -and $pick.Reason -eq 'the preferred display is connected and on; screens have different scale factors (100 %, 150 %), so the window is moved in physical pixels after launch')
$unread = @($deskLeft, (New-Screen '\\.\DISPLAY3' @('Big TV') 1920 -2160 3840 2160 $false 0))
$pick = Select-VisualsScreen $unread 'Big TV' 'on'
Check 'an unread scale factor omits launch geometry and moves after launch' ($null -eq $pick.Position -and $pick.Reason.EndsWith('; Windows did not report every screen''s scale factor, so the window is moved in physical pixels after launch'))

$pick = Select-VisualsScreen $layout 'Big TV' 'on'
$placedArgs = @(Get-BrowserArguments $pick)
Check 'a placed launch carries the chosen screen and stays fullscreen' ($placedArgs -contains '--window-position=1920,-2160' -and $placedArgs -contains '--window-size=3840,2160' -and $placedArgs -contains '--start-fullscreen' -and $placedArgs[-1] -eq ('--app=' + $VisualizerUrl))
Check 'a placement without geometry adds none' (-not (@(Get-BrowserArguments (Select-VisualsScreen $mixed 'Big TV' 'on')) -match '^--window-'))
Check 'the log line names the screen, its monitor, where it is and why' ((Format-VisualsPlacement (Select-VisualsScreen $layout 'Big TV' 'off')) -eq '\\.\DISPLAY2 (Desk Monitor, 3840x1600 at 3840,0): the preferred display is off; first screen other than the primary')
Throws 'an unknown power reading is refused' { Select-VisualsScreen $layout 'Big TV' 'maybe' }

Check 'Windows'' display configuration records keep their native layout' ([Runtime.InteropServices.Marshal]::SizeOf([type]'PartyBrowserNative+PathInfo') -eq 72 -and [Runtime.InteropServices.Marshal]::SizeOf([type]'PartyBrowserNative+ModeInfo') -eq 64 -and [Runtime.InteropServices.Marshal]::SizeOf([type]'PartyBrowserNative+SourceName') -eq 84 -and [Runtime.InteropServices.Marshal]::SizeOf([type]'PartyBrowserNative+TargetName') -eq 420)
$screens = @(Get-VisualsScreens)
Check 'this desktop lists its screens with one primary at the origin' ($screens.Count -ge 1 -and @($screens | Where-Object { $_.Primary }).Count -eq 1 -and @($screens | Where-Object { $_.Primary -and $_.X -eq 0 -and $_.Y -eq 0 }).Count -eq 1 -and @($screens | Where-Object { $_.Device -notlike '\\.\DISPLAY*' -or $_.Width -le 0 -or $_.Height -le 0 -or $_.Dpi -lt 96 }).Count -eq 0)
$helperArgs = @(Get-HelperArguments)
Check 'display helper has parent lifecycle and no curtain by default' ($helperArgs -contains '--parent-pid' -and $helperArgs -contains '--controls-url' -and $helperArgs -notcontains '--curtain')
Check 'display-only helper does not collect pixel telemetry' ($helperArgs -notcontains '--telemetry-file')
$Curtain = $true
$helperArgs = @(Get-HelperArguments)
Check 'curtain geometry leaves the default refresh rate to the helper' (($helperArgs -join '|') -match '\|--curtain\|--nodecg-config\|' -and ($helperArgs -join '|').EndsWith('|--width|68|--height|42|--fit|cover') -and $helperArgs -notcontains '--fps')
Check 'curtain diagnostics use the bounded local telemetry file' ($helperArgs -contains '--telemetry-file' -and $helperArgs -contains $TelemetryFile)
$Curtain = $false
$Room = $true
$helperArgs = @(Get-HelperArguments)
Check 'optional room picture helper gets the output configuration once' (($helperArgs -join '|') -match '\|--room\|--nodecg-config\|' -and $helperArgs -notcontains '--curtain')
$Curtain = $true
$helperArgs = @(Get-HelperArguments)
Check 'curtain and room together share one configuration path' ((@($helperArgs | Where-Object { $_ -eq '--nodecg-config' })).Count -eq 1 -and $helperArgs -contains '--room' -and $helperArgs -contains '--curtain')
Check 'both outputs share one telemetry file argument' ((@($helperArgs | Where-Object { $_ -eq '--telemetry-file' })).Count -eq 1)
$Fps = 60
$helperArgs = @(Get-HelperArguments)
Check 'a requested refresh rate is passed once for both outputs' ((@($helperArgs | Where-Object { $_ -eq '--fps' })).Count -eq 1 -and ($helperArgs -join '|').EndsWith('|--fps|60'))
$Curtain = $false
$helperArgs = @(Get-HelperArguments)
Check 'room-only output accepts a requested refresh rate' (($helperArgs -join '|').EndsWith('|--fps|60'))
$Curtain = $false
$Room = $false
$helperArgs = @(Get-HelperArguments)
Check 'display-only mode does not request pixel captures' ($helperArgs -notcontains '--fps')
$Panels = '38:20x6,39:20x6'
$helperArgs = @(Get-HelperArguments)
Check 'panel-only mode carries its grids, configuration and telemetry once' (($helperArgs -join '|') -match '\|--panels\|38:20x6,39:20x6\|--nodecg-config\|' -and @($helperArgs | Where-Object { $_ -eq '--telemetry-file' }).Count -eq 1 -and ($helperArgs -join '|').EndsWith('|--fps|60'))
$Curtain = $true
$Room = $true
$helperArgs = @(Get-HelperArguments)
Check 'panels coexist with curtain and room in one helper invocation' ($helperArgs -contains '--curtain' -and $helperArgs -contains '--room' -and $helperArgs -contains '--panels' -and @($helperArgs | Where-Object { $_ -eq '--nodecg-config' }).Count -eq 1 -and @($helperArgs | Where-Object { $_ -eq '--fps' }).Count -eq 1)
$Curtain = $false
$Room = $false
$Panels = ''
$Fps = 0

Check 'the session record matches the Windows WTSINFOW layout' ([Runtime.InteropServices.Marshal]::SizeOf([type]'PartyBrowserNative+SessionInfo') -eq 216)
$here = Get-DisplaySession
Check 'this session reports its connection and sign-in times' ($here.Active -is [bool] -and $here.Station -is [string] -and $here.LogonAt -gt [datetime]'2000-01-01' -and $here.LogonAt -le [datetime]::UtcNow -and $here.ConnectedAt -le [datetime]::UtcNow)
Check 'an unknown session cannot be queried' ($null -eq [PartyBrowserNative]::Session(2147483000))

$signIn = [pscustomobject]@{ LogonAt = [datetime]::UtcNow.AddHours(-1) }
Check 'no stop file, no stop' (-not (Test-StopRequested $signIn))
[IO.File]::WriteAllText($StopFile, 'stop')
Check 'a stop made during this sign-in holds' (Test-StopRequested $signIn)
[IO.File]::SetLastWriteTimeUtc($StopFile, [datetime]::UtcNow.AddHours(-2))
Check 'a stop from an earlier sign-in is dropped and removed' (-not (Test-StopRequested $signIn) -and -not [IO.File]::Exists($StopFile))
[IO.File]::WriteAllText($StopFile, 'stop')
[IO.File]::SetLastWriteTimeUtc($StopFile, [datetime]::UtcNow.AddHours(-2))
Check 'a stop holds when the sign-in time is unknown' (Test-StopRequested ([pscustomobject]@{ LogonAt = [datetime]::MinValue }))
[IO.File]::Delete($StopFile)

Check 'the first reopen waits 5 seconds' ((Get-RelaunchDelay 0 ([timespan]::FromSeconds(2))) -eq 5)
Check 'a browser that keeps closing at once waits twice as long each time' ((Get-RelaunchDelay 5 ([timespan]::FromSeconds(2))) -eq 10 -and (Get-RelaunchDelay 40 ([timespan]::FromSeconds(59))) -eq 80)
Check 'the pause between reopens is capped at 5 minutes' ((Get-RelaunchDelay 160 ([timespan]::FromSeconds(2))) -eq 300 -and (Get-RelaunchDelay 300 ([timespan]::FromSeconds(2))) -eq 300)
Check 'a browser that stayed up for a minute reopens after 5 seconds again' ((Get-RelaunchDelay 300 ([timespan]::FromSeconds(60))) -eq 5)

$script:events = @()
$script:closeExits = $true
function New-FakeBrowser([datetime] $Started = [datetime]::Now) {
    $fake = [pscustomobject]@{ HasExited = $false; StartTime = $Started; Handle = [IntPtr]::Zero }
    $fake | Add-Member ScriptMethod CloseMainWindow { $script:events += 'browser-close'; if ($script:closeExits) { $this.HasExited = $true }; return $true }
    $fake | Add-Member ScriptMethod WaitForExit { param($Milliseconds); return $this.HasExited }
    $fake | Add-Member ScriptMethod Kill { $script:events += 'browser-kill'; $this.HasExited = $true }
    $fake
}
Close-VisualsBrowser (New-FakeBrowser)
Check 'the browser is closed through its window, not killed' (($script:events -join ',') -eq 'browser-close')
$script:events = @()
$script:closeExits = $false
Close-VisualsBrowser (New-FakeBrowser)
Check 'a browser that ignores the close is ended' (($script:events -join ',') -eq 'browser-close,browser-kill')
$script:events = @()
$gone = New-FakeBrowser
$gone.HasExited = $true
Close-VisualsBrowser $gone
Close-VisualsBrowser $null
Check 'an exited or missing browser is left alone' ($script:events.Count -eq 0)
$script:closeExits = $true

Check 'the launcher knows its own file for the task' ($LauncherPath -eq $launcherFile)
$script:registered = $null
function Register-ScheduledTask { param($TaskName, $Xml, [switch] $Force); $script:registered = @{ Name = $TaskName; Xml = $Xml; Force = [bool]$Force } }
$bound = @{ Register = [switch]$true; Stop = [switch]$false; TaskName = 'other'; Verbose = [switch]$true; Room = [switch]$true; Curtain = [switch]$true; Fps = 60; Panels = '38:20x6,39:20x6'; VisualizerUrl = 'http://h.test/#/?a=1&b=2' }
Check 'registration succeeds' ((Register-VisualsTask $bound) -eq 0)
$task = ([xml]$script:registered.Xml).Task
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Check 'registration replaces the task of the configured name' ($script:registered.Name -eq $TaskName -and $script:registered.Force)
Check 'the task starts at logon and when the session connects or unlocks' ($task.Triggers.LogonTrigger.UserId -eq $user -and (@($task.Triggers.SessionStateChangeTrigger | ForEach-Object { $_.StateChange }) -join ',') -eq 'ConsoleConnect,RemoteConnect,SessionUnlock' -and @($task.Triggers.SessionStateChangeTrigger | Where-Object { $_.UserId -ne $user }).Count -eq 0)
Check 'the task ignores duplicates, has no time limit and retries failures every minute' ($task.Settings.MultipleInstancesPolicy -eq 'IgnoreNew' -and $task.Settings.ExecutionTimeLimit -eq 'PT0S' -and $task.Settings.StartWhenAvailable -eq 'true' -and $task.Settings.RestartOnFailure['Count'].InnerText -eq '999' -and $task.Settings.RestartOnFailure['Interval'].InnerText -eq 'PT1M')
Check 'the task runs at normal priority, not the Task Scheduler default below normal' ($task.Settings.Priority -eq '5')
Check 'the task runs on this user''s interactive desktop with limited rights' ($task.Principals.Principal.UserId -eq $user -and $task.Principals.Principal.LogonType -eq 'InteractiveToken' -and $task.Principals.Principal.RunLevel -eq 'LeastPrivilege')
Check 'the task runs this launcher hidden in Windows PowerShell' ($task.Actions.Exec.Command -eq "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -and $task.Actions.Exec.WorkingDirectory -eq (Split-Path -Parent $launcherFile))
Check 'the task keeps the launch options but not the management switches' ($task.Actions.Exec.Arguments -ceq ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $launcherFile + '" -Curtain -Fps "60" -Panels "38:20x6,39:20x6" -Room -VisualizerUrl "http://h.test/#/?a=1&b=2"'))
$scheduler = New-Object -ComObject Schedule.Service
$scheduler.Connect()
$validated = $true
try { [void]$scheduler.GetFolder('\').RegisterTask($TaskName, $script:registered.Xml, 1, $null, $null, 3) } catch { $validated = $false; Write-Host $_.Exception.Message }
Check 'Task Scheduler accepts the task definition (validation only)' $validated
Check 'the tests registered no real task' (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue))

$script:processes = @()
function Get-CimInstance { param($ClassName, $Filter); $script:processes }
function Get-Process { param($Id, $ErrorAction); [pscustomobject]@{ Id = $Id; SessionId = 2147483000; HasExited = $false } }
$unknown = Get-DisplaySession
Check 'an unknown session reads as connected, with no connection or sign-in time' ($unknown.Active -and $unknown.ConnectedAt -eq [datetime]::MinValue -and $unknown.LogonAt -eq [datetime]::MinValue)
Check 'normal Chrome has no dedicated profile owner' ($null -eq (Get-ProfileBrowser))
$command = 'chrome.exe ' + (($browserArgs | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
$owner = [pscustomobject]@{ SessionId = 2147483000; ProcessId = 123; CommandLine = $command }
$script:processes = @([pscustomobject]@{ SessionId = 2147483000; ProcessId = 456; CommandLine = 'chrome.exe' }, $owner)
Check 'only matching dedicated Chrome is adopted' ((Get-ProfileBrowser).Id -eq 123)
Check 'a dedicated window a launcher opened is not taken for one Windows restored' (-not (Get-ProfileBrowser).RestoredAtSignIn)
$owner.CommandLine = $command + ' --restore-last-session --restart'
$restored = Get-ProfileBrowser
Check 'a dedicated window Windows restored at sign-in is named as such' ($restored.Id -eq 123 -and $restored.RestoredAtSignIn)
$owner.CommandLine = $command
$owner.CommandLine = $command.Replace(' "--start-fullscreen"', '')
Check 'a dedicated window started without fullscreen is still adopted' ((Get-ProfileBrowser).Id -eq 123)
$owner.CommandLine = $command + ' --type=renderer'
Check 'renderer subprocess cannot own profile' ($null -eq (Get-ProfileBrowser))
$owner.CommandLine = $command.Replace('--remote-debugging-port=0', '--remote-debugging-port=9222')
Throws 'profile with incompatible startup flags is not taken over' { Get-ProfileBrowser }
$owner.CommandLine = $command.Replace(' "--disable-backgrounding-occluded-windows"', '')
Throws 'old browser must reopen before the background capture flags take effect' { Get-ProfileBrowser }
$owner.CommandLine = $command
$script:processes = @($owner, $owner)
Throws 'duplicate profile owners fail safely' { Get-ProfileBrowser }
$script:processes = @($owner)
$script:killed = $false
$script:disposed = $false
$script:waitReady = $true
$stopping = New-Object PSObject -Property @{ HasExited = $false; StandardInput = (New-Object IO.StringWriter) }
$stopping | Add-Member ScriptMethod WaitForExit { param($Milliseconds); return ($script:waitReady -or $script:killed) }
$stopping | Add-Member ScriptMethod Kill { $script:killed = $true }
$stopping | Add-Member ScriptMethod Dispose { $script:disposed = $true }
Stop-BrowserHelper $stopping
Check 'helper receives graceful stdin stop before disposal' ($stopping.StandardInput.ToString().Trim() -eq 'stop' -and $script:disposed -and -not $script:killed)
$script:waitReady = $false
Stop-BrowserHelper $stopping
Check 'unresponsive owned helper is terminated before retry' $script:killed

function Initialize-BrowserNative { }
function New-Object {
    param($TypeName, [Parameter(ValueFromRemainingArguments = $true)] $Arguments)
    if ($TypeName -ne 'Threading.Mutex') { throw "Unexpected object in launcher lifecycle test: $TypeName" }
    Microsoft.PowerShell.Utility\New-Object Threading.Mutex($false, ('Local\PartyVisuals-Browser-Test-' + [guid]::NewGuid().ToString('N')))
}
function New-Item { param($ItemType, $Path, [switch] $Force) }
function Start-BrowserHelper { $script:events += 'helper-start'; return [pscustomobject]@{ HasExited = $false } }
function Stop-BrowserHelper { param($Process); if ($null -ne $Process) { $script:events += 'helper-stop' } }
function Start-Process { param($FilePath, $WorkingDirectory, $ArgumentList, [switch] $PassThru); $script:events += 'browser-start'; $script:starts += $script:tick; $script:launchArgs = $ArgumentList; $script:browser = New-FakeBrowser $script:nextStart; return $script:browser }
function Get-ProfileBrowser { if ($null -ne $script:adopt -and -not $script:adopt.HasExited) { return $script:adopt }; return $null }
function Get-DisplaySession { $script:session }
function Test-StopRequested { param($Session); return $script:tick -ge $script:stopAt }
function Start-Sleep { param($Seconds); $script:tick++; if ($script:tick -gt 1000) { throw 'The launcher loop did not stop.' }; & $script:onTick }
function Test-Path { param($LiteralPath, $PathType); return $true }
function Reset-Run([int] $StopAt = 1000) {
    $script:tick = 0; $script:stopAt = $StopAt; $script:events = @(); $script:starts = @(); $script:adopt = $null; $script:onTick = { }
    $script:nextStart = [datetime]::Now.AddMinutes(-10)
    $script:session = [pscustomobject]@{ Active = $true; Station = 'Console'; ConnectedAt = [datetime]::UtcNow.AddHours(-1); LogonAt = [datetime]::UtcNow.AddHours(-1) }
}
function Set-Session([bool] $Active, [string] $Station, [datetime] $ConnectedAt) {
    $script:session = [pscustomobject]@{ Active = $Active; Station = $Station; ConnectedAt = $ConnectedAt; LogonAt = $script:session.LogonAt }
}
Reset-Run
$previousProfile = $BrowserProfile
$BrowserProfile = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Default'
Throws 'normal Chrome profile cannot be used by launcher' { Start-VisualsBrowser }
$BrowserProfile = $previousProfile
function Test-Path { param($LiteralPath, $PathType); return ($PathType -eq 'Leaf') }

Reset-Run -StopAt 3
$code = Start-VisualsBrowser
Check 'opens the browser once, runs the helper, and closes both on a stop request' ($code -eq 0 -and ($script:events -join ',') -eq 'browser-start,helper-start,browser-close,helper-stop')
Check 'launch carries no window geometry' ($script:launchArgs -notmatch '--window-(position|size)=')
$PreferredDisplay = 'Big TV'
function Get-VisualsScreens { $layout }
function Sync-VisualsWindow { param($Watch); $script:events += 'window-sync:' + $Watch.Placement.Screen.Device; return $true }
Reset-Run -StopAt 3
[void](Start-VisualsBrowser)
Check 'with a preferred display each launch carries the chosen screen' ($script:launchArgs -match '"--window-position=1920,-2160" "--window-size=3840,2160"' -and (Format-VisualsPlacement $script:VisualsPlacement).StartsWith('\\.\DISPLAY3 (Big TV, '))
Check 'start does not block helper on window placement, and placement continues across ticks' (($script:events[0..2] -join ',') -eq 'browser-start,helper-start,window-sync:\\.\DISPLAY3' -and (@($script:events | Where-Object { $_ -eq 'window-sync:\\.\DISPLAY3' }).Count -eq 3))
Reset-Run -StopAt 2
$script:adopt = New-FakeBrowser
[void](Start-VisualsBrowser)
Check 'an adopted browser with a preferred display is also kept on the chosen screen' (($script:events[0..1] -join ',') -eq 'helper-start,window-sync:\\.\DISPLAY3' -and (@($script:events | Where-Object { $_ -eq 'window-sync:\\.\DISPLAY3' }).Count -eq 2))
$sessionScript = Get-Content -LiteralPath (Join-Path (Split-Path -Parent $launcherFile) 'Run-PartyVisualsSession.ps1') -Raw
Check 'session worker creates a window watch and keeps syncing it inside the 200 ms loop after ready' ($sessionScript -match 'New-VisualsWindowWatch' -and $sessionScript -match 'Sync-VisualsWindow' -and $sessionScript.IndexOf('{"event":"ready"}') -lt $sessionScript.IndexOf('Sync-VisualsWindow'))
$PreferredDisplay = ''
Reset-Run -StopAt 0
$code = Start-VisualsBrowser
Check 'a stop request keeps the launcher from opening anything' ($code -eq 0 -and $script:events.Count -eq 0)
Reset-Run
$script:onTick = { if ($script:tick -eq 2) { $script:browser.HasExited = $true }; if ($script:starts.Count -ge 2) { $script:stopAt = $script:tick } }
[void](Start-VisualsBrowser)
Check 'a closed or crashed browser reopens 5 seconds later' ($script:starts.Count -eq 2 -and $script:starts[1] - 2 -eq 5)
Check 'the helper keeps running while the browser reopens' (@($script:events | Where-Object { $_ -eq 'helper-start' }).Count -eq 1)
Reset-Run
$script:nextStart = [datetime]::Now
$script:onTick = { if (-not $script:browser.HasExited) { $script:browser.HasExited = $true }; if ($script:starts.Count -ge 4) { $script:stopAt = $script:tick } }
[void](Start-VisualsBrowser)
Check 'a browser that keeps closing at once is reopened after 5, 10 and 20 seconds' (($script:starts[1] - $script:starts[0] - 1) -eq 5 -and ($script:starts[2] - $script:starts[1] - 1) -eq 10 -and ($script:starts[3] - $script:starts[2] - 1) -eq 20)
Reset-Run -StopAt 4
$script:onTick = { if ($script:tick -eq 2) { $script:browser.HasExited = $true } }
[void](Start-VisualsBrowser)
Check 'a stop request during the pause keeps the browser closed' (($script:events -join ',') -eq 'browser-start,helper-start,helper-stop')
Reset-Run
$script:onTick = { if ($script:tick -eq 2) { Set-Session $true 'Console' ([datetime]::UtcNow.AddMinutes(-5)); $script:nextStart = [datetime]::Now }; if ($script:starts.Count -ge 2) { $script:stopAt = $script:tick } }
[void](Start-VisualsBrowser)
Check 'a session connected after the browser started reopens it at once' (($script:events -join ',').StartsWith('browser-start,helper-start,browser-close,browser-start,') -and $script:starts[1] -eq 2)
Reset-Run
$script:session.Station = 'RDP-Tcp#3'
$script:onTick = { if ($script:tick -eq 2) { Set-Session $true 'Console' $script:session.ConnectedAt }; if ($script:starts.Count -ge 2) { $script:stopAt = $script:tick } }
[void](Start-VisualsBrowser)
Check 'a move from Remote Desktop to the console reopens the browser' (($script:events -join ',').StartsWith('browser-start,helper-start,browser-close,browser-start,') -and $script:starts[1] -eq 2)
Reset-Run -StopAt 6
$script:onTick = { if ($script:tick -eq 2) { Set-Session $true 'Console' ([datetime]::UtcNow) } }
[void](Start-VisualsBrowser)
Check 'a connection that is still settling leaves the browser running' ($script:starts.Count -eq 1 -and ($script:events -join ',') -eq 'browser-start,helper-start,browser-close,helper-stop')
Reset-Run -StopAt 6
$script:onTick = { if ($script:tick -eq 2) { Set-Session $false '' ([datetime]::UtcNow.AddMinutes(-5)) } }
[void](Start-VisualsBrowser)
Check 'a disconnected session leaves the browser running' ($script:starts.Count -eq 1)
Reset-Run -StopAt 3
$script:adopt = New-FakeBrowser
[void](Start-VisualsBrowser)
Check 'an already open dedicated browser is adopted, not relaunched' (($script:events -join ',') -eq 'helper-start,browser-close,helper-stop')
Reset-Run
$script:adopt = New-FakeBrowser ([datetime]::Now.AddHours(-2))
$script:nextStart = [datetime]::Now
$script:onTick = { if ($script:starts.Count -ge 1) { $script:stopAt = $script:tick } }
[void](Start-VisualsBrowser)
Check 'an adopted browser from before the session connected is reopened' (($script:events -join ',') -eq 'helper-start,browser-close,browser-start,browser-close,helper-stop')

$script:events = @()
$script:adopt = New-FakeBrowser
$script:stopFileAtClose = $false
$script:adopt | Add-Member -Force ScriptMethod CloseMainWindow { $script:stopFileAtClose = [IO.File]::Exists($StopFile); $script:events += 'browser-close'; $this.HasExited = $true; return $true }
Check '-Stop succeeds' ((Request-VisualsStop) -eq 0)
Check '-Stop records the stop before it closes the browser' ($script:stopFileAtClose -and [IO.File]::Exists($StopFile) -and ($script:events -join ',') -eq 'browser-close')
$script:startedTask = $null
function Start-ScheduledTask { param($TaskName); $script:startedTask = $TaskName }
Check '-Resume succeeds' ((Request-VisualsResume) -eq 0)
Check '-Resume clears the stop and starts the task' (-not [IO.File]::Exists($StopFile) -and $script:startedTask -eq $TaskName)
function Request-VisualsStop { 'stop-mode' }
$Stop = [switch]$true
Check 'a single management switch selects its mode' ((Invoke-BrowserLauncher) -eq 'stop-mode')
$Register = [switch]$true
Throws 'only one management switch is accepted at a time' { Invoke-BrowserLauncher }
$Register = [switch]$false
$Stop = [switch]$false
$VisualizerUrl = ''
$script:events = @()
$script:registered = $null
$refusals = @(foreach ($asTask in @($true, $false)) { $Register = [switch]$asTask; try { Invoke-BrowserLauncher } catch { $_.Exception.Message } })
$Register = [switch]$false
$Stop = [switch]$true
$stopMode = Invoke-BrowserLauncher
$Stop = [switch]$false
Check 'without a visualizer URL launch and registration fail fast, -Stop still runs' ($refusals.Count -eq 2 -and @($refusals | Where-Object { $_ -cne 'Pass -VisualizerUrl or set visualizerUrl in the controller configuration.' }).Count -eq 0 -and $script:events.Count -eq 0 -and $null -eq $script:registered -and $stopMode -eq 'stop-mode')
Write-Host "$script:passed passed, 0 failed"
