package main

import (
	"bufio"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"github.com/tyclab/party-visuals/controller/internal/lifecycle"
	"github.com/tyclab/party-visuals/controller/internal/owner"
	"github.com/tyclab/party-visuals/controller/internal/partysource"
	"github.com/tyclab/party-visuals/controller/internal/worker"
	"github.com/tyclab/tycswap/desktop/tray"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

var version = "dev"

// Windows restores apps seconds after sign-in, when the login task starts the
// controller, so the restored-window sweep runs on its own only that long.
const (
	signInSweep      = 10 * time.Minute
	signInSweepEvery = 3 * time.Second
)

type statusView struct {
	Version         string             `json:"version"`
	State           lifecycle.Status   `json:"state"`
	Diagnostics     worker.Diagnostics `json:"diagnostics"`
	FollowParty     partysource.Status `json:"followParty"`
	FollowLightshow partysource.Status `json:"followLightshow"`
}

func main() {
	if e := run(os.Args[1:]); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}
func run(args []string) error {
	f := flag.NewFlagSet("party-visuals", flag.ContinueOnError)
	root := f.String("root", filepath.Join(os.Getenv("LOCALAPPDATA"), "PartyVisuals", "controller"), "controller state directory")
	if e := f.Parse(args); e != nil {
		return e
	}
	a := f.Args()
	if len(a) == 0 {
		return menu(*root)
	}
	switch a[0] {
	case "version", "--version":
		fmt.Println(version)
		return nil
	case "app":
		return app(*root)
	case "menu":
		return menu(*root)
	case "check":
		c, e := worker.Load(filepath.Join(*root, "config.json"))
		if e != nil {
			return e
		}
		_, e = (lifecycle.FileStore{Path: filepath.Join(*root, "intent.json")}).Load()
		if e != nil {
			return e
		}
		source := followSource(c, nil, nil)
		if source != nil {
			if _, e = partysource.ReadToken(c.HomeAssistantTokenFile); e != nil {
				return e
			}
		}
		follows := func(mode string) string {
			if st := source.Status(mode); st.State != "unconfigured" {
				return "polls Home Assistant " + st.Entity
			}
			return partysource.Unconfigured
		}
		fmt.Printf("Configuration valid; worker %s; Follow Party: %s; Follow Lightshow: %s; no processes started\n", filepath.Base(c.WorkerScript), follows("follow-party"), follows("follow-lightshow"))
		return nil
	case "status":
		return invoke(*root, "")
	case "diagnostics":
		b, e := owner.Call(*root, "")
		if e != nil {
			return e
		}
		var s statusView
		if e = json.Unmarshal(b, &s); e != nil {
			return e
		}
		fmt.Println("Party Visuals · " + s.State.Phase)
		if s.State.Reason != "" {
			fmt.Println(s.State.Reason)
		}
		for _, line := range diagnosticLines(s.Diagnostics, s.FollowParty, s.FollowLightshow) {
			fmt.Println(line)
		}
		return nil
	case "start", "stop", "show", "quit":
		return invoke(*root, a[0])
	case "mode":
		if len(a) != 2 || (a[1] != "manual" && !lifecycle.Follows(a[1])) {
			return fmt.Errorf("mode requires manual, follow-party or follow-lightshow")
		}
		return invoke(*root, a[1])
	case "party":
		if len(a) != 2 || (a[1] != "on" && a[1] != "off") {
			return fmt.Errorf("party requires on or off")
		}
		return invoke(*root, "party-"+a[1])
	default:
		return fmt.Errorf("commands: app, menu, start, stop, status --json, diagnostics, show, mode manual|follow-party|follow-lightshow, party on|off, quit, check, version")
	}
}
func invoke(root, command string) error {
	b, e := owner.Call(root, command)
	if e != nil {
		return e
	}
	fmt.Println(string(b))
	return nil
}
func menu(root string) error {
	in := bufio.NewScanner(os.Stdin)
	for {
		fmt.Fprintln(os.Stderr, "\nParty Visuals\n1 Start visuals\n2 Stop visuals\n3 Status / diagnostics\n4 Open Music Assistant controls\n5 Manual mode\n6 Follow Party\n7 Follow Lightshow\n0 Close menu\nClosing this menu leaves visuals running.")
		if !in.Scan() {
			return in.Err()
		}
		command := ""
		switch strings.TrimSpace(in.Text()) {
		case "0":
			return nil
		case "1":
			command = "start"
		case "2":
			command = "stop"
		case "3":
		case "4":
			command = "show"
		case "5":
			command = "manual"
		case "6":
			command = "follow-party"
		case "7":
			command = "follow-lightshow"
		default:
			continue
		}
		if e := invoke(root, command); e != nil {
			fmt.Fprintln(os.Stderr, e)
		}
	}
}
func app(root string) error { return owned(root, serve) }

// detach is releaseAppConsole; a test keeps its console and its output.
var detach = releaseAppConsole

// owned takes the controller folder and runs the controller in it with
// controller.log open. A controller that cannot start or ends on an error
// says why there, since nothing reads its console.
func owned(root string, run func(string, worker.Config, *controllerLog) error) error {
	c, e := worker.Load(filepath.Join(root, "config.json"))
	if e != nil {
		return notStarted(root, e)
	}
	l, e := owner.Acquire(root)
	if e != nil {
		return notStarted(root, e)
	}
	defer l.Close()
	logFile, e := openLog(root)
	if e != nil {
		return notStarted(root, e)
	}
	defer logFile.Close()
	logger := &controllerLog{Logger: log.New(logFile, "", log.LstdFlags)}
	if e = detach(logFile); e != nil {
		logger.Printf("a crash of this controller will leave no report: %v", e)
	}
	logger.Printf("controller %s started", version)
	if e = run(root, c, logger); e != nil {
		logger.Printf("controller stopped: %v", e)
	}
	return e
}

// notStarted appends why a controller did not start to controller.log, which
// is not open yet, and returns e. A line that cannot be written is lost.
func notStarted(root string, e error) error {
	if f, err := os.OpenFile(filepath.Join(root, "controller.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600); err == nil {
		log.New(f, "", log.LstdFlags).Printf("controller did not start: %v", e)
		f.Close()
	}
	return e
}
func serve(root string, c worker.Config, logger *controllerLog) error {
	var e error
	var m *lifecycle.Manager
	source := followSource(c, func(mode, command string) error { return m.Event(mode, command) }, logger.Printf)
	var t tray.Tray
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var diagMu sync.Mutex
	diag := worker.Diagnostics{Screen: "unknown", Capture: "unknown", Audio: "unknown", OpenRGB: "unknown"}
	status := func() any {
		diagMu.Lock()
		d := diag
		diagMu.Unlock()
		return statusView{version, m.Snapshot(), d, source.Status("follow-party"), source.Status("follow-lightshow")}
	}
	refresh := func(s lifecycle.Status) {
		if t == nil {
			return
		}
		diagMu.Lock()
		d := diag
		diagMu.Unlock()
		t.SetTooltip("Party Visuals · " + s.Phase)
		t.SetMenu(trayItems(s, diagnosticLines(d, source.Status("follow-party"), source.Status("follow-lightshow"))))
	}
	command := func(command string) error {
		switch command {
		case "quit":
			if e := m.Quit(); e != nil {
				return e
			}
			go func() {
				time.Sleep(100 * time.Millisecond)
				cancel()
				if t != nil {
					t.Quit()
				}
			}()
			return nil
		case "show":
			return openURL(c.VisualizerURL)
		case "diagnostics":
			return openMenu(root)
		default:
			return m.Apply(command)
		}
	}
	systemEvent := systemEvents(ctx, func() *lifecycle.Manager { return m }, 2*time.Second)
	trayCommand := logger.command("tray", command)
	t, e = tray.New(icon(), tray.Options{Name: "Party Visuals", Identifier: "io.tyclab.partyvisuals.controller", Tooltip: "Party Visuals", OnClick: func(c string) {
		go func() {
			if e := trayCommand(c); e != nil {
				t.Notify("Party Visuals", e.Error())
			}
		}()
	}, OnSystemEvent: systemEvent})
	if e != nil {
		return e
	}
	notice := func(text string) {
		if logger.restored(text) {
			t.Notify("Party Visuals", text)
		}
	}
	var backend *worker.Backend
	var power *partysource.Power
	if c.DisplayPowerEntity != "" && source != nil {
		power = partysource.NewPower(source, c.DisplayPowerEntity, logger.Printf, reopenOnPower(c.DisplayPowerEntity, func() string { return m.Snapshot().Phase }, func() worker.Placement { return backend.Placement() }, func() string { return power.Reading() }, logger.Printf, systemEvent))
	}
	backend = &worker.Backend{Config: c, ConfigPath: filepath.Join(root, "config.json"), Notice: notice, Power: power.Reading, Placed: func(p worker.Placement) { logger.Printf("visuals open on %s", p.Text) }}
	m, _, e = startManager(ctx, root, backend, func(s lifecycle.Status) {
		logger.state(s)
		source.Follow(s.Intent.Mode)
		refresh(s)
	}, signInSweepEvery, signInSweep)
	if e != nil {
		return e
	}
	defer closing(m, logger)
	server, e := owner.Listen(root, status, logger.command("cli", command))
	if e != nil {
		return e
	}
	defer server.Close()
	refresh(m.Snapshot())
	if source != nil {
		source.Follow(m.Snapshot().Intent.Mode)
		go source.Run(ctx)
	}
	if power != nil {
		go power.Run(ctx)
	}
	go func() {
		tick := time.NewTicker(3 * time.Second)
		defer tick.Stop()
		for {
			d := worker.Diagnose(ctx, c)
			d.Browser = logger.browserNote()
			if m.Snapshot().Phase == "running" {
				d.Display = backend.Placement().Text
			}
			if power != nil {
				d.DisplayPower = power.Status().Summary
			}
			diagMu.Lock()
			diag = d
			diagMu.Unlock()
			refresh(m.Snapshot())
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
			}
		}
	}()
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, os.Interrupt)
	defer signal.Stop(signals)
	go func() {
		select {
		case <-signals:
			m.Apply("stop")
			cancel()
			t.Quit()
		case <-ctx.Done():
		}
	}()
	if e = m.Apply("restore"); e != nil {
		return e
	}
	return t.Run()
}

// closing ends m. What it could not do, an Off left unsaved or a worker that
// did not stop, goes to controller.log: nothing else hears of it.
func closing(m *lifecycle.Manager, logger *controllerLog) {
	if e := m.Close(); e != nil {
		logger.Printf("controller closed: %v", e)
	}
}

// startManager loads the intent and, for sweepFor or until ctx ends, closes
// every sweepEvery the windows Windows restores at sign-in while the
// controller owns no session, because they appear seconds after it starts.
// A close still in progress ends with that window too; done closes once the
// sweeps have ended. After that only the sweep before each Start looks.
func startManager(ctx context.Context, root string, backend lifecycle.Backend, changed func(lifecycle.Status), sweepEvery, sweepFor time.Duration) (m *lifecycle.Manager, done <-chan struct{}, e error) {
	m, e = lifecycle.New(lifecycle.FileStore{Path: filepath.Join(root, "intent.json")}, backend, changed)
	if e != nil {
		return nil, nil, e
	}
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		signIn, stop := context.WithTimeout(ctx, sweepFor)
		defer stop()
		tick := time.NewTicker(sweepEvery)
		defer tick.Stop()
		for signIn.Err() == nil {
			m.CloseRestored(signIn)
			select {
			case <-signIn.Done():
			case <-tick.C:
			}
		}
	}()
	return m, ended, nil
}

// systemEvents suspends visuals for sleep and a display change, and reopens them
// settle after the display change or once someone is back: a wake alone is no
// one, so a sign-in (unlock, connect) ends a suspend, and does nothing else.
// manager is read at each event: the tray needs the handler before it exists.
func systemEvents(ctx context.Context, manager func() *lifecycle.Manager, settle time.Duration) func(string) {
	var mu sync.Mutex
	var latest uint64
	next := func() uint64 {
		mu.Lock()
		defer mu.Unlock()
		latest++
		return latest
	}
	return func(event string) {
		switch event {
		case tray.EventSuspend, tray.EventResumeAutomatic:
			next()
			manager().Apply("suspend")
		case tray.EventResume, tray.EventDisplayChange, tray.EventUnlock, tray.EventConsoleConnect, tray.EventRemoteConnect:
			if event != tray.EventResume && manager().Snapshot().Suspended == (event == tray.EventDisplayChange) {
				return
			}
			generation := next()
			go func() {
				manager().Apply("suspend")
				select {
				case <-ctx.Done():
				case <-time.After(settle):
					mu.Lock()
					defer mu.Unlock()
					if latest == generation {
						manager().Apply("resume")
					}
				}
			}()
		}
	}
}

// reopenOnPower returns what runs after each display power reading: running
// visuals the settled reading would put on another screen reopen, by the same
// path as a display change.
func reopenOnPower(entity string, phase func() string, placement func() worker.Placement, reading func() string, logf func(string, ...any), event func(string)) func() {
	return func() {
		if now := reading(); phase() == "running" && placement().Stale(now) {
			logf("Display power: %s settled at %s; reopening the visuals", entity, now)
			event("display-change")
		}
	}
}

// followSource is the one Home Assistant poller of both follow modes; nil
// without homeAssistantUrl, and Follow Lightshow only with lightshowEntity.
func followSource(c worker.Config, event func(mode, command string) error, logf func(string, ...any)) *partysource.Source {
	if c.HomeAssistantURL == "" {
		return nil
	}
	targets := []partysource.Target{{Mode: "follow-party", Name: "Follow Party", Entity: c.PartyEntity, Value: c.PartyValue}}
	if c.LightshowEntity != "" {
		targets = append(targets, partysource.Target{Mode: "follow-lightshow", Name: "Follow Lightshow", Entity: c.LightshowEntity, Value: c.LightshowValue})
	}
	return partysource.New(partysource.Config{URL: c.HomeAssistantURL, TokenFile: c.HomeAssistantTokenFile, Poll: time.Duration(c.PartyPollMs) * time.Millisecond, Targets: targets}, event, logf)
}

func trayItems(s lifecycle.Status, lines []string) []tray.Item {
	items := []tray.Item{{Title: "Party Visuals · " + s.Phase, Disabled: true}, {Title: s.Reason, Disabled: true}, {ID: "start", Title: "Start visuals", Disabled: s.Phase == "starting" || s.Phase == "running"}, {ID: "stop", Title: "Stop visuals", Disabled: s.Phase == "off" || s.Phase == "waiting-for-party"}, {Separator: true}}
	for _, line := range lines {
		items = append(items, tray.Item{Title: line, Disabled: true})
	}
	return append(items, tray.Item{ID: "show", Title: "Open Music Assistant controls"}, tray.Item{ID: "diagnostics", Title: "Diagnostics / interactive menu"}, tray.Item{Separator: true}, tray.Item{ID: "manual", Title: "Manual", Checked: s.Intent.Mode == "manual"}, tray.Item{ID: "follow-party", Title: "Follow Party", Checked: s.Intent.Mode == "follow-party"}, tray.Item{ID: "follow-lightshow", Title: "Follow Lightshow", Checked: s.Intent.Mode == "follow-lightshow"}, tray.Item{ID: "quit", Title: "Stop visuals and quit"})
}

func diagnosticLines(d worker.Diagnostics, party, lightshow partysource.Status) []string {
	lines := []string{"Screen: " + d.Screen, "Audio: " + d.Audio, "OpenRGB: " + d.OpenRGB, "Follow Party: " + party.Summary, "Follow Lightshow: " + lightshow.Summary}
	if d.Display != "" {
		lines = append(lines, "Display: "+d.Display)
	}
	if d.DisplayPower != "" {
		lines = append(lines, "Display power: "+d.DisplayPower)
	}
	if d.Browser != "" {
		lines = append(lines, "Browser: "+d.Browser)
	}
	return lines
}

// controllerLog writes controller.log: tray and CLI commands with their
// result, state changes, and windows Windows restored at sign-in.
type controllerLog struct {
	*log.Logger
	mu      sync.Mutex
	last    lifecycle.Status
	logged  bool
	browser string
}

func (l *controllerLog) command(source string, run func(string) error) func(string) error {
	return func(command string) error {
		e := run(command)
		if e != nil {
			l.Printf("command %q from %s: refused: %v", command, source, e)
		} else {
			l.Printf("command %q from %s: accepted", command, source)
		}
		return e
	}
}
func (l *controllerLog) state(s lifecycle.Status) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.logged && s.Phase == l.last.Phase && s.Reason == l.last.Reason && s.Intent == l.last.Intent {
		return
	}
	l.logged, l.last = true, s
	intent := "Manual Off"
	if s.Intent.Requested && !s.Intent.ManualOff {
		intent = "Start requested"
	}
	line := fmt.Sprintf("phase %s (mode %s, %s)", s.Phase, s.Intent.Mode, intent)
	if s.Reason != "" {
		line += ": " + s.Reason
	}
	l.Print(line)
}

// restored records a notice about a window Windows restored at sign-in and
// reports whether it is new; a window that keeps refusing to close repeats it.
func (l *controllerLog) restored(text string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if strings.HasPrefix(l.browser, text+" at ") {
		return false
	}
	l.browser = text + " at " + time.Now().Format("15:04")
	l.Print(text)
	return true
}
func (l *controllerLog) browserNote() string { l.mu.Lock(); defer l.mu.Unlock(); return l.browser }

// openLog opens controller.log in root for appending, first moving a log
// over 1 MiB to controller.log.1.
func openLog(root string) (*os.File, error) {
	path := filepath.Join(root, "controller.log")
	if info, e := os.Stat(path); e == nil && info.Size() > 1024*1024 {
		os.Remove(path + ".1")
		if e = os.Rename(path, path+".1"); e != nil {
			return nil, e
		}
	}
	return os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
}
func openURL(raw string) error {
	u := strings.Split(raw, "#")[0]
	return desktopOpen(u)
}
func openMenu(root string) error {
	exe, e := os.Executable()
	if e != nil {
		return e
	}
	cmd := exec.Command(exe, "--root", root, "menu")
	newConsole(cmd)
	return cmd.Start()
}
