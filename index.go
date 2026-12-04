package main

// The index: every place of every kind, with what gad remembers about it,
// its git state, and when an agent last worked there (from Atuin's threads).
// A place is a folder of some kind.

import (
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type GitInfo struct {
	Branch     string     `json:"branch,omitempty"`
	Dirty      int        `json:"dirty"`
	Ahead      int        `json:"ahead,omitempty"`
	Behind     int        `json:"behind,omitempty"`
	LastCommit *time.Time `json:"last_commit,omitempty"`
}

type Place struct {
	Key     string     `json:"key"`
	Name    string     `json:"name"`
	Kind    string     `json:"kind,omitempty"`
	Host    string     `json:"host,omitempty"`
	Path    string     `json:"path,omitempty"`
	Display string     `json:"display,omitempty"`
	Machine string     `json:"machine,omitempty"`
	Exists  bool       `json:"exists"`
	Git     *GitInfo   `json:"git,omitempty"`
	Desc    string     `json:"desc,omitempty"`   // from the README
	Thread  string     `json:"thread,omitempty"` // the newest agent thread's title, from Atuin
	Last    *time.Time `json:"last,omitempty"`   // the latest of an agent thread and the last commit
	Due     *time.Time `json:"due,omitempty"`
	Overdue bool       `json:"overdue,omitempty"`
	Date    bool       `json:"date,omitempty"`    // Due is the day it's named for (a dated kind)
	Past    bool       `json:"past,omitempty"`    // that day has gone
	Owner   string     `json:"owner,omitempty"`   // the machine whose gad owns it, when not this one
	Offline bool       `json:"offline,omitempty"` // that machine couldn't be reached: its last list
	Meta

	owner     *Machine
	remoteKey string // its key on the machine that owns it
	kind      *Kind
	host      Host
}

func (p *Place) status() string {
	if p.Status == "" {
		return "open"
	}
	return p.Status
}

type Index struct {
	cfg    *Config
	store  *Store
	now    time.Time
	Places []*Place

	exports     map[string]*Export // each other machine's own list, by name
	MachineErrs map[string]error   // the machines that couldn't be reached
}

func placeKey(h Host, p string) string {
	if h == nil || h.ID() == "local" {
		return p
	}
	return h.ID() + ":" + p
}

// buildIndex lists every place. local leaves the other machines out, which
// is how another gad asks this one for its own.
func buildIndex(cfg *Config, store *Store, details, local bool) *Index {
	ix := &Index{cfg: cfg, store: store, now: time.Now(),
		exports: map[string]*Export{}, MachineErrs: map[string]error{}}
	byKey := map[string]*Place{}
	add := func(p *Place) *Place {
		if old := byKey[p.Key]; old != nil {
			return old
		}
		byKey[p.Key] = p
		ix.Places = append(ix.Places, p)
		return p
	}

	// 1. The folders of each kind.
	for _, k := range cfg.Kinds {
		for _, root := range k.Roots {
			root = k.host.Expand(root)
			folders, err := k.host.Folders(root)
			if err != nil {
				continue
			}
			for _, f := range folders {
				if !k.accepts(f) {
					continue
				}
				add(&Place{Key: placeKey(k.host, f.Path), Name: baseName(f.Path), Kind: k.Name,
					Host: k.host.ID(), Path: f.Path, Exists: true, kind: k, host: k.host})
			}
		}
	}

	// 1b. Each other machine's places, from its own gad, asked in parallel.
	if !local {
		type got struct {
			m       *Machine
			ex      *Export
			offline bool
			err     error
		}
		results := make(chan got, len(cfg.Machines))
		for _, m := range cfg.Machines {
			go func(m *Machine) {
				ex, offline, err := m.fetch()
				results <- got{m, ex, offline, err}
			}(m)
		}
		for range cfg.Machines {
			g := <-results
			if g.err != nil {
				ix.MachineErrs[g.m.Name] = g.err
			}
			if g.ex == nil {
				continue
			}
			ix.exports[g.m.Name] = g.ex
			for _, q := range g.ex.Places {
				p := *q
				p.remoteKey, p.Key = q.Key, "m:"+g.m.Name+":"+q.Key
				p.Owner, p.Machine, p.owner, p.Offline = g.m.Name, g.m.Name, g.m, g.offline
				add(&p)
			}
		}
	}

	// 2. What gad remembers, and what follows from it. Another machine's
	// places come worked out by its own gad.
	for _, p := range ix.Places {
		if p.owner != nil {
			continue
		}
		p.Meta = store.peek(p.Key)
		p.Display = p.host.Display(p.Path)
		ix.due(p)
	}

	// 3. When an agent last worked in each place: the newest Atuin thread
	// whose folder is the place or inside it.
	ix.threadActivity(atuinThreads())

	// 4. Git and the README, looked at in parallel.
	if details {
		var wg sync.WaitGroup
		sem := make(chan struct{}, 8)
		for _, p := range ix.Places {
			if p.owner != nil || !p.Exists || p.host == nil {
				continue
			}
			wg.Add(1)
			go func(p *Place) {
				defer wg.Done()
				sem <- struct{}{}
				defer func() { <-sem }()
				p.Git = gitInfo(p.host, p.Path)
				p.Desc = readmeLine(p.host, p.Path)
				if p.Git != nil && p.Git.LastCommit != nil && (p.Last == nil || p.Git.LastCommit.After(*p.Last)) {
					p.Last = p.Git.LastCommit
				}
			}(p)
		}
		wg.Wait()
	}

	ix.sort()
	return ix
}

// threadActivity gives each of this machine's places the title and time of
// the newest agent thread in it or in a folder inside it (a worktree, a
// subfolder). A thread counts for the innermost place that holds it.
func (ix *Index) threadActivity(threads map[string]atuinThread) {
	byPath := map[string]*Place{}
	for _, p := range ix.Places {
		if p.owner == nil && p.Host == "local" && p.Path != "" {
			byPath[filepath.Clean(p.Path)] = p
		}
	}
	for _, t := range threads {
		if t.Cwd == "" || t.Updated.IsZero() {
			continue
		}
		for d := filepath.Clean(t.Cwd); ; d = filepath.Dir(d) {
			if p := byPath[d]; p != nil {
				if p.Last == nil || t.Updated.After(*p.Last) {
					u := t.Updated
					p.Last, p.Thread = &u, t.Title
				}
				break
			}
			if parent := filepath.Dir(d); parent == d {
				break
			}
		}
	}
}

func (k *Kind) accepts(f Folder) bool {
	if k.Detect == "git" && !f.Git {
		return false
	}
	return k.re == nil || k.re.MatchString(baseName(f.Path))
}

// inRoot says whether p is directly inside one of the kind's roots.
func (k *Kind) inRoot(p string) bool {
	for _, r := range k.Roots {
		r = k.host.Expand(r)
		if dirName(p) == r {
			return true
		}
	}
	return false
}

func baseName(p string) string {
	p = strings.TrimRight(p, `/\`)
	if i := strings.LastIndexAny(p, `/\`); i >= 0 {
		return p[i+1:]
	}
	return p
}

func dirName(p string) string {
	if strings.Contains(p, `\`) && !strings.Contains(p, "/") {
		return filepath.Dir(p)
	}
	return path.Dir(strings.ReplaceAll(p, `\`, "/"))
}

// due works out when a place's next update is due: its kind has a cadence,
// it is open, and it has a severity.
// datePrefix is a dated place's date, at the start of its name.
var datePrefix = regexp.MustCompile(`^(\d{4}-\d{2}-\d{2})`)

// dateOf reads the date a dated place is named for.
func dateOf(name string) (time.Time, bool) {
	m := datePrefix.FindString(name)
	if m == "" {
		return time.Time{}, false
	}
	t, err := time.ParseInLocation("2006-01-02", m, time.Local)
	return t, err == nil
}

func (ix *Index) due(p *Place) {
	if p.kind != nil && p.status() == "open" {
		switch {
		case p.kind.Dated:
			if d, ok := dateOf(p.Name); ok {
				p.Due, p.Date = &d, true
				// Past: the day after the date. Tidy Up asks to close it.
				p.Past = ix.now.After(d.Add(24 * time.Hour))
			}
			return
		case p.kind.every > 0:
			// Due again every so often after it was last done; a chore
			// never done is due now.
			every := p.kind.every
			if p.Every != "" {
				if e, err := parseDuration(p.Every); err == nil {
					every = e
				}
			}
			d := ix.now
			if p.LastUpdate != nil {
				d = p.LastUpdate.Add(every)
			}
			p.Due, p.Overdue = &d, p.LastUpdate != nil && ix.now.After(d)
			return
		}
	}
	if p.kind == nil || len(p.kind.cadence) == 0 || p.Sev == 0 || p.status() != "open" {
		return
	}
	base := p.LastUpdate
	if base == nil {
		base = p.Created
	}
	if base == nil {
		return
	}
	every, ok := p.kind.cadence[p.Sev]
	if !ok { // a severity the config doesn't name gets the slowest cadence
		for _, d := range p.kind.cadence {
			if d > every {
				every = d
			}
		}
	}
	d := base.Add(every)
	p.Due, p.Overdue = &d, ix.now.After(d)
}

// sort: open before parked before closed; overdue, then soonest due; then
// the latest activity; then by name.
func (ix *Index) sort() {
	rank := map[string]int{"open": 0, "parked": 1, "closed": 2}
	sort.SliceStable(ix.Places, func(i, j int) bool {
		a, b := ix.Places[i], ix.Places[j]
		if ra, rb := rank[a.status()], rank[b.status()]; ra != rb {
			return ra < rb
		}
		if a.Overdue != b.Overdue {
			return a.Overdue
		}
		if (a.Due != nil) != (b.Due != nil) {
			return a.Due != nil
		}
		if a.Due != nil && !a.Due.Equal(*b.Due) {
			return a.Due.Before(*b.Due)
		}
		// Latest activity first: a thread or a commit, whichever is newer.
		if (a.Last != nil) != (b.Last != nil) {
			return a.Last != nil
		}
		if a.Last != nil && !a.Last.Equal(*b.Last) {
			return a.Last.After(*b.Last)
		}
		return strings.ToLower(a.Name) < strings.ToLower(b.Name)
	})
}

// find resolves what a person typed: a key, a path or a name.
func (ix *Index) find(q string) []*Place {
	q = strings.TrimSpace(q)
	for _, p := range ix.Places {
		if p.Key == q {
			return []*Place{p}
		}
	}
	local := localHost{}.Expand(q)
	var byName []*Place
	for _, p := range ix.Places {
		if p.Path == local && p.Host == "local" {
			return []*Place{p}
		}
		if strings.EqualFold(p.Name, q) {
			byName = append(byName, p)
		}
	}
	return byName
}

// ---- git and README ------------------------------------------------------

// gitInfo is the state of the repository whose top folder is dir, nil when
// dir isn't one: a plain folder inside a repository (a case inside ~/Work)
// would otherwise show that repository's branch and changes as its own.
func gitInfo(h Host, dir string) *GitInfo {
	if top, err := h.Run(10*time.Second, "git", "-C", dir, "rev-parse", "--show-cdup"); err != nil || strings.TrimSpace(top) != "" {
		return nil
	}
	out, err := h.Run(10*time.Second, "git", "-C", dir, "status", "--porcelain=v2", "--branch")
	if err != nil {
		return nil
	}
	g := &GitInfo{}
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimRight(line, "\r")
		switch {
		case strings.HasPrefix(line, "# branch.head "):
			g.Branch = strings.TrimPrefix(line, "# branch.head ")
		case strings.HasPrefix(line, "# branch.ab "):
			f := strings.Fields(strings.TrimPrefix(line, "# branch.ab "))
			if len(f) == 2 {
				g.Ahead, _ = strconv.Atoi(strings.TrimPrefix(f[0], "+"))
				g.Behind, _ = strconv.Atoi(strings.TrimPrefix(f[1], "-"))
			}
		case line == "" || strings.HasPrefix(line, "#"):
		default:
			g.Dirty++
		}
	}
	if out, err := h.Run(10*time.Second, "git", "-C", dir, "log", "-1", "--format=%ct"); err == nil {
		if sec, err := strconv.ParseInt(strings.TrimSpace(out), 10, 64); err == nil {
			t := time.Unix(sec, 0)
			g.LastCommit = &t
		}
	}
	return g
}

var (
	mdLink  = regexp.MustCompile(`\[([^\]]*)\]\([^)]*\)`)
	mdMarks = regexp.MustCompile("[*_`]+")
)

// readmeLine is the first line of prose in the folder's README: what the
// project says it is.
func readmeLine(h Host, dir string) string {
	sep := "/"
	if h.ID() == "local" {
		sep = string(filepath.Separator)
	}
	text := ""
	for _, name := range []string{"README.md", "readme.md", "README", "AGENTS.md", "CLAUDE.md"} {
		if text = h.ReadHead(dir+sep+name, 4096); text != "" {
			break
		}
	}
	inFence := false
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(strings.TrimRight(line, "\r"))
		if strings.HasPrefix(line, "```") {
			inFence = !inFence
			continue
		}
		if inFence || line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "<") ||
			strings.HasPrefix(line, "!") || strings.HasPrefix(line, "[!") || strings.HasPrefix(line, "|") ||
			strings.HasPrefix(line, "---") || strings.HasPrefix(line, ">") {
			continue
		}
		line = strings.TrimLeft(line, "-* ")
		line = mdLink.ReplaceAllString(line, "$1")
		line = strings.TrimSpace(mdMarks.ReplaceAllString(line, ""))
		if line == "" {
			continue
		}
		return clip(line, 90)
	}
	return ""
}

// clip shortens s to n characters, ending at a word when it can.
func clip(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	cut := string(r[:n])
	if i := strings.LastIndex(cut, " "); i > n/2 {
		cut = cut[:i]
	}
	return strings.TrimRight(cut, " ,;:.") + "…"
}
