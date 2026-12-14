package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

// The child runs before the testing package, which would itself hold os.Stdout.
func init() {
	path := os.Getenv("PARTY_TEST_REPLACED_OUTPUT")
	if path == "" {
		return
	}
	stdout := windows.Handle(os.Stdout.Fd())
	log, e := os.Create(path)
	if e != nil || releaseAppConsole(log) != nil {
		os.Exit(9)
	}
	for range 5 {
		runtime.GC()
		time.Sleep(50 * time.Millisecond)
	}
	if _, e = windows.GetFileType(stdout); e != nil {
		os.Exit(3)
	}
	os.Exit(0)
}

func TestTheReplacedOutputHandlesAreNeverClosed(t *testing.T) {
	exe, e := os.Executable()
	if e != nil {
		t.Fatal(e)
	}
	cmd := exec.Command(exe)
	cmd.Env = append(os.Environ(), "PARTY_TEST_REPLACED_OUTPUT="+filepath.Join(t.TempDir(), "controller.log"))
	if e = cmd.Run(); e != nil {
		t.Fatalf("a garbage collection closed the replaced standard output: %v", e)
	}
}
