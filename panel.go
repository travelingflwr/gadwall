package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// The panel is Gadwall's face in Rex: a block drawn by gadwall_panel.lua. A
// block does one thing at a time, so it never waits for gad. Instead gad
// writes each view here as rows that are ready to draw, and the panel reads
// them: a machine that's offline holds up its own view's refresh and nothing
// else.

// PanelRow is one card.
type PanelRow struct {
	ID      string            `json:"id"`
	Section string            `json:"section"`
	Tone    string            `json:"tone"` // alert, warn, busy, good or calm: the panel picks the color
	Title   string            `json:"title"`
	Tag     string            `json:"tag,omitempty"`  // the chip
	Word    string            `json:"word,omitempty"` // beside the chip
	Text    string            `json:"text,omitempty"`
	When    string            `json:"when,omitempty"`    // short, such as 4d
	Choices []PanelChoice     `json:"choices,omitempty"` // what picking it offers
	Thread  map[string]string `json:"thread,omitempty"`  // or the thread it goes to
}

// PanelChoice is one line under a picked card: a gad command. The panel puts
// its Rex session in place of {session}.
type PanelChoice struct {
	Title string   `json:"title"`
	Run   []string `json:"run"`
	Show  bool     `json:"show,omitempty"` // it prints a tab to go to
}

// startChoices offers each agent, in a new tab of the session the panel is in.
func startChoices(place string) []PanelChoice {
	var out []PanelChoice
	for _, a := range agents {
		out = append(out, PanelChoice{Title: "Start " + a.Title, Show: true,
			Run: []string{"panel", "start", "--place", place, "--session", "{session}", "--agent", a.ID}})
	}
	return out
}

// PanelView is one view's snapshot.
type PanelView struct {
	At       time.Time  `json:"at"`
	Error    string     `json:"error,omitempty"` // why the last refresh failed; the rows are older
	Warnings []string   `json:"warnings,omitempty"`
	Rows     []PanelRow `json:"rows"`
}

func panelDir() string { return filepath.Join(stateDir(), "panel") }

// panelSources is the gad command behind each view.
var panelSources = map[string][]string{
	"today":   {"board", "--json"},
	"threads": {"threads", "--json"},
	"places":  {"ls", "--json"},
	"tidy":    {"check", "--json"},
}

// shortAgo is how long ago t was, as the panel's corner shows it.
func shortAgo(t *time.Time, now time.Time) string {
	if t == nil || t.IsZero() {
		return ""
	}
	d := now.Sub(*t)
	switch {
	case d < time.Minute:
		return "now"
	case d < time.Hour:
		return fmt.Sprintf("%dm", int(d.Minutes()))
	case d < 24*time.Hour:
		return fmt.Sprintf("%dh", int(d.Hours()))
	}
	return fmt.Sprintf("%dd", int(d.Hours()/24))
}

func sectionTone(section string) string {
	switch s := strings.ToLower(section); {
	case strings.Contains(s, "overdue"):
		return "alert"
	case strings.Contains(s, "due"), strings.Contains(s, "coming"):
		return "warn"
	case strings.Contains(s, "unfinished"):
		return "busy"
	case strings.Contains(s, "mind"):
		return "good"
	}
	return "calm"
}

// panelRows turns a view's JSON into cards.
func panelRows(view string, raw []byte, now time.Time) ([]PanelRow, []string, error) {
	rows := []PanelRow{}
	switch view {
	case "today":
		var in []BoardRow
		if err := json.Unmarshal(raw, &in); err != nil {
			return nil, nil, err
		}
		for _, r := range in {
			p := PanelRow{ID: r.Section + "|" + r.ID, Section: r.Section, Tone: sectionTone(r.Section), Title: r.Title,
				Text: r.Subtitle, Choices: startChoices(r.ID)}
			// The detail reads "Unfinished · project · main ±3 · 4d ago".
			parts := strings.Split(r.Detail, " · ")
			if len(parts) > 0 && parts[0] == r.Section {
				parts = parts[1:]
			}
			if n := len(parts); n > 0 && strings.HasSuffix(parts[n-1], " ago") {
				p.When, parts = strings.TrimSuffix(parts[n-1], " ago"), parts[:n-1]
			}
			if len(parts) > 0 {
				p.Tag, p.Word = parts[0], strings.Join(parts[1:], " · ")
			}
			rows = append(rows, p)
		}
	case "threads":
		var in struct {
			Threads  []Thread `json:"threads"`
			Warnings []string `json:"warnings"`
		}
		if err := json.Unmarshal(raw, &in); err != nil {
			return nil, nil, err
		}
		// Sections in the order their newest thread comes: the list is newest first.
		var order []string
		by := map[string][]PanelRow{}
		for _, t := range in.Threads {
			section := t.Machine + " · " + t.Topic
			if _, ok := by[section]; !ok {
				order = append(order, section)
			}
			title := t.Title
			if title == "" {
				title = t.Tab
			}
			updated := t.Updated
			by[section] = append(by[section], PanelRow{ID: t.Host + "|" + t.BlockID, Section: section, Tone: "calm", Title: title,
				Tag: t.Agent, Text: shortHome(t.Cwd, homeDir(), "/"), When: shortAgo(&updated, now),
				Thread: map[string]string{"host": t.Host, "session": t.SessionID, "window": t.WindowID, "block": t.BlockID}})
		}
		for _, s := range order {
			rows = append(rows, by[s]...)
		}
		return rows, in.Warnings, nil
	case "places":
		var in []struct {
			Place
			Status string `json:"status"`
		}
		if err := json.Unmarshal(raw, &in); err != nil {
			return nil, nil, err
		}
		var order []string
		by := map[string][]PanelRow{}
		for _, r := range in {
			section := r.Kind
			if r.Owner != "" {
				section += " · " + r.Owner
			}
			if _, ok := by[section]; !ok {
				order = append(order, section)
			}
			p := PanelRow{ID: r.Key, Section: section, Tone: "calm", Title: r.Name, Text: r.Desc, When: shortAgo(r.Last, now)}
			if r.Owner == "" && (r.Host == "local" || r.Host == "") {
				p.Choices = startChoices(r.Key) // a thread can only start on this machine
			}
			if g := r.Git; g != nil {
				p.Tag = g.Branch
				var w []string
				if g.Dirty > 0 {
					w = append(w, fmt.Sprintf("±%d", g.Dirty))
				}
				if g.Ahead > 0 {
					w = append(w, fmt.Sprintf("↑%d", g.Ahead))
				}
				if g.Behind > 0 {
					w = append(w, fmt.Sprintf("↓%d", g.Behind))
				}
				p.Word = strings.Join(w, " ")
				if p.Word != "" {
					p.Tone = "busy"
				}
			}
			if r.Overdue {
				p.Tone, p.Word = "alert", "overdue"
			} else if r.Status != "" && r.Status != "open" {
				p.Word = r.Status
			}
			by[section] = append(by[section], p)
		}
		for _, s := range order {
			rows = append(rows, by[s]...)
		}
	case "tidy":
		var in []struct {
			Check, Key, Name, Text string
			Fixes                  []Fix
		}
		if err := json.Unmarshal(raw, &in); err != nil {
			return nil, nil, err
		}
		for _, f := range in {
			tone := "warn"
			if f.Check == "overdue" || f.Check == "unreachable" {
				tone = "alert"
			}
			p := PanelRow{ID: f.Check + "|" + f.Key, Section: f.Check, Tone: tone, Title: f.Name, Text: f.Text}
			for _, x := range f.Fixes {
				run := []string{x.ID, f.Key}
				if x.ID == "ignore" {
					run = append(run, f.Check)
				}
				p.Choices = append(p.Choices, PanelChoice{Title: x.Title, Run: run})
			}
			rows = append(rows, p)
		}
	default:
		return nil, nil, fmt.Errorf("the panel has no view called %q", view)
	}
	return rows, nil, nil
}

func writePanelView(view string, v PanelView) error {
	if err := os.MkdirAll(panelDir(), 0o700); err != nil {
		return err
	}
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	path := filepath.Join(panelDir(), view+".json")
	tmp := fmt.Sprintf("%s.%d.new", path, os.Getpid())
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// refreshPanelView runs the view's command and writes its snapshot. When that
// fails, the rows it had stay, with the reason.
func refreshPanelView(self, view string) error {
	src, ok := panelSources[view]
	if !ok {
		return fmt.Errorf("the panel has no view called %q", view)
	}
	out, err := runProcess(60*time.Second, append([]string{self}, src...)...)
	now := time.Now()
	v := PanelView{At: now}
	if err == nil {
		v.Rows, v.Warnings, err = panelRows(view, []byte(out), now)
	}
	if err != nil {
		var old PanelView
		if b, e := os.ReadFile(filepath.Join(panelDir(), view+".json")); e == nil {
			_ = json.Unmarshal(b, &old)
		}
		v.Rows, v.Error = old.Rows, err.Error()
		if v.Rows == nil {
			v.Rows = []PanelRow{}
		}
	}
	return writePanelView(view, v)
}

// startDetached runs argv on its own, so it outlives gad and the block that
// asked: Rex stops what a block started when the block closes.
func startDetached(argv ...string) error {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.SysProcAttr = detached()
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}

// panelStart opens a thread in a place, as New Thread does, and prints its tab.
func panelStart(place, session, agent string) error {
	if place == "" || session == "" {
		return fmt.Errorf("usage: gad panel start --place <place> --session <id> [--agent claude|codex|opencode]")
	}
	if agent == "" {
		agent = agents[0].ID
	}
	e, err := setup()
	if err != nil {
		return err
	}
	ix := e.index(true)
	p, err := ix.one(place)
	if err != nil {
		return err
	}
	if p.owner != nil || p.Host != "local" {
		return fmt.Errorf("%s isn't on this machine, so a thread can't start in it here", p.Name)
	}
	r, err := ix.resolve(p)
	if err != nil {
		return err
	}
	t, err := openThread(session, "", r.Path, agent, r.Dirs)
	if t != nil {
		e.store.Last[lastThreadDir] = r.Path
		_ = e.store.save()
	}
	if err != nil {
		return err
	}
	return printJSON(t)
}

func panelCmd(rest []string) error {
	usage := fmt.Errorf("usage: gad panel refresh [today|threads|places|tidy]… [--wait] | gad panel start --place <place> --session <id> [--agent claude|codex|opencode]")
	if len(rest) == 0 {
		return usage
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	switch rest[0] {
	case "refresh":
		a := parseArgs(rest[1:], "wait")
		views := a.pos
		if len(views) == 0 {
			views = []string{"today", "threads", "places", "tidy"}
		}
		for _, v := range views {
			if _, ok := panelSources[v]; !ok {
				return fmt.Errorf("the panel has no view called %q", v)
			}
		}
		if !a.has("wait") {
			return startDetached(append([]string{self, "panel", "refresh", "--wait"}, views...)...)
		}
		var wg sync.WaitGroup
		errs := make([]error, len(views))
		for i, v := range views {
			wg.Add(1)
			go func() { defer wg.Done(); errs[i] = refreshPanelView(self, v) }()
		}
		wg.Wait()
		for _, e := range errs {
			if e != nil {
				return e
			}
		}
		return nil
	case "start":
		a := parseArgs(rest[1:])
		return panelStart(a.flags["place"], a.flags["session"], a.flags["agent"])
	}
	return usage
}
