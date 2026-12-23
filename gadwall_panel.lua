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
-- Cards, tabs, pills and timelines come from plumage.lua, which goes beside this
-- file. That one is a copy: change it in Plumage, not here. Colors are terminal
-- color names, so the panel follows the Rex theme. Please keep hex colors out.
--
-- gadwall.lua declares this block and floats it (Ctrl-A X). The Lua block API is
-- experimental and undocumented, so a Rex update may break this. Rex's server
-- log names every field and event it doesn't accept.
local text = rex.text
local found, ui = pcall(require, "plumage")
if not found then
  error("gadwall: the panel needs plumage.lua beside gadwall_panel.lua (see Install in the README): " .. tostring(ui))
end
local TERMINAL = "com.superlogical.terminal"

local Board = rex.block_type{ name = "gadwall.rex.panel", title = "Gadwall",
  options = { type = "object", properties = {
    session = { type = "string" },  -- the session to show
    panel = { type = "boolean" },   -- floating: closes once you pick something
    client = { type = "string" },   -- the Rex app that opened it
    gad = { type = "string" },      -- where the gad program is
    state = { type = "string" },    -- where gad keeps its snapshots
  } } }

local STATES, TONES = ui.states, ui.tones
local line, ago, look = ui.line, ui.ago, ui.state
local VIEWS = {
  { id = "now", title = "Now", go = "go" },
  { id = "today", title = "Today", go = "start", none = "Nothing on the board today." },
  { id = "threads", title = "Threads", go = "go", none = "No agent threads are running." },
  { id = "places", title = "Places", go = "start", none = "No places yet." },
  { id = "tidy", title = "Tidy", go = "fix", none = "Nothing to tidy up." },
}
local STALE = 120 -- seconds before a view on screen is gathered again

-- GADWALL in letters two lines tall, when there's room.
local BIG = {
  { "█▀▀", "█▄█", "red" }, { "▄▀█", "█▀█", "yellow" }, { "█▀▄", "█▄▀", "green" }, { "█ █ █", "▀▄▀▄▀", "cyan" },
  { "▄▀█", "█▀█", "blue" }, { "█  ", "█▄▄", "magenta" }, { "█  ", "█▄▄", "red" },
}
local BIG_WIDTH = 30

-- Drops the status symbol that programs put before a title, such as "✳ ".
local function clean(title)
  return (tostring(title or ""):gsub("^[^%w%p]+%s+", ""))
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
Board.on["mouse"] = function(self, ev)
  if ev.kind == "wheel" then return move(self, (ev.dy or 0) > 0 and 1 or -1) end
  if ev.kind ~= "press" or ev.button ~= "left" then return end
  if ev.y == (self.cache.tab_row or 2) then
    local tab = ui.hit(self.cache.tabs, ev.x)
    if tab then return show(self, tab) end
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

-- Someone needs you: an agent is blocked or in trouble.
local function wants_you(self)
  for _, m in pairs(merged(self)) do if look(m.row.state).loud then return true end end
  return false
end

local function start(self)
  self.cache.started = true
  self:after(0, function() read(self); sync(self); gather(self); self:redraw() end)
  self:every(20, function() sync(self); gather(self); self:redraw() end)
  -- While gad gathers, look for what it wrote.
  self:every(1, function() if waiting(self) or self.cache.waited then
    self.cache.waited = waiting(self)
    read(self); self:redraw()
  end end)
  -- Easter egg: now and then, about every two hours when nobody needs you,
  -- the digital rain falls for a few seconds. GADWALL_EGGS=0 turns it off.
  if os.getenv and os.getenv("GADWALL_EGGS") == "0" then ui.eggs.off = true end
  self:every(20, function()
    if ui.eggs.off or wants_you(self) or math.random(360) ~= 1 then return end
    self.cache.rain_until, self.cache.rain_seed = os.time() + 4, math.random(1000)
  end)
  self:every(0.15, function()
    local c = self.cache
    if not c.rain_until then return end
    c.rain_tick = (c.rain_tick or 0) + 1
    if os.time() >= c.rain_until then c.rain_until = nil end
    self:redraw()
  end)
  -- Spins only while Now is on screen with an agent working, so a docked one
  -- costs nothing the rest of the time.
  self:every(0.2, function()
    if view_of(self).id ~= "now" then return end
    for _, m in pairs(merged(self)) do
      if m.row.state == "working" then
        self.cache.spin = (self.cache.spin or 0) + 1
        return self:redraw()
      end
    end
  end)
end

-- The panel is calm by default: thin round edges, plain text. A pill of
-- color holds the name of a card that wants you, and of the picked one while
-- you're here.
local function loud(c) return c.row and c.log and look(c.row.state).loud end

local function picking(self, c)
  return c.key == self.cache.pick and (self.options.panel or self.cache.focused or self.cache.menu ~= nil)
end

-- On Now the sections are the states, so a card doesn't repeat its own.
local function body(c, picked, w, span)
  return ui.agent_lines{ tag = c.tag, word = not c.log and c.word or nil, color = c.color, text = c.text, log = c.log,
    now = os.time(), span = span, more = picked or loud(c), width = w }
end

local function card(self, frame, y, c, picked, wide, under, menu)
  local spin, strong = c.spin and self.cache.spin or nil, picked or loud(c)
  if not wide then
    local choices = {}
    for i, choice in ipairs(menu and c.choices or {}) do choices[i] = choice.title end
    return ui.card(frame, y, { title = c.title, icon = c.icon, color = c.color, when = c.when, strong = strong, spin = spin,
      lines = under, choices = choices, at = menu and menu.at })
  end
  -- In a wide panel a card is its first line.
  local icon, title = spin and ui.spinner(spin) or c.icon, ui.fit(c.title, 26)
  local left = { { " " } }
  if strong then left = ui.join(left, ui.pill(icon .. " " .. title, c.color))
  else left = ui.join(left, { { " " .. icon .. " ", c.color, "bold" }, { title .. " ", nil, "bold" } }) end
  line(frame, y, ui.join(left, { { (" "):rep(28 - ui.width(title)) }, { c.tag, nil, strong and "plain" or "dim" },
    { "  " .. ui.pad(c.word, 10) .. "  ", c.color }, { c.text, nil, "soft" } }), { { c.when .. " ", c.color } })
  for i, choice in ipairs(menu and c.choices or {}) do
    local on = i == menu.at
    line(frame, y + i, { { on and "  ❯ " or "    ", "green", "bold" }, { choice.title, on and "green" or nil, on and "bold" or nil } })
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
  if self.cache.rain_until then return ui.matrix(frame, self.cache.rain_tick or 0, self.cache.rain_seed or 1) end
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
    if counts[l] then row[#row + 1] = { l.icon .. ui.say_count(counts[l]) .. " ", l.color, "bold" } end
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

  local tabs = {}
  for i, v in ipairs(VIEWS) do
    tabs[i] = { id = v.id, title = v.title, alert = v.id == "now" and counts[STATES.blocked] and "magenta" or nil }
  end
  self.cache.tab_row = head + 1
  self.cache.tabs = ui.tabs(frame, head + 1, tabs, view.id)
  ui.rule(frame, head + 2)
  local TOP = head + 3 -- the first line of cards

  local snap = (self.cache.snaps or {})[view.id]
  if #list == 0 then
    if view.id == "now" then
      local quiet = ui.day_line() or ui.lucky(ui.today(), 4) and ui.egg("empty", ui.today())
      line(frame, TOP + 1, { { "  " .. (quiet or "No agents here yet.") } })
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
  local logs = {}
  for _, c in ipairs(list) do if c.log then logs[#logs + 1] = c.log end end
  local span = ui.span(logs, os.time()) -- the same for every card, so they line up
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
  local scroll = ui.scroll_to(self.cache.scroll or 0, room, y, top, bottom)
  self.cache.scroll = scroll

  local hits = {}
  for _, it in ipairs(items) do
    local row = it.y - scroll + TOP
    if it.head and row >= TOP and row < h then
      ui.section(frame, row, it.head.section, per[it.head.section], it.head.color)
    elseif it.card and row >= TOP and row + it.tall - 1 < h then
      local menu = self.cache.menu
      if menu and menu.key ~= it.card.key then menu = nil end
      card(self, frame, row, it.card, picking(self, it.card), wide, it.under, menu)
      for i = row, row + it.tall - 1 do hits[i] = { key = it.card.key } end
      for n = 1, menu and #it.card.choices or 0 do
        hits[row + it.tall - #it.card.choices + n - 1] = { key = it.card.key, choice = n }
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
      if not wide and c.log and #c.log > 1 then right = { { "timeline " .. ui.took(span) .. " ", nil, "dim" } } end
    end
  else
    if waiting(self) then right = { { "gathering ", "yellow" } }
    elseif snap and (snap.error or #(snap.warnings or {}) > 0) then right = { { snap.error and "✖ old " or "▲ partial ", "red" } }
    elseif snap then right = { { ago(os.time() - snap.time) .. " ", nil, "dim" } } end
  end
  if self.cache.note then return line(frame, h, { { " " .. self.cache.note, "magenta", "bold" } }) end
  local go = self.cache.menu and "do it" or view.go
  local keys = { { "←→", "view" }, { "⏎", go, "green" } }
  if self.cache.menu or self.options.panel then keys[3] = { "esc", "close", "magenta" } end
  line(frame, h, ui.hints(keys), right)
end
