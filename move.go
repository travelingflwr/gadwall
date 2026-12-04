package main

// Move Thread: carry an agent thread to another machine. Atuin already has
// the conversation there (it syncs every capture), so a move is a tab in the
// topic's session on that machine, in the same place's folder there, running
// `atuin resume`, which catches the copy up from sync and resumes it. The
// original tab is closed separately (gad threads close), once the person
// says so: two live copies of one conversation become two branches.

import (
	"fmt"
	"regexp"
	"strings"
	"time"
)

type moved struct {
	Host      string   `json:"host"` // where it went: a Rex host label, "" for this machine
	Topic     string   `json:"topic"`
	SessionID string   `json:"session_id"`
	WindowID  string   `json:"window_id"`
	BlockID   string   `json:"block_id"`
	Dir       string   `json:"dir"` // the folder there, as the shell there writes it
	Created   bool     `json:"created,omitempty"`
	Warnings  []string `json:"warnings,omitempty"`
}

// homePrefix matches a home folder on macOS or Linux, which a move maps to
// the home folder on the other machine.
var homePrefix = regexp.MustCompile(`^/(Users|home)/[^/]+`)

// onThere writes a folder as the shell on the other machine should see it:
// a home folder's path becomes "$HOME"/rest, quoted so nothing else expands.
func onThere(dir string) string {
	if loc := homePrefix.FindStringIndex(dir); loc != nil {
		rest := strings.TrimPrefix(dir[loc[1]:], "/")
		if rest == "" {
			return `"$HOME"`
		}
		return `"$HOME"/` + shQuote(rest)
	}
	return shQuote(dir)
}

// sameHost says whether two host names mean the same Rex server: "" and this
// machine's own name both mean this one.
func sameHost(a, b string) bool {
	me := localMachineName()
	norm := func(h string) string {
		if strings.EqualFold(h, me) {
			return ""
		}
		return strings.ToLower(h)
	}
	return norm(a) == norm(b)
}

// resumeLine is what's typed into the new tab: make the folder (cloning the
// repository first when there is one to clone), go there, and resume.
func resumeLine(conv, dir, top, origin string) string {
	there := onThere(dir)
	line := ""
	if top != "" && origin != "" {
		line = fmt.Sprintf("{ [ -d %s ] || git clone %s %s; } && ", onThere(top), shQuote(origin), onThere(top))
	}
	return line + fmt.Sprintf("mkdir -p %s && cd %s && atuin resume %s", there, there, shQuote(conv))
}

func moveThread(host, window, to string) (*moved, error) {
	if sameHost(host, to) {
		return nil, fmt.Errorf("it's already on %s", orDefault(to, localMachineName()))
	}
	if sameHost(to, "") {
		to = ""
	}
	threads, err := hostThreads(host)
	if err != nil {
		return nil, err
	}
	var t *Thread
	for _, x := range threads {
		if x.WindowID == window {
			t = x
		}
	}
	if t == nil {
		return nil, fmt.Errorf("no agent thread in that tab any more")
	}
	if t.Conv == "" {
		return nil, fmt.Errorf("Rex doesn't know that tab's conversation (an agent that doesn't report it yet), so it can't be moved")
	}
	if t.Agent != "claude-code" && t.Agent != "codex" {
		return nil, fmt.Errorf("%s threads can't be moved yet", t.Agent)
	}
	m := &moved{Host: to, Topic: t.Topic, Dir: onThere(t.Cwd)}

	// What the folder there needs: the repository to clone, and a warning
	// for work that isn't pushed, which the copy there won't have.
	top, origin := "", ""
	if host == "" && t.Cwd != "" {
		if out, err := runProcess(10*time.Second, "git", "-C", t.Cwd, "rev-parse", "--show-toplevel"); err == nil {
			top = strings.TrimSpace(out)
			if out, err := runProcess(10*time.Second, "git", "-C", top, "remote", "get-url", "origin"); err == nil {
				origin = strings.TrimSpace(out)
			}
			if g := gitInfo(localHost{}, top); g != nil && (g.Dirty > 0 || g.Ahead > 0) {
				m.Warnings = append(m.Warnings, fmt.Sprintf("%s has %d uncommitted and %d unpushed changes here; the copy there won't have them",
					baseName(top), g.Dirty, g.Ahead))
			}
		}
		// Send this machine's newest turns, so the copy there is current.
		if bin := atuinBin(); bin != "" {
			runProcess(60*time.Second, bin, "sync")
		}
	}

	// The topic's session there, or a new one with its name.
	var ls struct {
		Sessions []rexSession `json:"sessions"`
	}
	if err := rexJSON(to, &ls, "ls", "--json"); err != nil {
		return nil, err
	}
	for _, s := range ls.Sessions {
		if s.Label == t.Topic {
			m.SessionID = s.SessionID
		}
	}
	if m.SessionID == "" {
		var made struct {
			SessionID      string `json:"session_id"`
			InitialWindows []struct {
				WindowID string   `json:"window_id"`
				BlockIDs []string `json:"block_ids"`
			} `json:"initial_windows"`
		}
		if err := rexJSON(to, &made, "new", "--json", t.Topic); err != nil {
			return nil, err
		}
		if len(made.InitialWindows) == 0 || len(made.InitialWindows[0].BlockIDs) == 0 {
			return nil, fmt.Errorf("Rex made %s there with no tab", t.Topic)
		}
		m.SessionID, m.WindowID, m.BlockID, m.Created = made.SessionID, made.InitialWindows[0].WindowID, made.InitialWindows[0].BlockIDs[0], true
	} else {
		var w struct {
			WindowID string   `json:"window_id"`
			BlockIDs []string `json:"block_ids"`
		}
		if err := rexJSON(to, &w, "window", "new", "-s", m.SessionID, "--json"); err != nil {
			return nil, err
		}
		if len(w.BlockIDs) == 0 {
			return nil, fmt.Errorf("Rex made a tab there with no pane")
		}
		m.WindowID, m.BlockID = w.WindowID, w.BlockIDs[0]
	}

	argv := []string{rexBin()}
	if to != "" {
		argv = append(argv, "-S", to)
	}
	argv = append(argv, "send", "-s", m.SessionID, "-b", m.BlockID, resumeLine(t.Conv, t.Cwd, top, origin)+"\r")
	if _, err := runProcess(15*time.Second, argv...); err != nil {
		return m, fmt.Errorf("the tab is open there, but typing the resume into it failed: %v", err)
	}
	return m, nil
}

// closeTab closes a thread's tab. The conversation stays: in the agent's own
// files, and in Atuin.
func closeTab(host, session, window string) error {
	argv := []string{rexBin()}
	if host != "" {
		argv = append(argv, "-S", host)
	}
	argv = append(argv, "window", "close", "-s", session, window)
	_, err := runProcess(15*time.Second, argv...)
	return err
}
