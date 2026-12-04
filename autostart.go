package main

// gad autostart on|off: start the manager at login and keep it running, as a
// launchd agent on a Mac. It runs with the PATH of the shell that turned it on,
// so rex, atuin, git and ssh are found as they are in a terminal.

import (
	"fmt"
	"html"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const launchLabel = "com.gadwall.serve"

func launchPlist() string {
	return filepath.Join(homeDir(), "Library", "LaunchAgents", launchLabel+".plist")
}

func plistText(self, addr, path, logPath string) string {
	x := html.EscapeString
	return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>` + launchLabel + `</string>
	<key>ProgramArguments</key>
	<array><string>` + x(self) + `</string><string>serve</string><string>--addr</string><string>` + x(addr) + `</string></array>
	<key>EnvironmentVariables</key>
	<dict><key>PATH</key><string>` + x(path) + `</string></dict>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>ThrottleInterval</key><integer>10</integer>
	<key>StandardOutPath</key><string>` + x(logPath) + `</string>
	<key>StandardErrorPath</key><string>` + x(logPath) + `</string>
</dict>
</plist>
`
}

func autostartCmd(rest []string) error {
	if runtime.GOOS != "darwin" {
		return fmt.Errorf("autostart is for a Mac; elsewhere, start `gad serve` from your init system")
	}
	a := parseArgs(rest)
	which := ""
	if len(a.pos) > 0 {
		which = a.pos[0]
	}
	domain := fmt.Sprintf("gui/%d", os.Getuid())
	plist := launchPlist()
	switch which {
	case "", "status":
		if _, err := os.Stat(plist); err != nil {
			fmt.Println("off: the manager starts when gad ui needs it")
			return nil
		}
		state := "not running"
		if answering(defaultAddr) {
			state = "running"
		}
		fmt.Println("on: starts at login and restarts if it stops;", state)
		return nil
	case "on":
		self, err := os.Executable()
		if err != nil {
			return err
		}
		if s, err := filepath.EvalSymlinks(self); err == nil {
			self = s
		}
		addr := orDefault(a.flags["addr"], defaultAddr)
		os.MkdirAll(stateDir(), 0o755)
		os.MkdirAll(filepath.Dir(plist), 0o755)
		text := plistText(self, addr, os.Getenv("PATH"), filepath.Join(stateDir(), "serve.log"))
		if err := os.WriteFile(plist, []byte(text), 0o644); err != nil {
			return err
		}
		exec.Command("launchctl", "bootout", domain+"/"+launchLabel).Run()
		// A manager started by gad ui holds the port; launchd's takes over.
		exec.Command("pkill", "-f", self+" serve").Run()
		for i := 0; i < 30 && answering(addr); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		if out, err := exec.Command("launchctl", "bootstrap", domain, plist).CombinedOutput(); err != nil {
			return fmt.Errorf("launchctl: %s", strings.TrimSpace(string(out)))
		}
		for i := 0; i < 50 && !answering(addr); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		if !answering(addr) {
			return fmt.Errorf("turned on, but the manager didn't answer; see %s", filepath.Join(stateDir(), "serve.log"))
		}
		fmt.Println("On: the manager starts at login and restarts if it stops.")
		fmt.Println("An open manager page picks up the new token by itself.")
		return nil
	case "off":
		exec.Command("launchctl", "bootout", domain+"/"+launchLabel).Run()
		if err := os.Remove(plist); err != nil && !os.IsNotExist(err) {
			return err
		}
		fmt.Println("Off: the manager is stopped; gad ui starts it when needed.")
		return nil
	}
	return fmt.Errorf("gad autostart on, off or status")
}
