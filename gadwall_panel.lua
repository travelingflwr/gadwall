-- Gadwall's panel in Rex: who needs you now, and your work, in one block.
--
--   Now       agents in this Rex session, live from Rex
--   Today     overdue, due soon, unfinished, this week   (gad board)
--   Threads   agent threads on every machine             (gad threads)
--   Places    your work, by kind                         (gad ls)
--   Tidy      what's stale, with fixes                   (gad check)
--
-- Now is Rex's own events. The rest are snapshots that `gad panel refresh`
-- writes (panel.go): a block does one thing at a time, so it never waits for
-- gad. What a card says is decided there; this file only draws and moves.
--
-- Every color is one of the terminal's own (red, green, ...) and the background is
-- left alone, so the panel follows the Rex theme. Please keep hex colors out.
--
-- gadwall.lua declares this block and floats it (Ctrl-A X). The Lua block API is
-- experimental and undocumented, so a Rex update may break this. Rex's server
-- log names every field and event it doesn't accept.
local style, text = rex.tui.style, rex.text
local TERMINAL = "com.superlogical.terminal"

local Board = rex.block_type{ name = "gadwall.rex.panel", title = "Gadwall",
  options = { type = "object", properties = {
    session = { type = "string" },  -- the session to show
    panel = { type = "boolean" },   -- floating: closes once you pick something
    client = { type = "string" },   -- the Rex app that opened it
    gad = { type = "string" },      -- where the gad program is
    state = { type = "string" },    -- where gad keeps its snapshots
  } } }

local STATES = {
  blocked = { rank = 1, title = "Needs you", word = "needs you", icon = "◆", color = "magenta", loud = true },
  error   = { rank = 2, title = "Trouble",   word = "error",     icon = "✖", color = "red", loud = true },
  done    = { rank = 3, title = "Done",      word = "done",      icon = "●", color = "green" },
  working = { rank = 4, title = "Working",   word = "working",   icon = "◐", color = "yellow" },
  idle    = { rank = 5, title = "Idle",      word = "idle",      icon = "○", color = "blue" },
}
-- The tones gad gives its cards.
local TONES = {
  alert = { icon = "◆", color = "red" }, warn = { icon = "▲", color = "magenta" },
  busy = { icon = "◐", color = "yellow" }, good = { icon = "●", color = "green" },
  calm = { icon = "○", color = "blue" },
}
local VIEWS = {
  { id = "now", title = "Now", go = "go" },
  { id = "today", title = "Today", go = "start", none = "Nothing on the board today." },
  { id = "threads", title = "Threads", go = "go", none = "No agent threads are running." },
  { id = "places", title = "Places", go = "start", none = "No places yet." },
  { id = "tidy", title = "Tidy", go = "fix", none = "Nothing to tidy up." },
}
local STALE = 120 -- seconds before a view on screen is gathered again
local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local APPS = { ["claude-code"] = "bright_yellow", codex = "cyan", opencode = "blue", pi = "magenta" }
local OTHERS = { "cyan", "bright_magenta", "bright_blue", "bright_green", "bright_red" }

local function look(state) return STATES[state] or STATES.idle end

local function app_color(app)
  if APPS[app] then return APPS[app] end
  local sum = 0
  for i = 1, #app do sum = sum + app:byte(i) end
  return OTHERS[sum % #OTHERS + 1]
end

-- How a piece of text looks. "chip" swaps text and background: the text takes the
-- theme's background color, so it reads on any theme.
local LOOKS = {
  plain = {}, bold = { bold = true }, dim = { dim = true }, chip = { bold = true, reverse = true },
  note = { italic = true }, soft = { italic = true, dim = true },
}

-- A block can't choose a font: it draws in the terminal's. Unicode has whole
-- alphabets that look like other fonts, though, and those do for a heading.
-- F goes through them; a screen reader may spell them out, so "Plain" is one.
local function glyph(c) -- a code point as UTF-8
  local floor, char = math.floor, string.char
  if c < 0x10000 then return char(224 + floor(c / 4096), 128 + floor(c / 64) % 64, 128 + c % 64) end
  return char(240 + floor(c / 262144), 128 + floor(c / 4096) % 64, 128 + floor(c / 64) % 64, 128 + c % 64)
end
-- The outline capitals Unicode had already put elsewhere.
local MOVED = { [0x1D53A] = 0x2102, [0x1D53F] = 0x210D, [0x1D545] = 0x2115, [0x1D547] = 0x2119,
  [0x1D548] = 0x211A, [0x1D549] = 0x211D, [0x1D551] = 0x2124 }
local FACES = {
  { name = "Plain" }, { name = "Outline", upper = 0x1D538, lower = 0x1D552 },
  { name = "Sans", upper = 0x1D5D4, lower = 0x1D5EE },
  { name = "Slanted", upper = 0x1D63C, lower = 0x1D656 }, { name = "Serif", upper = 0x1D400, lower = 0x1D41A },
  { name = "Typewriter", upper = 0x1D670, lower = 0x1D68A },
}
local function face_of(self)
  for i, f in ipairs(FACES) do if f.name == self.state.heading then return i, f end end
  return 1, FACES[1]
end

local function heading(self, s)
  local _, face = face_of(self)
  if not face.upper then return s end
  -- These letters come from other fonts and are wider than a cell, so each gets two.
  return (s:gsub(".", function(ch)
    if not ch:find("%a") then return ch .. " " end
    local b = ch:byte()
    local c = b < 97 and face.upper + b - 65 or face.lower + b - 97
    return glyph(MOVED[c] or c) .. " "
  end))
end

-- GADWALL in letters two lines tall, when there's room.
local BIG = {
  { "█▀▀", "█▄█", "red" }, { "▄▀█", "█▀█", "yellow" }, { "█▀▄", "█▄▀", "green" }, { "█ █ █", "▀▄▀▄▀", "cyan" },
  { "▄▀█", "█▀█", "blue" }, { "█  ", "█▄▄", "magenta" }, { "█  ", "█▄▄", "red" },
}
local BIG_WIDTH = 30

local styles = {}
local function paint(s, color, how)
  local key = (color or "") .. "/" .. (how or "plain")
  if not styles[key] then
    local st = { fg = color }
    for k, v in pairs(LOOKS[how or "plain"]) do st[k] = v end
    styles[key] = style(st)
  end
  return styles[key](s)
end

local function fit(s, width)
  if width < 1 then return "" end
  return text.width(s) > width and text.truncate(s, width, "…") or s
end

-- Prints one full-width line: `left` pieces, a gap, then `right` pieces. Each
-- piece is { text, color, look }; no color means the theme's text color. `fill`
-- is a color to paint the whole line with. Pieces on the left are cut to fit.
-- A short fill with round ends (Powerline's half circles), as wide as its text
-- and two cells more.
local function pill(s, color)
  return { "\238\130\182", color }, { s, color, "chip" }, { "\238\130\180", color }
end

local function line(frame, y, left, right)
  if y < 1 or y > frame.height then return end
  local room = frame.width
  for _, p in ipairs(right or {}) do room = room - text.width(p[1]) end
  local out = {}
  local function add(s, color, how)
    if s == "" then return end
    out[#out + 1] = paint(s, color, how)
  end
  for _, p in ipairs(left) do
    local s = fit(p[1], room)
    room = room - text.width(s)
    add(s, p[2], p[3])
  end
  if room > 0 then add((" "):rep(room)) end
  for _, p in ipairs(right or {}) do add(p[1], p[2], p[3]) end
  frame:print(1, y, unpack(out))
end

-- Drops the status symbol that programs put before a title, such as "✳ ".
local function clean(title)
  return (tostring(title or ""):gsub("^[^%w%p]+%s+", ""))
end

local function ago(seconds)
  if seconds < 60 then return "now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

---------------------------------------------------------------- what we know

local function rows_of(self)
  if type(self.state.rows) ~= "table" then
    -- Also clears what the first version saved.
    for k in pairs(self.state) do self.state[k] = nil end
    self.state.rows = {}
  end
  return self.state.rows
end

-- One row per pane and record, so two claude-code panes don't share a row.
-- A program can report several statuses for one pane: Claude Code may be done
-- while a command it left in the background still works. That's one agent, and
-- the first of these it has is what it's doing.
local SAY = { blocked = 1, error = 2, working = 3, done = 4, idle = 5 }

local function merged(self)
  local out = {}
  for key, row in pairs(rows_of(self)) do
    local id = row.block .. "|" .. row.app
    local best = out[id]
    local a, b = SAY[row.state] or 5, best and (SAY[best.row.state] or 5)
    if not best or a < b or (a == b and key < best.key) then out[id] = { key = key, row = row } end
  end
  return out
end

-- Writes down each agent's state when it's new, for Pulse, and forgets the
-- agents that are gone.
local LOG_MAX = 60
local function note_states(self)
  local logs, now = self.state.logs or {}, merged(self)
  for id, m in pairs(now) do
    local log = logs[id] or {}
    local last = log[#log]
    if not last or last.state ~= m.row.state then
      log[#log + 1] = { state = m.row.state, at = last and math.max(last.at, m.row.since) or m.row.since }
      if #log > LOG_MAX then table.remove(log, 1) end
    end
    logs[id] = log
  end
  for id in pairs(logs) do if not now[id] then logs[id] = nil end end
  self.state.logs = logs
end

local function put(self, block, r)
  local rows, key = rows_of(self), block .. "|" .. (r.id or "")
  local old, state = rows[key] or {}, r.state or "idle"
  local t = rex.block.call(TERMINAL, "title", { block_id = block })
  local name = clean(type(t) == "table" and t.title or nil)
  local since = old.since
  if old.state ~= state or not since then
    since = r.updated_at and rex.time.parse(r.updated_at) or os.time()
  end
  rows[key] = {
    block = block,
    app = r.effective_app or r.app or "unknown",
    name = name ~= "" and name or old.name,
    state = state,
    msg = r.msg or r.title or "",
    since = since, -- when it entered this state, not when it last reported
  }
end

-- Asks every pane for its status. Finds the agents that were running before the
-- board opened, and drops rows of panes that closed while it wasn't listening.
local function sync(self)
  local session = self.options.session or self.state.session
  if not session then return end
  if not self.cache.attached then
    self.cache.attached = rex.call("session.attach", { session_id = session }) ~= nil
  end
  local list = rex.call("session.list_blocks", { session_id = session })
  if type(list) ~= "table" or type(list.blocks) ~= "table" then return end
  local seen = {}
  for _, b in ipairs(list.blocks) do
    if b.creator_name == TERMINAL then
      local s = rex.block.call(TERMINAL, "program_status", { block_id = b.block_id })
      if type(s) == "table" then
        for _, r in ipairs(s.records or {}) do
          seen[b.block_id .. "|" .. (r.id or "")] = true
          put(self, b.block_id, r)
        end
      else
        -- It didn't answer: keep what we have for it.
        for key, row in pairs(rows_of(self)) do if row.block == b.block_id then seen[key] = true end end
      end
    end
  end
  for key in pairs(rows_of(self)) do
    if not seen[key] then self.state.rows[key] = nil end
  end
  note_states(self)
end

Board.on["terminal.program_status_changed"] = function(self, ev)
  rows_of(self)
  self.state.session = self.state.session or ev.session_id
  local r = ev.record
  r.id = ev.id
  put(self, ev.block_id, r)
  note_states(self)
end

Board.on["terminal.program_status_removed"] = function(self, ev)
  local rows = rows_of(self)
  for _, id in ipairs(ev.ids or {}) do rows[ev.block_id .. "|" .. (id or "")] = nil end
  note_states(self)
end

Board.on["block_closed"] = function(self, ev)
  local id = ev.block_id or (ev.payload or {}).block_id
  for key, row in pairs(rows_of(self)) do
    if id and row.block == id then self.state.rows[key] = nil end
  end
  note_states(self)
end

--------------------------------------------------------------------- Pulse
-- In an agent's card, once it has a history: its states over time as a
-- timeline, a meter of how much of it was work, and a flow of its last steps.
-- Rex keeps only an agent's current state, so the panel writes down each change.

local function took(seconds)
  seconds = math.max(0, seconds) -- Rex's clock can be a moment ahead
  if seconds < 60 then return math.floor(seconds) .. "s" end
  if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
  return math.floor(seconds / 3600) .. "h"
end

-- The shortest of these that holds everything written down.
local function window_of(list, now)
  local oldest = now
  for _, c in ipairs(list) do if c.log and c.log[1] then oldest = math.min(oldest, c.log[1].at) end end
  for _, m in ipairs{ 5, 15, 30, 60, 180 } do if now - oldest <= m * 60 then return m * 60 end end
  return 180 * 60
end

local function timeline(log, from, now, columns)
  local pieces, step, shown = {}, (now - from) / columns, nil
  for i = 1, columns do
    local a, b, best = from + (i - 1) * step, from + i * step, nil
    -- A column can hold several states: the one that wanted you most shows.
    for n, e in ipairs(log) do
      local till = log[n + 1] and log[n + 1].at or now + 1
      if e.at < b and till > a and (not best or look(e.state).rank < look(best).rank) then best = e.state end
    end
    if i == columns then best = log[#log].state end
    local l = best and look(best)
    if not l then pieces[i] = { "·", nil, "dim" }
    elseif i == columns or (l.loud and best ~= shown) then pieces[i] = { l.icon, l.color, "bold" }
    else pieces[i] = { (l.loud or best == "working") and "━" or "─", l.color } end
    shown = best
  end
  return pieces
end

local function meter(log, from, now)
  local work, all = 0, 0
  for n, e in ipairs(log) do
    local a, b = math.max(e.at, from), log[n + 1] and log[n + 1].at or now
    if b > a then
      all = all + b - a
      if e.state == "working" then work = work + b - a end
    end
  end
  local share = all > 0 and work / all or 0
  local on = math.floor(share * 8 + 0.5)
  return { { ("━"):rep(on), "yellow" }, { ("─"):rep(8 - on), nil, "dim" },
    { ("%4d%% "):format(math.floor(share * 100 + 0.5)), nil, "dim" } }
end

-- The last steps that fit, newest at the right end.
local function flow(log, now, width)
  local steps, used = {}, 0
  for n = #log, 1, -1 do
    local l, till = look(log[n].state), log[n + 1] and log[n + 1].at or now
    local s = l.icon .. " " .. took(till - log[n].at)
    local arrow = steps[1] and " → " or ""
    local more = n > 1 and 2 or 0 -- room for the "… " that says there's more
    if used + text.width(s .. arrow) + more > width then
      table.insert(steps, 1, { "… ", nil, "dim" })
      break
    end
    used = used + text.width(s .. arrow)
    if arrow ~= "" then table.insert(steps, 1, { arrow, nil, "dim" }) end
    table.insert(steps, 1, { s, l.color, l.loud and "bold" or nil })
  end
  return steps
end

local function view_of(self)
  for _, v in ipairs(VIEWS) do if v.id == self.state.view then return v end end
  return VIEWS[1]
end

-- The cards of the view on screen, in order:
-- { key, section, title, tag, word, text, when, icon, color, spin, row }
local function agents(self)
  local out = {}
  for id, m in pairs(merged(self)) do
    local row, l = m.row, look(m.row.state)
    out[#out + 1] = { key = id, log = (self.state.logs or {})[id], rank = l.rank, since = row.since, section = l.title, title = row.name or row.app,
      tag = row.app, word = l.word, text = row.msg, when = ago(os.time() - row.since),
      icon = l.icon, color = l.color, spin = row.state == "working", row = row }
  end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.since ~= b.since then return a.since > b.since end
    return a.key < b.key
  end)
  return out
end

local function cards(self)
  local v = view_of(self)
  if v.id == "now" then return agents(self) end
  local out, snap = {}, (self.cache.snaps or {})[v.id]
  for _, r in ipairs(snap and snap.rows or {}) do
    local tone = TONES[r.tone] or TONES.calm
    out[#out + 1] = { key = r.id, section = (r.section:gsub("^%l", string.upper)), title = r.title, tag = r.tag or "",
      word = r.word or "", text = r.text or "", when = r.when or "", choices = r.choices or {}, icon = tone.icon, color = tone.color, row = r }
  end
  return out
end

--------------------------------------------------------------------- gad

local function gad(self, ...)
  if not self.options.gad then return false end
  local r, err = rex.exec({ self.options.gad, ... }, { timeout = 60 })
  if not r then return false, tostring(err) end
  if not r.ok then return false, ((r.stderr ~= "" and r.stderr or r.stdout):gsub("^gad:%s*", ""):gsub("%s+$", "")) end
  return true, r.stdout
end

-- Reads the snapshot of the view on screen. Returns whether it's news.
local function read(self)
  local id = view_of(self).id
  if id == "now" or not self.options.state then return false end
  local f = io.open(self.options.state .. "/panel/" .. id .. ".json", "r")
  if not f then return false end
  local raw = f:read("*a")
  f:close()
  self.cache.raw, self.cache.snaps = self.cache.raw or {}, self.cache.snaps or {}
  if raw == self.cache.raw[id] then return false end
  local snap = rex.json.decode(raw)
  if type(snap) ~= "table" then return false end
  snap.time = rex.time.parse(snap.at) or 0
  self.cache.raw[id], self.cache.snaps[id] = raw, snap
  return true
end

-- Asks gad to gather the view on screen again. It answers by writing the file.
local function gather(self, force)
  local id = view_of(self).id
  if id == "now" then return end
  self.cache.asked = self.cache.asked or {}
  local snap, now = (self.cache.snaps or {})[id], os.time()
  if not force and snap and now - snap.time < STALE then return end
  if now - (self.cache.asked[id] or 0) < 15 then return end -- one is on its way
  self.cache.asked[id] = now
  if not gad(self, "panel", "refresh", id) then self.cache.broken = true end
end

-- Whether a refresh was asked for and hasn't landed. After 30 seconds it won't.
local function waiting(self)
  local id = view_of(self).id
  local asked, snap = (self.cache.asked or {})[id], (self.cache.snaps or {})[id]
  return asked ~= nil and os.time() - asked < 30 and (not snap or snap.time < asked)
end

local function show(self, id)
  self.state.view = id
  self.cache.pick, self.cache.scroll, self.cache.menu, self.cache.note = nil, 0, nil, nil
  read(self)
  self:redraw()
  self:after(0, function() gather(self); self:redraw() end)
end

local function turn(self, by)
  for i, v in ipairs(VIEWS) do
    if v == view_of(self) then return show(self, VIEWS[(i - 1 + by) % #VIEWS + 1].id) end
  end
end

------------------------------------------------------------------- moving

-- The Rex app to act in: the one that opened the panel, or for a pane the one
-- that was last typed in.
local function app(self)
  if self.options.client then return self.options.client end
  -- The panel is asked through its own creator; failing that, any agent's pane.
  local size = rex.block.call("gadwall.rex", "size", { block_id = self.id })
  if type(size) == "table" and size.owner then return size.owner end
  for _, row in pairs(rows_of(self)) do
    size = rex.block.call(TERMINAL, "size", { block_id = row.block })
    if type(size) == "table" and size.owner then return size.owner end
  end
  return nil
end

local function attach(self)
  local session = self.options.session or self.state.session
  if session and not self.cache.attached then
    self.cache.attached = rex.call("session.attach", { session_id = session }) ~= nil
  end
  return session
end

-- Brings a tab up in the app.
local function bring(self, host, session, window)
  local client = app(self)
  if not client then return false, "can't tell which Rex app to show it in" end
  if host == "" then
    local ok, err = rex.call("client.perform", { client_id = client, action = "session.select",
      args = { session_id = session, window_id = window } })
    return ok ~= nil, err
  end
  -- Another host's server knows the app by its label.
  local here = rex.call("session.list_clients", { session_id = attach(self) })
  for _, c in ipairs(here and here.clients or {}) do
    if c.client_id == client and c.info and c.info.label then
      return gad(self, "threads", "go", "--host", host, "--client", c.info.label, "--session", session, "--window", window)
    end
  end
  return false, "can't tell what " .. host .. " calls this app"
end

local function find(self, key)
  for _, c in ipairs(cards(self)) do if c.key == key then return c end end
end

local function finish(self, ok, err)
  self.cache.note = not ok and tostring(err or "that didn't work") or nil
  if ok and self.options.panel then return self:close() end
  self:redraw()
end

-- Runs a choice under a card. gad may take a second or two, so say so first.
local function choose(self, card, n)
  local choice, session = card.choices[n], attach(self)
  if not choice or not session then return end
  self.cache.menu, self.cache.note = nil, choice.title .. "…"
  self:redraw()
  self:after(0, function()
    local argv = {}
    for i, a in ipairs(choice.run) do argv[i] = a == "{session}" and session or a end
    local ok, out = gad(self, unpack(argv))
    if ok and choice.show then
      local t = rex.json.decode(out)
      return finish(self, bring(self, "", t.session_id, t.window_id))
    end
    self.cache.note = not ok and out or nil
    -- A fix changes the other views too.
    if ok then
      -- It's dealt with: drop the card now, and let gad's next snapshot confirm.
      local rows = self.cache.snaps[view_of(self).id].rows
      for i = #rows, 1, -1 do if rows[i].id == card.key then table.remove(rows, i) end end
      self:redraw()
      -- A fix changes the other views too.
      self.cache.asked = { [view_of(self).id] = os.time() }
      gad(self, "panel", "refresh")
    end
    self:redraw()
  end)
end

-- Enter or a click on a card: go to its agent, or open its choices.
local function jump(self, key)
  local c, session = find(self, key), attach(self)
  if not c or not session then return end
  self.cache.note = nil
  if view_of(self).id == "now" then
    local ok, err = rex.call("session.focus_block", { session_id = session, block_id = c.row.block })
    return finish(self, ok ~= nil, err)
  elseif c.row.thread then
    return finish(self, bring(self, c.row.thread.host, c.row.thread.session, c.row.thread.window))
  elseif #c.choices > 0 then
    self.cache.menu = self.cache.menu and self.cache.menu.key == key and self.cache.menu or { key = key, at = 1 }
  else
    self.cache.note = "It's on another machine."
  end
  self:redraw()
end

local function move(self, by)
  local menu = self.cache.menu
  local open = menu and find(self, menu.key)
  if open then
    menu.at = math.max(1, math.min(#open.choices, menu.at + by))
    return self:redraw()
  end
  local list, at = cards(self), 1
  for i, item in ipairs(list) do if item.key == self.cache.pick then at = i end end
  local item = list[math.max(1, math.min(#list, at + by))]
  if item then self.cache.pick = item.key end
  self:redraw()
end

for _, k in ipairs{ "down", "j" } do Board.keys[k] = function(self) move(self, 1) end end
for _, k in ipairs{ "up", "k" } do Board.keys[k] = function(self) move(self, -1) end end
Board.keys["enter"] = function(self)
  local menu = self.cache.menu
  local open = menu and find(self, menu.key)
  if open then return choose(self, open, menu.at) end
  jump(self, self.cache.pick)
end
for _, k in ipairs{ "escape", "q" } do
  Board.keys[k] = function(self)
    if self.cache.menu then self.cache.menu = nil; return self:redraw() end
    if self.options.panel then self:close() end
  end
end

Board.keys["right"] = function(self) turn(self, 1) end
Board.keys["tab"] = function(self) turn(self, 1) end
Board.keys["left"] = function(self) turn(self, -1) end
for i, v in ipairs(VIEWS) do Board.keys[tostring(i)] = function(self) show(self, v.id) end end
Board.keys["r"] = function(self) gather(self, true); self:redraw() end
Board.keys["f"] = function(self)
  self.state.heading = FACES[face_of(self) % #FACES + 1].name
  local note = "Headings: " .. self.state.heading
  self.cache.note = note
  self:redraw()
  self:after(2, function()
    if self.cache.note == note then self.cache.note = nil; self:redraw() end
  end)
end

Board.on["mouse"] = function(self, ev)
  if ev.kind == "wheel" then return move(self, (ev.dy or 0) > 0 and 1 or -1) end
  if ev.kind ~= "press" or ev.button ~= "left" then return end
  if ev.y == (self.cache.tab_row or 2) then
    for _, t in ipairs(self.cache.tabs or {}) do if ev.x >= t.from and ev.x <= t.to then return show(self, t.id) end end
  end
  local hit = (self.cache.hits or {})[ev.y]
  if not hit then return end
  if hit.duck then
    self.cache.quack = true
    self:after(2, function() self.cache.quack = nil; self:redraw() end)
    return self:redraw()
  end
  if hit.choice then return choose(self, find(self, hit.key), hit.choice) end
  if self.cache.menu and self.cache.menu.key ~= hit.key then self.cache.menu = nil end
  self.cache.pick = hit.key
  jump(self, hit.key)
end

Board.on["focus"] = function(self, ev) self.cache.focused = ev.focused; self:redraw() end

------------------------------------------------------------------ drawing

local function start(self)
  self.cache.started = true
  self:after(0, function() read(self); sync(self); gather(self); self:redraw() end)
  self:every(20, function() sync(self); gather(self); self:redraw() end)
  -- While gad gathers, look for what it wrote.
  self:every(1, function() if waiting(self) or self.cache.waited then
    self.cache.waited = waiting(self)
    read(self); self:redraw()
  end end)
  -- Only the floating panel spins: one left open in a tab stays cheap.
  if self.options.panel then
    self:every(0.2, function() self.cache.spin = (self.cache.spin or 0) + 1; self:redraw() end)
  end
end

-- Text in lines of at most width, broken between words; what doesn't fit in
-- the last one is cut.
local function wrap(s, width, most)
  local out, now = {}, ""
  for word in s:gmatch("%S+") do
    local longer = now == "" and word or now .. " " .. word
    if now == "" or #out == most - 1 or text.width(longer) <= width then now = longer
    else out[#out + 1] = now; now = word end
  end
  if now ~= "" then out[#out + 1] = now end
  return out
end

-- The panel is calm by default: thin round edges, plain text. A pill of
-- color holds the name of a card that wants you, and of the picked one while
-- you're here.
local function loud(c) return c.row and c.log and look(c.row.state).loud end

local function picking(self, c)
  return c.key == self.cache.pick and (self.options.panel or self.cache.focused or self.cache.menu ~= nil)
end

-- What's under a card's title: a list of { left, right } lines. As many as it
-- has something to say on: an agent that has only ever done one thing has no
-- timeline, and its last steps show when it wants you or is picked.
local function body(c, picked, w, span)
  local out, now, log = {}, os.time(), c.log
  local past, more = log and #log > 1, picked or loud(c)
  if c.tag ~= "" or c.word ~= "" then
    local tag = { c.tag, app_color(c.tag) }
    out[#out + 1] = { { c.tag ~= "" and tag or { "" }, { c.tag ~= "" and "  " or "" }, { c.word, c.color, more and "bold" or nil } },
      past and meter(log, now - span, now) or nil }
  end
  for _, l in ipairs(wrap(c.text, w - 5, not log and 1 or more and 3 or 2)) do
    out[#out + 1] = { { { l, nil, more and "note" or "soft" } } }
  end
  if past then out[#out + 1] = { timeline(log, now - span, now, w - 5) } end
  if past and more then out[#out + 1] = { flow(log, now, w - 5) } end
  return out
end

-- In a wide panel a card is its first line.
local function card(self, frame, y, c, picked, wide, under, open)
  local icon = c.icon
  if c.spin and self.cache.spin then icon = SPIN[self.cache.spin % #SPIN + 1] end
  local time = { { c.when .. " ", c.color } }
  local title = wide and 26 or frame.width - 5 - text.width(time[1][1])
  local left = { { #under > 0 and "╭" or " ", c.color } }
  if picked or loud(c) then
    for _, p in ipairs{ pill(icon .. " " .. fit(c.title, title), c.color) } do left[#left + 1] = p end
  else
    left[#left + 1] = { " " .. icon .. " ", c.color, "bold" }
    left[#left + 1] = { fit(c.title, title) .. " ", nil, "bold" }
  end
  if wide then
    left[#left + 1] = { (" "):rep(28 - text.width(fit(c.title, title))) }
    left[#left + 1] = { c.tag, app_color(c.tag) }
    left[#left + 1] = { "  " .. text.pad(c.word, 10) .. "  ", c.color }
    left[#left + 1] = { c.text, nil, "soft" }
  end
  line(frame, y, left, time)
  if wide then return end
  for i, l in ipairs(under) do
    line(frame, y + i, { { (i == #under and not open) and "╰   " or "│   ", c.color }, unpack(l[1]) }, l[2])
  end
end

-- Ruckus, a gadwall: the icon's duck, faint, in whatever room the cards leave
-- at the bottom. The eye tells how the agents are doing. It draws only when
-- the panel does, so it costs nothing to keep around.
local DUCKS = {
  { eye = { 16, 4 }, wing = { 10, 18, 10 },
    "           ⢀⣠⡤⠶⠶⠶⢤⣄         ",
    "         ⢠⡾⠋⠁     ⠈⠻⣦       ",
    "        ⢠⡏          ⠈⢷⡀     ",
    "        ⣾            ⠈⠳⣄⡀   ",
    "        ⢿              ⠈⠙⠲⠶⣤",
    "        ⠸⡇           ⢀⣀⣀⣀⣀⣀⣿",
    "         ⣷           ⠉⠻⢯⡉⠉  ",
    "        ⣰⠇             ⠈⢷   ",
    "⣤⣄⣀⣀⣀⣠⣤⠞⠃               ⣸   ",
    "⠸⣆⠉⠉⠉                  ⢠⡟   ",
    " ⠹⣦⡀                 ⢀⣠⠟    ",
    "  ⠈⠛⠦⣄⣀           ⣀⣤⠶⠛⠁     ",
    "      ⠉⠙⠛⠓⠲⠶⠶⠶⠒⠚⠛⠋⠉         ",
  },
  { eye = { 11, 3 }, wing = { 7, 12, 6 },
    "      ⣠⠴⠚⠋⠙⠓⢦⡀    ",
    "     ⢰⠃      ⠹⡄   ",
    "     ⢿        ⠙⠲⢤⣄",
    "     ⢸⡄      ⢠⣤⡤⠤⠿",
    "     ⣸⠃       ⠈⢳  ",
    "⢶⠦⠤⠶⠚⠁         ⣸  ",
    "⠈⢧⡀          ⢀⡴⠃  ",
    "  ⠉⠓⠦⠤⣤⣤⣤⣤⠤⠴⠚⠉    ",
  },
}
local FEATHERS = { "red", "yellow", "green", "cyan", "blue", "magenta" }
local MOODS = {
  { of = "blocked", eye = "◆", color = "magenta", says = "Ruckus wants you" },
  { of = "error", eye = "✖", color = "red", says = "Ruckus is ruffled" },
  { of = "working", eye = "◆", color = "yellow", says = "Ruckus is on watch" },
  { of = "done", eye = "◆", color = "green", says = "Ruckus is pleased" },
  { of = "idle", eye = "─", color = "blue", says = "Ruckus is napping" },
}

-- Draws the duck between two lines, if one fits, and returns its first line.
local function ruckus(self, frame, from, to, counts)
  local duck
  for _, d in ipairs(DUCKS) do
    if not duck and to - from + 1 >= #d + 2 and frame.width >= text.width(d[1]) + 2 then duck = d end
  end
  if not duck then return end
  local mood = MOODS[#MOODS]
  for i = #MOODS, 1, -1 do if counts[STATES[MOODS[i].of]] then mood = MOODS[i] end end
  local loud = STATES[mood.of].loud
  local wide = text.width(duck[1])
  local margin, first = (" "):rep(math.floor((frame.width - wide) / 2)), to - #duck
  for n, row in ipairs(duck) do
    local color, x = FEATHERS[math.ceil(n * #FEATHERS / #duck)], 0
    local out, run = { { margin } }, ""
    local function flush() if run ~= "" then out[#out + 1] = { run, color, "dim" }; run = "" end end
    for ch in row:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      x = x + 1
      if n == duck.eye[2] and x == duck.eye[1] then
        flush(); out[#out + 1] = { mood.eye, mood.color, loud and "bold" or "dim" }
      elseif n == duck.wing[3] and x >= duck.wing[1] and x <= duck.wing[2] then
        flush()
        local third = math.floor((x - duck.wing[1]) * 3 / (duck.wing[2] - duck.wing[1] + 1))
        out[#out + 1] = { "━", ({ "yellow", "green", "cyan" })[third + 1], "dim" }
      else run = run .. ch end
    end
    flush()
    line(frame, first + n - 1, out)
  end
  local says = self.cache.quack and "Quack!" or mood.says
  line(frame, to, { { (" "):rep(math.floor((frame.width - text.width(says)) / 2)) }, { says, mood.color, "soft" } })
  return first
end

function Board:draw(frame)
  if not self.cache.started then start(self) end
  local w, h, view = frame.width, frame.height, view_of(self)
  local list, wide = cards(self), w >= 90

  -- Title, with a count of each agent state whatever the view: who needs you
  -- should never be a tab away.
  local counts, pills, more = {}, {}, {}
  local big = w >= BIG_WIDTH + 9 and h >= 20
  for _, m in pairs(merged(self)) do local l = look(m.row.state); counts[l] = (counts[l] or 0) + 1 end
  for _, id in ipairs{ "blocked", "error", "done", "working", "idle" } do
    local l = STATES[id]
    -- Beside the big title: what wants you above, the rest below.
    local row = big and (id == "working" or id == "idle") and more or pills
    if counts[l] then row[#row + 1] = { l.icon .. counts[l] .. " ", l.color, "bold" } end
  end
  if big then
    for n, right in ipairs{ pills, more } do
      local letters = {}
      for _, l in ipairs(BIG) do letters[#letters + 1] = { " " .. l[n], l[3], "bold" } end
      line(frame, n, letters, right)
    end
  else
    line(frame, 1, { { " ▲", "red" }, { "▲", "yellow" }, { "▲", "green" }, { " Gadwall", nil, "bold" } }, pills)
  end
  local head = big and 3 or 1 -- the last line of the title; a big one has a gap under it

  -- The views. The one on screen is a chip.
  local tabs, x, at = {}, 1, {}
  for _, v in ipairs(VIEWS) do
    local s = " " .. v.title .. " "
    if w < 34 then s = v == view and s or " " .. v.title:sub(1, 2) end
    if v == view then
      for _, p in ipairs{ pill(s:match("^ ?(.-) ?$"), "yellow") } do tabs[#tabs + 1] = p end
    elseif v.id == "now" and counts[STATES.blocked] then tabs[#tabs + 1] = { s, "magenta", "bold" }
    else tabs[#tabs + 1] = { s, nil, "dim" } end
    at[#at + 1] = { id = v.id, from = x, to = x + text.width(s) - 1 }
    x = x + text.width(s)
  end
  self.cache.tabs = at
  self.cache.tab_row = head + 1
  line(frame, head + 1, tabs)
  local stripe = { "red", "yellow", "green", "cyan", "blue", "magenta" }
  local pieces, from = {}, 0
  for i, color in ipairs(stripe) do
    local to = math.floor(w * i / #stripe)
    pieces[i] = { ("─"):rep(to - from), color }
    from = to
  end
  line(frame, head + 2, pieces)
  local TOP = head + 3 -- the first line of cards

  local snap = (self.cache.snaps or {})[view.id]
  if #list == 0 then
    if view.id == "now" then
      line(frame, TOP + 1, { { "  No agents here yet." } })
      line(frame, TOP + 2, { { "  They show up when they report.", nil, "dim" } })
    elseif self.cache.broken or not self.options.gad then
      line(frame, TOP + 1, { { "  Can't run gad.", "red", "bold" } })
      line(frame, TOP + 2, { { "  gad doctor says why.", nil, "dim" } })
    else
      line(frame, TOP + 1, { { snap and "  " .. view.none or "  Gathering…" } })
    end
  end

  -- Lay everything out first, so the picked card can be scrolled into view.
  local found, per = false, {}
  for _, c in ipairs(list) do
    if c.key == self.cache.pick then found = true end
    per[c.section] = (per[c.section] or 0) + 1
  end
  if not found then self.cache.pick = list[1] and list[1].key end
  local span = window_of(list, os.time()) -- the same for every card, so they line up
  local items, y, section, top, bottom = {}, 0, nil, 0, 0
  for _, c in ipairs(list) do
    if c.section ~= section then
      section = c.section
      items[#items + 1] = { y = y, head = c }
      y = y + 1
    end
    local under = wide and {} or body(c, picking(self, c), w, span)
    local tall = 1 + #under + (self.cache.menu and self.cache.menu.key == c.key and #c.choices or 0)
    items[#items + 1] = { y = y, card = c, tall = tall, under = under }
    if c.key == self.cache.pick then top, bottom = y - 1, y + tall end
    y = y + tall + (wide and 0 or 1)
  end
  local room = h - TOP
  local scroll = self.cache.scroll or 0
  if bottom > scroll + room then scroll = bottom - room end
  if top < scroll then scroll = top end
  scroll = math.max(0, math.min(scroll, y - room))
  self.cache.scroll = scroll

  local hits = {}
  for _, it in ipairs(items) do
    local row = it.y - scroll + TOP
    if it.head and row >= TOP and row < h then
      line(frame, row, { { " " .. heading(self, it.head.section), it.head.color, "bold" }, { "  " .. per[it.head.section], nil, "dim" } })
    elseif it.card and row >= TOP and row + it.tall - 1 < h then
      card(self, frame, row, it.card, picking(self, it.card), wide, it.under,
        self.cache.menu and self.cache.menu.key == it.card.key)
      for i = row, row + it.tall - 1 do hits[i] = { key = it.card.key } end
      local menu = self.cache.menu
      if menu and menu.key == it.card.key then
        local first = row + it.tall - #it.card.choices
        for n, choice in ipairs(it.card.choices) do
          local on = n == menu.at
          line(frame, first + n - 1, { { n == #it.card.choices and "╰" or "│", it.card.color }, { on and " ❯ " or "   ", "green", "bold" },
            { choice.title, on and "green" or nil, on and "bold" or nil } })
          hits[first + n - 1] = { key = it.card.key, choice = n }
        end
      end
    end
  end
  -- The cards end at `y`; without any there's a note of two lines.
  local pond = ruckus(self, frame, TOP + (#list > 0 and y - scroll or 4), h - 2, counts)
  if pond then for i = pond, h - 2 do hits[i] = { duck = true } end end
  self.cache.hits = hits

  -- Hints, and how fresh a gathered view is.
  local right = {}
  if view.id == "now" then
    for _, c in ipairs(list) do
      if not wide and c.log and #c.log > 1 then right = { { "timeline " .. took(span) .. " ", nil, "dim" } } end
    end
  else
    if waiting(self) then right = { { "gathering ", "yellow" } }
    elseif snap and (snap.error or #(snap.warnings or {}) > 0) then right = { { snap.error and "✖ old " or "▲ partial ", "red" } }
    elseif snap then right = { { ago(os.time() - snap.time) .. " ", nil, "dim" } } end
  end
  if self.cache.note then return line(frame, h, { { " " .. self.cache.note, "magenta", "bold" } }) end
  local go = self.cache.menu and "do it" or view.go
  line(frame, h, { { " ←→", "blue", "bold" }, { " view ", nil, "dim" }, { "⏎", "green", "bold" }, { " " .. go .. " ", nil, "dim" },
    (self.cache.menu or self.options.panel) and { "esc", "magenta", "bold" } or { "" } }, right)
end
