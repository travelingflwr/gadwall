package main

// Tidy Up for threads: tabs worth archiving. Archiving closes the tab and
// nothing else; the conversation stays in the agent's files and in Atuin,
// and `atuin resume` (or the agent's own --resume) brings it back.

import (
	"fmt"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type ThreadFinding struct {
	Check  string  `json:"check"` // twin, closed, parked, quiet
	Text   string  `json:"text"`
	Place  string  `json:"place,omitempty"`
	Thread *Thread `json:"thread"`
}

// placeOf finds the innermost place holding a thread's folder, on the
// thread's own machine.
func placeOf(ix *Index, t *Thread) *Place {
	if t.Cwd == "" {
		return nil
	}
	var best *Place
	for _, p := range ix.Places {
		if p.Path == "" {
			continue
		}
		mine := t.Host == "" && p.owner == nil && p.Host == "local"
		theirs := t.Host != "" && p.Machine != "" && strings.EqualFold(p.Machine, t.Machine)
		if !mine && !theirs {
			continue
		}
		root := filepath.Clean(p.Path)
		if (t.Cwd == root || strings.HasPrefix(t.Cwd, root+"/")) && (best == nil || len(root) > len(best.Path)) {
			best = p
		}
	}
	return best
}

func tidyThreads(ix *Index, threads []*Thread, quiet time.Duration, now time.Time) []ThreadFinding {
	var out []ThreadFinding
	// The same conversation in more than one tab: what a move that kept
	// the old tab leaves. Every copy but the newest-looking one is raised.
	byConv := map[string][]*Thread{}
	for _, t := range threads {
		if t.Conv != "" {
			byConv[t.Conv] = append(byConv[t.Conv], t)
		}
	}
	seen := map[*Thread]bool{}
	for _, t := range threads {
		twins := byConv[t.Conv]
		if len(twins) < 2 || twins[0] != t {
			continue
		}
		for _, x := range twins {
			var elsewhere []string
			for _, y := range twins {
				if y != x {
					elsewhere = append(elsewhere, y.Machine+" · "+y.Topic)
				}
			}
			out = append(out, ThreadFinding{Check: "twin", Thread: x,
				Text: "also open on " + strings.Join(elsewhere, ", ") + "; if both go on, the conversation splits"})
			seen[x] = true
		}
	}
	for _, t := range threads {
		if seen[t] {
			continue
		}
		p := placeOf(ix, t)
		name := ""
		if p != nil {
			name = p.Name
		}
		switch {
		case p != nil && p.status() == "closed":
			out = append(out, ThreadFinding{Check: "closed", Place: name, Thread: t, Text: name + " is closed"})
		case p != nil && p.status() == "parked":
			out = append(out, ThreadFinding{Check: "parked", Place: name, Thread: t, Text: name + " is parked"})
		case !t.Updated.IsZero() && now.Sub(t.Updated) > quiet:
			out = append(out, ThreadFinding{Check: "quiet", Place: name, Thread: t, Text: "quiet for " + span(now.Sub(t.Updated))})
		}
	}
	order := map[string]int{"twin": 0, "closed": 1, "parked": 2, "quiet": 3}
	sort.SliceStable(out, func(i, j int) bool { return order[out[i].Check] < order[out[j].Check] })
	return out
}

func tidyThreadsCmd(rest []string) error {
	a := parseArgs(rest, "json", "rows")
	e, err := setup()
	if err != nil {
		return err
	}
	threads, warnings := listThreads(threadHosts(e.cfg))
	found := tidyThreads(e.index(false), threads, e.cfg.quiet, time.Now())
	switch {
	case a.has("json"):
		return printJSON(map[string]any{"findings": found, "warnings": warnings})
	case a.has("rows"):
		rows := []Row{}
		for _, f := range found {
			rows = append(rows, Row{ID: threadID(f.Thread), Title: threadTitle(f.Thread),
				Subtitle: f.Thread.Machine + " · " + f.Thread.Topic + " · " + f.Text, Icon: "archivebox"})
		}
		return printJSON(map[string]any{"rows": rows, "warnings": warnings})
	}
	for _, f := range found {
		fmt.Printf("%-7s %-10s %-18s %s: %s\n", f.Check, f.Thread.Machine, f.Thread.Topic, threadTitle(f.Thread), f.Text)
	}
	if len(found) == 0 {
		fmt.Println("Nothing to tidy up.")
	}
	return nil
}
