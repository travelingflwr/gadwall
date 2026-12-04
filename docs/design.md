# Gadwall: design

Status: living document · updated 2026-12-04

## What it is

Gadwall ties your work to the agent threads working on it, in Rex. It knows your **places** (folders of work, sorted into kinds you name) and finds your **threads** (Claude Code, Codex or OpenCode conversations in Rex tabs), and offers what to do next with them: start a thread, jump to one, see what's due, tidy up.

It began as t3p, an index of work in T3 Code driven through tr3x. tr3x broke in ways that were expensive to fix (state went wrong after a wake, a server restart or an update; fixes went through someone else's repo; everything landed in one session). Rex now resumes Claude Code and Codex by itself after a restart, and the agents' own interfaces in a Rex tab are good enough, so on 2026-12-04 Gadwall left T3 and tr3x entirely. Work Claude stays with T3 Code, as its own fork, tested on Eider.

## Goals

- **iPad and Mac are equal.** Same look and same flow. The iPad gets extra care for streamlining.
- **Survive a restart, sleep or update with nothing to clean up.**
- **Session per topic,** with 2–3 long-lived topics running at once.
- **Places and threads are easy to start, find, move and tidy.**
- **Move a thread** to another machine, and later to another agent.
- **Small and fully ours.** Rex will keep changing, so lean on what Rex provides and keep our layer thin.
- **More than code.** Life areas, not just repositories (below).

## Not in scope

- Work Claude: a fork of T3 Code, a separate tool.
- A custom conversation renderer. Each agent's own interface is used as it is.
- The iPhone.

## Concepts

| Term | What it is | In Rex |
|---|---|---|
| **Place** | A folder of work: a repository, a case, a cabin plan. | A row in the palette and the manager. |
| **Kind** | What you call a sort of place (project, case, …), where those folders live, and what's special about them (template, due dates, tracked folders). | Config, per machine. |
| **Topic** | A long-lived area of work, such as Admin, Rex or Mac. Holds any mix of agents. | A Rex session with the topic's name, on each machine where it has threads. |
| **Thread** | One agent conversation started in a place's folder. | One tab in the topic's session. |
| **Machine** | Where a thread runs and where a place's folder is. **Nova** is home, **mallard** is overflow, **Eider** (a VM on Nova) tests the Work Claude fork. | A Rex host. |

## How it fits together

```
iPad / Mac Rex app
   │  palette actions (gadwall.lua) and the manager page (gad ui)
   ▼
Rex server on Nova ──── rex -S ──── Rex server on mallard
   │  sessions = topics                    │  sessions = topics (mirrors)
   │  tabs = threads running agents        │
   │  resumes them after restarts          │
   ▼                                       ▼
gad on Nova (home)  ◄──────── ssh ───────  gad on mallard (owns its places)
        ▲                                        ▲
        └──────── Atuin Threads (synced) ────────┘
```

- **Rex** owns sessions, tabs, resuming, and the connection between machines for threads. We never re-create what Rex restores.
- **The agents** own their conversations: Claude Code in `~/.claude/projects/<folder>/<id>.jsonl`, Codex in its own store.
- **Atuin** captures every conversation and syncs it between machines: titles, last activity, search, and resuming one elsewhere.
- **gad** owns only what nobody else knows: the kinds, and each place's note, tags, status, severity and due date. Threads aren't stored: every listing reconciles from Rex (`rex ls` and each pane's resume record, on each host) and Atuin. Storing them was what tr3x got wrong.
- **Rex is the transport for threads.** gad reaches another machine's sessions and tabs with `rex -S <host>`.
- **Places on other machines go over SSH** (`ssh <machine> gad export --local`). Rex can't run a command on another host and return its output: `rex -S Mallard do -e …` runs its Lua on the calling machine. If Rex adds that, places move onto it and SSH drops out.

## What it does

| Action | State | What happens |
|---|---|---|
| **New Thread…** | built | Pick a topic (or a new one), a place and an agent. Opens a tab in the topic's session, running the agent in the place's folder (with the kind's tracked folders as `--add-dir`). Nova only; to work elsewhere, start here and Move. |
| **Go to Thread…** | built | Lists threads across topics and machines with title and last activity, and jumps to one. |
| **Resume** | Rex does it | After a restart, Rex reruns `claude --resume <id>` in the same tab. Gadwall reconciles and changes nothing. |
| **Today, Tidy Up, Manage** | built | The board, stale and overdue places with fixes, and a place's note, tags, status and severity. |
| **The manager** | built | All of the above in a page beside your pane (`gad ui`). |
| **Move Thread…** | built | Another machine: open a tab in the topic's session there through `rex -S`, in the mapped folder (`/Users/amyde/X` → `/home/amyde/X`, made if missing), running `atuin resume <id>`. A repository missing there is cloned from its origin; uncommitted or unpushed work here is warned about. Then offer to close the original tab; closing is the default, since two live copies of one conversation fork it. Tested Nova → Mallard 2026-12-04. |
| **Tidy Up for threads** | built | Archive tabs: a conversation open twice, a closed or parked place, quiet for `thread_quiet` (14d). Merged branches are still to do. See below. |
| **Hand Off…** | later | The same as Move, into another agent: `atuin resume --in codex` in a new tab of the same topic. |
| **Map** | later | A picture of topics → threads → places. |
| **Overflow** | later | Suggest mallard when Nova is busy. |
| **Drafts** | later | Keep an unsent reply. Atuin doesn't cover this. |

## Cleanup: archive, never delete

A thread is a candidate when any of these hold, with the thresholds configurable:

- no activity for N days (`stale_after`);
- its branch is merged, or its worktree is gone;
- its place is closed or parked;
- its tab was closed while the conversation stayed.

**Archiving** closes the tab and keeps everything. An archived thread can be reopened with `--resume` or `atuin resume`. Nothing is ever deleted unless you ask. Claude Code's `cleanupPeriodDays` is 3650 on all four machines since 2026-11-28, so transcripts outlive archiving; Atuin keeps a second copy.

## Atuin

Since 18.24, Atuin has **Threads** as well as shell history: it captures Claude Code, Codex and OpenCode sessions (opt-in), syncs them end to end encrypted, resumes one on another machine or in another agent, and lets agents search past sessions (`atuin mcp`). That is Move and Hand Off, built and maintained by someone else, so Gadwall doesn't build its own.

Learned by installing 18.25.1 on Nova and mallard (2026-11-26):

- **Capture** uses agent hooks (`atuin hook install claude`), and `atuin threads import` brings in older sessions.
- **Scriptable:** `atuin resume <id or unique prefix>` resumes without the picker; `--print` gives the command instead of running it.
- **Cross-agent:** `--in codex` writes the thread out as a new session of that agent with the full history.
- **Branches:** a thread continued separately on two machines becomes branches; `--branch`, `--switch` and `--fork` choose between them.
- **Sync works:** mallard lists the same threads as Nova.
- **Dry run, Nova → mallard:** `atuin resume <id> --print` on mallard rebuilt a Nova session and printed `cd -- … && claude --resume <id>`. The folder didn't exist there, so Atuin fell back to the current one: Gadwall maps the folder and runs the resume from inside it.
- `atuin threads list --style ndjson` answers in about 20 ms, so Gadwall asks it on every listing for each place's last activity.

Still to test: a full move with a real turn on mallard, and `--in codex`.

## Life areas

Beyond code, Gadwall should hold the rest of life (the user's list, 2026-12-04):

1. Coding projects
2. Creative projects
3. Cabin
4. Offroad and outdoor planning
5. House and home chores
6. Events and anniversaries
7. Dreaming: life and deep-thought discussions (more to come)

Most of these are plain folders of notes, lists and plans, with an agent to think alongside. Each becomes a kind; what's due and what's been on your mind come up on the surfaces (Today, the manager, the palette). A proposal follows once Move Thread and thread tidying are in.

## Risks and open questions

- **Go to Thread across hosts:** Rex can't yet select a session on another host from this one. Jumping to a mallard thread from Nova may need the sessions bar for now.
- **Two sessions with the same name:** do mirrored topics read as one topic on the iPad, or as clutter?
- **A turn running when the server restarts is stopped.** The conversation resumes; the work in progress doesn't continue.
- **Path differences** between Nova (macOS, `/Users/amyde`) and mallard (Linux, `/home/amyde`): Claude Code files conversations by folder path, so a move maps one home to the other.
- **Depending on Atuin:** a second moving part we don't own. Calls to it stay in one place (`threads.go`), so a file-copy fallback stays easy.
- **Rex keeps changing:** keep each Rex-facing piece small, in `gadwall.lua` or one Go file.
- **Hosts that don't answer** slow every thread listing by up to 20 seconds (Eider, when Parallels isn't running). `rex_hosts` in the config limits which hosts are asked.

## History

1. 2026-11-22: t3p, an index of T3 projects by kind, through tr3x.
2. 2026-11-26: Atuin spike; rexurrect removed; Go to Thread.
3. 2026-11-28: New Thread, topics as Rex sessions.
4. 2026-12-04: left T3 and tr3x; places are folders, activity comes from Atuin; the manager page; renamed Gadwall (`gad`).
