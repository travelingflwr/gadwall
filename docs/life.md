# Gadwall for the rest of life: a proposal

Status: built 2026-12-04 (`gad life`), except where marked. See the README's Life areas section for how to use it.

Gadwall already has what life areas need: **kinds** (each a folder of places), **Today** (what's due), **Tidy Up** (what's drifted) and **threads** (an agent working in a place's folder). This proposal gives each area a kind and adds three small things kinds can't do yet: **dates in names**, **chores that come back**, and **places that never nag**.

## The areas as kinds

| Area | Kind | A place is | Folder | What makes it special |
|---|---|---|---|---|
| Coding | `project` | a repository | `~/Projects` | git state, as today |
| Creative | `creative` | a piece: a story, a design, a song | `~/Life/Creative` | stale after 60 days (just a nudge); a draft-and-notes template |
| Cabin | `cabin` | a job at the cabin: winterize, deck, water system | `~/Life/Cabin` | a materials list and a log in the template; parked between seasons |
| Outdoors | `trip` | one trip or run: `2027-05-14 Moab` | `~/Life/Outdoors` | **dated**: on Today 30 days ahead; a gear and route template |
| Home | `chore` | a recurring job: furnace filter, gutters | `~/Life/Home` | **comes back**: due again `every` N days after you mark it done |
| Events | `event` | `2027-06-14 Anniversary` | `~/Life/Events` | **dated**, with lead times: a month out (plan), a week out (book), the day |
| Dreaming | `dream` | a subject Amy and Claude keep talking about: AI and society, aspirations | `~/Life/Dreaming` | **built**: every conversation indexed and continuable; never nags; Today brings one back |

The folders sit under `~/Life` so they sync and back up together, apart from code. Each is plain Markdown that you, an agent or any editor can read.

## Three additions to kinds

1. **Dated names** (`dated = true`). A folder whose name starts with a date (`2027-06-14 Anniversary`) is due on that date. `lead = ["30d", "7d", "1d"]` puts it on Today at each step: "Anniversary in 30 days: plan it." After the date it asks to be closed. This is for trips and events.
2. **Chores that come back** (`every = "90d"`). "Done" (the same button as "I've sent an update") sets the next due date. Home chores show up on Today when due and drop off once done. Nothing to track elsewhere.
3. **Places that never nag** (`quiet = true`). Never stale, never in Tidy Up, never overdue. Instead, Today has one line, **"Something you were thinking about"**: an older dream, a different one each day, with its last thread's title. One click starts a thread in it to pick the conversation back up.

## An agent that knows its job

Each kind's template carries an `AGENTS.md` (and `CLAUDE.md` pointing to it), so the agent starting in the folder knows its role there:

- **Cabin and Home:** keep `materials.md` and `log.md` current; when a job is done, write down what was learned for next season.
- **Trips:** keep the plan, gear list and route in one file; check the weather and road conditions when asked.
- **Events:** track ideas, bookings and confirmations; remind of lead times.
- **Creative:** keep drafts and notes apart; don't rewrite your work unless asked.
- **Dreaming:** be a thinking partner. Ask, reflect and remember. Don't turn it into tasks or plans unless asked. Keep `threads.md`, a short summary of each conversation, so the next one picks up where the last left off.

This puts the "deep thought discussions" in a place made for them: a folder that keeps what was said, a thread that resumes it, and Today bringing one back when you might have forgotten it.

## Surfaces

- **Today:** grouped by area, at most three per area so code doesn't crowd out the cabin, plus the "Something you were thinking about" line.
- **The manager:** an **Areas** strip at the top of Places (one chip per kind, with a count of what's due); the kind filter already does the rest.
- **The palette:** **New Trip…**, **New Event…** and **New Chore…** (kinds with `create = true` already get one), and **Think…**, which starts a thread in a dream (new or old) in a "Dreaming" topic.
- **Rex sessions:** one topic per area that's in use (Cabin, Outdoors, Dreaming), so life threads don't mix with code topics.

## Order to build

1. `dated`, `every` and `quiet` in kinds; Today grouped by area, with the resurfacing line.
2. Templates with `AGENTS.md` for each kind; `gad config init --life` writes the seven kinds and makes `~/Life/…` with templates.
3. Areas strip in the manager; Think… in the palette.

## Dreaming, as built (2026-12-04)

Amy's words: aspirations, but all of them Amy and Claude conversations about big things, AI and society, deep thought; tracked and indexed, and able to be continued.

- A subject is a folder; its template's `AGENTS.md` makes Claude a thinking partner and the keeper of `conversations.md` and `notes.md`.
- Atuin indexes every conversation in the folder; **Think…**, `gad talks` and the manager list them, and **Continue** resumes any of them in the Dreaming topic.
- `quiet = true`: no nagging; **On your mind** on Today instead.

At the deepest level this is what SupplicantCity was about: a continuity layer that lowers the cost of carrying many threads of thought. Rex is now SupplicantCity's supplicant: resident on the Mac, reaching every device, and able to bring up a pane, a page, a picker or a tab anywhere. The agent drives it, choosing what to bring forward and in what form, and Gadwall is the memory that tells the agent what's worth bringing. The difference from SupplicantCity is the agent's place in it. It isn't a reasoning layer behind the surfaces; it's a participant: doing the work in each place, thinking alongside in Dreaming, and keeping the record of what was said.

Earlier conversations from other folders can be brought in: found by their words through Atuin and linked to a subject. Conversations on claude.ai aren't in Atuin, so they can't be yet.
