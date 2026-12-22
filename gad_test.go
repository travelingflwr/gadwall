package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// world is a fake machine: a home with folders, and a fake atuin that lists
// the agent threads written with w.threads.
type world struct {
	t    *testing.T
	home string
	fake string
}

func newWorld(t *testing.T) *world {
	if runtime.GOOS == "windows" {
		t.Skip("the fake tools are shell scripts")
	}
	w := &world{t: t, home: t.TempDir(), fake: t.TempDir()}
	t.Setenv("HOME", w.home)
	t.Setenv("GAD_CONFIG_DIR", filepath.Join(w.home, ".config", "gadwall"))
	t.Setenv("GAD_STATE_DIR", filepath.Join(w.home, ".local", "state", "gadwall"))
	w.script("atuin", `[ "$1 $2" = "threads list" ] && cat "`+w.fake+`/threads.ndjson" 2>/dev/null`)
	t.Setenv("GAD_ATUIN", filepath.Join(w.fake, "atuin"))
	return w
}

func (w *world) script(name, body string) {
	p := filepath.Join(w.fake, name)
	if err := os.WriteFile(p, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
		w.t.Fatal(err)
	}
}

// thread is one agent conversation as Atuin lists it: its folder, its title
// and how long ago it was last active.
type thread struct {
	cwd, title string
	ago        time.Duration
}

func (w *world) threads(ts ...thread) {
	var lines []string
	for i, t := range ts {
		b, _ := json.Marshal(map[string]any{"harness": "claude-code", "session_id": fmt.Sprintf("s%d", i),
			"cwd": t.cwd, "title": t.title, "updated_at": time.Now().Add(-t.ago)})
		lines = append(lines, string(b))
	}
	os.WriteFile(filepath.Join(w.fake, "threads.ndjson"), []byte(strings.Join(lines, "\n")+"\n"), 0o644)
}

func (w *world) dir(rel string, git bool) string {
	p := filepath.Join(w.home, rel)
	os.MkdirAll(p, 0o755)
	if git {
		os.MkdirAll(filepath.Join(p, ".git"), 0o755)
	}
	return p
}

func (w *world) config(toml string) {
	os.MkdirAll(filepath.Join(w.home, ".config", "gadwall"), 0o755)
	os.WriteFile(filepath.Join(w.home, ".config", "gadwall", "config.toml"), []byte(toml), 0o644)
}

func (w *world) index() (*env, *Index) {
	e, err := setup()
	if err != nil {
		w.t.Fatal(err)
	}
	return e, e.index(false)
}

func names(ps []*Place) string {
	var n []string
	for _, p := range ps {
		n = append(n, p.Name)
	}
	return strings.Join(n, ",")
}

// ---------------------------------------------------------------------------

func TestDefaultsToOneProjectKind(t *testing.T) {
	newWorld(t)
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Found || len(cfg.Kinds) != 1 || cfg.Kinds[0].Name != "project" || cfg.Kinds[0].Plural != "projects" {
		t.Fatalf("defaults: %+v", cfg.Kinds[0])
	}
}

func TestConfigKinds(t *testing.T) {
	w := newWorld(t)
	w.config(`
stale_after = "2w"
[[kind]]
name = "case"
roots = ["~/Cases"]
match = '^\d{6,}'
cadence = { 1 = "24h", 3 = "5d" }
[[kind]]
name = "engagement"
plural = "engagements"
host = "wsl:Ubuntu"
roots = ["~/eng"]
`)
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	c := cfg.kind("cases")
	if c == nil || c.Detect != "any" || c.cadence[3] != 5*24*time.Hour {
		t.Fatalf("case kind: %+v", c)
	}
	if got := c.severities(); len(got) != 2 || got[0] != 1 {
		t.Fatalf("severities %v", got)
	}
	if cfg.kind("engagement").host.ID() != "wsl:Ubuntu" || cfg.stale != 14*24*time.Hour {
		t.Fatal("host or stale_after")
	}
	w.config("[[kind]]\nname = \"x\"\nhost = \"vm\"\n")
	if _, err := loadConfig(); err == nil {
		t.Fatal("a bad host is refused")
	}
}

func TestDurationsAndAgo(t *testing.T) {
	for in, want := range map[string]time.Duration{"5d": 120 * time.Hour, "2w": 336 * time.Hour, "90m": 90 * time.Minute} {
		if got, err := parseDuration(in); err != nil || got != want {
			t.Errorf("%s: %v %v", in, got, err)
		}
	}
	if span(3*time.Hour) != "3h" || span(5*24*time.Hour) != "5d" || ago(time.Second) != "just now" {
		t.Error("span and ago")
	}
}

func TestWSLHost(t *testing.T) {
	var calls [][]string
	h := &wslHost{distro: "Ubuntu", run: func(_ time.Duration, argv ...string) (string, error) {
		calls = append(calls, argv)
		if strings.Contains(strings.Join(argv, " "), `printf %s "$HOME"`) {
			return "/home/amy", nil
		}
		return "1\tapp\n0\tnotes\n", nil
	}}
	if got := h.Expand("~/Cases"); got != "/home/amy/Cases" {
		t.Fatalf("expand: %s", got)
	}
	folders, _ := h.Folders("/home/amy/Cases")
	if len(folders) != 2 || folders[0].Path != "/home/amy/Cases/app" || !folders[0].Git || folders[1].Git {
		t.Fatalf("folders: %+v", folders)
	}
	last := calls[len(calls)-1]
	if last[0] != "wsl.exe" || last[1] != "-d" || last[2] != "Ubuntu" || last[len(last)-1] != "/home/amy/Cases" {
		t.Fatalf("folders argv: %q", last)
	}
	// A program runs with its arguments as arguments, never in the script.
	argv := h.argv("t3", "project", "add", "/home/amy/it's here")
	if strings.Join(argv[:8], " ") != `wsl.exe -d Ubuntu -- bash -lc exec "$@" gad` || argv[len(argv)-1] != "/home/amy/it's here" {
		t.Fatalf("run argv: %q", argv)
	}
	if got := h.Display("/home/amy/Cases/app"); got != `\\wsl.localhost\Ubuntu\home\amy\Cases\app` {
		t.Fatalf("display: %s", got)
	}
}

// A place's last activity is its newest agent thread, in it or in a folder
// inside it, or its last commit; with nothing to say, the thread's title
// says what it is.
func TestActivityComesFromAgentThreads(t *testing.T) {
	w := newWorld(t)
	a := w.dir("Projects/a", true)
	w.dir("Projects/a/sub", false)
	w.dir("Projects/b", true)
	told := w.dir("Projects/told", true)
	os.WriteFile(filepath.Join(told, "README.md"), []byte("Has a README.\n"), 0o644)
	w.threads(
		thread{a, "Older one", 48 * time.Hour},
		thread{filepath.Join(a, "sub"), "Jeep Repair Planning", time.Hour},
		thread{told, "Not shown", 3 * time.Hour},
		thread{"/elsewhere", "Not a place", time.Minute})
	e, _ := w.index()
	ix := e.index(true)
	if got := names(ix.Places); got != "a,told,b" {
		t.Fatalf("latest activity first: %s", got)
	}
	pa, _ := ix.one("a")
	if pa.Thread != "Jeep Repair Planning" || pa.Last == nil || ix.now.Sub(*pa.Last) > 2*time.Hour {
		t.Fatalf("a: %q %v", pa.Thread, pa.Last)
	}
	if whatItIs(pa) != "Last thread: Jeep Repair Planning" {
		t.Fatalf("what a is: %q", whatItIs(pa))
	}
	pt, _ := ix.one("told")
	if whatItIs(pt) != "Has a README." {
		t.Fatal("a README line wins over a thread's title")
	}
	if pb, _ := ix.one("b"); pb.Last != nil {
		t.Fatal("b has no thread and no commit")
	}
}

func TestResolveGivesTheAgentTrackedFolders(t *testing.T) {
	w := newWorld(t)
	share := w.dir("share", false)
	w.dir("share/123456", false)
	w.dir("share/777777", false)
	c := w.dir("Cases/123456_acme", false)
	os.WriteFile(filepath.Join(c, "RELATED"), []byte("# related\n777777\n888888\n"), 0o644)
	w.config(`[[kind]]
name = "case"
roots = ["~/Cases"]
match = '^\d{6}'
track = ["` + share + `/{number}"]
related = "RELATED"
`)
	e, ix := w.index()
	p, err := ix.one("123456_acme")
	if err != nil {
		t.Fatal(err)
	}
	r, err := ix.resolve(p)
	if err != nil {
		t.Fatal(err)
	}
	if r.Path != c || r.Host != "local" {
		t.Fatalf("resolved: %+v", r)
	}
	if strings.Join(r.Dirs, " ") != share+"/123456 "+share+"/777777" || len(r.Skipped) != 1 || !strings.HasSuffix(r.Skipped[0], "888888") {
		t.Fatalf("tracks: %v skipped %v", r.Dirs, r.Skipped)
	}
	// Starting a thread in a closed place reopens it.
	e.store.meta(p.Key).Status = "closed"
	p.Status = "closed"
	if _, err := ix.resolve(p); err != nil || e.store.meta(p.Key).Status != "" {
		t.Fatalf("reopened: %v", err)
	}
}

func TestCreateFromTemplateAndDue(t *testing.T) {
	w := newWorld(t)
	tpl := w.dir("Cases/.template", false)
	os.WriteFile(filepath.Join(tpl, "CLAUDE.md"), []byte("# Case\n"), 0o644)
	w.config(`[[kind]]
name = "case"
roots = ["~/Cases"]
match = '^\d{6}'
create = true
template = "~/Cases/.template"
cadence = { 1 = "24h", 2 = "48h" }
`)
	e, ix := w.index()
	k := e.cfg.kind("case")
	if _, err := ix.create(k, "notacase", 1); err == nil {
		t.Fatal("a name that doesn't match is refused")
	}
	if _, err := ix.create(k, "123456", 9); err == nil {
		t.Fatal("a severity the cadence doesn't name is refused")
	}
	r, err := ix.create(k, "123456", 2)
	if err != nil || r.Path != filepath.Join(w.home, "Cases/123456") {
		t.Fatalf("%+v %v", r, err)
	}
	if _, err := os.Stat(filepath.Join(w.home, "Cases/123456/CLAUDE.md")); err != nil {
		t.Fatal("the template is copied")
	}
	if _, err := ix.create(k, "123456", 2); err == nil {
		t.Fatal("an existing folder is refused")
	}
	e.store.save()

	// Two days later, a Sev 2 case is due; a bit later, overdue.
	e, ix = w.index()
	p, _ := ix.one("123456")
	if p.Due == nil || p.Overdue || p.Due.Sub(*p.Created) != 48*time.Hour {
		t.Fatalf("due: %v overdue %v", p.Due, p.Overdue)
	}
	ix.now = ix.now.Add(49 * time.Hour)
	ix.due(p)
	if !p.Overdue {
		t.Fatal("overdue after 49h")
	}
	if f := ix.checks(false); len(f) == 0 || f[0].Check != "overdue" {
		t.Fatalf("overdue comes first: %+v", f)
	}
}

func TestChecks(t *testing.T) {
	w := newWorld(t)
	a := w.dir("Projects/a", true)
	b := w.dir("Projects/b", true)
	w.dir("Projects/fresh", true)
	w.threads(thread{a, "old", 200 * 24 * time.Hour}, thread{b, "old too", 100 * 24 * time.Hour})
	e, ix := w.index()
	got := map[string]string{}
	for _, f := range ix.checks(false) {
		got[f.Check+":"+f.Name] = f.Text
	}
	if len(got) != 2 || got["stale:a"] == "" || got["stale:b"] == "" {
		t.Fatalf("stale a and b, nothing about fresh: %v", got)
	}
	// ignore keeps a check quiet.
	p, _ := ix.one("b")
	e.store.meta(p.Key).Ignore = []string{"stale"}
	e.store.save()
	_, ix = w.index()
	for _, f := range ix.checks(false) {
		if f.Name == "b" {
			t.Fatal("ignored check came back")
		}
	}
}

func TestReadmeLine(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "README.md"), []byte("# Title\n\n[![badge](x)](y)\n<p>html</p>\n\nA **terminal** [control room](z) for cases.\n"), 0o644)
	if got := readmeLine(localHost{}, dir); got != "A terminal control room for cases." {
		t.Fatalf("%q", got)
	}
	if got := clip(strings.Repeat("word ", 40), 20); len([]rune(got)) > 21 || !strings.HasSuffix(got, "…") {
		t.Fatalf("clip: %q", got)
	}
}

func TestArgs(t *testing.T) {
	a := parseArgs([]string{"x", "--kind", "case", "--json", "y", "--sev=2"}, "json")
	if strings.Join(a.pos, ",") != "x,y" || a.flags["kind"] != "case" || !a.has("json") || a.flags["sev"] != "2" {
		t.Fatalf("%+v", a)
	}
}

func TestMkdir(t *testing.T) {
	w := newWorld(t)
	parent := w.dir("Projects", false)
	e, _ := w.index()
	if err := mkdirCmd(e, parseArgs([]string{"--git", parent, "fresh idea"}, "git")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(parent, "fresh idea", ".git")); err != nil {
		t.Fatal("--git makes a repository")
	}
	if err := mkdirCmd(e, parseArgs([]string{parent, "fresh idea"})); err == nil {
		t.Fatal("an existing folder is refused")
	}
	for _, bad := range []string{".hidden", "a/b", "..", " "} {
		if err := mkdirCmd(e, parseArgs([]string{parent, bad})); err == nil {
			t.Errorf("%q is refused", bad)
		}
	}
	if err := mkdirCmd(e, parseArgs([]string{parent, "plain"})); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(parent, "plain", ".git")); err == nil {
		t.Fatal("without --git, a plain folder")
	}
}

// Close takes a place out of the picker and never touches its folder.
func TestCloseNeverDeletes(t *testing.T) {
	w := newWorld(t)
	dir := w.dir("Projects/busy", true)
	os.WriteFile(filepath.Join(dir, "keep.txt"), []byte("x"), 0o644)
	w.threads(thread{dir, "old", 200 * 24 * time.Hour})
	e, ix := w.index()
	p, _ := ix.one("busy")
	if msg, err := ix.close(p); err != nil || !strings.Contains(msg, "untouched") {
		t.Fatalf("%q %v", msg, err)
	}
	if _, err := os.Stat(filepath.Join(dir, "keep.txt")); err != nil {
		t.Fatal("the folder is untouched")
	}
	e.store.save()
	_, ix = w.index()
	p, _ = ix.one("busy")
	if p.status() != "closed" || len(filterPlaces(ix, "", false)) != 0 {
		t.Fatal("closed, out of the picker")
	}
	for _, f := range ix.checks(false) {
		if f.Name == "busy" {
			t.Fatalf("a closed place isn't nagged about: %+v", f)
		}
	}
}

func TestAgentCommand(t *testing.T) {
	got, err := agentCommand("claude", []string{"/mnt/t/it's here"})
	if err != nil || got != `claude --add-dir '/mnt/t/it'\''s here'` {
		t.Fatalf("%s %v", got, err)
	}
	if got, _ := agentCommand("opencode", []string{"/x"}); got != "opencode" {
		t.Fatalf("an agent without --add-dir: %s", got)
	}
	if _, err := agentCommand("t3", nil); err == nil {
		t.Fatal("an unknown agent is refused")
	}
}

func TestGitOnlyForARepositorysTopFolder(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	top := t.TempDir()
	if out, err := exec.Command("git", "init", "-q", top).CombinedOutput(); err != nil {
		t.Fatal(string(out))
	}
	inner := filepath.Join(top, "cases", "123")
	os.MkdirAll(inner, 0o755)
	if g := gitInfo(localHost{}, top); g == nil {
		t.Fatal("the top folder has git state")
	}
	if g := gitInfo(localHost{}, inner); g != nil {
		t.Fatalf("a folder inside it doesn't: %+v", g)
	}
	if g := gitInfo(localHost{}, t.TempDir()); g != nil {
		t.Fatal("nor a folder outside any repository")
	}
}

// ---- other machines ------------------------------------------------------

// farbox is a stand-in for another machine's gad over ssh: export prints
// its places; anything else is logged and answered from replies.
type farbox struct {
	calls   [][]string
	down    bool
	replies map[string]string
}

func (f *farbox) install(t *testing.T) {
	old := sshRun
	t.Cleanup(func() { sshRun = old })
	sshRun = func(m *Machine, _ time.Duration, args ...string) (string, error) {
		f.calls = append(f.calls, args)
		if f.down {
			return "", errors.New("ssh: connect to host farbox: Operation timed out")
		}
		if args[0] == "export" {
			return `{"machine":"farbox","home":"/home/u","version":"0.1.0",
			 "kinds":[{"name":"case","plural":"cases","host":"local","create":true,"worktrees":false,"severities":[1,2]}],
			 "places":[
			  {"key":"/home/u/Cases/123","name":"123","kind":"case","host":"local","path":"/home/u/Cases/123","display":"~/Cases/123","exists":true,"note":"remote note","sev":2},
			  {"key":"/home/u/Cases/456","name":"456","kind":"case","host":"local","path":"/home/u/Cases/456","display":"~/Cases/456","exists":true}]}`, nil
		}
		return f.replies[args[0]], nil
	}
}

func farWorld(t *testing.T) (*world, *farbox) {
	w := newWorld(t)
	w.config("[[machine]]\nname = \"farbox\"\n")
	f := &farbox{replies: map[string]string{}}
	f.install(t)
	return w, f
}

func TestOtherMachinesPlaces(t *testing.T) {
	_, f := farWorld(t)
	e, ix := (&world{}).indexWith(t)
	p, err := ix.one("m:farbox:/home/u/Cases/123")
	if err != nil {
		t.Fatal(err)
	}
	if p.Owner != "farbox" || p.Machine != "farbox" || p.Note != "remote note" {
		t.Fatalf("%+v", p)
	}
	if len(e.store.Places) != 0 {
		t.Fatal("nothing about farbox's places is kept here")
	}
	if got := f.calls[0]; strings.Join(got, " ") != "export --local" {
		t.Fatalf("one call, and farbox doesn't ask further: %q", got)
	}
	// Its kinds come from the last list, without ssh, for Rex's startup.
	f.calls = nil
	if err := run([]string{"kinds", "--json"}); err != nil || len(f.calls) != 0 {
		t.Fatalf("kinds asked over ssh: %v %v", f.calls, err)
	}
}

// indexWith builds the index with the environment newWorld set.
func (*world) indexWith(t *testing.T) (*env, *Index) {
	e, err := setup()
	if err != nil {
		t.Fatal(err)
	}
	return e, e.index(false)
}

func TestChangesGoToTheMachineThatOwnsThePlace(t *testing.T) {
	_, f := farWorld(t)
	if err := run([]string{"note", "m:farbox:/home/u/Cases/123", "it's", "the", "VPN"}); err != nil {
		t.Fatal(err)
	}
	last := f.calls[len(f.calls)-1]
	if strings.Join(last, "|") != "note|--local|/home/u/Cases/123|--|it's|the|VPN" {
		t.Fatalf("forwarded: %q", last)
	}
	e, _ := setup()
	if len(e.store.Places) != 0 {
		t.Fatal("the note isn't kept here")
	}
	// Where a thread works is resolved there, and comes back with its key here.
	f.replies["resolve"] = `{"key":"/home/u/Cases/456","name":"456","path":"/home/u/Cases/456"}`
	_, ix := (&world{}).indexWith(t)
	p, _ := ix.one("m:farbox:/home/u/Cases/456")
	r, err := ix.resolve(p)
	if err != nil || r.Key != "m:farbox:/home/u/Cases/456" || r.Machine != "farbox" || r.Path != "/home/u/Cases/456" {
		t.Fatalf("%+v %v", r, err)
	}
	if last := f.calls[len(f.calls)-1]; strings.Join(last, " ") != "resolve --local /home/u/Cases/456" {
		t.Fatalf("resolved there: %q", last)
	}
}

func TestAMachineThatCantBeReachedShowsItsLastList(t *testing.T) {
	_, f := farWorld(t)
	_, ix := (&world{}).indexWith(t) // reachable once: the list is kept
	if len(ix.MachineErrs) != 0 {
		t.Fatal(ix.MachineErrs)
	}
	f.down = true
	_, ix = (&world{}).indexWith(t)
	p, err := ix.one("m:farbox:/home/u/Cases/123")
	if err != nil || !p.Offline || ix.MachineErrs["farbox"] == nil {
		t.Fatalf("offline copy: %+v %v", p, err)
	}
	for _, c := range ix.checks(false) {
		if c.Key == p.Key {
			t.Fatal("no fixes offered for an old list")
		}
	}
	if err := run([]string{"park", p.Key}); err == nil || !strings.Contains(err.Error(), "offline") {
		t.Fatalf("a change while it's offline: %v", err)
	}
}

func TestRemoteCommandQuoting(t *testing.T) {
	m := &Machine{Name: "x"}
	if got := m.command("note", "k", "it's $HOME `x`"); got != `"$HOME"/'.local/bin/gad' 'note' 'k' 'it'\''s $HOME `+"`x`"+`'` {
		t.Fatalf("%s", got)
	}
	m.Gad = "/opt/gad"
	if got := m.command("ls"); got != `'/opt/gad' 'ls'` {
		t.Fatalf("%s", got)
	}
	ex := &Export{Home: "/home/u"}
	if ex.expand("~/Cases/1") != "/home/u/Cases/1" || ex.expand("/srv/x") != "/srv/x" {
		t.Fatal("expand")
	}
}

func TestBoard(t *testing.T) {
	w := newWorld(t)
	dirs := map[string]string{}
	for _, n := range []string{"busy", "recent", "old", "parked"} {
		dirs[n] = w.dir("Projects/"+n, true)
	}
	w.threads(thread{dirs["busy"], "b", 21 * 24 * time.Hour}, thread{dirs["recent"], "r", 48 * time.Hour},
		thread{dirs["old"], "o", 90 * 24 * time.Hour}, thread{dirs["parked"], "p", time.Hour})
	e, ix := w.index()
	p, _ := ix.one("parked")
	e.store.meta(p.Key).Status = "parked"
	e.store.save()
	_, ix = w.index()
	b, _ := ix.one("busy")
	b.Git = &GitInfo{Branch: "main", Dirty: 2}
	r, _ := ix.one("recent")
	r.Git = &GitInfo{Branch: "main", Dirty: 1} // recent and unfinished
	o, _ := ix.one("old")
	o.Git = &GitInfo{Branch: "main", Dirty: 9} // uncommitted for months: forgotten, not today's
	soon := ix.now.Add(3 * time.Hour)
	o.Due = &soon
	got := board(ix, ix.now)
	var line []string
	for _, r := range got {
		line = append(line, r.Section+":"+r.Title)
	}
	if strings.Join(line, ",") != "Due soon:old,Unfinished:recent,Unfinished:busy" {
		t.Fatalf("board: %v", line)
	}
	if !strings.HasPrefix(got[2].Detail, "Unfinished · main ±2") {
		t.Fatalf("detail: %q", got[2].Detail)
	}
}

func TestMoveMapsHomeAndQuotes(t *testing.T) {
	if got := onThere("/Users/amyde/Projects/it's"); got != `"$HOME"/'Projects/it'\''s'` {
		t.Fatalf("onThere: %s", got)
	}
	if onThere("/home/u") != `"$HOME"` || onThere("/srv/x") != `'/srv/x'` {
		t.Fatal("onThere: home alone, and a folder outside home")
	}
	got := resumeLine("abc", "/Users/a/Projects/x/sub", "/Users/a/Projects/x", "git@github.com:a/x.git")
	want := `{ [ -d "$HOME"/'Projects/x' ] || git clone 'git@github.com:a/x.git' "$HOME"/'Projects/x'; } && ` +
		`mkdir -p "$HOME"/'Projects/x/sub' && cd "$HOME"/'Projects/x/sub' && atuin resume 'abc'`
	if got != want {
		t.Fatalf("resume line:\n%s\n%s", got, want)
	}
	if got := resumeLine("abc", "/tmp/y", "", ""); got != `mkdir -p '/tmp/y' && cd '/tmp/y' && atuin resume 'abc'` {
		t.Fatalf("no repository: %s", got)
	}
	if !sameHost("", localMachineName()) || sameHost("", "mallard") {
		t.Fatal("sameHost")
	}
}

func TestTidyThreads(t *testing.T) {
	now := time.Now()
	parked := &Place{Name: "old", Path: "/w/old", Host: "local", Meta: Meta{Status: "parked"}}
	open := &Place{Name: "live", Path: "/w/live", Host: "local"}
	ix := &Index{Places: []*Place{parked, open}}
	th := func(machine, host, conv, cwd string, ago time.Duration) *Thread {
		return &Thread{Machine: machine, Host: host, Topic: "T", Conv: conv, Cwd: cwd, Updated: now.Add(-ago)}
	}
	a, b := th("Nova", "", "c1", "/w/live", time.Hour), th("Mallard", "Mallard", "c1", "/home/u/live", time.Hour)
	inParked, quiet, fresh := th("Nova", "", "c2", "/w/old/sub", time.Hour), th("Nova", "", "c3", "/w/live", 30*24*time.Hour), th("Nova", "", "c4", "/w/live", time.Hour)
	got := tidyThreads(ix, []*Thread{fresh, a, quiet, b, inParked}, 14*24*time.Hour, now)
	var checks []string
	for _, f := range got {
		checks = append(checks, f.Check+":"+f.Thread.Conv)
	}
	if want := "twin:c1 twin:c1 parked:c2 quiet:c3"; strings.Join(checks, " ") != want {
		t.Fatalf("got %v, want %s", checks, want)
	}
}

func TestErrTextKeepsTheReason(t *testing.T) {
	got := errText("Error: host Eider could not be reached:\n  probing https://eider:7297: dial tcp 10.0.0.5:7297: connect: connection refused\n")
	if got != "host Eider could not be reached: connection refused" {
		t.Fatal(got)
	}
	if errText("plain failure\nmore") != "plain failure" {
		t.Fatal("one line stays one line")
	}
}

func TestConversationsAndOnYourMind(t *testing.T) {
	now := time.Now()
	all := map[string]atuinThread{
		"a": {SessionID: "a", Cwd: "/life/Dreaming/ai-and-work", Title: "older", Updated: now.Add(-48 * time.Hour)},
		"b": {SessionID: "b", Cwd: "/life/Dreaming/ai-and-work/notes", Title: "newer", Updated: now.Add(-time.Hour)},
		"c": {SessionID: "c", Cwd: "/life/Dreaming/ai-and-workshop", Title: "elsewhere", Updated: now},
	}
	cs := conversationsIn("/life/Dreaming/ai-and-work", all)
	if len(cs) != 2 || cs[0].ID != "b" || cs[1].ID != "a" {
		t.Fatalf("conversations: %+v", cs)
	}
	quiet := &Kind{Name: "dream", Quiet: true}
	old := now.Add(-200 * 24 * time.Hour)
	p := &Place{Key: "d", Name: "ai-and-work", Host: "local", Path: "/x", Last: &old, kind: quiet}
	ix := &Index{cfg: &Config{stale: 90 * 24 * time.Hour}, now: now, Places: []*Place{p}}
	if f := ix.checks(false); len(f) != 0 {
		t.Fatalf("a quiet place nagged: %+v", f)
	}
	b := board(ix, now)
	if len(b) != 1 || b[0].Section != "On your mind" {
		t.Fatalf("board: %+v", b)
	}
}

func TestDatedAndRepeating(t *testing.T) {
	now := time.Date(2027, 6, 1, 12, 0, 0, 0, time.Local)
	ev := &Kind{Name: "event", Dated: true, lead: []time.Duration{30 * 24 * time.Hour, 7 * 24 * time.Hour}}
	ch := &Kind{Name: "chore", every: 90 * 24 * time.Hour}
	soon := &Place{Key: "a", Name: "2027-06-14 Anniversary", Host: "local", Exists: true, kind: ev}
	far := &Place{Key: "b", Name: "2027-12-25 Christmas", Host: "local", Exists: true, kind: ev}
	gone := &Place{Key: "c", Name: "2027-05-01 Trip", Host: "local", Exists: true, kind: ev}
	done := now.Add(-100 * 24 * time.Hour)
	filter := &Place{Key: "d", Name: "furnace filter", Host: "local", Exists: true, kind: ch}
	filter.LastUpdate = &done
	fresh := &Place{Key: "e", Name: "gutters", Host: "local", Exists: true, kind: ch}
	ix := &Index{cfg: &Config{Kinds: []*Kind{ev, ch}, stale: 90 * 24 * time.Hour}, now: now, Places: []*Place{soon, far, gone, filter, fresh}}
	for _, p := range ix.Places {
		ix.due(p)
	}
	if !soon.Date || soon.Past || !gone.Past || !filter.Overdue || fresh.Overdue || fresh.Due == nil {
		t.Fatalf("due: soon %+v gone %+v filter %+v fresh %+v", soon, gone, filter, fresh)
	}
	if got := inDays(now, *soon.Due); got != "in 13 days" {
		t.Fatal(got)
	}
	var sections []string
	for _, r := range board(ix, now) {
		sections = append(sections, r.Section+":"+r.Title)
	}
	want := "Overdue:furnace filter Due soon:gutters Coming up:2027-06-14 Anniversary"
	if strings.Join(sections, " ") != want {
		t.Fatalf("board: %v", sections)
	}
	var checks []string
	for _, f := range ix.checks(false) {
		checks = append(checks, f.Check+":"+f.Name+":"+f.Fixes[0].ID)
	}
	if strings.Join(checks, " ") != "overdue:furnace filter:done past:2027-05-01 Trip:close" {
		t.Fatalf("checks: %v", checks)
	}
}

func TestLifeSetsUpAreas(t *testing.T) {
	w := newWorld(t)
	_ = w
	if err := lifeCmd(nil); err != nil {
		t.Fatal(err)
	}
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, k := range cfg.Kinds {
		names = append(names, k.Name)
	}
	if strings.Join(names, " ") != "project creative cabin trip chore event dream" {
		t.Fatalf("kinds: %v", names)
	}
	if _, err := os.Stat(filepath.Join(homeDir(), "Life", "Dreaming", ".template", "AGENTS.md")); err != nil {
		t.Fatal(err)
	}
	if err := lifeCmd(nil); err != nil { // again: nothing changes
		t.Fatal(err)
	}
	if cfg2, _ := loadConfig(); len(cfg2.Kinds) != 7 {
		t.Fatalf("ran twice: %d kinds", len(cfg2.Kinds))
	}
}

func TestPlistEscapesAndKeepsPath(t *testing.T) {
	p := plistText("/Users/a b/gad", "127.0.0.1:7357", "/opt/homebrew/bin:/usr/bin", "/tmp/s&e.log")
	for _, want := range []string{"<string>/Users/a b/gad</string>", "/opt/homebrew/bin:/usr/bin", "s&amp;e.log", "<key>KeepAlive</key><true/>"} {
		if !strings.Contains(p, want) {
			t.Errorf("plist lacks %q", want)
		}
	}
}

func TestSurfaceBits(t *testing.T) {
	if icao("phx") != "KPHX" || icao("EGLL") != "EGLL" {
		t.Error("icao")
	}
	sixty := 60
	f := weatherFlags(nwsPeriod{Name: "Tonight", Temperature: 22, Unit: "F", WindSpeed: "15 to 30 mph", Precip: struct {
		Value *int `json:"value"`
	}{&sixty}})
	if len(f) != 3 || !strings.HasPrefix(f[0], "Freezing tonight: 22") || !strings.Contains(f[2], "30 mph") {
		t.Errorf("flags %q", f)
	}
	raw := tafBreak.ReplaceAllString("TAF KPHX 041742Z 0418/0524 16005KT P6SM FM042000 19007KT TEMPO 0420/0424 VCSH", "\n  $1")
	if strings.Count(raw, "\n") != 2 {
		t.Errorf("taf %q", raw)
	}
}

func TestSurfaceHidesAndReacts(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("GAD_STATE_DIR", dir)
	t.Setenv("GAD_CONFIG_DIR", dir)
	cfg := &Config{Surface: SurfaceConfig{Airports: []string{"PHX"}}}
	sf := newSurfacer(cfg)
	sf.f.Sources["metar"].Cards = []Card{{ID: "metar:KPHX", Title: "KPHX now", Topic: "Aviation"}}
	if err := sf.react("metar:KPHX", "not"); err != nil {
		t.Fatal(err)
	}
	v := sf.view()
	if len(v.Handled) != 1 || len(v.Sources[0].Cards) != 0 || v.Handled[0].Verdict != "not" {
		t.Errorf("view %+v", v)
	}
	// A worse flight category brings it back; undo does too.
	sf.f.Sources["metar"].Cards[0].Tag = "IFR"
	if v := sf.view(); len(v.Handled) != 0 {
		t.Error("a new category should bring the card back")
	}
	sf.f.Sources["metar"].Cards[0].Tag = ""
	if err := sf.react("metar:KPHX", "clear"); err != nil || len(sf.view().Handled) != 0 {
		t.Error("undo should bring it back")
	}
	now := time.Now()
	h := handled{At: now.Add(-48 * time.Hour), Level: "info"}
	if stillHandled(h, Card{ID: "weather:X", Level: "info"}, now) {
		t.Error("a status card comes back the next day")
	}
	if !stillHandled(h, Card{ID: "rex:a", Picked: true}, now) {
		t.Error("a pick stays handled")
	}
	if kb, err := readKB(SurfaceTopic{Name: "Rex", Key: "rex", Look: "rex"}); err != nil || !strings.Contains(kb, `name="SKILL.md"`) || strings.Index(kb, "SKILL.md") > strings.Index(kb, "about.md") {
		t.Errorf("kb %v", err)
	}
}

func TestSurfaceTopics(t *testing.T) {
	ts := SurfaceConfig{Rex: true, Topics: []SurfaceTopic{{Name: "Post-quantum cryptography"}, {Name: "Sports cars", Every: "1d"}}}.topics()
	if len(ts) != 3 || ts[0].Key != "rex" || ts[1].Key != "post-quantum-cryptography" || ts[1].Look != "web" || ts[1].Every != "12h" || ts[2].Model != "sonnet" {
		t.Errorf("topics %+v", ts)
	}
	if !strings.Contains(kbDefaults(ts[1])["about.md"], "FIPS 203") || !strings.Contains(kbDefaults(ts[2])["SKILL.md"], "Sports cars") {
		t.Error("topic defaults")
	}
}

// The shadow model runs the same prompt; its picks go only to shadow.jsonl,
// and its failing never touches the main run.
func TestSurfaceShadow(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("GAD_STATE_DIR", dir)
	t.Setenv("GAD_CONFIG_DIR", dir)
	fake := filepath.Join(dir, "claude")
	os.WriteFile(fake, []byte(`#!/bin/sh
cat > "$PWD/prompt-$3.txt"
[ "$3" = broken ] && { echo boom >&2; exit 1; }
echo '{"type":"system","subtype":"init"}'
echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"see https://example.com/'$3'"}]}}'
echo '{"type":"result","is_error":false,"total_cost_usd":0.05,"structured_output":{"cards":[{"key":"k-'$3'","title":"T","body":"B","why":"W","link":"https://example.com/'$3'","level":"notice"}],"note":"looked '$3'"}}'
`), 0o755)
	old := claudeBin
	claudeBin = fake
	defer func() { claudeBin = old }()

	if k := pickKey("rex", "rex:rex:ios/1.0.1"); k != "ios/1.0.1" {
		t.Errorf("pickKey %q", k)
	}
	cfg := &Config{Surface: SurfaceConfig{Rex: true, ShadowModel: "haiku",
		Topics: []SurfaceTopic{{Name: "Sports cars"}}}}
	ts := cfg.Surface.topics()
	if ts[0].ShadowModel != "haiku" || ts[1].ShadowModel != "" {
		t.Fatalf("only Rex should be shadowed: %+v", ts)
	}
	sf := newSurfacer(cfg)
	topic := ts[1]
	topic.ShadowModel = "haiku"
	waitShadow := func(n int) []shadowPair {
		var pairs []shadowPair
		for i := 0; i < 100; i++ {
			b, _ := os.ReadFile(filepath.Join(surfaceDir(), "shadow.jsonl"))
			pairs = nil
			for _, l := range strings.Split(strings.TrimSpace(string(b)), "\n") {
				var p shadowPair
				if json.Unmarshal([]byte(l), &p) == nil {
					pairs = append(pairs, p)
				}
			}
			if len(pairs) >= n {
				return pairs
			}
			time.Sleep(50 * time.Millisecond)
		}
		t.Fatalf("no shadow pair after waiting; have %d", len(pairs))
		return nil
	}
	cards, note, err := picks(context.Background(), sf, topic, &sourceState{})
	if err != nil || len(cards) != 1 || cards[0].ID != "sports-cars:k-sonnet" || note != "looked sonnet" {
		t.Fatalf("main run: %v %q %+v", err, note, cards)
	}
	p := waitShadow(1)[0]
	if p.Main.Model != "sonnet" || p.Shadow.Model != "haiku" || p.Shadow.Cards[0].Key != "k-haiku" ||
		p.Main.CostUSD != 0.05 || p.Shadow.Note != "looked haiku" || len(p.PromptSHA256) != 64 {
		t.Errorf("pair %+v", p)
	}
	a, _ := os.ReadFile(filepath.Join(surfaceDir(), "prompt-sonnet.txt"))
	b, _ := os.ReadFile(filepath.Join(surfaceDir(), "prompt-haiku.txt"))
	if len(a) == 0 || string(a) != string(b) {
		t.Error("the shadow should get the very same prompt")
	}
	var tools map[string][]toolResult
	tb, _ := os.ReadFile(p.ToolsPath)
	if json.Unmarshal(tb, &tools) != nil || len(tools["shadow"]) != 1 ||
		!strings.Contains(string(tools["shadow"][0].Content), "https://example.com/haiku") {
		t.Errorf("tool results %s", tb)
	}
	runs, _ := os.ReadFile(filepath.Join(surfaceDir(), "runs.jsonl"))
	if strings.Count(string(runs), `"shadow":true`) != 1 || strings.Count(string(runs), "\n") != 2 {
		t.Errorf("runs.jsonl %s", runs)
	}

	// A broken shadow is written down as an error; the main run is unaffected.
	topic.ShadowModel = "broken"
	cards, _, err = picks(context.Background(), sf, topic, &sourceState{})
	if err != nil || len(cards) != 1 {
		t.Fatalf("main run with a broken shadow: %v", err)
	}
	if p := waitShadow(2)[1]; p.Shadow.Err == "" || len(p.Main.Cards) != 1 {
		t.Errorf("broken pair %+v", p)
	}
	for _, s := range sf.f.Sources {
		for _, c := range s.Cards {
			if strings.Contains(c.ID, "haiku") {
				t.Error("a shadow card reached the page")
			}
		}
	}
}

func TestPanelRows(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	rows, _, err := panelRows("today", []byte(`[{"id":"/p/tidepool","title":"tidepool","subtitle":"Low tides","detail":"Unfinished · project · main ±3 · 4d ago","section":"Unfinished"}]`), now)
	if err != nil || len(rows) != 1 {
		t.Fatal(rows, err)
	}
	r := rows[0]
	if r.Tag != "project" || r.Word != "main ±3" || r.When != "4d" || r.Tone != "busy" || len(r.Choices) != len(agents) || r.Choices[0].Run[3] != "/p/tidepool" || !r.Choices[0].Show {
		t.Errorf("today: %+v", r)
	}

	rows, warnings, err := panelRows("threads", []byte(`{"warnings":["Eider: timed out"],"threads":[
		{"machine":"Nova","topic":"rex","agent":"codex","title":"One","updated":"2026-12-22T11:55:00Z","window_id":"w1","session_id":"s1","block_id":"b1"},
		{"machine":"Mallard","host":"Mallard","topic":"x","agent":"codex","title":"Two","updated":"2026-12-22T10:00:00Z","block_id":"b2"},
		{"machine":"Nova","topic":"rex","agent":"codex","tab":"tab name","block_id":"b3"}]}`), now)
	if err != nil || len(rows) != 3 || len(warnings) != 1 {
		t.Fatal(rows, warnings, err)
	}
	// A topic's threads stay together, and one with no title shows its tab.
	if rows[0].When != "5m" || rows[1].Title != "tab name" || rows[1].When != "" || rows[2].Thread["host"] != "Mallard" {
		t.Errorf("threads: %+v", rows)
	}

	rows, _, err = panelRows("places", []byte(`[{"key":"/p/a","name":"a","kind":"project","git":{"branch":"main","dirty":2,"ahead":1}},{"key":"/p/b","name":"b","kind":"case","overdue":true,"owner":"mallard"}]`), now)
	if err != nil || len(rows) != 2 || rows[0].Word != "±2 ↑1" || rows[0].Tone != "busy" || rows[1].Tone != "alert" || len(rows[0].Choices) == 0 || len(rows[1].Choices) != 0 {
		t.Errorf("places: %+v %v", rows, err)
	}

	rows, _, err = panelRows("tidy", []byte(`[{"check":"stale","key":"/p/a","name":"a","text":"nothing for 3mo","fixes":[{"id":"park","title":"Park it"},{"id":"ignore","title":"Leave it"}]}]`), now)
	if err != nil || len(rows) != 1 || strings.Join(rows[0].Choices[0].Run, " ") != "park /p/a" || strings.Join(rows[0].Choices[1].Run, " ") != "ignore /p/a stale" {
		t.Errorf("tidy: %+v %v", rows, err)
	}
	// Nothing to show is an empty list, not null: the panel tells it from no snapshot.
	if rows, _, _ = panelRows("tidy", []byte(`[]`), now); rows == nil {
		t.Error("an empty view has null rows")
	}
	if _, _, err = panelRows("nope", nil, now); err == nil {
		t.Error("an unknown view was accepted")
	}
}

func TestPanelKeepsRowsWhenRefreshFails(t *testing.T) {
	t.Setenv("GAD_STATE_DIR", t.TempDir())
	if err := writePanelView("tidy", PanelView{Rows: []PanelRow{{ID: "x"}}}); err != nil {
		t.Fatal(err)
	}
	if err := refreshPanelView(filepath.Join(t.TempDir(), "no-such-gad"), "tidy"); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(panelDir(), "tidy.json"))
	if err != nil {
		t.Fatal(err)
	}
	var v PanelView
	if err := json.Unmarshal(b, &v); err != nil || v.Error == "" || len(v.Rows) != 1 {
		t.Errorf("%+v %v", v, err)
	}
}
