package main

// gad serve: the manager, a page for seeing and changing everything gad
// knows (places, threads and topics, today's board, Tidy Up, the config),
// served on this machine for a browser in a Rex pane.
//
// The page reads through a small JSON API. Every change runs gad itself
// with the same arguments the palette uses, so a change to another
// machine's place still goes to that machine's gad, and nothing here can do
// more than the command line can.
//
// It listens on 127.0.0.1 by default. Each page carries a token that every
// API call must send back, and requests must name this server as their
// host, so another web page open in a browser can't drive it.

import (
	"context"
	"crypto/rand"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/BurntSushi/toml"
)

//go:embed ui/index.html
var managerPage string

//go:embed ui/surface.html
var surfacePage string

const defaultAddr = "127.0.0.1:7357"

type server struct {
	token string
	self  string // this gad binary, which every change runs
	addr  string
	sf    *surfacer
}

// changes are the gad commands the page may run, and how many positional
// arguments each needs at least.
var changes = map[string]int{
	"note": 1, "tag": 1, "park": 1, "open": 1, "close": 1, "sev": 2, "updated": 1, "done": 1, "every": 2, "link": 2, "unlink": 2,
	"ignore": 2, "resolve": 1, "new": 2, "mkdir": 2,
}

// lastShowIn is the store key for the app last chosen under Show in.
const lastShowIn = "ui:app"

func serveCmd(rest []string) error {
	a := parseArgs(rest)
	addr := orDefault(a.flags["addr"], defaultAddr)
	self, err := os.Executable()
	if err != nil {
		return err
	}
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return err
	}
	s := &server{token: hex.EncodeToString(b), self: self, addr: addr}
	if cfg, err := loadConfig(); err == nil {
		s.sf = newSurfacer(cfg)
		go s.sf.loop()
	} else {
		fmt.Println("the Surface is off:", err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/", s.page)
	mux.HandleFunc("/api/", s.api)
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	fmt.Println("gad manager on http://" + addr)
	return (&http.Server{Handler: s.guard(mux), ReadHeaderTimeout: 10 * time.Second}).Serve(ln)
}

// guard refuses requests that don't name this server as their host (a page
// elsewhere pointing a name at 127.0.0.1) and API calls without the token.
func (s *server) guard(next http.Handler) http.Handler {
	_, port, _ := net.SplitHostPort(s.addr)
	ok := map[string]bool{s.addr: true, "localhost:" + port: true, "127.0.0.1:" + port: true}
	if h, err := os.Hostname(); err == nil {
		ok[strings.ToLower(h)+":"+port] = true
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !ok[strings.ToLower(r.Host)] {
			http.Error(w, "not this server", http.StatusForbidden)
			return
		}
		if strings.HasPrefix(r.URL.Path, "/api/") && r.Header.Get("X-Gad-Token") != s.token {
			http.Error(w, "no token", http.StatusForbidden)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func (s *server) page(w http.ResponseWriter, r *http.Request) {
	page := managerPage
	switch r.URL.Path {
	case "/":
	case "/surface":
		page = surfacePage
	default:
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline' https://fonts.googleapis.com; font-src https://fonts.gstatic.com; connect-src 'self'")
	fmt.Fprint(w, strings.Replace(page, "__GAD_TOKEN__", s.token, 1))
}

func reply(w http.ResponseWriter, v any, err error) {
	w.Header().Set("Content-Type", "application/json")
	if err != nil {
		w.WriteHeader(http.StatusBadRequest)
		json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
		return
	}
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	enc.Encode(v)
}

// placeView is a place as the page shows it: everything gad knows, plus the
// palette's one-line facts and its answer to "what is this?".
type placeView struct {
	*Place
	Status string `json:"status"`
	Facts  string `json:"facts"`
	What   string `json:"what"`
	Local  bool   `json:"local"` // a folder on this machine, so a thread can start here
}

func (s *server) api(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/api/")
	if r.Method == http.MethodPost {
		s.post(w, r, path)
		return
	}
	switch path {
	case "surface":
		if s.sf == nil {
			reply(w, nil, fmt.Errorf("the Surface is off: the config didn't load"))
			return
		}
		reply(w, s.sf.view(), nil)
		return
	case "places":
		e, err := setup()
		if err != nil {
			reply(w, nil, err)
			return
		}
		ix := e.index(true)
		out := struct {
			Places   []placeView       `json:"places"`
			Kinds    []KindInfo        `json:"kinds"`
			Machines map[string]string `json:"machines,omitempty"` // the ones that couldn't be reached
		}{Places: []placeView{}, Kinds: e.cfg.kindInfos(), Machines: map[string]string{}}
		for _, p := range filterPlaces(ix, "", true) {
			out.Places = append(out.Places, placeView{Place: p, Status: p.status(), Facts: strings.Join(facts(ix, p), " · "),
				What: whatItIs(p), Local: p.owner == nil && p.Host == "local" && p.Exists})
		}
		for name, err := range ix.MachineErrs {
			out.Machines[name] = firstLine(err.Error())
		}
		reply(w, out, nil)
	case "board":
		e, err := setup()
		if err != nil {
			reply(w, nil, err)
			return
		}
		ix := e.index(true)
		reply(w, board(ix, ix.now), nil)
	case "find":
		out, err := s.run(60*time.Second, append([]string{"find", "--json", "--"}, strings.Fields(r.URL.Query().Get("q"))...)...)
		var v any
		if err == nil {
			err = json.Unmarshal([]byte(out), &v)
		}
		reply(w, v, err)
	case "talks":
		// Every conversation captured in a place's folder.
		out, err := s.run(30*time.Second, "talks", r.URL.Query().Get("place"), "--json")
		var v any
		if err == nil {
			err = json.Unmarshal([]byte(out), &v)
		}
		reply(w, v, err)
	case "check":
		e, err := setup()
		if err != nil {
			reply(w, nil, err)
			return
		}
		f := e.index(true).checks(r.URL.Query().Get("reach") == "1")
		if f == nil {
			f = []Finding{}
		}
		reply(w, f, nil)
	case "threads":
		cfg, err := loadConfig()
		if err != nil {
			reply(w, nil, err)
			return
		}
		threads, warnings := listThreads(threadHosts(cfg))
		if threads == nil {
			threads = []*Thread{}
		}
		reply(w, map[string]any{"threads": threads, "warnings": warnings, "machine": localMachineName()}, nil)
	case "topics":
		rows, err := topicRows("")
		reply(w, rows, err)
	case "agents":
		reply(w, agentRows(), nil)
	case "threadtidy":
		out, err := s.run(60*time.Second, "threads", "tidy", "--json")
		var v any
		if err == nil {
			err = json.Unmarshal([]byte(out), &v)
		}
		reply(w, v, err)
	case "machines":
		cfg, err := loadConfig()
		if err != nil {
			reply(w, nil, err)
			return
		}
		reply(w, machineRows(cfg), nil)
	case "apps":
		// The Rex apps, and the one last chosen under Show in: a Ladybird
		// pane forgets everything, so gad keeps it.
		last := ""
		if st, err := loadStore(); err == nil {
			last = st.Last[lastShowIn]
		}
		reply(w, map[string]any{"apps": rexApps(), "last": last}, nil)
	case "config":
		text, _ := os.ReadFile(configPath())
		if len(text) == 0 {
			text = []byte(exampleConfig)
		}
		reply(w, map[string]string{"path": configPath(), "text": string(text)}, nil)
	case "doctor":
		out, err := s.run(120*time.Second, "doctor")
		reply(w, map[string]any{"text": out, "ok": err == nil}, nil)
	default:
		http.NotFound(w, r)
	}
}

func (s *server) post(w http.ResponseWriter, r *http.Request, path string) {
	var body struct {
		Args    []string `json:"args"`
		Text    string   `json:"text"`
		Session string   `json:"session"`
		Topic   string   `json:"topic"`
		Dir     string   `json:"dir"`
		Agent   string   `json:"agent"`
		Dirs    []string `json:"dirs"`
		Host    string   `json:"host"`
		Window  string   `json:"window"`
		App     string   `json:"app"`
		To      string   `json:"to"`
		Conv    string   `json:"conv"`
		Close   bool     `json:"close"`
		Source  string   `json:"source"`
		ID      string   `json:"id"`
		Verdict string   `json:"verdict"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&body); err != nil {
		reply(w, nil, err)
		return
	}
	if (path == "surfacecheck" || path == "react") && s.sf == nil {
		reply(w, nil, fmt.Errorf("the Surface is off: the config didn't load"))
		return
	}
	switch path {
	case "surfacecheck":
		reply(w, map[string]bool{"ok": true}, s.sf.checkNow(body.Source))
		return
	case "react":
		reply(w, map[string]bool{"ok": true}, s.sf.react(body.ID, body.Verdict))
		return
	case "do":
		// A change, as `gad <command> <args>…`. Its output is JSON for
		// resolve, new and mkdir, a line of text for the rest.
		if len(body.Args) == 0 {
			reply(w, nil, errors.New("no command"))
			return
		}
		need, ok := changes[body.Args[0]]
		if !ok || len(body.Args)-1 < need {
			reply(w, nil, fmt.Errorf("gad %s isn't something the manager runs", body.Args[0]))
			return
		}
		out, err := s.run(120*time.Second, body.Args...)
		var v any
		if json.Unmarshal([]byte(out), &v) != nil {
			v = strings.TrimSpace(out)
		}
		reply(w, map[string]any{"out": v}, err)
	case "thread":
		// New Thread: a tab in the topic's session running the agent in dir,
		// then shown in the app named.
		args := []string{"threads", "new", "--dir", body.Dir, "--agent", orDefault(body.Agent, agents[0].ID)}
		if body.Session != "" {
			args = append(args, "--session", body.Session)
		} else {
			args = append(args, "--topic", body.Topic)
		}
		for _, d := range body.Dirs {
			args = append(args, "--add-dir", d)
		}
		out, err := s.run(30*time.Second, args...)
		if err != nil {
			reply(w, nil, err)
			return
		}
		t := &newThread{}
		if err := json.Unmarshal([]byte(out), t); err != nil {
			reply(w, nil, err)
			return
		}
		if body.App != "" {
			if err := goTo("", body.App, t.SessionID, t.WindowID); err != nil {
				reply(w, map[string]any{"thread": t, "warning": "opened, but couldn't show it: " + err.Error()}, nil)
				return
			}
		}
		reply(w, map[string]any{"thread": t}, nil)
	case "go":
		reply(w, map[string]bool{"ok": true}, goTo(body.Host, body.App, body.Session, body.Window))
	case "app":
		st, err := loadStore()
		if err == nil {
			st.Last[lastShowIn] = body.App
			err = st.save()
		}
		reply(w, map[string]bool{"ok": true}, err)
	case "resume":
		// Continue a conversation: a tab in the topic's session running
		// atuin resume, shown in the app named.
		out, err := s.run(30*time.Second, "threads", "resume", "--conv", body.Conv, "--dir", body.Dir, "--topic", body.Topic)
		t := &newThread{}
		if err == nil {
			err = json.Unmarshal([]byte(out), t)
		}
		if err != nil {
			reply(w, nil, err)
			return
		}
		res := map[string]any{"thread": t}
		if body.App != "" {
			if err := goTo("", body.App, t.SessionID, t.WindowID); err != nil {
				res["warning"] = "opened, but couldn't show it: " + err.Error()
			}
		}
		reply(w, res, nil)
	case "archive":
		// Close a thread's tab; the conversation stays.
		reply(w, map[string]bool{"ok": true}, closeTab(body.Host, body.Session, body.Window))
	case "move":
		// Move Thread: resume it on body.To, close the original if asked, and
		// show it there in the app named.
		args := []string{"threads", "move", "--window", body.Window, "--to", body.To}
		if body.Host != "" {
			args = append(args, "--host", body.Host)
		}
		out, err := s.run(120*time.Second, args...)
		if err != nil {
			reply(w, nil, err)
			return
		}
		m := &moved{}
		if err := json.Unmarshal([]byte(out), m); err != nil {
			reply(w, nil, err)
			return
		}
		res := map[string]any{"moved": m}
		if body.Close {
			if err := closeTab(body.Host, body.Session, body.Window); err != nil {
				res["warning"] = "moved, but the tab here didn't close: " + err.Error()
			}
		}
		if body.App != "" {
			if err := goTo(m.Host, body.App, m.SessionID, m.WindowID); err != nil && res["warning"] == nil {
				res["warning"] = "moved, but couldn't show it: " + err.Error()
			}
		}
		reply(w, res, nil)
	case "config":
		reply(w, map[string]string{"path": configPath()}, saveConfig(body.Text))
	default:
		http.NotFound(w, r)
	}
}

// run runs this gad with args and returns what it printed. Its error is the
// message it printed, without the "gad:" in front.
func (s *server) run(timeout time.Duration, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, s.self, args...)
	var out, errb strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(errb.String()), "gad: "))
		if msg == "" {
			msg = err.Error()
		}
		return out.String(), errors.New(msg)
	}
	return out.String(), nil
}

// saveConfig writes the config after checking it reads, keeping the old one
// beside it as config.toml.bak.
func saveConfig(text string) error {
	cfg := &Config{}
	if _, err := toml.Decode(text, cfg); err != nil {
		return err
	}
	if len(cfg.Kinds) == 0 {
		return errors.New("the config needs at least one [[kind]]")
	}
	if err := cfg.prepare(); err != nil {
		return err
	}
	path := configPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	if old, err := os.ReadFile(path); err == nil {
		if err := os.WriteFile(path+".bak", old, 0o644); err != nil {
			return err
		}
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, []byte(text), 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// rexApps are the Rex apps connected to this machine's server, by label
// (such as "Nova" or an iPad's name): where the page can show a thread.
func rexApps() []string {
	var r struct {
		Clients []struct {
			Info struct {
				Label string `json:"label"`
				Kind  string `json:"kind"`
			} `json:"info"`
		} `json:"clients"`
	}
	out := []string{}
	if err := rexJSON("", &r, "do", "-e", `return rex.call("client.list", {})`, "--json"); err != nil {
		return out
	}
	seen := map[string]bool{}
	for _, c := range r.Clients {
		if c.Info.Kind == "app" && c.Info.Label != "" && !seen[c.Info.Label] {
			seen[c.Info.Label] = true
			out = append(out, c.Info.Label)
		}
	}
	return out
}

// uiCmd opens the manager in a Ladybird pane beside this one, starting the
// server first if it isn't running.
func uiCmd(rest []string) error {
	a := parseArgs(rest, "below", "print")
	addr := orDefault(a.flags["addr"], defaultAddr)
	url := "http://" + addr + "/"
	if a.flags["page"] == "surface" {
		url += "surface"
	}
	if app := a.flags["app"]; app != "" {
		url += "#app=" + app
		// Opened from an app: that's where to show things from now on too.
		if st, err := loadStore(); err == nil {
			st.Last[lastShowIn] = app
			st.save()
		}
	}
	if !answering(addr) {
		self, err := os.Executable()
		if err != nil {
			return err
		}
		logPath := filepath.Join(stateDir(), "serve.log")
		os.MkdirAll(stateDir(), 0o755)
		log, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
		if err != nil {
			return err
		}
		cmd := exec.Command(self, "serve", "--addr", addr)
		cmd.Stdout, cmd.Stderr = log, log
		cmd.SysProcAttr = detached()
		if err := cmd.Start(); err != nil {
			return err
		}
		cmd.Process.Release()
		for i := 0; i < 50 && !answering(addr); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		if !answering(addr) {
			return fmt.Errorf("the manager didn't start; see %s", logPath)
		}
	}
	if a.has("print") {
		fmt.Println(url)
		return nil
	}
	lb, err := exec.LookPath("lb")
	if err != nil {
		fmt.Println(url)
		return nil
	}
	args := []string{lb, url}
	if a.has("below") {
		args = append(args, "--below")
	}
	return replaceWith(args)
}

func answering(addr string) bool {
	c, err := net.DialTimeout("tcp", addr, 300*time.Millisecond)
	if err != nil {
		return false
	}
	c.Close()
	return true
}
