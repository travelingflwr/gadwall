package main

// What gad does to a place: say where a thread in it works, create one from
// a template, park, close and reopen it, and the checks Tidy Up raises.

import (
	"fmt"
	"regexp"
	"sort"
	"strings"
	"time"
)

// Resolved is where a new thread in a place works: its folder, and the
// folders outside it the agent may also use (the kind's tracks).
type Resolved struct {
	Key     string   `json:"key"`
	Name    string   `json:"name"`
	Kind    string   `json:"kind,omitempty"`
	Path    string   `json:"path"`
	Display string   `json:"display,omitempty"`
	Host    string   `json:"host,omitempty"`    // "local", or a kind's other host (WSL)
	Machine string   `json:"machine,omitempty"` // set when the place is another machine's
	Dirs    []string `json:"dirs,omitempty"`    // tracked folders that could be reached
	Skipped []string `json:"skipped,omitempty"` // tracked folders that couldn't
}

var leadingDigits = regexp.MustCompile(`^\d+`)

// tracks lists the folders outside p that a thread in it also works in: the
// kind's track patterns for p, and for each name in its related file. Only
// the reachable ones are returned; the rest are skipped, never walked.
func (ix *Index) tracks(p *Place) (ok, skipped []string) {
	k := p.kind
	if k == nil || len(k.Track) == 0 {
		return nil, nil
	}
	names := []string{p.Name}
	if k.Related != "" {
		text := p.host.ReadHead(joinOn(p.host, p.Path, k.Related), 8192)
		for _, line := range strings.Split(text, "\n") {
			line = strings.TrimSpace(strings.TrimRight(line, "\r"))
			if line != "" && !strings.HasPrefix(line, "#") {
				names = append(names, strings.Fields(line)[0])
			}
		}
	}
	seen := map[string]bool{}
	for _, name := range names {
		number := leadingDigits.FindString(name)
		if number == "" {
			number = name
		}
		for _, pattern := range k.Track {
			t := strings.NewReplacer("{name}", name, "{number}", number, "{case}", number).Replace(pattern)
			t = p.host.Expand(t)
			if seen[t] {
				continue
			}
			seen[t] = true
			if p.host.Reachable(t, 3*time.Second) {
				ok = append(ok, t)
			} else {
				skipped = append(skipped, t)
			}
		}
	}
	return ok, skipped
}

func joinOn(h Host, dir, name string) string {
	if h.ID() == "local" && strings.Contains(dir, `\`) {
		return dir + `\` + name
	}
	return strings.TrimRight(dir, "/") + "/" + name
}

// resolve says where a thread in p works. Starting one there reopens a
// closed place. Another machine's place is resolved by its own gad.
func (ix *Index) resolve(p *Place) (*Resolved, error) {
	if p.owner != nil {
		out, err := ix.forward(p, "resolve", "\x00key")
		if err != nil {
			return nil, err
		}
		return ix.adopt(p.owner, out)
	}
	if p.host == nil {
		return nil, fmt.Errorf("%s isn't on this machine", p.Name)
	}
	if !p.Exists || !p.host.IsDir(p.Path) {
		return nil, fmt.Errorf("%s doesn't exist", p.Display)
	}
	r := &Resolved{Key: p.Key, Name: p.Name, Kind: p.Kind, Path: p.Path, Display: p.Display, Host: p.host.ID()}
	if r.Display == "" {
		r.Display = p.host.Display(p.Path)
	}
	r.Dirs, r.Skipped = ix.tracks(p)
	if p.Status == "closed" {
		ix.store.meta(p.Key).Status = ""
	}
	return r, nil
}

var badName = regexp.MustCompile(`[/\\:*?"<>|]`)

// create makes a new place of kind k called name, from the kind's template,
// and says where a thread in it works.
func (ix *Index) create(k *Kind, name string, sev int) (*Resolved, error) {
	name = strings.TrimSpace(name)
	switch {
	case !k.Create:
		return nil, fmt.Errorf("%s isn't a kind gad creates (set create = true)", k.Plural)
	case len(k.Roots) == 0:
		return nil, fmt.Errorf("kind %s has no roots", k.Name)
	case name == "" || strings.HasPrefix(name, ".") || badName.MatchString(name):
		return nil, fmt.Errorf("%q can't be a folder name", name)
	case k.re != nil && !k.re.MatchString(name):
		return nil, fmt.Errorf("a %s's name matches %s; %q doesn't", k.Name, k.Match, name)
	}
	if sev != 0 && len(k.cadence) > 0 {
		if _, ok := k.cadence[sev]; !ok {
			return nil, fmt.Errorf("severity %d isn't one of %v", sev, k.severities())
		}
	}
	root := k.host.Expand(k.Roots[0])
	dest := joinOn(k.host, root, name)
	template := ""
	if k.Template != "" {
		template = k.host.Expand(k.Template)
		if !k.host.IsDir(template) {
			template = ""
		}
	}
	if err := k.host.Copy(template, dest); err != nil {
		return nil, err
	}
	now := ix.now
	m := ix.store.meta(placeKey(k.host, dest))
	m.Created, m.LastUpdate, m.Sev = &now, &now, sev
	p := &Place{Key: placeKey(k.host, dest), Name: name, Kind: k.Name, Host: k.host.ID(), Path: dest,
		Exists: true, kind: k, host: k.host, Meta: *m}
	ix.Places = append(ix.Places, p)
	return ix.resolve(p)
}

// close marks p closed, so it leaves the picker. Nothing is deleted: the
// folder is never touched.
func (ix *Index) close(p *Place) (string, error) {
	if p.host == nil {
		return "", fmt.Errorf("%s isn't on this machine", p.Name)
	}
	ix.store.meta(p.Key).Status = "closed"
	return "Closed " + p.Name + ". Its folder is untouched.", nil
}

// ---- Today's Board -------------------------------------------------------

type BoardRow struct {
	Row
	Section string `json:"section"`
}

// board is what to look at today, most pressing first: updates overdue and
// due within a day (kinds with a cadence, like cases), then work that's
// unfinished (uncommitted or unpushed, touched in the last 30 days), then
// what was active this week.
// Each place is listed once, in its most pressing section. Parked, closed
// and offline places stay off it.
func board(ix *Index, now time.Time) []BoardRow {
	sections := []struct {
		name string
		in   func(p *Place) bool
	}{
		{"Overdue", func(p *Place) bool { return p.Overdue }},
		{"Due soon", func(p *Place) bool { return p.Due != nil && !p.Date && p.Due.Sub(now) < 24*time.Hour }},
		// A dated place within its longest lead time, up to its day.
		{"Coming up", func(p *Place) bool {
			return p.Date && !p.Past && len(p.kind.lead) > 0 && p.Due.Sub(now) < p.kind.lead[0]
		}},
		// Unfinished and recent: older uncommitted work is forgotten, not today's.
		{"Unfinished", func(p *Place) bool {
			return p.Git != nil && (p.Git.Dirty > 0 || p.Git.Ahead > 0) && p.Last != nil && now.Sub(*p.Last) < 30*24*time.Hour
		}},
		{"This week", func(p *Place) bool { return p.Last != nil && now.Sub(*p.Last) < 7*24*time.Hour }},
	}
	out := []BoardRow{}
	shown := map[*Place]bool{}
	all := rows(ix, ix.Places)
	for _, s := range sections {
		// What's merely recent is capped per kind, so one area (code,
		// usually) doesn't crowd out the rest. What's due never is.
		capped := s.name == "Unfinished" || s.name == "This week"
		perKind := map[string]int{}
		for i, p := range ix.Places {
			if shown[p] || p.Offline || p.status() != "open" || !s.in(p) {
				continue
			}
			if capped && perKind[p.Kind] >= 3 {
				continue
			}
			perKind[p.Kind]++
			shown[p] = true
			r := all[i]
			r.Detail = strings.TrimPrefix(s.name+" · "+r.Detail, " · ")
			out = append(out, BoardRow{Row: r, Section: s.name})
		}
	}
	// On your mind: one quiet place a day, not touched in the last three
	// days, so an old conversation comes back before it's forgotten.
	var quiet []int
	for i, p := range ix.Places {
		if !shown[p] && !p.Offline && p.status() == "open" && p.kind != nil && p.kind.Quiet &&
			(p.Last == nil || now.Sub(*p.Last) > 3*24*time.Hour) {
			quiet = append(quiet, i)
		}
	}
	if len(quiet) > 0 {
		i := quiet[int(now.Unix()/86400)%len(quiet)]
		r := all[i]
		r.Detail = strings.TrimPrefix("On your mind · "+r.Detail, " · ")
		out = append(out, BoardRow{Row: r, Section: "On your mind"})
	}
	return out
}

// ---- Tidy Up -------------------------------------------------------------

type Fix struct {
	ID    string `json:"id"` // park, close, open, updated, ignore
	Title string `json:"title"`
}

type Finding struct {
	Check string `json:"check"`
	Key   string `json:"key"`
	Name  string `json:"name"`
	Text  string `json:"text"`
	Fixes []Fix  `json:"fixes"`
}

var fixTitles = map[string]string{
	"park":    "Park it",
	"close":   "Close it (out of the picker; nothing is deleted)",
	"open":    "Reopen it",
	"updated": "I've just sent an update",
	"done":    "Done (it comes back when it's due again)",
	"ignore":  "Leave it, and don't ask again",
}

func fixes(ids ...string) []Fix {
	out := make([]Fix, len(ids))
	for i, id := range ids {
		out[i] = Fix{ID: id, Title: fixTitles[id]}
	}
	return out
}

// checks are what Tidy Up looks for, most pressing first.
func (ix *Index) checks(reach bool) []Finding {
	var out []Finding
	raise := func(p *Place, check, text string, f []Fix) {
		if !p.ignores(check) {
			out = append(out, Finding{Check: check, Key: p.Key, Name: p.Name, Text: text, Fixes: f})
		}
	}
	for _, p := range ix.Places {
		if p.Offline {
			continue // an old list: nothing to tidy
		}
		open := p.status() == "open"
		if p.Overdue && p.kind != nil && p.kind.every > 0 {
			raise(p, "overdue", "due "+span(ix.now.Sub(*p.Due))+" ago", fixes("done", "park"))
		} else if p.Overdue {
			raise(p, "overdue", fmt.Sprintf("update overdue by %s (Sev %d)", span(ix.now.Sub(*p.Due)), p.Sev),
				fixes("updated", "park"))
		}
		if p.Past {
			raise(p, "past", "that was "+inDays(ix.now, *p.Due), fixes("close", "park", "ignore"))
		}
		if open && p.Last != nil && ix.now.Sub(*p.Last) > ix.cfg.stale && (p.kind == nil || !p.kind.Quiet) &&
			!p.Date && (p.kind == nil || p.kind.every == 0) {
			raise(p, "stale", "nothing for "+span(ix.now.Sub(*p.Last)), fixes("park", "close", "ignore"))
		}
		if reach && open && p.kind != nil && p.owner == nil && len(p.kind.Track) > 0 {
			if _, skipped := ix.tracks(p); len(skipped) > 0 {
				raise(p, "unreachable", "can't reach "+strings.Join(skipped, ", "), fixes("ignore"))
			}
		}
	}
	order := map[string]int{"overdue": 0, "past": 1, "unreachable": 2, "stale": 3}
	sort.SliceStable(out, func(i, j int) bool { return order[out[i].Check] < order[out[j].Check] })
	return out
}

func ago(d time.Duration) string {
	if d < time.Minute {
		return "just now"
	}
	return span(d) + " ago"
}

// span is a duration in words: "3h", "5d", "2mo".
func span(d time.Duration) string {
	switch {
	case d < time.Hour:
		return fmt.Sprintf("%dm", int(d.Minutes()))
	case d < 48*time.Hour:
		return fmt.Sprintf("%dh", int(d.Hours()))
	case d < 60*24*time.Hour:
		return fmt.Sprintf("%dd", int(d.Hours()/24))
	case d < 365*24*time.Hour:
		return fmt.Sprintf("%dmo", int(d.Hours()/24/30))
	}
	return fmt.Sprintf("%dy", int(d.Hours()/24/365))
}
