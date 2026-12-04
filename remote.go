package main

// Other machines. Each machine runs its own gad, which owns the places whose
// folders are there: their notes, statuses, due dates. To show everything,
// this gad asks each machine's gad for its places in one SSH call and
// merges them in. A change to a place goes to the machine that owns it. Nothing is copied
// between machines, so there's nothing to keep in sync, and work that lives
// on one machine stays there.

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

type Machine struct {
	Name string `toml:"name"` // what to call it
	SSH  string `toml:"ssh"`  // the ssh destination; default Name
	Gad  string `toml:"gad"`  // gad there; default ~/.local/bin/gad
}

// Export is what `gad export` prints: a machine's own view, for another gad.
type Export struct {
	Machine string     `json:"machine,omitempty"`
	Home    string     `json:"home"`
	Version string     `json:"version"`
	Kinds   []KindInfo `json:"kinds"`
	Places  []*Place   `json:"places"`
	At      time.Time  `json:"at"`
}

type KindInfo struct {
	Name       string `json:"name"`
	Plural     string `json:"plural"`
	Host       string `json:"host"`
	Machine    string `json:"machine,omitempty"` // set when the kind is another machine's
	Create     bool   `json:"create"`
	Severities []int  `json:"severities,omitempty"`
	Match      string `json:"match,omitempty"`
	Quiet      bool   `json:"quiet,omitempty"`
	Dated      bool   `json:"dated,omitempty"`
	Every      string `json:"every,omitempty"`
}

func (cfg *Config) kindInfos() []KindInfo {
	var out []KindInfo
	for _, k := range cfg.Kinds {
		out = append(out, KindInfo{k.Name, k.Plural, k.host.ID(), "", k.Create, k.severities(), k.Match, k.Quiet, k.Dated, k.Every})
	}
	return out
}

func (cfg *Config) machine(name string) *Machine {
	for _, m := range cfg.Machines {
		if strings.EqualFold(m.Name, name) {
			return m
		}
	}
	return nil
}

// shQuote quotes s for the remote shell, which ssh hands the command line to.
func shQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// command is the remote command line: gad there and its arguments, each
// quoted, so nothing in a name or a note is read by the shell.
func (m *Machine) command(args ...string) string {
	bin := orDefault(m.Gad, "~/.local/bin/gad")
	var prog string
	if strings.HasPrefix(bin, "~/") {
		prog = `"$HOME"/` + shQuote(bin[2:])
	} else {
		prog = shQuote(bin)
	}
	parts := []string{prog}
	for _, a := range args {
		parts = append(parts, shQuote(a))
	}
	return strings.Join(parts, " ")
}

// sshRun runs gad on m. A var, so tests can stand in for ssh.
var sshRun = func(m *Machine, timeout time.Duration, args ...string) (string, error) {
	return runProcess(timeout, "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
		orDefault(m.SSH, m.Name), m.command(args...))
}

// run runs a gad command on m. --local goes right after the command, before
// any "--", so it's never read as text (a note's words).
func (m *Machine) run(timeout time.Duration, args ...string) (string, error) {
	if len(args) > 0 {
		args = append([]string{args[0], "--local"}, args[1:]...)
	}
	out, err := sshRun(m, timeout, args...)
	if err != nil {
		return out, fmt.Errorf("%s: %s", m.Name, strings.TrimPrefix(err.Error(), "gad: "))
	}
	return out, nil
}

func cachePath(name string) string {
	safe := regexp.MustCompile(`[^A-Za-z0-9._-]`).ReplaceAllString(name, "_")
	return filepath.Join(stateDir(), "machines", safe+".json")
}

// fetch asks m for its places, keeping a copy for when it can't be reached.
// offline is true when the copy is all there is.
func (m *Machine) fetch() (ex *Export, offline bool, err error) {
	out, err := m.run(45*time.Second, "export")
	if err == nil {
		ex = &Export{}
		if jerr := json.Unmarshal([]byte(out), ex); jerr != nil {
			err = fmt.Errorf("%s: gad export: %w", m.Name, jerr)
		} else {
			if data, merr := json.Marshal(ex); merr == nil {
				os.MkdirAll(filepath.Dir(cachePath(m.Name)), 0o755)
				os.WriteFile(cachePath(m.Name), data, 0o644)
			}
			return ex, false, nil
		}
	}
	if cached := m.cached(); cached != nil {
		return cached, true, err
	}
	return nil, true, err
}

func (m *Machine) cached() *Export {
	data, err := os.ReadFile(cachePath(m.Name))
	if err != nil {
		return nil
	}
	ex := &Export{}
	if json.Unmarshal(data, ex) != nil {
		return nil
	}
	return ex
}

// expand writes a leading ~ as the machine's home.
func (ex *Export) expand(p string) string {
	if p == "~" {
		return ex.Home
	}
	if strings.HasPrefix(p, "~/") {
		return strings.TrimRight(ex.Home, "/") + p[1:]
	}
	return p
}

// forwarded runs a command for a place another machine owns, there, on its
// own key, and returns what it printed.
func (ix *Index) forward(p *Place, args ...string) (string, error) {
	if p.owner == nil {
		return "", fmt.Errorf("%s isn't another machine's", p.Name)
	}
	if p.Offline {
		return "", fmt.Errorf("%s is offline; %s can change when it's back", p.Owner, p.Name)
	}
	out := []string{}
	for _, a := range args {
		if a == "\x00key" {
			a = p.remoteKey
		}
		out = append(out, a)
	}
	return p.owner.run(90*time.Second, out...)
}

// adopt turns what another machine's resolve or new printed into this
// machine's view: the place's key here, and which machine it's on.
func (ix *Index) adopt(m *Machine, out string) (*Resolved, error) {
	r := &Resolved{}
	if err := json.Unmarshal([]byte(out), r); err != nil {
		return nil, fmt.Errorf("%s: %w", m.Name, err)
	}
	r.Key = "m:" + m.Name + ":" + r.Key
	r.Machine = m.Name
	return r, nil
}
