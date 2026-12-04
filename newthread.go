package main

// New Thread: an agent in a new tab of a topic's Rex session, in a
// project's folder, on this machine (docs/design.md, step 2).
//
// A topic is a Rex session, so the topics are the sessions' names. The tab
// is a plain shell with the agent typed into it, as you would: Rex only
// resumes an agent that runs under a shell, and when the agent exits you're
// left in the project folder. Nothing is recorded but what to offer first
// next time (the folder used last); Go to Thread finds the thread
// from Rex and Atuin like any other.

import (
	"fmt"
	"os"
	"sort"
	"strings"
	"time"
)

// agents are the ones New Thread offers, first the default. AddDir is the
// flag that lets the agent work in a folder outside its own, "" when it has
// none.
var agents = []struct{ ID, Title, Command, AddDir string }{
	{"claude", "Claude Code", "claude", "--add-dir"},
	{"codex", "Codex", "codex", "--add-dir"},
	{"opencode", "OpenCode", "opencode", ""},
}

// lastThreadDir is the store's key for the folder used last.
const lastThreadDir = "thread:dir"

// agentCommand is the line typed into the new tab: the agent, and each
// extra folder it may work in, quoted for the shell.
func agentCommand(id string, dirs []string) (string, error) {
	for _, a := range agents {
		if a.ID != id {
			continue
		}
		line := a.Command
		if a.AddDir != "" {
			for _, d := range dirs {
				line += " " + a.AddDir + " " + shQuote(d)
			}
		}
		return line, nil
	}
	return "", fmt.Errorf("unknown agent %q (claude, codex or opencode)", id)
}

// topicRows are this machine's Rex sessions, the current one first.
func topicRows(current string) ([]Row, error) {
	var ls struct {
		Sessions []rexSession `json:"sessions"`
	}
	if err := rexJSON("", &ls, "ls", "--json"); err != nil {
		return nil, err
	}
	rows := []Row{}
	for _, s := range ls.Sessions {
		r := Row{ID: s.SessionID, Title: s.Label, Icon: "terminal"}
		if s.SessionID == current {
			r.Subtitle = "This topic"
			rows = append([]Row{r}, rows...)
			continue
		}
		rows = append(rows, r)
	}
	return rows, nil
}

// placeRows are this machine's own places with a folder here, the one used
// last for a thread first. Each row's id is the folder.
func placeRows(e *env) []Row {
	ix := e.index(false)
	var places []*Place
	for _, p := range filterPlaces(ix, "", false) {
		if p.owner == nil && p.Host == "local" && p.Exists && p.Path != "" {
			places = append(places, p)
		}
	}
	last := e.store.Last[lastThreadDir]
	sort.SliceStable(places, func(i, j int) bool { return places[i].Path == last && places[j].Path != last })
	out := rows(ix, places)
	for i, p := range places {
		out[i].ID = p.Path
	}
	return out
}

// agentRows are the agents, the default (Claude Code) first.
func agentRows() []Row {
	out := []Row{}
	for _, a := range agents {
		out = append(out, Row{ID: a.ID, Title: a.Title, Icon: "terminal"})
	}
	return out
}

type newThread struct {
	SessionID string `json:"session_id"`
	WindowID  string `json:"window_id"`
	BlockID   string `json:"block_id"`
	Topic     string `json:"topic"`
	Created   bool   `json:"created,omitempty"` // a new topic (session)
}

// openThread opens a tab running the agent in dir: in session, or in the
// session named topic, made if there's none.
func openThread(session, topic, dir, agent string, dirs []string) (*newThread, error) {
	cmd, err := agentCommand(agent, dirs)
	if err != nil {
		return nil, err
	}
	return openTab(session, topic, dir, cmd)
}

// openTab opens a tab in a topic's session (found by id, or by name and
// made if missing) with a shell in dir, and types cmd into it.
func openTab(session, topic, dir, cmd string) (*newThread, error) {
	if st, err := os.Stat(dir); err != nil || !st.IsDir() {
		return nil, fmt.Errorf("%s isn't a folder here", dir)
	}
	topic = strings.TrimSpace(topic)
	var ls struct {
		Sessions []rexSession `json:"sessions"`
	}
	if err := rexJSON("", &ls, "ls", "--json"); err != nil {
		return nil, err
	}
	found := false
	for _, s := range ls.Sessions {
		if (session != "" && s.SessionID == session) || (session == "" && topic != "" && s.Label == topic) {
			session, topic, found = s.SessionID, s.Label, true
			break
		}
	}
	if session != "" && !found {
		return nil, fmt.Errorf("no session %s here", session)
	}
	t := &newThread{Topic: topic}
	if session == "" {
		if topic == "" {
			return nil, fmt.Errorf("give a topic: --session ID or --topic NAME")
		}
		var made struct {
			SessionID      string `json:"session_id"`
			InitialWindows []struct {
				WindowID string   `json:"window_id"`
				BlockIDs []string `json:"block_ids"`
			} `json:"initial_windows"`
		}
		if err := rexJSON("", &made, "new", "--json", "-c", dir, topic); err != nil {
			return nil, err
		}
		if len(made.InitialWindows) == 0 || len(made.InitialWindows[0].BlockIDs) == 0 {
			return nil, fmt.Errorf("Rex made %s with no tab", topic)
		}
		t.SessionID, t.WindowID, t.BlockID, t.Created = made.SessionID,
			made.InitialWindows[0].WindowID, made.InitialWindows[0].BlockIDs[0], true
	} else {
		var w struct {
			WindowID string   `json:"window_id"`
			BlockIDs []string `json:"block_ids"`
		}
		if err := rexJSON("", &w, "window", "new", "-s", session, "-c", dir, "--json"); err != nil {
			return nil, err
		}
		if len(w.BlockIDs) == 0 {
			return nil, fmt.Errorf("Rex made a tab with no pane")
		}
		t.SessionID, t.WindowID, t.BlockID = session, w.WindowID, w.BlockIDs[0]
	}
	// The shell reads what's typed once it's ready, so this needn't wait.
	if _, err := runProcess(10*time.Second, rexBin(), "send", "-s", t.SessionID, "-b", t.BlockID, cmd+"\r"); err != nil {
		return t, fmt.Errorf("the tab is open, but typing %s into it failed: %v", cmd, err)
	}
	return t, nil
}

// newThreadCmd is `gad threads topics|places|agents|new`.
func newThreadCmd(sub string, rest []string) error {
	a := parseArgs(rest)
	var dirs []string
	for i := 0; i+1 < len(rest); i++ { // --add-dir may come more than once
		if rest[i] == "--add-dir" {
			dirs = append(dirs, rest[i+1])
		}
	}
	switch sub {
	case "topics":
		r, err := topicRows(a.flags["current"])
		if err != nil {
			return err
		}
		return printJSON(r)
	case "agents":
		return printJSON(agentRows())
	}
	e, err := setup()
	if err != nil {
		return err
	}
	if sub == "places" {
		return printJSON(placeRows(e))
	}
	dir, agent := a.flags["dir"], a.flags["agent"]
	if dir == "" {
		return fmt.Errorf("usage: gad threads new --dir DIR (--session ID | --topic NAME) [--agent claude|codex|opencode]")
	}
	if agent == "" {
		agent = agents[0].ID
	}
	t, err := openThread(a.flags["session"], a.flags["topic"], dir, agent, dirs)
	if t != nil {
		e.store.Last[lastThreadDir] = dir
		_ = e.store.save()
	}
	if err != nil {
		return err
	}
	return printJSON(t)
}
