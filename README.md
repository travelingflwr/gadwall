<p align="center"><img src="assets/icon.svg" alt="Gadwall's icon: a duck drawn in one line of soft colors, with a diamond for an eye" width="140"></p>

# Gadwall

Your work, by kind, and the agent threads working on it, in [Rex](https://www.superlogical.com/rex). The command is `gad`.

You decide what your work is called. One machine might have **projects** (repositories under `~/Projects`), another **cases** (folders named by number, made from a template, with due dates by severity and a share they also work in). Gadwall calls each of these folders a **place**, lists every place together, and says what each one is and where it stands:

- **What it is:** your note, or else the first line of its README, or else the title of the last agent thread in it.
- **Git:** branch, uncommitted changes, ahead and behind.
- **Last activity:** whichever is newer, the last agent thread in the folder (or a folder inside it) or the last commit.
- **Status and due dates:** open, parked or closed, plus severity and when the next update is due, for kinds that track those.

**Threads** are agent conversations (Claude Code, Codex or OpenCode) running in Rex tabs. A **topic** is a Rex session that holds threads, such as Admin or Rex. Gadwall stores nothing about threads: each time it asks Rex what's running in each tab on every machine, and asks [Atuin](https://atuin.sh) for each conversation's title and last activity.

## In Rex

| | Action | |
|---|---|---|
| Threads | **New Thread…** `⌥⌘T` | Pick a topic (the session you're in comes first, or start a new one), a place (the one used last comes first, or any folder) and an agent (Claude Code comes first). A new tab opens in that session: a shell in the place's folder with the agent typed in, so Rex can resume it after a restart. |
| | **Go to Thread…** | Every agent thread in Rex tabs, on every machine, newest first. Pick one to jump to it. |
| | **Move Thread…** | Carry a thread to another machine. A tab in the same topic there runs `atuin resume` in the same folder (cloning the repository or making the folder if it's missing), and the tab here closes if you say so. Work that isn't pushed is warned about, since the copy there won't have it. Claude Code and Codex. |
| | **Tidy Up Threads…** | Tabs worth archiving: a conversation open in two tabs, a thread whose place is closed or parked, and threads quiet for `thread_quiet`. Archiving closes the tab; the conversation stays, and `atuin resume` brings it back. |
| | **Think…** | Dreaming: pick a subject (or a new one), then continue one of its conversations or start a new one, in the Dreaming topic. See below. |
| Gadwall | **Today's Board…** `⌃⌘B` | What to look at today: updates overdue and due soon, unfinished work (uncommitted or unpushed, touched in the last 30 days), then this week's. Pick one to start a thread in it. |
| | **New *Kind*…** | For each kind with `create = true`: name it, pick a severity, and it's made from the template, then a thread starts in it. |
| | **Tidy Up…** | What's stale, overdue, or tracks a share that can't be reached, each with its fixes: park, close, mark an update as sent, or don't ask again. |
| | **Manage Places…** | Describe, tag, park, close, reopen, or set the severity. |
| | **Open Manager…** | All of the above in a page beside your pane (see below). |
| | **Open Shell in…** | A plain shell session in a place's folder. |
| Agents | **Agent Board** | Every agent as a card, floating over the tab. The same action closes it. |
| | **Agent Activity** | Who needs you, what's working, and your plan usage, in a pane beside yours. The same action closes it. |
| | **Agent Chat…** | Pick a place, and Claude Code opens there as a drawn chat, in a new tab. |

The Agents actions are [agentpad](https://github.com/travelingflwr/agentpad)'s views, and show when it's installed.

**Gadwall never deletes anything.** Closing a place only takes it out of the picker; its folder is never touched.

A kind's tracked folders (`track` below) are given to the agent with `--add-dir`, so a case's thread can read its share too. Claude Code and Codex take that flag; OpenCode doesn't, so it starts in the folder only.

### The panel

**Show or Hide the Panel** (`Ctrl-A X`) floats Gadwall over the left of the tab; `Ctrl-A →` and `Ctrl-A ←` dock it at that side of the tab. The same keys again hide it, and the other arrow moves it across. It's a native Rex block, not a terminal, and takes its colors from your Rex theme. Five views:

| View | What's in it | Enter |
| --- | --- | --- |
| Now | Every agent in this session that reports its status: ◆ needs you, ✖ trouble, ● done, ◐ working, ○ idle | Go to its pane |
| Today | Today's Board | Start an agent there |
| Threads | Agent threads, on every host | Go to the thread |
| Places | Every place | Start an agent there |
| Tidy | What Tidy Up found | Pick a fix |

An agent's card grows as it has more to say. Once it has done more than one thing, it shows how much of the time it was working, a timeline of its states (the bottom line says how long it covers, up to 3 hours) and, for a card that wants you or is picked, its last steps: `◐ 22m → ◆ 12m → ◐ 16s`. Rex keeps only an agent's current state, so the panel writes down each change while it's open; a panel that has just opened has no history yet.

The panel is quiet on purpose: thin lines, and a pill of color only around the name of an agent that needs you or is in trouble, or the card you've picked.

The duck at the bottom is **Ruckus**, a gadwall, drawn faintly wherever the cards leave room. Ruckus is on watch while agents work, naps when they're idle, is pleased when one is done, ruffled when one is in trouble, and wants you when an agent does. Click for a quack.

Move with `←` `→` or `1`–`5`, `↑` `↓` or `j` `k`, `Enter`, `r` to gather again and `Esc` to close, or click. `gad panel refresh` gathers the views in the background, so an offline host never holds up the panel. The Tail and Gadwall for iPhone and Mac use the same shapes and colors.

Change or drop the key with `require("gadwall").setup{ panel_key = "ctrl+a>g" }` (or `false`); `panel_right_key` and `panel_left_key` are the docking keys.

## The Surface

`gad surface open` (or **Open Surface…** in the palette, or **Surface** in the manager's bar) shows a page of cards that keeps itself current while the manager runs:

- **Weather** for each `[[surface.place]]`, from the National Weather Service, every 30 minutes: the next few periods, with freezing, very hot, wet and windy periods flagged, and any active alerts.
- **Aviation** for each of `airports`, from aviationweather.gov: the current report (METAR) with its flight category every 15 minutes, and the forecast (TAF) every hour.
- **Topics** (`[[surface.topic]]`, each with `name`, `every` (default 12h) and optionally `model`): Claude searches the web for what's new and picks at most five items, each with why. Only web search and fetch are allowed. Each topic has its own knowledge folder, like Rex's below; `gad surface kb` lists them.
- **Rex**, with `rex = true`: Claude (the `model`, default sonnet) reads the Rex changelog and community through the superlogical server every `rex_every` (default 3h) and picks at most five things worth your attention, each with why. What it knows and how it judges is in a knowledge folder of Markdown files, written like a skill (`gad surface kb` prints where): `SKILL.md` (the job), `about.md` (you), `lessons.md` (what your reactions taught). Tuning is editing those, so a smaller model can take over by changing `model` once its picks match. Each run's model, cost and note go to `runs.jsonl` in the state folder.
- **Shadow runs**: `shadow_model` (in `[surface]` for Rex, or on a topic) runs a second model after each look, with the same prompt, tools and budget. Its picks are never shown; each pair goes to `surface/shadow.jsonl` in the state folder (prompt hash, Rex versions, both models' cards, notes and costs), with both runs' tool results in `surface/shadow/`, so you can see whether a smaller model could take over. Shadow runs are marked `"shadow": true` in `runs.jsonl`.

Every card says why it's there, when its information is from, and when its source was checked and will be next. A source that misses its check is marked late and its cards fade: a page that stops changing is broken, and says so. **Useful**, **Less of this** and **Not this** on each card are kept in `reactions.jsonl` for tuning, and any of them moves the card to **Handled**, like inbox zero. Claude's picks and weather alerts stay handled; a forecast or airport report comes back when something new happens (a higher level, a different flag or flight category, or a new day). **Undo** in the Handled list brings a card back. Clear them all and the page says so, with a line of its own. `gad surface` prints the cards.

```toml
[surface]
airports = ["PHX", "SEA"]
rex      = true

[[surface.topic]]
name  = "Post-quantum cryptography"
every = "12h"

[[surface.place]]
name = "Vernon"
why  = "the cabin"
lat  = 34.2648
lon  = -109.6965
```

## Life areas

`gad life` sets up six areas besides code, each a kind with its folder under `~/Life` and a template whose `AGENTS.md` gives the agent its job there. It leaves alone any file or kind you already have, keeps the old config as `config.toml.bak`, and can run again safely.

| Area | Kind | A place is | Special |
|---|---|---|---|
| Creative | `creative` | a story, a design, a song | drafts kept apart from notes |
| Cabin | `cabin` | a job: winterizing, the deck | plan, materials, and a log of lessons for next season |
| Outdoors | `trip` | `2027-05-14 Moab` | **dated**: on Today 30, 7 and 1 days ahead; route and gear lists |
| Home | `chore` | the furnace filter, the gutters | **repeats**: due again 90 days after **Done** (`gad every <chore> 30d` for its own interval) |
| Events | `event` | `2027-06-14 Anniversary` | **dated**; plan and bookings with cancel-by dates |
| Dreaming | `dream` | a subject: AI and society | **quiet**; every conversation indexed and continuable (below) |

What these add to a kind:

- `dated = true`, `lead = ["30d", "7d", "1d"]`: a place named for its date comes up on Today under **Coming up** within its longest lead time, and Tidy Up asks to close it once the day has passed.
- `every = "90d"`: due that long after it was last marked done (`gad done`, or **Done** in the manager); never done means due now.
- `quiet = true`: never stale or in Tidy Up; Today's **On your mind** brings one back instead.

Today caps what's merely recent (unfinished, this week) at three per area, so code doesn't crowd out the cabin; what's due is never capped. The manager's Places view shows each area with a count of what needs you.

## Dreaming

Dreaming is for long conversations with Claude about big things: AI and society, aspirations, what a good life is. Each **subject** is a folder in `~/Life/Dreaming`, made from a template whose `AGENTS.md` asks Claude to be a thinking partner rather than a task list, to read the notes and where you left off first, and to add each conversation's summary to `conversations.md`.

- **Every conversation is indexed.** Atuin captures each one started in the subject's folder; `gad talks <subject>`, Think… and the manager's place view list them, newest first.
- **Any of them can be continued.** Continue opens a tab in the Dreaming topic running `atuin resume`, with the whole conversation.
- **Earlier conversations can be brought in.** Bring In a Conversation… (in Think…, or the search box on a subject in the manager) searches the words of every conversation Atuin has, from any folder, and links the one you pick to the subject (`gad find`, `gad link`). It's listed and continued there like the rest.
- **It never nags.** The kind is `quiet`: never stale, never in Tidy Up. Instead Today has an **On your mind** line, a different subject each day, from those not talked about in the last three days.

```toml
[[kind]]
name     = "dream"
plural   = "Dreaming"
roots    = ["~/Life/Dreaming"]
detect   = "any"
create   = true
template = "~/Life/Dreaming/.template"   # copy templates/dream from this repo
quiet    = true
```

## The manager

`gad ui` (or `gad gui`, or **Open Manager…** in the palette) opens a page in a [Ladybird](https://ladybird.org) pane beside yours, with five views:

- **Today:** the board, with Open and New Thread on each line.
- **Places:** filter by text, kind and status. Open a place to see its folder, git state, README line and every conversation in it (each with Continue), and to change its note, tags, status or severity, or start a thread in it.
- **Threads:** by machine, then topic. **Show** brings a thread up in the Rex app chosen under **Show in**.
- **Tidy Up:** threads to archive, then places, each with its fixes as buttons.
- **Setup:** your kinds, the health check (`gad doctor`), and an editor for the config that checks it before saving and keeps the old one as `config.toml.bak`.

The page is served by `gad serve`, which `gad ui` starts when it isn't running, on `127.0.0.1:7357`. Each change it makes runs `gad` itself with one of a short list of commands, so it can do nothing the command line can't. Each page carries a token that the server requires on every call, and the server refuses requests addressed to any other host name, so another web page can't drive it.

On a Mac, `gad autostart on` starts the manager at login and restarts it if it stops (a launchd agent, run with the PATH of the shell that turned it on); `gad autostart off` undoes it. The server makes a new token each time it starts; an open page fetches the new one by itself.

## Install

```sh
go build -o ~/.local/bin/gad .
ln -s "$PWD/gadwall.lua" ~/.config/rex/gadwall.lua
ln -s "$PWD/gadwall_panel.lua" ~/.config/rex/gadwall_panel.lua   # the panel; needs Rex server 1.1
ln -s "$PWD/plumage.lua" ~/.config/rex/plumage.lua               # how the panel looks
```

Then add this line to `~/.config/rex/init.lua`:

```lua
pcall(require, "gadwall")
```

Gadwall needs Rex, and Atuin 18.24 or later with Threads turned on (`atuin hook install claude`) for thread titles and last activity. Without Atuin it still works; threads just have no titles, and places only know their last commit. `gad doctor` checks the setup.

## Configure

You don't need a config to start: with none, there's one kind, `project`, in `~/Projects`. `gad config init` writes an example to `~/.config/gadwall/config.toml` (`%APPDATA%\gadwall` on Windows). You can also edit it in the manager's Setup view.

```toml
stale_after = "90d"                  # no thread or commit for this long: Tidy Up asks about it
thread_quiet = "14d"                 # a thread's tab this quiet: Tidy Up offers to archive it
rex_hosts = ["Mallard"]              # Rex hosts whose tabs Go to Thread looks at; default: every host Rex knows

[[kind]]
name  = "project"
roots = ["~/Projects"]
detect = "git"                       # git: repositories only. any: every folder.

[[kind]]
name     = "case"
host     = "wsl"                     # in this machine's WSL ("wsl:Ubuntu" for a named distro)
roots    = ["~/Cases"]
detect   = "any"
match    = '^\d{6,}'
create   = true
template = "~/Cases/.template"
track    = ["/mnt/t/upload/{number}"]   # given to the agent with --add-dir; {name} and {number}
related  = "RELATED"                 # numbers in this file get their tracked folders too
cadence  = { 1 = "24h", 2 = "48h", 3 = "5d", 4 = "7d" }
```

The panel has an easter egg or two, and they stay out of the way of anything that needs you. `GADWALL_EGGS=0` in the Rex server's environment turns them off.

Notes, tags, statuses and due dates are kept in `~/.local/state/gadwall/places.json` (`%LOCALAPPDATA%\gadwall` on Windows), on the machine they belong to.

## Other machines

**Threads** on other machines are reached through Rex: Gadwall asks each Rex host what's in its tabs with `rex -S <host>`, using the connection Rex already has.

**Places** on other machines go over SSH, because Rex has no way to run a command on another host and return its output. Each machine runs its own `gad`, which owns the places whose folders are there. Name the other machines in your config:

```toml
[[machine]]
name = "mallard"
ssh  = "mallard"             # the ssh destination; default: name
gad  = "~/.local/bin/gad"    # gad there; this is the default
```

Your `gad` asks each machine's `gad` for its places in one SSH call (`gad export`), and sends each change to the machine that owns the place, whose `gad` makes it: a note, park or close, or `gad new --machine mallard case 123`.

- **Nothing is copied between machines,** so nothing needs syncing.
- **A machine that can't be reached** shows the last list it sent, marked *offline*, and can't be changed until it's back.
- **Each machine needs** `gad` and its own config, and `ssh <name>` must work without a password.

Install on a Linux machine from here:

```sh
GOOS=linux GOARCH=amd64 go build -o gad-linux . && scp gad-linux mallard:.local/bin/gad
gad doctor        # checks each machine too
```

New Thread opens tabs on this machine; Move Thread carries one to another.

## Mac, Linux and Windows

- **Mac and Linux:** every kind runs on the local machine unless its config says otherwise.
- **Windows:** `gad` is a native Windows binary. A kind with `host = "wsl"` is reached inside the distro through `wsl.exe -d <distro> -- bash -lc …`, with arguments passed as arguments and never pasted into a script. Gadwall never walks the slow `\\wsl.localhost` share, and shows paths the way Windows opens them (`\\wsl.localhost\Ubuntu\home\…`). WSL is tested with fakes and the cross-compile only, not yet on a real machine, and threads in a WSL place aren't supported yet.
- **Shares:** Gadwall checks whether a tracked folder can be reached, with a timeout. It never lists what's in it.

On Linux there is also a window of its own for talking to your agents, made
for Omarchy: see [linux/README.md](linux/README.md).

## Command line

```
gad ls [--kind K] [--all] [--json]     everything, most pressing first
gad board [--json]                     today: overdue, due soon, unfinished, active this week
gad check [--json] [--reach]           what needs tidying up
gad threads [--json]                   agent threads in Rex tabs, on every host, newest first
gad threads new --dir DIR (--session ID | --topic NAME) [--agent claude|codex|opencode] [--add-dir D]…
gad threads move --window W --to HOST [--host H]
gad threads close --session S --window W [--host H]
gad threads tidy [--json]              tabs worth archiving
gad threads resume --conv ID --dir DIR (--session ID | --topic NAME)
gad life [--root ~/Life]               set up the life areas
gad done <chore>   gad every <chore> 30d
gad talks <place> [--json]             every conversation captured in a place's folder
gad think                              Dreaming's subjects, most recently talked about first
gad resolve <place|folder>             where a thread in it works: its folder and tracked ones
gad new <kind> <name> [--sev N] [--machine M]
gad note <place> [text…]   gad tag <place> +a -b
gad park | open | close <place>        gad sev <place> N   gad updated <place>
gad ui   gad serve   gad autostart   gad kinds   gad browse   gad config [init]   gad doctor
```

`gad help` lists everything.

## Tests

```sh
go test ./...                               # a fake atuin and temporary home folders
GOOS=windows GOARCH=amd64 go build -o /dev/null .
```

## History

Gadwall began in November 2026 as t3p, an index of work in [T3 Code](https://github.com/pingdotgg/t3code) driven from Rex through tr3x, and as a replacement for [rex-projects](https://github.com/almonk/rex-projects). In December 2026 it left T3 entirely: Rex now holds and resumes the agents' tabs, Atuin knows their conversations, and Gadwall is the layer that ties them to your work. `legacy/` keeps the first Lua-only version for reference.

## License

MIT. See [LICENSE](LICENSE).
