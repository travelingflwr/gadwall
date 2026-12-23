-- Plumage: how our blocks in Rex look. Calm by default; color means something.
--
--   local ui = require("plumage")
--   ui.line(frame, 1, { { " Title", nil, "bold" } }, { { "3m ", "green" } })
--
-- It draws and measures, and holds no state: what's picked, scrolled or open is
-- the block's business. A piece of text is { text, color, look }. Without a
-- color it's the theme's own text color.
--
-- Every color is a terminal color name, so a block follows the Rex theme.
-- Please keep hex colors out. The Lua block API (rex.tui) is experimental, so
-- everything that touches it is in "Rex" just below.
--
-- Rex's Lua is gopher-lua (5.1). A gsub inside a ".." expression has made it
-- panic, so gsub results go into locals here.
local M = { version = "0.7.1" }

--------------------------------------------------------------------- Rex

local new_style, measure = rex.tui.style, rex.text

function M.width(s) return measure.width(s) end

-- Cuts text to a width, with an ellipsis when something was cut.
function M.fit(s, width)
  if width < 1 then return "" end
  return measure.width(s) > width and measure.truncate(s, width, "…") or s
end

function M.pad(s, width) return measure.pad(s, width) end

-- "chip" swaps text and background: its text takes the theme's background
-- color, so it reads on any theme.
M.looks = {
  plain = {}, bold = { bold = true }, dim = { dim = true }, chip = { bold = true, reverse = true },
  note = { italic = true }, soft = { italic = true, dim = true },
}

local styles = {}
function M.paint(s, color, look)
  look = look or "plain"
  local key = (color or "") .. "/" .. look
  if not styles[key] then
    local st = { fg = color }
    for k, v in pairs(M.looks[look] or error("plumage: no look named " .. tostring(look), 2)) do st[k] = v end
    styles[key] = new_style(st)
  end
  return styles[key](s)
end

-- Draws one full-width line: `left`, a gap, then `right`. The left is cut to
-- fit. A line outside the frame is skipped, so callers needn't check.
function M.line(frame, y, left, right)
  if y < 1 or y > frame.height then return end
  local room = frame.width
  for _, p in ipairs(right or {}) do room = room - M.width(p[1]) end
  local out = {}
  local function add(s, color, look)
    if s ~= "" then out[#out + 1] = M.paint(s, color, look) end
  end
  for _, p in ipairs(left or {}) do
    local s = M.fit(p[1], room)
    room = room - M.width(s)
    add(s, p[2], p[3])
  end
  if room > 0 then add((" "):rep(room)) end
  for _, p in ipairs(right or {}) do add(p[1], p[2], p[3]) end
  frame:print(1, y, unpack(out))
end

------------------------------------------------------------------ meaning

-- What an agent is doing. The same five on Mac and iPhone (NodKit's
-- AgentLook). The shapes differ, so a state never rests on color alone.
-- `loud` is for the two that want a person.
M.states = {
  blocked = { rank = 1, title = "Needs you", word = "needs you", icon = "◆", color = "magenta", loud = true },
  error   = { rank = 2, title = "Trouble",   word = "error",     icon = "✖", color = "red", loud = true },
  done    = { rank = 3, title = "Done",      word = "done",      icon = "●", color = "green" },
  working = { rank = 4, title = "Working",   word = "working",   icon = "◐", color = "yellow" },
  idle    = { rank = 5, title = "Idle",      word = "idle",      icon = "○", color = "blue" },
}
M.order = { "blocked", "error", "done", "working", "idle" }

function M.state(name) return M.states[name] or M.states.idle end

-- For things that aren't agents.
M.tones = {
  alert = { icon = "◆", color = "red" }, warn = { icon = "▲", color = "magenta" },
  busy = { icon = "◐", color = "yellow" }, good = { icon = "●", color = "green" },
  calm = { icon = "○", color = "blue" },
}

function M.tone(name) return M.tones[name] or M.tones.calm end

M.rainbow = { "red", "yellow", "green", "cyan", "blue", "magenta" }

------------------------------------------------------------------ words

-- How long ago, for a corner: "now", "4m", "2h", "3d".
function M.ago(seconds)
  if seconds < 60 then return "now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

-- How long something took: "16s", "22m", "3h".
function M.took(seconds)
  seconds = math.max(0, seconds) -- Rex's clock can be a moment ahead
  if seconds < 60 then return math.floor(seconds) .. "s" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  return math.floor(seconds / 3600) .. "h"
end

-- At most `most` lines, broken between words. The last takes whatever is left,
-- for the line that draws it to cut.
function M.wrap(s, width, most)
  local out, now = {}, ""
  for word in s:gmatch("%S+") do
    local longer = now == "" and word or now .. " " .. word
    if now == "" or #out == most - 1 or M.width(longer) <= width then now = longer
    else out[#out + 1] = now; now = word end
  end
  if now ~= "" then out[#out + 1] = now end
  return out
end

-- A block draws in the terminal's font, but Unicode has alphabets that look
-- like other fonts. Sections stay plain: these are wide, and a screen reader
-- may spell them out.
M.faces = {
  { name = "Plain" }, { name = "Outline", upper = 0x1D538, lower = 0x1D552 },
  { name = "Sans", upper = 0x1D5D4, lower = 0x1D5EE },
  { name = "Slanted", upper = 0x1D63C, lower = 0x1D656 }, { name = "Serif", upper = 0x1D400, lower = 0x1D41A },
  { name = "Typewriter", upper = 0x1D670, lower = 0x1D68A },
}
-- The outline capitals Unicode had already put elsewhere.
local MOVED = { [0x1D53A] = 0x2102, [0x1D53F] = 0x210D, [0x1D545] = 0x2115, [0x1D547] = 0x2119,
  [0x1D548] = 0x211A, [0x1D549] = 0x211D, [0x1D551] = 0x2124 }

local function glyph(c) -- a code point as UTF-8
  local floor, char = math.floor, string.char
  if c < 0x10000 then return char(224 + floor(c / 4096), 128 + floor(c / 64) % 64, 128 + c % 64) end
  return char(240 + floor(c / 262144), 128 + floor(c / 4096) % 64, 128 + floor(c / 64) % 64, 128 + c % 64)
end

function M.heading(s, face_name)
  local face = M.faces[1]
  for _, f in ipairs(M.faces) do if f.name == face_name then face = f end end
  if not face.upper then return s end
  -- These letters come from other fonts and are wider than a cell, so each gets two.
  local out = s:gsub(".", function(ch)
    if not ch:find("%a") then return ch .. " " end
    local b = ch:byte()
    local c = b < 97 and face.upper + b - 65 or face.lower + b - 97
    return glyph(MOVED[c] or c) .. " "
  end)
  return out
end

------------------------------------------------------------------- pieces
-- These return lists of pieces, to go in a line.

-- Joins lists of pieces into one.
function M.join(...)
  local out = {}
  for _, list in ipairs{ ... } do for _, p in ipairs(list) do out[#out + 1] = p end end
  return out
end

-- A short fill with round ends, two cells wider than its text. The loudest
-- thing there is: for what wants a person, and what they've picked.
function M.pill(s, color)
  return { { "\238\130\182", color }, { s, color, "chip" }, { "\238\130\180", color } }
end

-- ◆1 ◐2 from { blocked = 1, working = 2 }. `only` limits it to some states.
function M.counts(by_state, only)
  local out = {}
  for _, id in ipairs(only or M.order) do
    local s = M.states[id]
    if (by_state[id] or 0) > 0 then out[#out + 1] = { s.icon .. M.say_count(by_state[id]) .. " ", s.color, "bold" } end
  end
  return out
end

-- Key hints: { { "⏎", "go", "green" }, ... }.
function M.hints(keys)
  local out = { { " " } }
  for _, k in ipairs(keys) do
    out[#out + 1] = { k[1], k[3] or "blue", "bold" }
    out[#out + 1] = { " " .. k[2] .. " ", nil, "dim" }
  end
  return out
end

-- History ---------------------------------------------------------------
-- A log is a list of { state, at }, oldest first: each time the state changed.

-- The seconds that a group of timelines should share, so they line up: the
-- shortest of these that holds everything.
function M.span(logs, now)
  local oldest = now
  for _, log in ipairs(logs) do if log[1] then oldest = math.min(oldest, log[1].at) end end
  for _, m in ipairs{ 5, 15, 30, 60, 180 } do if now - oldest <= m * 60 then return m * 60 end end
  return 180 * 60
end

-- States over time, a cell per slice: ··──━━◆━━◐
function M.timeline(log, now, span, columns)
  local pieces, from, shown = {}, now - span, nil
  local step = span / columns
  for i = 1, columns do
    local a, b, best = from + (i - 1) * step, from + i * step, nil
    -- A cell can hold several states: the one that wanted you most shows.
    for n, e in ipairs(log) do
      local till = log[n + 1] and log[n + 1].at or now + 1
      if e.at < b and till > a and (not best or M.state(e.state).rank < M.state(best).rank) then best = e.state end
    end
    if i == columns and #log > 0 then best = log[#log].state end
    local s = best and M.state(best)
    if not s then pieces[i] = { "·", nil, "dim" }
    elseif i == columns or (s.loud and best ~= shown) then pieces[i] = { s.icon, s.color, "bold" }
    else pieces[i] = { (s.loud or best == "working") and "━" or "─", s.color } end
    shown = best
  end
  return pieces
end

-- A bar of eight cells and its percentage: ━━━━──── 50% working
-- Say what it measures with `label`, unless the line already does.
function M.meter(share, color, label)
  share = math.max(0, math.min(1, share))
  local on = math.floor(share * 8 + 0.5)
  return { { ("━"):rep(on), color or "yellow" }, { ("─"):rep(8 - on), nil, "dim" },
    { ("%4d%% "):format(math.floor(share * 100 + 0.5)) .. (label and label .. " " or ""), nil, "dim" } }
end

-- How much of the span was spent in a state, 0 to 1.
function M.share(log, now, span, state)
  local part, all = 0, 0
  for n, e in ipairs(log) do
    local a, b = math.max(e.at, now - span), log[n + 1] and log[n + 1].at or now
    if b > a then
      all = all + b - a
      if e.state == (state or "working") then part = part + b - a end
    end
  end
  return all > 0 and part / all or 0
end

-- The last steps that fit, newest at the right: ◐ 22m → ◆ 12m → ◐ 16s
function M.flow(log, now, width)
  local steps, used = {}, 0
  for n = #log, 1, -1 do
    local s, till = M.state(log[n].state), log[n + 1] and log[n + 1].at or now
    local step = s.icon .. " " .. M.took(till - log[n].at)
    local arrow = steps[1] and " → " or ""
    local more = n > 1 and 2 or 0 -- room for the "… " that says there's more
    if used + M.width(step .. arrow) + more > width then
      table.insert(steps, 1, { "… ", nil, "dim" })
      break
    end
    used = used + M.width(step .. arrow)
    if arrow ~= "" then table.insert(steps, 1, { arrow, nil, "dim" }) end
    table.insert(steps, 1, { step, s.color, s.loud and "bold" or nil })
  end
  return steps
end

-------------------------------------------------------------------- parts
-- These draw into a frame.

local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
function M.spinner(n) return SPIN[n % #SPIN + 1] end

-- The thin rainbow under a title.
function M.rule(frame, y, colors)
  colors = colors or M.rainbow
  local pieces, from = {}, 0
  for i, color in ipairs(colors) do
    local to = math.floor(frame.width * i / #colors)
    if color == "octarine" then pieces[i] = { ("┄"):rep(to - from), nil, "dim" } -- see M.octarine
    else pieces[i] = { ("─"):rep(to - from), color } end
    from = to
  end
  M.line(frame, y, pieces)
end

-- Tabs: a list of { id, title, alert = color }. The one that's `on` is a pill.
-- The others shorten to two letters when they don't all fit. Returns where
-- each one is, for M.hit.
function M.tabs(frame, y, list, on, color)
  local total = 0
  for _, t in ipairs(list) do total = total + M.width(t.title) + 2 end
  local short = total > frame.width
  local pieces, spots, x = {}, {}, 1
  for _, t in ipairs(list) do
    local title = t.title
    if short and t.id ~= on then title = measure.truncate(title, 2, "") end
    if t.id == on then pieces = M.join(pieces, M.pill(title, color or "yellow"))
    else pieces[#pieces + 1] = { " " .. title .. " ", t.alert, t.alert and "bold" or "dim" } end
    local wide = M.width(title) + 2
    spots[#spots + 1] = { id = t.id, from = x, to = x + wide - 1 }
    x = x + wide
  end
  M.line(frame, y, pieces)
  return spots
end

-- The id of the tab at x, if any.
function M.hit(spots, x)
  for _, t in ipairs(spots or {}) do if x >= t.from and x <= t.to then return t.id end end
end

-- The name of a group of cards, and how many it has.
function M.section(frame, y, title, count, color)
  M.line(frame, y, { { " " .. title, color, "bold" }, { count and "  " .. count or "", nil, "dim" } })
end

-- What an agent's card says under its title, as lines for M.card:
-- { tag, word, color, text, log, now, span, more, width }. `more` is for a
-- card that wants you or is picked. No history, no timeline. Leave `word` out
-- when the cards are grouped by state: the section has said it.
function M.agent_lines(a)
  local out, tag, word = {}, a.tag or "", a.word or ""
  local past = a.log and #a.log > 1
  if tag ~= "" or word ~= "" then
    local meter = past and M.meter(M.share(a.log, a.now, a.span), nil, a.width >= 40 and word == "" and "working" or nil) or nil
    local room = a.width - 4 -- after the card's edge
    for _, p in ipairs(meter or {}) do room = room - M.width(p[1]) end
    if meter then room = room - 1 end -- so the name never touches the meter
    local name = M.fit(tag, room)
    local gap = name ~= "" and word ~= "" and "  " or ""
    if room - M.width(name .. gap) < 1 then gap, word = "", "" end -- no room for the word
    out[#out + 1] = { { { name, nil, a.more and "plain" or "dim" }, { gap },
      { M.fit(word, room - M.width(name .. gap)), a.color, a.more and "bold" or nil } }, meter }
  end
  for _, l in ipairs(M.wrap(a.text or "", a.width - 5, not a.log and 1 or a.more and 3 or 2)) do
    out[#out + 1] = { { { l, nil, a.more and "note" or "soft" } } }
  end
  if past then out[#out + 1] = { M.timeline(a.log, a.now, a.span, a.width - 5) } end
  if past and a.more then out[#out + 1] = { M.flow(a.log, a.now, a.width - 5) } end
  return out
end

-- A card: thin round edges, and a pill around the title only when `strong`.
-- { title, icon, color, when, strong, spin, lines, choices, at }
--   spin     a tick count, while it's working
--   lines    { left, right } pieces for each line under the title
--   choices  titles of an open menu, and `at`, the one that's picked
-- Returns its height, and the line its first choice is on.
function M.card(frame, y, c)
  local lines, choices = c.lines or {}, c.choices or {}
  local icon = c.spin and M.spinner(c.spin) or c.icon
  local when = { { (c.when or "") .. " ", c.color } }
  local title = M.fit(c.title, frame.width - 5 - M.width(when[1][1]))
  local left = { { #lines + #choices > 0 and "╭" or " ", c.color } }
  if c.strong then left = M.join(left, M.pill(icon .. " " .. title, c.color))
  else left = M.join(left, { { " " .. icon .. " ", c.color, "bold" }, { title .. " ", nil, "bold" } }) end
  M.line(frame, y, left, when)
  for i, l in ipairs(lines) do
    local last = i == #lines and #choices == 0
    M.line(frame, y + i, M.join({ { last and "╰   " or "│   ", c.color } }, l[1]), l[2])
  end
  local first = y + #lines + 1
  for i, choice in ipairs(choices) do
    local on = i == c.at
    M.line(frame, first + i - 1, { { i == #choices and "╰" or "│", c.color }, { on and " ❯ " or "   ", "green", "bold" },
      { choice, on and "green" or nil, on and "bold" or nil } })
  end
  return M.card_height(c), #choices > 0 and first or nil
end

function M.card_height(c) return 1 + #(c.lines or {}) + #(c.choices or {}) end

-- How far to scroll so that lines `top` to `bottom` show, moving as little as
-- possible from `scroll`.
function M.scroll_to(scroll, room, total, top, bottom)
  if bottom > scroll + room then scroll = bottom - room end
  if top < scroll then scroll = top end
  return math.max(0, math.min(scroll, total - room))
end

--------------------------------------------------------------------- eggs
-- Easter eggs. Rare, quiet, and never over something that wants you: a
-- block shows one only when nothing needs a person. M.eggs.off = true turns
-- them all off.

M.eggs = { off = false }

-- What to say at a moment. Pick one with `n`: a tick, a day, a count.
M.sayings = {
  empty = { -- nothing on the page
    "These aren't the droids you're looking for.",
    "It is pitch black. You are likely to be eaten by a grue.",
    "None more black.",
    "Great A'Tuin swims on. Nothing else stirs.",
    "Quiet. Too quiet.",
    "The spice must flow. It isn't, just now.",
    "Nobody here but us chickens.",
    "In space, no one can hear you idle.",
  },
  all_done = { -- every agent finished
    "End of line.", "So long, and thanks for all the fish.", "Be well.",
    "The Luggage has come home, on hundreds of little legs.",
    "I love it when a plan comes together.",
    "Mischief managed.",
    "That's all, folks!",
    "Achievement unlocked.",
  },
  stuck = { -- trouble that's sat a long while
    "I'm sorry, Dave. I'm afraid I can't do that.", "Hello, Cleveland!",
    "Crisis energy is building somewhere in New Crobuzon.",
    "Rincewind has run away. Again.",
    "Houston, we have a problem.",
    "It's a trap!",
    "I've got a bad feeling about this.",
  },
  crowd = { -- a great many agents
    "It's a UNIX system! I know this!", "The Construct Council is in session.",
    "The Weaver approves of this web.", "Ludicrous speed.",
    "We're gonna need a bigger boat.", "Resistance is futile.",
  },
  streams = { "Don't cross the streams." }, -- two agents, one file
  start = { "Hold on to your butts.", "Wake up, Neo…", "Shall we play a game?",
    "Punch it, Chewie.", "Engage.", "Let's light this candle." },
  broke = { -- a step that failed
    "The drummer has spontaneously combusted.",
    "It's such a fine line between stupid and clever.",
    "Don't look at the slake-moth. Use a mirror.",
    "Well, that's not supposed to happen.",
    "It's not a bug, it's a feature. (It's a bug.)",
    "Have you tried turning it off and on again?",
  },
  ok = { -- everything checked out
    "These go to eleven.", "Excellent.", "The octarine glows: only wizards and cats can see it.",
    "Make it so.", "Most impressive.",
  },
}

-- Some days have their own line, shown without anyone looking for it.
M.days = {
  ["03-14"] = "Happy Pi Day: 3.14159…",
  ["05-04"] = "May the Fourth be with you.",
  ["05-25"] = "Towel Day. Don't panic.",
  ["09-19"] = "Arr. Talk Like a Pirate Day, matey.",
  ["10-21"] = "Great Scott! It's Back to the Future Day.",
  ["10-31"] = "It is pitch black. Happy Halloween, from the grue.",
  ["11-11"] = "11/11: Nigel Tufnel Day. This one goes to eleven.",
  ["12-25"] = "Happy Hogswatch. The Hogfather is on his rounds.",
  ["12-31"] = "Auld lang syne. Same procedure as every year.",
}

-- Today's line, or nil. `t` is a time, for tests.
function M.day_line(t)
  if M.eggs.off then return nil end
  return M.days[os.date("%m-%d", t or os.time())]
end

function M.egg(moment, n)
  if M.eggs.off then return nil end
  local list = M.sayings[moment]
  if not list then return nil end
  return list[math.floor(n or 0) % #list + 1]
end

-- A number from two others that looks random, the same every time.
function M.hash(a, b)
  local x = (math.floor(a or 0) * 7919 + math.floor(b or 0) * 104729 + 12345) % 2147483629
  x = (x * 48271) % 2147483647
  return x
end

-- True about once in `odds` for `n`: for "rarely", decided the same way every
-- time for the same n, such as the day.
function M.lucky(n, odds)
  return not M.eggs.off and M.hash(n, odds) % odds == 0
end

-- The day, as a number, for eggs that come and go a day at a time.
function M.today() return math.floor(os.time() / 86400) end

-- Three seashells, one at a time, then back to none. How do they work?
local SHELLS = { "      ", "🐚    ", "🐚🐚  ", "🐚🐚🐚" }
function M.seashells(n) return SHELLS[math.floor(n / 3) % #SHELLS + 1] end

-- Wizards never say the number between seven and nine: saying it calls up
-- Bel-Shamharoth. So a count of it is written the safe way.
function M.say_count(n)
  if n == 8 and not M.eggs.off then return "7+1" end
  return tostring(n)
end

-- Octarine is the eighth color of the rainbow, the color of magic. A
-- terminal can't show it, so it's the one you can only just see.
M.octarine = { "red", "yellow", "green", "cyan", "blue", "magenta", "octarine" }

-- Digital rain over the whole frame. `tick` moves it, `seed` makes each
-- shower its own. Draw it for a few seconds, then go back to the page.
local RAIN = {}
for c in ("ｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ0123456789Z:.\"=*+-<>¦|"):gmatch("[%z\1-\127\194-\244][\128-\191]*") do
  RAIN[#RAIN + 1] = c
end
function M.matrix(frame, tick, seed)
  local h = frame.height
  for y = 1, h do
    local pieces, run, look, color = {}, "", nil, nil
    local function flush() if run ~= "" then pieces[#pieces + 1] = { run, color, look }; run = "" end end
    for x = 1, frame.width do
      local speed = M.hash(x, seed) % 3 + 1
      local len = M.hash(seed, x) % (h > 6 and 12 or 4) + 4
      local head = (tick * speed + M.hash(x * 31, seed)) % (h + len)
      local d = head - y
      local ch, c, l = " ", nil, nil
      if d >= 0 and d < len then
        ch = RAIN[M.hash(x * h + y, math.floor(tick / 2) + seed) % #RAIN + 1]
        if d == 0 then c, l = "white", "bold" elseif d < len / 2 then c, l = "green", "plain" else c, l = "green", "dim" end
      end
      if c ~= color or l ~= look then flush(); color, look = c, l end
      run = run .. ch
    end
    flush()
    M.line(frame, y, pieces)
  end
end

return M
