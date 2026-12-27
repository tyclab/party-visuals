# Windows controller

`party-visuals.exe` owns one session of NodeCG, the visuals Chrome window and the capture helper,
and starts or stops it from the tray, a menu, the command line or its login task.

- Off holds across sleep, unlock, sign-in and restarts until Start; in a follow mode only until its
  source reads no party.
- Sleep closes the visuals. A wake alone does not reopen them; signing in does.
- Nothing the controller does arms the rig, releases Freeze or Blackout, or stops music.
- OpenRGB is shared and only read: Stop never ends it or writes a lighting mode.
- The tray uses tycswap's native tray adapter (a Go dependency); it does not run tycswap or need WSL.

## Commands

| Command | Does |
| --- | --- |
| `party-visuals app` · `menu` | the tray (what the login task runs) · an interactive menu |
| `party-visuals start` · `stop` · `show` | start the visuals · stop them and record Off · open `visualizerUrl` |
| `party-visuals status` · `diagnostics` | everything as JSON · the phase and the tray's diagnostic lines |
| `party-visuals mode manual` · `follow-party` · `follow-lightshow` | choose the mode; choosing a follow mode is its Start |
| `party-visuals party on` · `off` | set the followed state by hand until the source next changes |
| `party-visuals check` | validate the folder's `config.json` and `intent.json` without starting anything |
| `party-visuals quit` · `version` | end the controller · print its version |

`--root PATH` before the command selects another controller folder (default
`%LOCALAPPDATA%\PartyVisuals\controller`). `controller.log` there records every command with its
source and result, and every change of phase, mode or intent with its reason.

## Modes

| Mode | Visuals run |
| --- | --- |
| Manual | after Start, until Stop; after a restart it begins Off, and a switch to it keeps running visuals and otherwise begins Off |
| Follow Party | while `partyEntity` equals `partyValue` |
| Follow Lightshow | while `lightshowEntity` equals `lightshowValue` |

Choosing a follow mode is its Start, also during a party. In a follow mode Stop holds for the rest of
the party, Start or choosing the mode again brings the visuals back within it, and
the source's next reading of no party ends the Off, also one left by a quit, a restart or an update.
With no party on, Stop records nothing; the tray offers it only while there is something to stop.
To keep the visuals off across parties, choose Manual. A follow mode keeps its Start across restarts
and acts on the source's first reading; switching between follow modes changes nothing until the new
mode's first reading. Home Assistant is polled with these `config.json` keys:

```json
"homeAssistantUrl": "https://ha.example.invalid:8123",
"homeAssistantTokenFile": "C:\\Users\\<user>\\AppData\\Local\\PartyVisuals\\controller\\ha.token",
"partyEntity": "sensor.house_mode_code",
"partyValue": "3",
"partyPollMs": 5000,
"lightshowEntity": "binary_sensor.engine_visualizer",
"lightshowValue": "on"
```

- The URL must be https and the token path absolute. The token file holds one Home Assistant
  long-lived access token and nothing else; keep it in the controller folder, never in
  `config.json` or this repository.
- The controller refuses the token when the file's permissions grant any account other than this
  user, SYSTEM or Administrators (a conditional entry for another account too; no DACL counts as
  Everyone), and logs that account.
- Home Assistant counts every rejected token toward its IP ban: an empty token file sends nothing,
  and a 401 stops all polling until the controller restarts. A failed reading (including 403,
  which Home Assistant returns while an IP ban is in effect) keeps the last state and retries,
  doubling the wait up to 60 s.
- `partyPollMs` takes 1000 to 60000 and applies to both follow modes. `partyEntity`, `partyValue`
  and `lightshowValue` default to the values shown; `lightshowEntity` has no default.
- Without these keys nothing polls and each follow mode waits for `party on`.

Music Assistant's player visualizer must be enabled in Music Assistant's own UI; the controller
never changes it.

## Choosing the screen

Without `preferredDisplay`, Chrome opens the visuals where they were last closed. With it, each open
(Start, a follow mode, a reopen) puts them fullscreen on:

1. the preferred display, while Windows lists it and it does not read off;
2. otherwise the leftmost screen that is not the primary (the upper one of two with the same left edge);
3. otherwise the primary screen.

```json
"preferredDisplay": "<monitor name>",
"displayPowerEntity": "media_player.<tv>"
```

- `preferredDisplay` is the monitor's name from Settings > System > Display > Advanced display,
  matched whole, any letter case, at most 64 characters.
- Windows keeps listing a TV that is off or in standby. `displayPowerEntity` (optional, needs
  `preferredDisplay` and the Home Assistant keys above) reads `off` and `standby` as off. The first
  reading counts at once; a change counts after it held 30 seconds.
- With different scale factors on the screens, Chrome gets no position; the window is moved to the
  chosen screen after it opens, and the log says why.
- While `preferredDisplay` is set, a window moved by hand, taken out of fullscreen or minimized is
  put back within about a second; to place it by hand, leave `preferredDisplay` out.
- Each open logs `visuals open on <screen> (<monitor>, <size> at <position>): <reason>`; the tray
  and `diagnostics` show it as `Display: …`. A window that has not settled there for 15 seconds is
  logged and shown once more, ending `; its window did not stay on that screen`.

## Keeping the controller running

The **PartyVisuals Controller** task starts the controller at sign-in and again every minute while
none runs. So **Stop visuals and quit** ends it for at most a minute, with the visuals Off (in a
follow mode until its source reads no party). To keep it closed, run `Disable-ScheduledTask -TaskName 'PartyVisuals Controller'` first, then quit.

If Off cannot be saved to `intent.json`, Stop still stops the visuals and reports the error; in a
follow mode the quit is then refused, since a restarted controller would resume the Start.

Why a controller ended is at the end of `controller.log`:

| Line | Meaning |
| --- | --- |
| `controller did not start: <error>` | refused configuration, or another controller holds the folder (exit 1) |
| `controller stopped: <error>` | gave up while running, for example Windows refused the tray's window (exit 1) |
| `panic: …` or `Exception 0x…` with stacks | Go runtime crash (exit 2) |
| `controller closed: Off was not saved, …` | ended (for example Ctrl+C) with Off unsaved |

## Sign-in restore

Windows can reopen apps after sign-in ("Automatically save my restartable apps", Settings >
Accounts > Sign-in options), and Chrome takes part: the kiosk window can come back outside the
controller with `--restore-last-session`.

- For 10 minutes after the controller starts, every 3 s while it owns no session, and before every
  session start, it closes Chrome processes in this session whose only `--user-data-dir` is the
  configured `browserProfile` and that carry `--restore-last-session`: through their windows
  first, after 15 s by ending the process.
- Chrome on any other profile is never touched. `browserProfile` may not be a browser's own
  `User Data` folder under `%LOCALAPPDATA%`.
- While such a window stays open, Start is refused. Chrome's own relaunch after an update carries
  the same flag and is closed the same way. Turning the Windows setting off avoids the brief window.

## Installation

Pushing a `vX.Y.Z` tag runs the checks and attaches `party-visuals.exe`, the installers, the worker
scripts and `SHA256SUMS` to the tag's release (a new draft when none exists). Publish the draft
before installing. Nothing is code-signed.

On the show PC, as the user who runs the show, after NodeCG, the bundle and the capture helper
([README, Install on the show PC](../README.md#install-on-the-show-pc)):

```powershell
$t = 'vX.Y.Z'; $f = "$env:TEMP\Install-PartyVisualsRelease.ps1"; [Net.ServicePointManager]::SecurityProtocol = 'Tls12'; Invoke-WebRequest -UseBasicParsing "https://github.com/tyclab/party-visuals/releases/download/$t/Install-PartyVisualsRelease.ps1" -OutFile $f; powershell -NoProfile -ExecutionPolicy Bypass -File $f -Tag $t
```

1. It downloads the release to `%LOCALAPPDATA%\PartyVisuals\installer\<tag>` over https and checks
   each file against `SHA256SUMS`. That catches damage, not tampering; `-ExpectedSha256` pins the
   executable to a hash reviewed elsewhere. The installer script itself is not checked.
2. Without a `config.json` it asks for the Music Assistant address and player id; `-LiveAudio`
   uses the live-audio page instead, `-MusicAssistantUrl` and `-Player` answer the prompts.
3. It stages the controller. Add `-Cutover` to activate it in the same run: the old tasks are
   disabled, and the new controller must answer within 30 seconds, running no visuals. Visuals begin Off.
4. With Music Assistant's page, sign in to Music Assistant once in the dedicated browser window.

To update, run the line again with the new tag and `-Cutover`; visuals begin Off, and a follow mode
follows again once its source reads no party. To change the configuration, edit a copy of
`%LOCALAPPDATA%\PartyVisuals\controller\config.json` and add `-ConfigPath <copy>`; Stage
validates it before anything changes. A failed cutover is run again once the cause is fixed. Releases up to v0.1.5
do not know Follow Lightshow, `preferredDisplay` or `displayPowerEntity`: before going back to one,
select Manual or Follow Party and stage a copy without those keys.

### From a checkout

In `controller/`:

```
go tool goversioninfo -64 -o cmd/party-visuals/resource_windows_amd64.syso -manifest cmd/party-visuals/resource/party-visuals.exe.manifest -propagate-ver-strings -file-version 0.0.0-dev -product-version 0.0.0-dev cmd/party-visuals/resource/versioninfo.json
go build -trimpath -o party-visuals.exe ./cmd/party-visuals
```

The first line generates the Windows version resource and manifest (`asInvoker`, per-monitor DPI
aware); CI does the same, so no binary resource is committed. Then, in Windows PowerShell 5.1:

```powershell
../install/Install-PartyVisualsController.ps1 -Action Stage -ControllerExe ./party-visuals.exe -ExpectedSha256 <reviewed-sha256> -ImportLegacy
../install/Install-PartyVisualsController.ps1 -Action Cutover
```

Stage verifies the hash, validates the configuration without starting anything and copies the
executable and worker scripts to `controller\releases\<hash>`. `-Action Rollback` stops the new
controller and restores the previous tasks disabled, keeping Off. The tray icons are generated from
`cmd/party-visuals/icon/krake-rainbow.svg` with `CHROME=/path/to/chrome go generate ./cmd/party-visuals`.

## Validation

Run `go test ./...`, `go test -race ./...` and `go vet ./...` in `controller/`. Windows CI also runs
the worker against dummy child processes and the installer tests; it sends nothing to the lamps.
Real Chrome GPU recovery, sleep and wake, audio and a real sign-in restore are checked on the show
PC. `test\display-target.acceptance.ps1` checks where Chrome puts the visuals on each screen; it
opens visible windows, so run it only with the operator's go. Never stop production NodeCG for an
uninstall test: its port guard refuses removal while the port is in use.
