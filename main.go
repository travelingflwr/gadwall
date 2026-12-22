// Gadwall (the gad command) keeps track of your work: the projects, cases or whatever kinds of
// work you define, what each one is and what state it's in, and the agent
// threads (Claude Code, Codex, OpenCode) running on it in Rex tabs. Rex's
// palette (gadwall.lua) is its main face; everything it shows comes from here,
// as JSON.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"sort"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"
)

const version = "0.1.0"

const usage = `gad (Gadwall): your work, by kind, and the agent threads on it.

  gad ls [--kind K] [--all] [--json]     everything, most pressing first
  gad rows [--kind K] [--all]            the same, as Rex palette rows
  gad kinds [--json]                     the kinds of work this machine has
  gad resolve [--kind K] <place|folder>  where a thread in it works: its folder and tracked ones
  gad new <kind> <name> [--sev N] [--machine M]  create one from the kind's template
  gad note <place> [text…] [--clear]     a one-line note: what is this?
  gad tag <place> +tag -tag …
  gad park | open | close <place>        close: out of the picker. Nothing is ever deleted
  gad done <place>                       a chore is done; it comes back when it is due again
  gad every <place> <30d|default>        how often this chore comes back
  gad sev <place> <N>                    a severity, for kinds with a cadence
  gad updated <place>                    you just sent an update: the next one is due from now
  gad check [--json] [--reach]           what needs tidying up (--reach also checks shares)
  gad board [--json]                     today: overdue, due soon, unfinished, active this week
  gad ignore <place> <check>             don't raise that check for it again
  gad browse [--kind K] [dir]            folders, for the palette's folder browser
  gad mkdir [--kind K] [--git] <dir> <name>  a new folder in dir (--git: a repository)
  gad threads [--json|--rows]            agent threads in Rex tabs, on every host, newest first
  gad threads new --dir DIR (--session ID | --topic NAME) [--agent claude|codex|opencode] [--add-dir D]…
                                         a tab in that topic's session, running the agent there
  gad threads topics [--current S] | places | agents   New Thread's choices, as palette rows
  gad threads go --client APP --session S [--window W] [--host H]   show one in a Rex app
  gad threads move --window W --to HOST [--host H]   carry a thread to another machine (atuin resume there)
  gad threads close --session S --window W [--host H]   close a thread's tab; the conversation stays
  gad threads machines                   where a thread can go, as palette rows
  gad threads resume --conv ID --dir DIR (--session ID | --topic NAME)   pick a conversation back up in a new tab
  gad life [--root ~/Life]               set up the life areas: kinds, folders and templates
  gad find <words…> [--json|--rows]      search every captured conversation's words (Atuin)
  gad link | unlink <place> <conv id>    bring a conversation from elsewhere into a place, or take it out
  gad talks <place> [--json|--rows]      every conversation captured in a place's folder, newest first
  gad think                              the quiet places (Dreaming), most recently talked about first, as palette rows
  gad threads tidy [--json|--rows]       tabs worth archiving: a conversation open twice, a closed or parked place, quiet ones
  gad ui (or gui) [--below] [--app APP]  the manager: everything above in a page, in a pane beside this one
  gad serve [--addr HOST:PORT]           the manager's server (127.0.0.1:7357); gad ui starts it
  gad surface [open|kb]                  the Surface: weather, airports and Rex, kept current (open: the page; kb: the Rex picker's knowledge folder)
  gad panel refresh [view…] [--wait]     gather the Rex panel's views (today, threads, places, tidy) in the background
  gad autostart [on|off]                 on a Mac: start the manager at login and keep it running
  gad config [init]                      where the config is; init writes an example
  gad doctor                             check the setup, and each machine's
  gad export                             this machine's own places, for another gad

Other machines ([[machine]] in the config) run their own gad, which owns
their places; changes to them are made there. --local leaves them out.

A <place> is a name, a path, or a key from ls --json.
`

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "gad:", err)
		os.Exit(1)
	}
}

// args splits flags from the rest, in any order. bools are the flags that
// take no value.
type args struct {
	pos   []string
	flags map[string]string
}

func parseArgs(in []string, bools ...string) args {
	a := args{flags: map[string]string{}}
	isBool := map[string]bool{}
	for _, b := range bools {
		isBool[b] = true
	}
	for i := 0; i < len(in); i++ {
		s := in[i]
		if s == "--" {
			a.pos = append(a.pos, in[i+1:]...)
			break
		}
		if strings.HasPrefix(s, "--") && len(s) > 2 {
			name, val, hasVal := strings.Cut(s[2:], "=")
			if !hasVal && !isBool[name] && i+1 < len(in) {
				i++
				val = in[i]
			}
			if isBool[name] && !hasVal {
				val = "true"
			}
			a.flags[name] = val
			continue
		}
		a.pos = append(a.pos, s)
	}
	return a
}

func (a args) has(name string) bool { return a.flags[name] != "" && a.flags[name] != "false" }

type env struct {
	cfg   *Config
	store *Store
	local bool // --local: this machine's places only, for another gad
}

func setup() (*env, error) {
	cfg, err := loadConfig()
	if err != nil {
		return nil, err
	}
	store, err := loadStore()
	if err != nil {
		return nil, err
	}
	return &env{cfg: cfg, store: store}, nil
}

func (e *env) index(details bool) *Index { return buildIndex(e.cfg, e.store, details, e.local) }

// one finds exactly one place for q.
func (ix *Index) one(q string) (*Place, error) {
	found := ix.find(q)
	switch len(found) {
	case 0:
		return nil, fmt.Errorf("no place called %q (gad ls lists them)", q)
	case 1:
		return found[0], nil
	}
	var keys []string
	for _, p := range found {
		keys = append(keys, p.Key)
	}
	return nil, fmt.Errorf("%q could be any of: %s", q, strings.Join(keys, ", "))
}

func printJSON(v any) error {
	enc := json.NewEncoder(os.Stdout)
	enc.SetEscapeHTML(false)
	return enc.Encode(v)
}

func run(argv []string) error {
	if len(argv) == 0 || argv[0] == "help" || argv[0] == "-h" || argv[0] == "--help" {
		fmt.Print(usage)
		return nil
	}
	cmd, rest := argv[0], argv[1:]
	if cmd == "version" || cmd == "--version" {
		fmt.Println("gad", version)
		return nil
	}
	if cmd == "config" {
		return configCmd(rest)
	}
	if cmd == "threads" {
		return threadsCmd(rest)
	}
	if cmd == "serve" {
		return serveCmd(rest)
	}
	if cmd == "panel" {
		return panelCmd(rest)
	}
	if cmd == "surface" {
		return surfaceCmd(rest)
	}
	if cmd == "autostart" {
		return autostartCmd(rest)
	}
	if cmd == "life" {
		return lifeCmd(rest)
	}
	if cmd == "find" {
		return findCmd(rest)
	}
	if cmd == "talks" {
		return talksCmd(rest)
	}
	if cmd == "think" {
		e, err := setup()
		if err != nil {
			return err
		}
		return printJSON(thinkRows(e))
	}
	if cmd == "ui" || cmd == "gui" {
		return uiCmd(rest)
	}
	e, err := setup()
	if err != nil {
		return err
	}
	a := parseArgs(rest, "json", "all", "clear", "reach", "git", "local")
	e.local = a.has("local")

	need := func(n int, what string) error {
		if len(a.pos) < n {
			return fmt.Errorf("usage: gad %s %s", cmd, what)
		}
		return nil
	}
	// mutate runs f on one place and saves.
	mutate := func(f func(ix *Index, p *Place) error) error {
		if err := need(1, "<place>"); err != nil {
			return err
		}
		ix := e.index(false)
		p, err := ix.one(a.pos[0])
		if err != nil {
			return err
		}
		if p.owner != nil { // another machine's: its gad makes the change
			fwd := []string{cmd, "\x00key"}
			if a.has("clear") {
				fwd = append(fwd, "--clear")
			}
			out, err := ix.forward(p, append(append(fwd, "--"), a.pos[1:]...)...)
			fmt.Print(out)
			return err
		}
		if err := f(ix, p); err != nil {
			return err
		}
		return e.store.save()
	}

	switch cmd {
	case "ls":
		ix := e.index(true)
		places := filterPlaces(ix, a.flags["kind"], a.has("all"))
		if a.has("json") {
			return printJSON(places)
		}
		printTable(ix, places)
		return nil

	case "rows":
		ix := e.index(true)
		return printJSON(rows(ix, filterPlaces(ix, a.flags["kind"], a.has("all"))))

	case "kinds":
		// This machine's kinds, and the other machines' from their last list,
		// so Rex can start without waiting on ssh.
		out := e.cfg.kindInfos()
		if !e.local {
			for _, m := range e.cfg.Machines {
				if ex := m.cached(); ex != nil {
					for _, k := range ex.Kinds {
						k.Machine = m.Name
						out = append(out, k)
					}
				}
			}
		}
		if a.has("json") {
			return printJSON(out)
		}
		for _, k := range out {
			where := k.Host
			if k.Machine != "" {
				where = k.Machine + " (" + k.Host + ")"
			}
			fmt.Printf("%s (%s) on %s\n", k.Name, k.Plural, where)
		}
		return nil

	case "export":
		// This machine's own places, for another machine's gad.
		e.local = true
		ix := e.index(true)
		return printJSON(Export{Machine: localMachineName(), Home: localHost{}.Home(), Version: version,
			Kinds: e.cfg.kindInfos(), Places: filterPlaces(ix, "", true), At: time.Now()})

	case "resolve":
		if err := need(1, "<place>"); err != nil {
			return err
		}
		ix := e.index(true)
		p, err := ix.one(a.pos[0])
		if err != nil {
			// Any folder will do (Other Folder…): on the --kind's host, as
			// that kind, else here with no kind.
			var k *Kind
			var h Host = localHost{}
			if name := a.flags["kind"]; name != "" {
				if k = e.cfg.kind(name); k == nil {
					return fmt.Errorf("no kind called %q", name)
				}
				h = k.host
			}
			dir := h.Expand(a.pos[0])
			if !h.IsDir(dir) {
				return err
			}
			p = &Place{Key: placeKey(h, dir), Name: baseName(dir), Host: h.ID(), Path: dir,
				Exists: true, host: h, kind: k}
			if k != nil {
				p.Kind = k.Name
			}
			p.Git = gitInfo(h, dir)
		}
		r, err := ix.resolve(p)
		if err != nil {
			return err
		}
		if err := e.store.save(); err != nil {
			return err
		}
		return printJSON(r)

	case "new":
		if err := need(2, "<kind> <name> [--sev N]"); err != nil {
			return err
		}
		sev := 0
		if s := a.flags["sev"]; s != "" {
			if sev, err = strconv.Atoi(s); err != nil {
				return fmt.Errorf("--sev is a number")
			}
		}
		if name := a.flags["machine"]; name != "" { // made there, by its gad
			m := e.cfg.machine(name)
			if m == nil {
				return fmt.Errorf("no machine called %q in %s", name, configPath())
			}
			fwd := []string{"new", a.pos[0], "--"}
			if sev != 0 {
				fwd = []string{"new", a.pos[0], "--sev", fmt.Sprint(sev), "--"}
			}
			out, err := m.run(120*time.Second, append(fwd, a.pos[1:]...)...)
			if err != nil {
				return err
			}
			r, err := e.index(false).adopt(m, out)
			if err != nil {
				return err
			}
			return printJSON(r)
		}
		k := e.cfg.kind(a.pos[0])
		if k == nil {
			return fmt.Errorf("no kind called %q", a.pos[0])
		}
		ix := e.index(false)
		r, err := ix.create(k, strings.Join(a.pos[1:], " "), sev)
		if serr := e.store.save(); err == nil {
			err = serr
		}
		if err != nil {
			return err
		}
		return printJSON(r)

	case "note":
		return mutate(func(ix *Index, p *Place) error {
			m := e.store.meta(p.Key)
			switch {
			case a.has("clear"):
				m.Note = ""
			case len(a.pos) > 1:
				m.Note = strings.TrimSpace(strings.Join(a.pos[1:], " "))
			default:
				fmt.Println(m.Note)
			}
			return nil
		})

	case "tag":
		return mutate(func(ix *Index, p *Place) error {
			m := e.store.meta(p.Key)
			for _, t := range a.pos[1:] {
				switch {
				case strings.HasPrefix(t, "-"):
					m.Tags = without(m.Tags, t[1:])
				default:
					t = strings.TrimPrefix(t, "+")
					m.Tags = append(without(m.Tags, t), t)
				}
			}
			fmt.Println(strings.Join(m.Tags, " "))
			return nil
		})

	case "park":
		return mutate(func(ix *Index, p *Place) error { e.store.meta(p.Key).Status = "parked"; return nil })
	case "open":
		return mutate(func(ix *Index, p *Place) error { e.store.meta(p.Key).Status = ""; return nil })
	case "close":
		return mutate(func(ix *Index, p *Place) error {
			msg, err := ix.close(p)
			if err == nil {
				fmt.Println(msg)
			}
			return err
		})

	case "link", "unlink":
		if err := need(2, "<place> <conversation id>"); err != nil {
			return err
		}
		return mutate(func(ix *Index, p *Place) error {
			m := e.store.meta(p.Key)
			var keep []string
			for _, id := range m.Links {
				if id != a.pos[1] {
					keep = append(keep, id)
				}
			}
			if cmd == "link" {
				keep = append(keep, a.pos[1])
			}
			m.Links = keep
			return nil
		})
	case "every":
		if err := need(2, "<place> <30d|default>"); err != nil {
			return err
		}
		v := a.pos[1]
		if v != "default" {
			if _, err := parseDuration(v); err != nil {
				return fmt.Errorf("every: %w", err)
			}
		}
		return mutate(func(ix *Index, p *Place) error {
			if p.kind == nil || p.kind.every == 0 {
				return fmt.Errorf("%s's kind doesn't repeat (no every in its config)", p.Name)
			}
			e.store.meta(p.Key).Every = map[bool]string{true: "", false: v}[v == "default"]
			return nil
		})
	case "sev":
		if err := need(2, "<place> <N>"); err != nil {
			return err
		}
		n, err := strconv.Atoi(a.pos[1])
		if err != nil || n < 0 {
			return fmt.Errorf("a severity is a number")
		}
		return mutate(func(ix *Index, p *Place) error {
			if p.kind == nil || len(p.kind.cadence) == 0 {
				return fmt.Errorf("%s's kind has no cadence, so no severities", p.Name)
			}
			m := e.store.meta(p.Key)
			m.Sev = n
			if m.LastUpdate == nil && m.Created == nil {
				now := time.Now()
				m.LastUpdate = &now // due dates count from when it got a severity
			}
			return nil
		})

	case "updated", "done":
		return mutate(func(ix *Index, p *Place) error {
			now := time.Now()
			e.store.meta(p.Key).LastUpdate = &now
			return nil
		})

	case "check":
		ix := e.index(true)
		found := ix.checks(a.has("reach"))
		if a.has("json") {
			if found == nil {
				found = []Finding{}
			}
			return printJSON(found)
		}
		if len(found) == 0 {
			fmt.Println("Nothing to tidy up.")
			return nil
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
		for _, f := range found {
			fmt.Fprintf(w, "%s\t%s\t%s\n", f.Check, f.Name, f.Text)
		}
		return w.Flush()

	case "ignore":
		if err := need(2, "<place> <check>"); err != nil {
			return err
		}
		return mutate(func(ix *Index, p *Place) error {
			m := e.store.meta(p.Key)
			m.Ignore = append(without(m.Ignore, a.pos[1]), a.pos[1])
			return nil
		})

	case "mkdir":
		if err := need(2, "[--kind K] [--git] <dir> <name>"); err != nil {
			return err
		}
		return mkdirCmd(e, a)

	case "board":
		ix := e.index(true)
		b := board(ix, ix.now)
		if a.has("json") {
			return printJSON(b)
		}
		if len(b) == 0 {
			fmt.Println("Nothing on the board today.")
			return nil
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
		for _, r := range b {
			fmt.Fprintf(w, "%s\t%s\t%s\n", r.Section, r.Title, r.Detail)
		}
		return w.Flush()

	case "browse":
		return browse(e, a)

	case "doctor":
		return doctor(e)
	}
	return fmt.Errorf("no command %q (gad help lists them)", cmd)
}

func without(list []string, s string) []string {
	out := list[:0:0]
	for _, x := range list {
		if x != s {
			out = append(out, x)
		}
	}
	return out
}

func filterPlaces(ix *Index, kind string, all bool) []*Place {
	out := []*Place{}
	var k *Kind
	if kind != "" {
		k = ix.cfg.kind(kind)
	}
	for _, p := range ix.Places {
		if !all && p.status() == "closed" {
			continue
		}
		if kind != "" && (k == nil || p.Kind != k.Name) {
			continue
		}
		out = append(out, p)
	}
	return out
}

// ---- output --------------------------------------------------------------

type Row struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Subtitle string `json:"subtitle,omitempty"`
	Detail   string `json:"detail,omitempty"`
	Icon     string `json:"icon,omitempty"`
}

// facts are the short things the palette shows beside a place's name.
// inDays says when a dated place's day is, in days: "today", "tomorrow",
// "in 12 days", "3 days ago".
func inDays(now, day time.Time) string {
	y, m, d := now.Date()
	today := time.Date(y, m, d, 0, 0, 0, 0, now.Location())
	n := int(day.Sub(today).Hours() / 24)
	switch {
	case n == 0:
		return "today"
	case n == 1:
		return "tomorrow"
	case n == -1:
		return "yesterday"
	case n < 0:
		return fmt.Sprintf("%d days ago", -n)
	}
	return fmt.Sprintf("in %d days", n)
}

func facts(ix *Index, p *Place) []string {
	var f []string
	if len(ix.cfg.Kinds) > 1 && p.Kind != "" {
		f = append(f, p.Kind)
	}
	if p.Offline {
		f = append(f, "offline")
	}
	if p.Status == "parked" || p.Status == "closed" {
		f = append(f, p.Status)
	}
	if p.Sev > 0 {
		f = append(f, fmt.Sprintf("Sev %d", p.Sev))
	}
	if p.Due != nil && p.Date {
		f = append(f, inDays(ix.now, *p.Due))
	} else if p.Due != nil {
		if p.Overdue {
			f = append(f, "overdue "+span(ix.now.Sub(*p.Due)))
		} else {
			f = append(f, "due in "+span(p.Due.Sub(ix.now)))
		}
	}
	if g := p.Git; g != nil && g.Branch != "" {
		b := g.Branch
		if g.Dirty > 0 {
			b += fmt.Sprintf(" ±%d", g.Dirty)
		}
		if g.Ahead > 0 {
			b += fmt.Sprintf(" ↑%d", g.Ahead)
		}
		if g.Behind > 0 {
			b += fmt.Sprintf(" ↓%d", g.Behind)
		}
		f = append(f, b)
	}
	if !p.Exists {
		f = append(f, "folder gone")
	} else if p.Last != nil {
		f = append(f, ago(ix.now.Sub(*p.Last)))
	}
	return f
}

// whatItIs is the best answer to "what was this?": a note, the README's
// first line, the newest agent thread's title, or at least where it is.
func whatItIs(p *Place) string {
	switch {
	case p.Note != "":
		return p.Note
	case p.Desc != "":
		return p.Desc
	case p.Thread != "":
		return "Last thread: " + clip(p.Thread, 70)
	}
	return p.Display
}

func rows(ix *Index, places []*Place) []Row {
	out := []Row{}
	for _, p := range places {
		sub := whatItIs(p)
		if p.Machine != "" {
			sub += " · " + p.Machine
		}
		if len(p.Tags) > 0 {
			sub += " · #" + strings.Join(p.Tags, " #")
		}
		icon := "folder"
		if p.Git != nil {
			icon = "branch"
		}
		out = append(out, Row{ID: p.Key, Title: p.Name, Subtitle: sub, Detail: strings.Join(facts(ix, p), " · "), Icon: icon})
	}
	return out
}

func printTable(ix *Index, places []*Place) {
	for name, err := range ix.MachineErrs {
		fmt.Fprintf(os.Stderr, "gad: %s: showing its last list (%v)\n", name, err)
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', 0)
	fmt.Fprintln(w, "NAME\tFACTS\tWHAT IT IS")
	for _, p := range places {
		what := whatItIs(p)
		if p.Machine != "" {
			what += " · " + p.Machine
		}
		fmt.Fprintf(w, "%s\t%s\t%s\n", p.Name, strings.Join(facts(ix, p), " · "), what)
	}
	w.Flush()
}

// ---- config, browse, doctor --------------------------------------------

func configCmd(rest []string) error {
	cfg, err := loadConfig()
	path := configPath()
	if len(rest) > 0 && rest[0] == "init" {
		if _, serr := os.Stat(path); serr == nil {
			return fmt.Errorf("%s already exists", path)
		}
		if err := os.MkdirAll(configDir(), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(path, []byte(exampleConfig), 0o644); err != nil {
			return err
		}
		fmt.Println("Wrote", path)
		return nil
	}
	if err != nil {
		return err
	}
	if cfg.Found {
		fmt.Println(path)
	} else {
		fmt.Println(path, "(none yet: one kind, project, in ~/Projects; gad config init writes an example)")
	}
	return nil
}

func configPath() string { return configDir() + string(os.PathSeparator) + "config.toml" }

// mkdirCmd makes a new folder for Add Folder…, on the --kind's host, and
// prints its path. --git makes it a repository.
func mkdirCmd(e *env, a args) error {
	var h Host = localHost{}
	if name := a.flags["kind"]; name != "" {
		k := e.cfg.kind(name)
		if k == nil {
			return fmt.Errorf("no kind called %q", name)
		}
		h = k.host
	}
	dir := h.Expand(a.pos[0])
	name := strings.TrimSpace(strings.Join(a.pos[1:], " "))
	if name == "" || name == "." || name == ".." || strings.HasPrefix(name, ".") || badName.MatchString(name) {
		return fmt.Errorf("%q can't be a folder name", name)
	}
	if !h.IsDir(dir) {
		return fmt.Errorf("not a folder: %s", h.Display(dir))
	}
	dest := joinOn(h, dir, name)
	if err := h.Copy("", dest); err != nil {
		return err
	}
	if a.has("git") {
		if _, err := h.Run(30*time.Second, "git", "init", "-q", dest); err != nil {
			return fmt.Errorf("made %s, but git init failed: %w", h.Display(dest), err)
		}
	}
	return printJSON(map[string]string{"path": dest, "display": h.Display(dest)})
}

func browse(e *env, a args) error {
	var h Host = localHost{}
	var k *Kind
	if name := a.flags["kind"]; name != "" {
		if k = e.cfg.kind(name); k == nil {
			return fmt.Errorf("no kind called %q", name)
		}
		h = k.host
	}
	dir := ""
	if len(a.pos) > 0 {
		dir = h.Expand(a.pos[0])
	} else if k != nil && len(k.Roots) > 0 {
		dir = h.Expand(k.Roots[0])
	} else {
		dir = h.Home()
	}
	if !h.IsDir(dir) {
		return fmt.Errorf("not a folder: %s", dir)
	}
	folders, err := h.Folders(dir)
	if err != nil {
		return err
	}
	sort.Slice(folders, func(i, j int) bool {
		return strings.ToLower(baseName(folders[i].Path)) < strings.ToLower(baseName(folders[j].Path))
	})
	type item struct {
		Path string `json:"path"`
		Name string `json:"name"`
		Git  bool   `json:"git"`
	}
	out := struct {
		Dir     string `json:"dir"`
		Display string `json:"display"`
		Parent  string `json:"parent,omitempty"`
		Items   []item `json:"items"`
	}{Dir: dir, Display: h.Display(dir), Items: []item{}}
	if parent := dirName(dir); parent != dir && parent != "." {
		out.Parent = parent
	}
	for _, f := range folders {
		out.Items = append(out.Items, item{f.Path, baseName(f.Path), f.Git})
	}
	return printJSON(out)
}

func doctor(e *env) error {
	bad := 0
	say := func(ok bool, what, fix string) {
		mark := "✓"
		if !ok {
			mark, bad = "✗", bad+1
		}
		fmt.Printf("%s %s\n", mark, what)
		if !ok && fix != "" {
			fmt.Printf("    %s\n", fix)
		}
	}
	if e.cfg.Found {
		say(true, "config: "+e.cfg.Path, "")
	} else {
		say(true, "config: none, so one kind (project, in ~/Projects)", "")
	}
	rex := rexBin()
	say(rex != "", "rex: "+orDefault(rex, "not found"), "Install Rex, or set GAD_REX. New Thread and Go to Thread need it.")
	atuin := atuinBin()
	say(atuin != "", "atuin: "+orDefault(atuin, "not found"),
		"Install Atuin 18.24 or later with Threads on, or set GAD_ATUIN. Without it threads have no titles and places no last activity.")
	for _, k := range e.cfg.Kinds {
		for _, r := range k.Roots {
			full := k.host.Expand(r)
			say(k.host.IsDir(full), fmt.Sprintf("%s root on %s: %s", k.Name, k.host.ID(), k.host.Display(full)),
				"Make the folder, or change roots in "+configPath())
		}
		if k.Template != "" {
			t := k.host.Expand(k.Template)
			say(k.host.IsDir(t), k.Name+" template: "+k.host.Display(t), "New ones start empty until it exists.")
		}
	}
	for _, m := range e.cfg.Machines {
		out, err := m.run(30*time.Second, "version")
		say(err == nil, fmt.Sprintf("machine %s: %s", m.Name, orDefault(strings.TrimSpace(out), fmt.Sprint(err))),
			"gad must be on "+m.Name+" (at "+orDefault(m.Gad, "~/.local/bin/gad")+"), and `ssh "+orDefault(m.SSH, m.Name)+"` must work without a password.")
		if err == nil {
			rep, derr := m.run(60*time.Second, "doctor")
			for _, line := range strings.Split(strings.TrimSpace(rep), "\n") {
				if line != "" {
					fmt.Println("    " + m.Name + ": " + line)
				}
			}
			if derr != nil {
				bad++
			}
		}
	}
	say(true, "state: "+e.store.path, "")
	if bad > 0 {
		return errors.New("some checks failed")
	}
	return nil
}
