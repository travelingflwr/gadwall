package main

// The Surface: a page of cards that keeps itself current. Sources check on a
// schedule while the manager runs: the weather for your places and the
// reports for your airports (plain fetches), and Rex, where Claude reads the
// community and picks what's worth your attention. Every card says why it's
// there and how fresh it is; a card that misses its check shows it, because a
// page that stops changing is broken. Your reactions (useful, less, not this)
// are kept for tuning what gets picked.

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

type SurfaceConfig struct {
	Places   []SurfacePlace `toml:"place"`
	Airports []string       `toml:"airports"`
	Topics   []SurfaceTopic `toml:"topic"`     // topics Claude picks for
	Rex      bool           `toml:"rex"`       // shorthand for a Rex topic
	RexEvery string         `toml:"rex_every"` // default 3h
	// The model that picks; default sonnet. What it knows and how it judges
	// is in the knowledge folder (gad surface kb), so a smaller model can
	// take over once its picks match.
	Model string `toml:"model"`
}

// A topic Claude looks into on a schedule and picks from, guided by its
// knowledge folder (gad surface kb <key>).
type SurfaceTopic struct {
	Name  string `toml:"name"`  // "Post-quantum cryptography"
	Key   string `toml:"key"`   // its folder and source name; default from name
	Every string `toml:"every"` // default 12h
	Model string `toml:"model"` // default the [surface] model, then sonnet
	Look  string `toml:"look"`  // web (search the web, the default) or rex (the Rex community server)
}

var nonWord = regexp.MustCompile(`[^a-z0-9]+`)

// topics are the configured topics, Rex first if rex = true, with defaults filled.
func (sc SurfaceConfig) topics() []SurfaceTopic {
	var out []SurfaceTopic
	if sc.Rex {
		out = append(out, SurfaceTopic{Name: "Rex", Key: "rex", Every: orDefault(sc.RexEvery, "3h"), Look: "rex"})
	}
	for _, t := range sc.Topics {
		if strings.TrimSpace(t.Name) == "" {
			continue
		}
		if t.Key == "" {
			t.Key = strings.Trim(nonWord.ReplaceAllString(strings.ToLower(t.Name), "-"), "-")
		}
		if t.Look == "" {
			t.Look = "web"
		}
		if t.Every == "" {
			t.Every = "12h"
		}
		out = append(out, t)
	}
	for i := range out {
		out[i].Model = orDefault(out[i].Model, orDefault(sc.Model, "sonnet"))
	}
	return out
}

type SurfacePlace struct {
	Name string  `toml:"name"`
	Why  string  `toml:"why"` // "home", "the cabin"
	Lat  float64 `toml:"lat"`
	Lon  float64 `toml:"lon"`
}

type Card struct {
	ID     string    `json:"id"`
	Source string    `json:"source"`
	Topic  string    `json:"topic"` // Weather, Aviation, Rex
	Title  string    `json:"title"`
	Body   string    `json:"body,omitempty"`
	Raw    string    `json:"raw,omitempty"` // shown as is: a METAR, a TAF
	Why    string    `json:"why,omitempty"`
	Link   string    `json:"link,omitempty"`
	Level  string    `json:"level"` // info, notice, alert
	Tag    string    `json:"tag,omitempty"`
	At     time.Time `json:"at"`               // when the information is from
	Picked bool      `json:"picked,omitempty"` // chosen by Claude
}

type sourceState struct {
	Name    string    `json:"name"`
	Topic   string    `json:"topic"`
	Label   string    `json:"label"`
	Every   string    `json:"every"`
	Checked time.Time `json:"checked"`
	Next    time.Time `json:"next"`
	Err     string    `json:"error,omitempty"`
	Note    string    `json:"note,omitempty"` // Claude's word on its last look
	Running bool      `json:"running"`
	Picked  bool      `json:"picked"` // Claude picks this source's cards
	Cards   []Card    `json:"cards"`
}

type nwsPoint struct {
	Forecast string `json:"forecast"`
	City     string `json:"city"`
}

type surfaceFile struct {
	Sources map[string]*sourceState `json:"sources"`
	Points  map[string]nwsPoint     `json:"points"`
	Handled map[string]handled      `json:"handled"` // card id: when you reacted, and what it was then
}

type Reaction struct {
	At      time.Time `json:"at"`
	ID      string    `json:"id"`
	Topic   string    `json:"topic"`
	Title   string    `json:"title"`
	Verdict string    `json:"verdict"` // useful, less, not
}

type source struct {
	name, topic, label string
	every              time.Duration
	picked             bool
	run                func(ctx context.Context, sf *surfacer, prev *sourceState) ([]Card, string, error)
}

func surfaceDir() string { return filepath.Join(stateDir(), "surface") }

func surfaceSources(cfg *Config) []source {
	sc := cfg.Surface
	var out []source
	for _, p := range sc.Places {
		p := p
		out = append(out, source{"weather:" + p.Name, "Weather", p.Name, 30 * time.Minute, false,
			func(ctx context.Context, sf *surfacer, _ *sourceState) ([]Card, string, error) {
				return weatherCards(ctx, sf, p)
			}})
	}
	if len(sc.Airports) > 0 {
		ids := make([]string, len(sc.Airports))
		for i, a := range sc.Airports {
			ids[i] = icao(a)
		}
		out = append(out,
			source{"metar", "Aviation", "Airport reports", 15 * time.Minute, false,
				func(ctx context.Context, _ *surfacer, _ *sourceState) ([]Card, string, error) {
					return metarCards(ctx, ids)
				}},
			source{"taf", "Aviation", "Airport forecasts", time.Hour, false,
				func(ctx context.Context, _ *surfacer, _ *sourceState) ([]Card, string, error) {
					return tafCards(ctx, ids)
				}})
	}
	for _, t := range sc.topics() {
		t := t
		every, err := parseDuration(t.Every)
		if err != nil || every < 30*time.Minute {
			every = 12 * time.Hour
		}
		label := "Claude, searching the web"
		if t.Look == "rex" {
			label = "Claude, reading the Rex community"
		}
		out = append(out, source{t.Key, t.Name, label, every, true,
			func(ctx context.Context, sf *surfacer, prev *sourceState) ([]Card, string, error) {
				return picks(ctx, sf, t, prev)
			}})
	}
	return out
}

// icao turns "PHX" into "KPHX"; four-letter codes are kept.
func icao(s string) string {
	s = strings.ToUpper(strings.TrimSpace(s))
	if len(s) == 3 {
		return "K" + s
	}
	return s
}

// The surfacer runs the sources while the manager serves.
type surfacer struct {
	mu      sync.Mutex
	cfg     *Config
	sources []source
	f       surfaceFile
}

func newSurfacer(cfg *Config) *surfacer {
	sf := &surfacer{cfg: cfg, sources: surfaceSources(cfg)}
	if b, err := os.ReadFile(filepath.Join(surfaceDir(), "cards.json")); err == nil {
		json.Unmarshal(b, &sf.f)
	}
	if sf.f.Sources == nil {
		sf.f.Sources = map[string]*sourceState{}
	}
	if sf.f.Points == nil {
		sf.f.Points = map[string]nwsPoint{}
	}
	if sf.f.Handled == nil {
		sf.f.Handled = map[string]handled{}
	}
	keep := map[string]bool{}
	for _, s := range sf.sources {
		keep[s.name] = true
		st := sf.f.Sources[s.name]
		if st == nil {
			st = &sourceState{Name: s.name}
			sf.f.Sources[s.name] = st
		}
		st.Topic, st.Label, st.Every, st.Running, st.Picked = s.topic, s.label, s.every.String(), false, s.picked
	}
	for name := range sf.f.Sources {
		if !keep[name] {
			delete(sf.f.Sources, name)
		}
	}
	return sf
}

// save writes the file; the caller holds mu.
func (sf *surfacer) save() {
	os.MkdirAll(surfaceDir(), 0o755)
	b, _ := json.MarshalIndent(sf.f, "", " ")
	tmp := filepath.Join(surfaceDir(), "cards.json.tmp")
	if os.WriteFile(tmp, b, 0o644) == nil {
		os.Rename(tmp, filepath.Join(surfaceDir(), "cards.json"))
	}
}

func (sf *surfacer) loop() {
	for {
		sf.due(time.Now())
		time.Sleep(20 * time.Second)
	}
}

// due starts every source whose next check has come.
func (sf *surfacer) due(now time.Time) {
	for _, s := range sf.sources {
		sf.mu.Lock()
		st := sf.f.Sources[s.name]
		start := !st.Running && !now.Before(st.Next)
		if start {
			st.Running = true
		}
		sf.mu.Unlock()
		if start {
			go sf.check(s)
		}
	}
}

// checkNow runs one source (or all, for "") now, unless it's already running.
func (sf *surfacer) checkNow(name string) error {
	found := false
	for _, s := range sf.sources {
		if name != "" && s.name != name {
			continue
		}
		found = true
		sf.mu.Lock()
		st := sf.f.Sources[s.name]
		start := !st.Running
		st.Running = true
		sf.mu.Unlock()
		if start {
			go sf.check(s)
		}
	}
	if !found {
		return fmt.Errorf("no source %q", name)
	}
	return nil
}

func (sf *surfacer) check(s source) {
	timeout := 2 * time.Minute
	if s.picked {
		timeout = 10 * time.Minute
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	sf.mu.Lock()
	prev := *sf.f.Sources[s.name]
	sf.mu.Unlock()
	cards, note, err := s.run(ctx, sf, &prev)
	now := time.Now()
	sf.mu.Lock()
	defer sf.mu.Unlock()
	st := sf.f.Sources[s.name]
	st.Running, st.Checked = false, now
	if err != nil {
		// Keep the last cards; the error and the late check say they're old.
		st.Err = errText(err.Error())
		retry := s.every
		if retry > 15*time.Minute {
			retry = 15 * time.Minute
		}
		st.Next = now.Add(retry)
	} else {
		for i := range cards {
			cards[i].Source, cards[i].Topic = s.name, s.topic
		}
		st.Err, st.Note, st.Cards, st.Next = "", note, cards, now.Add(s.every)
		live := map[string]bool{}
		for _, x := range sf.f.Sources {
			for _, c := range x.Cards {
				live[c.ID] = true
			}
		}
		for id := range sf.f.Handled {
			if !live[id] {
				delete(sf.f.Handled, id)
			}
		}
	}
	sf.save()
}

// handled is a card you reacted to: like inbox zero, it's off the page
// until something new happens to it.
type handled struct {
	At      time.Time `json:"at"`
	Verdict string    `json:"verdict"`
	Level   string    `json:"level"`
	Tag     string    `json:"tag"`
}

var levelRank = map[string]int{"info": 0, "notice": 1, "alert": 2}

// stillHandled says whether a card you reacted to stays off the page. A
// one-off card (Claude's picks, a weather alert) stays off. A card that
// shows a current state (a forecast, an airport report) comes back when
// something new happens: a higher level, a different flag or flight
// category, or a new day.
func stillHandled(h handled, c Card, now time.Time) bool {
	if c.Picked || strings.Contains(c.ID, ":alert:") {
		return true
	}
	if levelRank[c.Level] > levelRank[h.Level] {
		return false
	}
	if c.Tag != "" && c.Tag != h.Tag {
		return false
	}
	y1, m1, d1 := h.At.Date()
	y2, m2, d2 := now.Date()
	return y1 == y2 && m1 == m2 && d1 == d2
}

type handledCard struct {
	Card
	Verdict string    `json:"verdict"`
	When    time.Time `json:"handled_at"`
}

type surfaceView struct {
	Now     time.Time      `json:"now"`
	Sources []*sourceState `json:"sources"`
	Handled []handledCard  `json:"handled"`
}

func (sf *surfacer) view() surfaceView {
	sf.mu.Lock()
	defer sf.mu.Unlock()
	v := surfaceView{Now: time.Now()}
	for _, s := range sf.sources {
		st := *sf.f.Sources[s.name]
		var cards []Card
		for _, c := range st.Cards {
			if h, ok := sf.f.Handled[c.ID]; ok && stillHandled(h, c, v.Now) {
				v.Handled = append(v.Handled, handledCard{c, h.Verdict, h.At})
				continue
			}
			cards = append(cards, c)
		}
		st.Cards = cards
		v.Sources = append(v.Sources, &st)
	}
	return v
}

func (sf *surfacer) react(id, verdict string) error {
	switch verdict {
	case "useful", "less", "not", "clear":
	default:
		return fmt.Errorf("a reaction is useful, less, not or clear (undo)")
	}
	sf.mu.Lock()
	var card *Card
	for _, st := range sf.f.Sources {
		for i := range st.Cards {
			if st.Cards[i].ID == id {
				card = &st.Cards[i]
			}
		}
	}
	if card == nil {
		sf.mu.Unlock()
		return fmt.Errorf("that card has gone; the page will catch up")
	}
	r := Reaction{At: time.Now(), ID: id, Topic: card.Topic, Title: card.Title, Verdict: verdict}
	if verdict == "clear" {
		delete(sf.f.Handled, id)
	} else {
		sf.f.Handled[id] = handled{At: r.At, Verdict: verdict, Level: card.Level, Tag: card.Tag}
	}
	sf.save()
	sf.mu.Unlock()
	os.MkdirAll(surfaceDir(), 0o755)
	f, err := os.OpenFile(filepath.Join(surfaceDir(), "reactions.jsonl"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	defer f.Close()
	b, _ := json.Marshal(r)
	_, err = f.Write(append(b, '\n'))
	return err
}

// readReactions returns the last n reactions, oldest first.
func readReactions(n int) []Reaction {
	b, err := os.ReadFile(filepath.Join(surfaceDir(), "reactions.jsonl"))
	if err != nil {
		return nil
	}
	var out []Reaction
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		var r Reaction
		if json.Unmarshal([]byte(line), &r) == nil && r.ID != "" {
			out = append(out, r)
		}
	}
	if len(out) > n {
		out = out[len(out)-n:]
	}
	return out
}

// ---- fetching ----

func getJSON(ctx context.Context, u string, v any) error {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return err
	}
	// The weather service asks for a User-Agent naming the app; nothing personal.
	req.Header.Set("User-Agent", "gadwall-surface (personal weather page)")
	req.Header.Set("Accept", "application/geo+json, application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode != 200 {
		host := req.URL.Host
		return fmt.Errorf("%s answered %s", host, resp.Status)
	}
	return json.Unmarshal(b, v)
}

// ---- weather (National Weather Service) ----

type nwsPeriod struct {
	Name          string `json:"name"`
	Temperature   int    `json:"temperature"`
	Unit          string `json:"temperatureUnit"`
	WindSpeed     string `json:"windSpeed"`
	WindDirection string `json:"windDirection"`
	Short         string `json:"shortForecast"`
	Detailed      string `json:"detailedForecast"`
	IsDaytime     bool   `json:"isDaytime"`
	Precip        struct {
		Value *int `json:"value"`
	} `json:"probabilityOfPrecipitation"`
}

func weatherCards(ctx context.Context, sf *surfacer, p SurfacePlace) ([]Card, string, error) {
	key := fmt.Sprintf("%.4f,%.4f", p.Lat, p.Lon)
	sf.mu.Lock()
	pt, ok := sf.f.Points[key]
	sf.mu.Unlock()
	if !ok {
		var r struct {
			Properties struct {
				Forecast         string `json:"forecast"`
				RelativeLocation struct {
					Properties struct {
						City string `json:"city"`
					} `json:"properties"`
				} `json:"relativeLocation"`
			} `json:"properties"`
		}
		if err := getJSON(ctx, "https://api.weather.gov/points/"+key, &r); err != nil {
			return nil, "", err
		}
		pt = nwsPoint{Forecast: r.Properties.Forecast, City: r.Properties.RelativeLocation.Properties.City}
		sf.mu.Lock()
		sf.f.Points[key] = pt
		sf.mu.Unlock()
	}
	var fc struct {
		Properties struct {
			Updated time.Time   `json:"updateTime"`
			Periods []nwsPeriod `json:"periods"`
		} `json:"properties"`
	}
	if err := getJSON(ctx, pt.Forecast, &fc); err != nil {
		return nil, "", err
	}
	link := fmt.Sprintf("https://forecast.weather.gov/MapClick.php?lat=%.4f&lon=%.4f", p.Lat, p.Lon)
	why := p.Why
	if why == "" {
		why = "one of your places"
	}
	var cards []Card
	ps := fc.Properties.Periods
	if len(ps) > 0 {
		now := ps[0]
		c := Card{ID: "weather:" + p.Name, Title: fmt.Sprintf("%s: %s, %d°", p.Name, now.Short, now.Temperature),
			Why: why, Link: link, Level: "info", At: fc.Properties.Updated}
		var lines, flags []string
		for i, x := range ps {
			if i >= 6 {
				break
			}
			line := fmt.Sprintf("%s: %d°, %s", x.Name, x.Temperature, x.Short)
			if x.Precip.Value != nil && *x.Precip.Value >= 20 {
				line += fmt.Sprintf(", %d%% chance", *x.Precip.Value)
			}
			if x.WindSpeed != "" {
				line += ", wind " + x.WindDirection + " " + x.WindSpeed
			}
			lines = append(lines, line)
			flags = append(flags, weatherFlags(x)...)
		}
		c.Body = strings.Join(lines, "\n")
		if len(flags) > 0 {
			c.Level, c.Tag = "notice", dedupe(flags)[0]
			c.Body = strings.Join(dedupe(flags), " · ") + "\n\n" + c.Body
		}
		cards = append(cards, c)
	}
	var al struct {
		Features []struct {
			Properties struct {
				ID       string    `json:"id"`
				Event    string    `json:"event"`
				Headline string    `json:"headline"`
				Severity string    `json:"severity"`
				Desc     string    `json:"description"`
				Sent     time.Time `json:"sent"`
			} `json:"properties"`
		} `json:"features"`
	}
	if err := getJSON(ctx, fmt.Sprintf("https://api.weather.gov/alerts/active?point=%.4f,%.4f", p.Lat, p.Lon), &al); err != nil {
		return cards, "", err
	}
	for _, f := range al.Features {
		a := f.Properties
		desc := a.Desc
		if len(desc) > 600 {
			desc = desc[:600] + "…"
		}
		cards = append(cards, Card{ID: "weather:" + p.Name + ":alert:" + a.ID, Title: p.Name + ": " + a.Event,
			Body: a.Headline + "\n\n" + desc, Why: "an active alert for " + why, Link: link,
			Level: "alert", Tag: a.Severity, At: a.Sent})
	}
	return cards, "", nil
}

var windRe = regexp.MustCompile(`(\d+)\s*mph`)

// weatherFlags notes what's out of the ordinary in a forecast period.
func weatherFlags(x nwsPeriod) []string {
	var out []string
	t := x.Temperature
	if x.Unit == "C" {
		t = int(math.Round(float64(t)*9/5 + 32))
	}
	if t <= 32 {
		out = append(out, fmt.Sprintf("Freezing %s: %d°", strings.ToLower(x.Name), t))
	}
	if t >= 105 {
		out = append(out, fmt.Sprintf("Very hot %s: %d°", strings.ToLower(x.Name), t))
	}
	if x.Precip.Value != nil && *x.Precip.Value >= 50 {
		out = append(out, fmt.Sprintf("%d%% chance of precipitation %s", *x.Precip.Value, strings.ToLower(x.Name)))
	}
	max := 0
	for _, m := range windRe.FindAllStringSubmatch(x.WindSpeed, -1) {
		var n int
		fmt.Sscan(m[1], &n)
		if n > max {
			max = n
		}
	}
	if max >= 25 {
		out = append(out, fmt.Sprintf("Wind to %d mph %s", max, strings.ToLower(x.Name)))
	}
	return out
}

func dedupe(in []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, s := range in {
		if !seen[s] {
			seen[s] = true
			out = append(out, s)
		}
	}
	return out
}

// ---- aviation (aviationweather.gov) ----

type metar struct {
	ID      string   `json:"icaoId"`
	Name    string   `json:"name"`
	Cat     string   `json:"fltCat"`
	Raw     string   `json:"rawOb"`
	ObsTime int64    `json:"obsTime"`
	Temp    *float64 `json:"temp"`
	Dewp    *float64 `json:"dewp"`
	Wdir    any      `json:"wdir"`
	Wspd    *int     `json:"wspd"`
	Wgst    *int     `json:"wgst"`
	Visib   any      `json:"visib"`
	Altim   *float64 `json:"altim"`
	Clouds  []struct {
		Cover string `json:"cover"`
		Base  *int   `json:"base"`
	} `json:"clouds"`
}

func metarCards(ctx context.Context, ids []string) ([]Card, string, error) {
	var ms []metar
	u := "https://aviationweather.gov/api/data/metar?format=json&ids=" + url.QueryEscape(strings.Join(ids, ","))
	if err := getJSON(ctx, u, &ms); err != nil {
		return nil, "", err
	}
	var cards []Card
	for _, m := range ms {
		var parts []string
		if m.Wspd != nil {
			w := fmt.Sprintf("Wind %v° %d kt", m.Wdir, *m.Wspd)
			if *m.Wspd == 0 {
				w = "Calm"
			}
			if m.Wgst != nil {
				w += fmt.Sprintf(", gusts %d", *m.Wgst)
			}
			parts = append(parts, w)
		}
		if m.Visib != nil {
			parts = append(parts, fmt.Sprintf("vis %v sm", m.Visib))
		}
		ceiling := "no ceiling"
		for _, c := range m.Clouds {
			if (c.Cover == "BKN" || c.Cover == "OVC" || c.Cover == "VV") && c.Base != nil {
				ceiling = fmt.Sprintf("ceiling %s %d ft", c.Cover, *c.Base)
				break
			}
		}
		parts = append(parts, ceiling)
		if m.Temp != nil && m.Dewp != nil {
			parts = append(parts, fmt.Sprintf("%.0f°C / dew %.0f°C", *m.Temp, *m.Dewp))
		}
		if m.Altim != nil {
			parts = append(parts, fmt.Sprintf("%.2f inHg", *m.Altim/33.8639))
		}
		level := "info"
		if m.Cat != "" && m.Cat != "VFR" {
			level = "notice"
		}
		if m.Wgst != nil && *m.Wgst >= 25 {
			level = "notice"
		}
		name := m.Name
		if i := strings.IndexAny(name, "/,"); i > 0 {
			name = name[:i]
		}
		cards = append(cards, Card{ID: "metar:" + m.ID, Title: m.ID + " now" + titleName(name),
			Body: strings.Join(parts, " · "), Raw: m.Raw, Tag: m.Cat, Level: level,
			Why: "an airport you watch", Link: "https://aviationweather.gov/data/metar/?id=" + m.ID,
			At: time.Unix(m.ObsTime, 0)})
	}
	return cards, "", nil
}

func titleName(n string) string {
	n = strings.TrimSpace(n)
	if n == "" {
		return ""
	}
	return " · " + n
}

var tafBreak = regexp.MustCompile(`\s+(FM\d{6}|TEMPO|BECMG|PROB\d{2})`)

func tafCards(ctx context.Context, ids []string) ([]Card, string, error) {
	var ts []struct {
		ID    string `json:"icaoId"`
		Issue string `json:"issueTime"`
		Raw   string `json:"rawTAF"`
	}
	u := "https://aviationweather.gov/api/data/taf?format=json&ids=" + url.QueryEscape(strings.Join(ids, ","))
	if err := getJSON(ctx, u, &ts); err != nil {
		return nil, "", err
	}
	var cards []Card
	for _, t := range ts {
		at, _ := time.Parse(time.RFC3339, t.Issue)
		raw := tafBreak.ReplaceAllString(t.Raw, "\n  $1")
		cards = append(cards, Card{ID: "taf:" + t.ID, Title: t.ID + " forecast (TAF)", Raw: raw, Level: "info",
			Why: "an airport you watch", Link: "https://aviationweather.gov/data/taf/?id=" + t.ID, At: at})
	}
	return cards, "", nil
}

// ---- topics: Claude picks ----

// The knowledge folder: Markdown files, written like a skill, that tell the
// picker its job, about Amy, and what earlier reactions taught. Tuning is
// editing these; the code only adds the date, the last picks and the latest
// reactions.
func kbDir(key string) string { return filepath.Join(configDir(), "surface", key) }

var rexKBDefaults = map[string]string{
	"SKILL.md": `---
name: rex-surface
description: Pick what from the Rex community is worth bringing to Amy's Surface, and say why.
---

# Picking Rex items for the Surface

You choose what goes on Amy's Surface: a page that brings up what's worth her attention without being asked. This job is about Rex, the terminal she lives in. Read about.md for who she is and lessons.md for what her reactions have taught.

## Looking

Use the superlogical tools: the changelog (releases by platform), the docs, and community feedback (bug reports, requests, and the team's decisions on them). Look at what's new since the last look, and anything still important from the last 7 days.

## Choosing

At most 5 items. Most items are not important; returning none is better than filler. Important means one of:

- a release with a change that affects how she works (iPad, Mac, Server & CLI, Lua, multi-host);
- a fix or a team decision on something she would hit;
- a bug that could bite her setup;
- a breaking change or a security issue;
- a big direction from the team.

## Writing a card

- **title:** short and plain.
- **body:** two or three sentences: what happened and what it means for her.
- **why:** the specific reason it's for her, never just "you use Rex".
- **level:** alert only for something that could break her setup or needs action soon; notice for worth reading today; info otherwise.
- **link:** only links that appear in tool results; never build one.
- **key:** stable: keep the same key for an item shown before.

In note, say in one sentence what you looked at and how much you passed over.
`,
	"about.md": `# About Amy and Rex

Amy uses Rex every day as her main terminal and workspace. The iPad app is her usual client; Nova (a Mac) runs the Rex server and the Mac app; Linux machines (mallard, a VM) are reached with rex -S.

She builds on Rex: Gadwall (Lua palette actions, sessions as topics, tabs as agent threads), rexpad (kitty images in panes), Ladybird browser panes, rex block capture and rex send. She runs Claude Code, Codex and OpenCode inside Rex tabs, and uses Atuin for history and thread capture.

She has filed feedback herself and cares about the iPad experience, multi-host, the Lua API and the CLI.
`,
	"lessons.md": `# Lessons from her reactions

(Added as reactions come in: what she found useful, what she wanted less of.)
`,
}

// webSkill is the job for a topic Claude searches the web for.
func webSkill(t SurfaceTopic) string {
	return `---
name: ` + t.Key + `-surface
description: Pick what's new in ` + t.Name + ` that's worth bringing to Amy's Surface, and say why.
---

# Picking ` + t.Name + ` items for the Surface

You choose what goes on Amy's Surface: a page that brings up what's worth her attention without being asked. This job is ` + t.Name + `. Read about.md for what she cares about here and lessons.md for what her reactions have taught.

## Looking

Search the web for what's new since the last look (on the first look, the last 14 days). Prefer primary sources: the organization's own announcement, the paper, the maker's release. Read an item before you pick it; don't pick from a headline.

## Choosing

At most 5 items, and fewer is fine: returning none is better than filler. This topic is also where she tunes how much you hold back, so pick only what you'd bet she wants, and say in why what makes it hers. Mark opinion and controversy as such, with who disagrees.

## Writing a card

- **title:** short and plain.
- **body:** two or three sentences: what happened and what it means.
- **why:** the specific reason it's for her.
- **level:** alert only for something that needs action soon; notice for worth reading today; info otherwise.
- **link:** only links you actually opened; never build one.
- **key:** stable: keep the same key for an item shown before.

In note, say in one sentence what you looked at and how much you passed over.
`
}

var topicAbout = map[string]string{
	"post-quantum-cryptography": `# About Amy and post-quantum cryptography

Amy follows NIST's push to post-quantum cryptography: the standards (FIPS 203 ML-KEM, FIPS 204 ML-DSA, FIPS 205 SLH-DSA, the FN-DSA (Falcon) draft, HQC as a backup KEM), the transition timeline in NIST IR 8547 (deprecating RSA and elliptic-curve algorithms, then disallowing them), CNSA 2.0, and how the move is going in practice: TLS hybrid key exchange, browsers, OpenSSH, cloud providers, HSMs and certificates.

She's technical and reads security news. She expects some of this to be boring (comment periods, minor revisions) and some controversial (hybrid versus pure PQC, timelines, NSA's role, performance and key sizes). Both are useful for tuning: say plainly which an item is.
`,
	"sports-cars": `# About Amy and sports cars

A general interest: new models and reveals, notable reviews and comparisons, racing tech that reaches road cars, the shift to hybrid and electric performance, and the occasional remarkable sale or restoration. No particular make yet; lessons.md will narrow it down as she reacts.

She lives in Arizona and likes driving and the outdoors; she also follows aviation, so engineering stories land well.
`,
}

// kbDefaults are the files a topic's folder starts with.
func kbDefaults(t SurfaceTopic) map[string]string {
	if t.Look == "rex" {
		return rexKBDefaults
	}
	about := topicAbout[t.Key]
	if about == "" {
		about = "# About Amy and " + t.Name + "\n\n(What she cares about here; edit this.)\n"
	}
	return map[string]string{"SKILL.md": webSkill(t), "about.md": about, "lessons.md": rexKBDefaults["lessons.md"]}
}

// readKB makes a topic's folder with its defaults if it's missing, and
// returns its Markdown files, SKILL.md first.
func readKB(t SurfaceTopic) (string, error) {
	dir := kbDir(t.Key)
	os.MkdirAll(dir, 0o755)
	for name, text := range kbDefaults(t) {
		p := filepath.Join(dir, name)
		if _, err := os.Stat(p); os.IsNotExist(err) {
			os.WriteFile(p, []byte(text), 0o644)
		}
	}
	files, _ := filepath.Glob(filepath.Join(dir, "*.md"))
	sort.Slice(files, func(i, j int) bool {
		si, sj := filepath.Base(files[i]) == "SKILL.md", filepath.Base(files[j]) == "SKILL.md"
		if si != sj {
			return si
		}
		return files[i] < files[j]
	})
	var b strings.Builder
	for _, f := range files {
		t, err := os.ReadFile(f)
		if err != nil {
			return "", err
		}
		fmt.Fprintf(&b, "<file name=%q>\n%s\n</file>\n\n", filepath.Base(f), strings.TrimSpace(string(t)))
	}
	return b.String(), nil
}

var rexSchema = `{"type":"object","properties":{"cards":{"type":"array","maxItems":6,"items":{"type":"object","properties":{` +
	`"key":{"type":"string","description":"stable id for this item, e.g. a release name or feedback id"},` +
	`"title":{"type":"string"},"body":{"type":"string"},"why":{"type":"string"},` +
	`"link":{"type":"string"},"level":{"type":"string","enum":["info","notice","alert"]},` +
	`"date":{"type":"string","description":"ISO date of the item"}},"required":["key","title","body","why","level"]}},` +
	`"note":{"type":"string"}},"required":["cards","note"]}`

func picks(ctx context.Context, sf *surfacer, t SurfaceTopic, prev *sourceState) ([]Card, string, error) {
	kb, err := readKB(t)
	if err != nil {
		return nil, "", err
	}
	var reacts []Reaction
	for _, r := range readReactions(200) {
		if r.Topic == t.Name {
			reacts = append(reacts, r)
		}
	}
	prevJSON, _ := json.Marshal(prev.Cards)
	reactJSON, _ := json.Marshal(reacts)
	since := "Nothing has been looked at before."
	if !prev.Checked.IsZero() {
		since = "The last look was " + prev.Checked.Format(time.RFC3339) + "."
	}
	extra := ""
	if t.Look == "rex" {
		extra = "The Rex versions she runs right now (judge every release against these: a change in a version she already has isn't news, and her setup working on it is the proof):\n" + rexVersions(sf.cfg) + "\n\n"
	}
	prompt := fmt.Sprintf(`Today is %s. %s

%sYour knowledge folder (follow SKILL.md):

%s
What you showed last time (keep, update or drop each):
%s

Her latest reactions to %s cards (useful; less = less of this; not = not this):
%s
`, time.Now().Format("Monday 2006-01-02"), since, extra, kb, prevJSON, t.Name, reactJSON)

	model := t.Model
	// Only the tools the look needs: the Rex community server, or web search
	// and fetch. Nothing that runs commands or touches files.
	mcp, tools, allowed := `{"mcpServers":{}}`, "WebSearch,WebFetch", "WebSearch,WebFetch"
	if t.Look == "rex" {
		mcp = `{"mcpServers":{"superlogical":{"type":"http","url":"https://www.superlogical.com/rex/community-mcp"}}}`
		tools, allowed = "", "mcp__superlogical"
	}
	cmd := exec.CommandContext(ctx, "claude", "-p", "--model", model, "--tools", tools,
		"--strict-mcp-config", "--mcp-config", mcp, "--allowedTools", allowed,
		"--no-session-persistence", "--output-format", "json", "--json-schema", rexSchema,
		"--max-budget-usd", "1")
	cmd.Dir = surfaceDir()
	os.MkdirAll(cmd.Dir, 0o755)
	cmd.Stdin = strings.NewReader(prompt)
	out, err := cmd.Output()
	if err != nil {
		msg := err.Error()
		if ee, ok := err.(*exec.ExitError); ok && len(ee.Stderr) > 0 {
			msg = strings.TrimSpace(string(ee.Stderr))
		} else if len(out) > 0 {
			msg += ": " + string(out)
		}
		if ctx.Err() != nil {
			msg = "Claude took too long"
		}
		return nil, "", fmt.Errorf("claude: %s", msg)
	}
	var res struct {
		Result     string          `json:"result"`
		Structured json.RawMessage `json:"structured_output"`
		IsError    bool            `json:"is_error"`
		Cost       float64         `json:"total_cost_usd"`
	}
	if err := json.Unmarshal(out, &res); err != nil {
		return nil, "", fmt.Errorf("claude's answer wasn't JSON")
	}
	if res.IsError {
		return nil, "", fmt.Errorf("claude: %s", res.Result)
	}
	var picked struct {
		Cards []struct {
			Key, Title, Body, Why, Link, Level, Date string
		} `json:"cards"`
		Note string `json:"note"`
	}
	raw := []byte(res.Structured)
	if len(raw) == 0 || string(raw) == "null" {
		raw = []byte(res.Result)
	}
	if err := json.Unmarshal(raw, &picked); err != nil {
		return nil, "", fmt.Errorf("claude's picks didn't parse: %v", err)
	}
	logRun(t.Key, model, res.Cost, len(picked.Cards), picked.Note)
	var cards []Card
	for _, p := range picked.Cards {
		if p.Key == "" || p.Title == "" {
			continue
		}
		at := time.Now()
		if t, err := time.Parse("2006-01-02", strings.TrimSpace(p.Date)); err == nil {
			at = t
		} else if t, err := time.Parse(time.RFC3339, strings.TrimSpace(p.Date)); err == nil {
			at = t
		}
		level := p.Level
		if level != "alert" && level != "notice" {
			level = "info"
		}
		link := p.Link
		if !strings.HasPrefix(link, "https://") {
			link = ""
		}
		cards = append(cards, Card{ID: t.Key + ":" + p.Key, Title: p.Title, Body: p.Body, Why: p.Why,
			Link: link, Level: level, At: at, Picked: true})
	}
	return cards, picked.Note, nil
}

// rexVersions lists the Rex server version on this machine and each host
// gad looks at, one line each.
func rexVersions(cfg *Config) string {
	type who struct {
		Version string `json:"rex_version"`
	}
	one := func(args ...string) string {
		out, err := runProcess(8*time.Second, append([]string{rexBin()}, args...)...)
		if err != nil {
			return "not reachable"
		}
		var w who
		if json.Unmarshal([]byte(out), &w) != nil || w.Version == "" {
			return "unknown"
		}
		return w.Version
	}
	lines := []string{"- this Mac's server (the one the iPad and Mac apps use): " + one("whoami", "--json")}
	local, _ := os.Hostname()
	for _, h := range threadHosts(cfg) {
		if strings.EqualFold(strings.SplitN(local, ".", 2)[0], h) || strings.Contains(h, ".") {
			continue // this machine, or a host that isn't one of hers
		}
		lines = append(lines, "- "+h+": "+one("-S", h, "whoami", "--json"))
	}
	return strings.Join(lines, "\n")
}

// logRun keeps a line per agent run: what it cost and what it said.
func logRun(source, model string, cost float64, n int, note string) {
	f, err := os.OpenFile(filepath.Join(surfaceDir(), "runs.jsonl"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	b, _ := json.Marshal(map[string]any{"at": time.Now(), "source": source, "model": model, "cost_usd": cost, "cards": n, "note": note})
	f.Write(append(b, '\n'))
}

// ---- the command ----

// gad surface: print the cards; gad surface open: the page beside this pane.
func surfaceCmd(rest []string) error {
	a := parseArgs(rest, "json")
	if len(a.pos) > 0 && a.pos[0] == "kb" {
		cfg, err := loadConfig()
		if err != nil {
			return err
		}
		for _, t := range cfg.Surface.topics() {
			if len(a.pos) > 1 && a.pos[1] != t.Key && !strings.EqualFold(a.pos[1], t.Name) {
				continue
			}
			if _, err := readKB(t); err != nil {
				return err
			}
			fmt.Printf("%-28s %s\n", t.Name, kbDir(t.Key))
		}
		return nil
	}
	if len(a.pos) > 0 && a.pos[0] == "open" {
		return uiCmd(append([]string{"--page", "surface"}, rest[1:]...))
	}
	var f surfaceFile
	b, err := os.ReadFile(filepath.Join(surfaceDir(), "cards.json"))
	if err != nil {
		return fmt.Errorf("nothing yet: the manager fills the Surface while it runs (gad autostart on)")
	}
	if err := json.Unmarshal(b, &f); err != nil {
		return err
	}
	if a.has("json") {
		return printJSON(f.Sources)
	}
	var names []string
	for n := range f.Sources {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		st := f.Sources[n]
		state := "checked " + ago(time.Since(st.Checked))
		if st.Checked.IsZero() {
			state = "not checked yet"
		}
		if st.Running {
			state = "checking now"
		}
		fmt.Printf("%s (%s; %s)\n", st.Label, st.Topic, state)
		if st.Err != "" {
			fmt.Println("  error:", st.Err)
		}
		if st.Note != "" {
			fmt.Println("  " + st.Note)
		}
		for _, c := range st.Cards {
			mark := " "
			if c.Level != "info" {
				mark = "!"
			}
			fmt.Printf(" %s %s\n", mark, c.Title)
		}
	}
	return nil
}
