package main

// Conversations: every agent conversation Atuin has captured in a place's
// folder, open in a tab or not. They're the index for Dreaming, where a
// place is a subject and its conversations are what's been said about it,
// and Continue picks one back up with `atuin resume`.

import (
	"fmt"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type Conversation struct {
	ID       string    `json:"id"` // the agent's session id; atuin resume takes it
	Agent    string    `json:"agent"`
	Title    string    `json:"title"`
	Cwd      string    `json:"cwd"`
	Updated  time.Time `json:"updated"`
	Messages int       `json:"messages,omitempty"`
}

// conversationsIn are the conversations started in dir or a folder inside
// it, newest first.
func conversationsIn(dir string, all map[string]atuinThread) []Conversation {
	root := filepath.Clean(dir)
	out := []Conversation{}
	for _, t := range all {
		c := filepath.Clean(t.Cwd)
		if t.Cwd == "" || (c != root && !strings.HasPrefix(c, root+"/")) {
			continue
		}
		out = append(out, Conversation{ID: t.SessionID, Agent: t.Harness, Title: t.Title, Cwd: t.Cwd, Updated: t.Updated, Messages: t.Messages})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Updated.After(out[j].Updated) })
	return out
}

func talksCmd(rest []string) error {
	a := parseArgs(rest, "json", "rows")
	if len(a.pos) != 1 {
		return fmt.Errorf("usage: gad talks <place> [--json|--rows]")
	}
	e, err := setup()
	if err != nil {
		return err
	}
	p, err := e.index(false).one(a.pos[0])
	if err != nil {
		return err
	}
	if p.owner != nil || p.Host != "local" {
		return fmt.Errorf("%s is on %s; its conversations are listed there", p.Name, orDefault(p.Machine, p.Host))
	}
	cs := conversationsIn(p.Path, atuinThreads())
	switch {
	case a.has("json"):
		return printJSON(cs)
	case a.has("rows"):
		rows := []Row{}
		for _, c := range cs {
			sub := since(c.Updated)
			if c.Messages > 0 {
				sub += fmt.Sprintf(" · %d messages", c.Messages)
			}
			rows = append(rows, Row{ID: c.ID, Title: orDefault(c.Title, "Untitled conversation"), Subtitle: sub, Icon: "bubble.left.and.bubble.right"})
		}
		return printJSON(rows)
	}
	for _, c := range cs {
		fmt.Printf("%-8s %-36s %s\n", since(c.Updated), c.ID, c.Title)
	}
	if len(cs) == 0 {
		fmt.Println("No conversations yet.")
	}
	return nil
}

// thinkRows are the quiet places (Dreaming), most recently talked about
// first, as palette rows whose id is the place's key.
func thinkRows(e *env) []Row {
	ix := e.index(false)
	all := atuinThreads()
	type item struct {
		p    *Place
		n    int
		last time.Time
	}
	var items []item
	for _, p := range ix.Places {
		if p.kind == nil || !p.kind.Quiet || p.owner != nil || p.Host != "local" || p.status() == "closed" {
			continue
		}
		cs := conversationsIn(p.Path, all)
		it := item{p: p, n: len(cs)}
		if len(cs) > 0 {
			it.last = cs[0].Updated
		}
		items = append(items, it)
	}
	sort.SliceStable(items, func(i, j int) bool { return items[i].last.After(items[j].last) })
	rows := []Row{}
	for _, it := range items {
		sub := "No conversations yet"
		if it.n > 0 {
			sub = fmt.Sprintf("%d conversation%s · %s", it.n, map[bool]string{true: "", false: "s"}[it.n == 1], since(it.last))
		}
		rows = append(rows, Row{ID: it.p.Key, Title: it.p.Name, Subtitle: sub, Detail: orDefault(it.p.Note, it.p.Desc), Icon: "sparkles"})
	}
	return rows
}

// resumeIn opens a tab in a topic's session that picks a conversation back
// up. atuin resume goes to the conversation's own folder itself.
func resumeIn(session, topic, dir, conv string) (*newThread, error) {
	if conv == "" {
		return nil, fmt.Errorf("which conversation? (--conv ID)")
	}
	return openTab(session, topic, dir, "atuin resume "+shQuote(conv))
}
