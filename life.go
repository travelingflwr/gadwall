package main

// gad life: set up the life areas. Each area is a kind with a folder under
// ~/Life and a template whose AGENTS.md gives the agent its job there.
// Existing files and kinds are left alone, so it's safe to run again.

import (
	"embed"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
)

//go:embed all:templates
var templates embed.FS

type area struct {
	kind, folder, toml string
}

var areas = []area{
	{"creative", "Creative", `
# Creative: a piece of yours (a story, a design, a song).
[[kind]]
name     = "creative"
plural   = "Creative"
roots    = ["~/Life/Creative"]
detect   = "any"
create   = true
template = "~/Life/Creative/.template"
`},
	{"cabin", "Cabin", `
# Cabin: one job there, with its plan, materials and log.
[[kind]]
name     = "cabin"
plural   = "Cabin"
roots    = ["~/Life/Cabin"]
detect   = "any"
create   = true
template = "~/Life/Cabin/.template"
`},
	{"trip", "Outdoors", `
# Outdoors: one trip, named for the day it starts ("2027-05-14 Moab").
[[kind]]
name     = "trip"
plural   = "Outdoors"
roots    = ["~/Life/Outdoors"]
detect   = "any"
create   = true
template = "~/Life/Outdoors/.template"
match    = '^\d{4}-\d{2}-\d{2} '
dated    = true
lead     = ["30d", "7d", "1d"]
`},
	{"chore", "Home", `
# Home: chores that come back. gad every <chore> 30d sets one's own interval.
[[kind]]
name     = "chore"
plural   = "Home"
roots    = ["~/Life/Home"]
detect   = "any"
create   = true
template = "~/Life/Home/.template"
every    = "90d"
`},
	{"event", "Events", `
# Events: anniversaries, birthdays, gatherings, named for the day.
[[kind]]
name     = "event"
plural   = "Events"
roots    = ["~/Life/Events"]
detect   = "any"
create   = true
template = "~/Life/Events/.template"
match    = '^\d{4}-\d{2}-\d{2} '
dated    = true
lead     = ["30d", "7d", "1d"]
`},
	{"dream", "Dreaming", `
# Dreaming: conversations about big things. Each is indexed and can be
# continued; it never nags, and Today brings one back now and then.
[[kind]]
name     = "dream"
plural   = "Dreaming"
roots    = ["~/Life/Dreaming"]
detect   = "any"
create   = true
template = "~/Life/Dreaming/.template"
quiet    = true
`},
}

// installTemplate copies the embedded template for kind into dest, keeping
// any file already there.
func installTemplate(kind, dest string) (added int, err error) {
	root := path.Join("templates", kind)
	err = fs.WalkDir(templates, root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		out := filepath.Join(dest, filepath.FromSlash(strings.TrimPrefix(p, root)))
		if d.IsDir() {
			return os.MkdirAll(out, 0o755)
		}
		if _, err := os.Stat(out); err == nil {
			return nil
		}
		b, err := templates.ReadFile(p)
		if err != nil {
			return err
		}
		added++
		return os.WriteFile(out, b, 0o644)
	})
	return added, err
}

func lifeCmd(rest []string) error {
	a := parseArgs(rest)
	base := localHost{}.Expand(orDefault(a.flags["root"], "~/Life"))
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	have := map[string]bool{}
	for _, k := range cfg.Kinds {
		have[k.Name] = true
	}
	text := ""
	if b, err := os.ReadFile(configPath()); err == nil {
		text = string(b)
	}
	var add []string
	if !cfg.Found || !strings.Contains(text, "[[kind]]") {
		// No kinds yet means the default one; keep it once others are added.
		add = append(add, "\n[[kind]]\nname  = \"project\"\nroots = [\"~/Projects\"]\n")
	}
	for _, ar := range areas {
		dir := filepath.Join(base, ar.folder)
		n, err := installTemplate(ar.kind, filepath.Join(dir, ".template"))
		if err != nil {
			return err
		}
		state := "kind already in the config"
		if !have[ar.kind] {
			t := ar.toml
			if base != (localHost{}).Expand("~/Life") {
				t = strings.ReplaceAll(t, "~/Life", base)
			}
			add = append(add, t)
			state = "kind added"
		}
		fmt.Printf("%-9s %s (%s; %d template files added)\n", ar.folder, shortHome(dir, homeDir(), "/"), state, n)
	}
	if len(add) == 0 {
		return nil
	}
	if text != "" {
		if err := os.WriteFile(configPath()+".bak", []byte(text), 0o644); err != nil {
			return err
		}
	}
	os.MkdirAll(filepath.Dir(configPath()), 0o755)
	next := strings.TrimRight(text, "\n") + "\n" + strings.Join(add, "")
	if err := os.WriteFile(configPath(), []byte(next), 0o644); err != nil {
		return err
	}
	if _, err := loadConfig(); err != nil {
		os.WriteFile(configPath(), []byte(text), 0o644)
		return fmt.Errorf("the new config didn't load, so it was put back: %w", err)
	}
	fmt.Println("Config updated; the old one is", configPath()+".bak")
	return nil
}
