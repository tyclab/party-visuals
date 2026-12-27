package main

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func main() {
	for _, a := range os.Args[1:] {
		if a == "--test-window" {
			window()
			return
		}
	}
	for _, a := range os.Args[1:] {
		if strings.HasPrefix(a, "--user-data-dir=") {
			// A browser stays open until a file named quit appears in its profile.
			quit := filepath.Join(strings.TrimPrefix(a, "--user-data-dir="), "quit")
			for {
				if _, e := os.Stat(quit); e == nil {
					return
				}
				time.Sleep(100 * time.Millisecond)
			}
		}
	}
	s := bufio.NewScanner(os.Stdin)
	for s.Scan() {
		if s.Text() == "stop" {
			return
		}
	}
}
