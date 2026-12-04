# TycStation Lightshow — party visuals

Browser visuals for the show PC that follow the [TycStation Lightshow](https://github.com/tyclab/lightshow)
engine. Three parts:

| Part | What it does |
| --- | --- |
| NodeCG bundle (this repository) | A [NodeCG](https://www.nodecg.dev) 2 bundle beside [EclipseGraphics](https://github.com/LightD31/EclipseGraphics): the live-audio visualizer page, an optional colour wash and beat bar, a dashboard panel and HTTP commands for Companion |
| Capture helper | `tools/browser-visuals` from the lightshow repository: shows the visualizer in a dedicated Chrome profile and can stream its picture to the lamps |
| Windows controller | `party-visuals.exe`: one owner for NodeCG, Chrome and the helper, with tray, Start/Stop, Manual Off and follow modes ([controller/README.md](controller/README.md)) |

The visualizer page is one of two, set by `visualizerUrl`:

| Page | `visualizerUrl` | Draws from |
| --- | --- | --- |
| Music Assistant's visualizer | `http://<music-assistant-host>:8095/#/now-playing?player=<player-id>&frameless=1` | audio Music Assistant hands that browser through its player queue |
| Live-audio visualizer | `http://127.0.0.1:9090/bundles/party-visuals/graphics/milkdrop.html` | the engine's live input |

## Rules

- The wash and the bar pulse at most five times a second, at least 200 ms apart, and go calm
  when NodeCG or the engine is gone or the beat is more than two seconds old. The live-audio page
  is not bound by that cap: its picture reaches the lamps only through the capture helper, where
  the engine's arming, photosensitivity acknowledgement, flash limits and blackout apply.
- The engine's token lives only in `cfg\party-visuals.token`, read by the extension. NodeCG hands
  `cfg\party-visuals.json` to every page, so a `token` key there stops NodeCG at startup.
- The extension is a read-only client of the engine; nothing here arms the rig.
- NodeCG listens on 127.0.0.1 only: the capture helper and Companion run on the show PC.
- The engine's host must admit the show PC on port 3000, and the address must use a host name the
  engine answers to (its machine name, an IP address or its **Public URL**), or the engine answers
  403.

## Install on the show PC

As the Windows user who runs the show, in a normal (not elevated) PowerShell window:

1. Install Node.js 22 or later, Git and Chrome:
   `winget install --id OpenJS.NodeJS.LTS --exact`, `winget install --id Git.Git --exact`,
   `winget install --id Google.Chrome --exact`.
2. Install NodeCG, EclipseGraphics and this bundle, without `-Autostart` (the controller starts
   NodeCG). Check with `-WhatIf` first; the real run asks for the engine's token (engine
   **Settings → Server & access**) at a hidden prompt and stores it readable by this user only:

   ```powershell
   git clone https://github.com/tyclab/party-visuals
   cd party-visuals\install
   powershell -ExecutionPolicy Bypass -File .\Install-PartyVisuals.ps1 -LightshowUrl http://<engine host>:3000 -WhatIf
   powershell -ExecutionPolicy Bypass -File .\Install-PartyVisuals.ps1 -LightshowUrl http://<engine host>:3000
   ```

3. Copy `tools/browser-visuals` from lightshow commit `91d0b405` or later to
   `%LOCALAPPDATA%\PartyVisuals\browser-visuals` and run `npm.cmd ci --omit=dev --ignore-scripts`
   there. Lightshow has no releases; an older helper refuses the live-audio page.
4. Install the controller from a release with `-Cutover`
   ([controller/README.md](controller/README.md#installation)), then choose **Start visuals** in
   its tray. Visuals begin Off, and NodeCG runs only while they run.
5. Open the dashboard at <http://127.0.0.1:9090/>: the **Party visuals** panel shows the link to
   the engine.

`Install-PartyVisuals.ps1` can run again: it keeps what is in place. `-NewToken` asks for a
changed token, `-LightshowUrl` changes the address, `-BundleRef` moves the bundle to a commit or
`vX.Y.Z` tag, `-Uninstall` removes what it set up. NodeCG reads its configuration and the token
at start, so restart it after a change. Full help:
`powershell -ExecutionPolicy Bypass -Command "Get-Help .\Install-PartyVisuals.ps1 -Detailed"`.

### Without the controller

The older launchers run NodeCG and Chrome as the tasks **PartyVisuals NodeCG**
(`Install-PartyVisuals.ps1 -Autostart`, refused once a controller migration has started) and
**PartyVisuals Browser** (`Start-PartyVisualsBrowser.ps1 -Register -VisualizerUrl "<url>"`, run
from a copy in `%LOCALAPPDATA%\PartyVisuals\startup`). `-Stop` and `-Resume` on either launcher
close or bring back its part until the next sign-in; `Stop-ScheduledTask` alone does not hold.
`-Curtain`, `-Room` and `-Panels "38:20x6,39:20x6"` stream the picture to the lamps through the
engine's leases and never arm the rig. NodeCG logs to `%LOCALAPPDATA%\PartyVisuals\logs\nodecg.log`.

## Update a show PC

To bring the live-audio page to a show PC, in this order:

1. **The engine**, at lightshow commit `91d0b405` or later, through its own deployment. An older
   engine has no `samples` topic: the page waits with "No audio from the lightshow".
2. **The capture helper**, `tools/browser-visuals` from the same or a later commit, as in
   Install step 3. An older helper refuses the page's address and exits.
3. **The bundle**: `Install-PartyVisuals.ps1` (with `-BundleRef` for a later commit or tag), then
   restart NodeCG.
4. **The configuration**: `visualizerUrl` in a copy of the controller's `config.json`, staged
   with `-ConfigPath` ([controller/README.md](controller/README.md#installation)); `-LiveAudio`
   on a fresh install needs release v0.1.3 or later.

## At a party

- **Start and stop** with the controller's tray or `party-visuals.exe start` / `stop`. Stop holds
  until the next Start ([controller/README.md](controller/README.md)).
- **Companion** (Bitfocus, on the show PC): one **Generic HTTP Requests** connection with base URL
  `http://127.0.0.1:9090/bundles/party-visuals/api/cmd/`; each button is a GET of
  `<target>/<command>`:

  | Target | Command | Effect |
  | --- | --- | --- |
  | `wash` · `bar` · `all` | `air.on` · `air.off` · `air.toggle` | on or off; the wash switch also covers or reveals the visualizer page |
  | `wash` · `bar` · `all` | `intensity.<0-100>` · `intensity.+<n>` · `intensity.-<n>` | brightness of the wash and the bar only |

  A refused command answers HTTP 400 with the reason; open the same address in a browser to read
  it. Commands from another site (browser `Origin`) and from a host name outside IP addresses,
  `localhost`, `*.localhost`, `*.local` and `allowHosts` are refused with 403.
- **Optional graphics** at 1920 × 1080 with a transparent background, for a browser source:
  `…/graphics/wash.html` and `…/graphics/bar.html` (`?position=top` for the top), under
  `http://127.0.0.1:9090/bundles/party-visuals/`. With NodeCG's login on, add the user's `?key=…`.
  The live-audio page needs NodeCG's login off; the installer does not turn it on.

## Recover

| Symptom | Check |
| --- | --- |
| Live-audio page calm or black | its lower left and its `data-party-wait` attribute name the wait, see below; a helper from lightshow `52ad9beb` or later names it in its log and status file too (an older one logs `data`, `renderer`, `presets` and `webgl` as a general wait and leaves them out of its status file) |
| Music Assistant page black while music plays | Music Assistant draws from its player queue; audio that bypasses the queue plays with a black visualizer |
| Visuals on the wrong screen | the newest `visuals open on` line in `controller.log` ([Choosing the screen](controller/README.md#choosing-the-screen)) |
| Controller not running | the end of `controller.log` ([Keeping the controller running](controller/README.md#keeping-the-controller-running)) |
| Black screen while music plays | the helper covers the visualizer while NodeCG is unreachable: check NodeCG first; a covered Chrome window can stop painting, so bring it forward |
| NodeCG does not listen on 9090 | `EACCES` or `EADDRINUSE` in the NodeCG log; `netsh int ipv4 show excludedportrange protocol=tcp` lists port ranges Windows reserves |
| New bundle not active | restart NodeCG after every bundle update |

Live-audio waits (`data-party-wait`):

| Wait | Meaning |
| --- | --- |
| `webgl` | the browser has no WebGL 2; the page reloads every 30 s |
| `renderer`, `presets` | Butterchurn or its preset pack did not load (a bundle without `node_modules`); reloads in 30 s |
| `context` | the browser took the WebGL context; reloads within 3 s |
| `nodecg` | no answer from NodeCG within two seconds |
| `busy` | more than eight live-audio pages are waiting (HTTP 503) |
| `endpoint`, `data` | `api/samples` refused the page or sent data it cannot read |
| `lightshow`, `live-input` | the extension has no socket to the engine, or the engine has no live input |
| `audio`, `silence` | no sample for a second, or three seconds under −80 dBFS |

## Configuration

`cfg\party-visuals.json` in the NodeCG folder; [`configschema.json`](configschema.json) holds the
full schema, and nothing else is accepted.

| Option | Default | |
| --- | --- | --- |
| `lightshow.url` | `http://127.0.0.1:3000` | the engine's address |
| `lightshow.tokenFile` | empty | the token file; relative to the folder NodeCG runs from |
| `lightshow.pollMs` | 1000 | HTTP poll interval while the socket is down |
| `lightshow.reconnect.minMs`, `maxMs` | 500, 15000 | reconnect backoff |
| `graphics.maxFps` | 30 | frame cap of the wash and the bar (10 to 60) |
| `graphics.offsetMs` | 0 | shifts the wash and bar beat, −1000 to 1000 ms; positive draws earlier, for a projector's delay |
| `graphics.presetSeconds` | 30 | seconds of picture per live-audio preset (10 to 600) |
| `allowHosts` | empty | host names `api/` answers to besides IP addresses, `localhost`, `*.localhost` and `*.local` |

## Local checks

```sh
npm ci
npx playwright-core install chromium
npm test
```

The tests use a local mock of the engine; nothing leaves the machine. Without WebGL 2 in the
headless Chromium, set `PARTY_VISUALS_BROWSER_CHANNEL=chromium` and `PARTY_VISUALS_BROWSER_ARGS`.
On Windows (PowerShell 5.1): `powershell -NoProfile -ExecutionPolicy Bypass -File test\<name>.test.ps1`
for `install` (needs port 9090 free), `browser-start`, `nodecg-start`, `controller-install` and
`release-install`; they install nothing and register no task. Controller: [Validation](controller/README.md#validation).

## Licence

MIT, see [LICENSE](LICENSE). NodeCG and Socket.IO are MIT-licensed. Butterchurn and
`butterchurn-presets` are MIT-licensed npm dependencies, installed on the show PC by `npm ci` and
not part of this repository; the presets in the pack are community MilkDrop presets by the
authors their names give and carry no licence of their own.
