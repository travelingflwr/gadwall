-- Gadwall in Rex: your work, by kind, and the agent threads on it, in the palette.
--
-- The work happens in the gad binary (which kinds of work this machine has,
-- git, notes, due dates, which agents run in which Rex tabs). This file only
-- asks and shows:
--
--   Threads
--     New Thread…           (⌥⌘T) a topic (Rex session), a place and an agent:
--                           a new tab there running the agent in the place's folder
--     Go to Thread…         agent threads in Rex tabs on every machine; jump to one
--     Move Thread…          carry one to another machine, where it resumes from Atuin
--     Tidy Up Threads…      archive (close) tabs that are doubled, quiet, or in a closed place
--     Think…                Dreaming: pick a subject, then continue a conversation or start one
--   Gadwall
--     Show or Hide the Panel (Ctrl-A X) who needs you now, today, threads, places
--                           and Tidy Up, floating over the tab (gadwall_panel.lua);
--                           Ctrl-A → and Ctrl-A ← dock it at that side
--     Today's Board…        (⌃⌘B) overdue, due soon, unfinished, this week
--     New <Kind>…           for each kind with create = true (a case, say)
--     Tidy Up…              what's stale, unreachable, overdue
--     Manage Places…        describe, tag, park, close, reopen, severity
--     Open Manager…         all of the above in a page beside this pane (gad ui)
--     Open Surface…         weather, airports and Rex, kept current (gad surface open)
--     Open Shell in…        a plain shell session in a place's folder
--   Agents (with agentpad installed)
--     Agent Board           every agent as a card, floating over the tab
--     Agent Activity        who needs you, what's working, plan usage, beside this pane
--     Agent Chat…           Claude Code as a drawn chat, in a place's folder
--
-- Picking a place on the board, or making a new one, starts a thread in it
-- the same way New Thread does.
--
-- Install: put this file next to init.lua, and add to it:
--
--     require("gadwall")
--
-- and gadwall_panel.lua and plumage.lua beside it, for the panel (Rex server
-- 1.1 or later).
--
-- Optional: require("gadwall").setup{ key = "alt+cmd+t", board_key = "ctrl+cmd+b", bin = "~/.local/bin/gad" }
-- Written for Lua 5.1 (what Rex embeds). Every command runs through rex.exec
-- with an argument list, never a shell.

local M = {}

local has_ui, ui = pcall(function() return rex.ui end)
if not has_ui or ui == nil then return M end

local config = { key = "alt+cmd+t", board_key = "ctrl+cmd+b", panel_key = "ctrl+a>x",
  panel_right_key = "ctrl+a>right", panel_left_key = "ctrl+a>left", bin = nil }
local bound_key, bound_board_key, bound_panel = nil, nil, {}

local is_windows = (package and package.config or "/"):sub(1, 1) == "\\"

local function getenv(name)
  if os == nil or os.getenv == nil then return nil end
  local v = os.getenv(name)
  if v == nil or v == "" then return nil end
  return v
end

local home = (getenv("HOME") or getenv("USERPROFILE") or ""):gsub("\\", "/")

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local function expand(p)
  p = trim(p):gsub("\\", "/")
  if p == "~" then return home end
  if p:sub(1, 2) == "~/" then return home .. p:sub(2) end
  return p
end

---------------------------------------------------------------------------
-- gad
---------------------------------------------------------------------------

local tools = nil
local function find_tools()
  if tools then return tools end
  tools = { gad = config.bin and expand(config.bin) or (home .. (is_windows and "/.local/bin/gad.exe" or "/.local/bin/gad")) }
  return tools
end

local function fail(msg) error(tostring(msg), 0) end

-- gad runs the binary and returns its output, or raises its message.
local function gad(args, timeout)
  local t = find_tools()
  local argv = { t.gad }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { timeout = timeout or 60 })
  if r == nil then fail(err) end
  if not r.ok then
    local msg = trim(r.stderr ~= "" and r.stderr or r.stdout):gsub("^gad:%s*", "")
    fail(msg ~= "" and msg or ("gad exited with status " .. tostring(r.code)))
  end
  return r.stdout
end

local function gad_json(args, timeout) return rex.json.decode(gad(args, timeout)) end

-- tell shows a one-line result in the palette.
local function tell(msg)
  if msg == nil or msg == "" then return end
  rex.ui.pick{ title = msg, confirm = "OK", items = { { id = "ok", title = "OK" } } }
end

-- A person who cancels is not worth a log line.
local function stop(why)
  if why ~= nil and why ~= "cancelled" and why ~= "timeout" then rex.log("warn", "gad: " .. tostring(why)) end
end

---------------------------------------------------------------------------
-- Pickers
---------------------------------------------------------------------------

local PICK_HERE, UP, NEW_FOLDER = "\0here", "\0up", "\0new"

-- new_folder asks for a name and whether it's a repository, makes it inside
-- dir, and returns its path, or nil and why.
local function new_folder(dir, display, kind)
  local name, why = rex.ui.input{ title = "New Folder in " .. display, placeholder = "Folder name", confirm = "Next" }
  if name == nil then return nil, why end
  name = trim(name)
  if name == "" then return nil, "cancelled" end
  local what
  what, why = rex.ui.pick{ title = name, confirm = "Create", items = {
    { id = "git", title = "Git repository", subtitle = "git init", icon = "branch" },
    { id = "plain", title = "Plain folder", icon = "folder" },
  } }
  if what == nil then return nil, why end
  local args = { "mkdir" }
  if kind then args[#args + 1] = "--kind"; args[#args + 1] = kind end
  if what == "git" then args[#args + 1] = "--git" end
  args[#args + 1] = "--"
  args[#args + 1] = dir
  args[#args + 1] = name
  return gad_json(args).path
end

-- browse is the folder browser: Return on a repository picks it, on any
-- other folder opens it; the first row picks the folder you're in; New
-- Folder… makes one there and picks it; typing a path jumps there. kind
-- (optional) browses that kind's host, such as WSL.
local function browse(kind, title, use)
  local dir = nil
  for _ = 1, 200 do
    local args = { "browse" }
    if kind then args[#args + 1] = "--kind"; args[#args + 1] = kind end
    if dir then args[#args + 1] = dir end
    local ok, listing = pcall(gad_json, args)
    if not ok then return nil, listing end
    dir = listing.dir
    local here = listing.display:match("([^/\\]+)$") or listing.display
    local rows = { { id = PICK_HERE, title = (use or "Use") .. " " .. here,
      subtitle = listing.display, icon = "plus" } }
    rows[#rows + 1] = { id = NEW_FOLDER, title = "New Folder…", subtitle = "Make one in " .. listing.display, icon = "plus" }
    if listing.parent then rows[#rows + 1] = { id = UP, title = "..", subtitle = listing.parent, icon = "folder" } end
    local repo = {}
    for _, item in ipairs(listing.items) do
      repo[item.path] = item.git
      rows[#rows + 1] = { id = item.path, title = item.name, subtitle = item.git and "repository" or nil,
        icon = item.git and "branch" or "folder" }
    end
    local picked, why = rex.ui.pick{ title = title or "Choose a Folder", placeholder = listing.display .. "  (type a path to jump)",
      allow_other = true, items = rows }
    if picked == nil then return nil, why end
    if type(picked) == "table" then
      local typed = trim(picked.text or "")
      if typed == "" then return nil, "cancelled" end
      dir = typed
    elseif picked == PICK_HERE then return dir
    elseif picked == NEW_FOLDER then return new_folder(dir, listing.display, kind)
    elseif picked == UP then dir = listing.parent
    elseif repo[picked] then return picked
    else dir = picked end
  end
  return nil, "too many steps"
end

local function pick_place(title, args, extra)
  local rows = gad_json(args or { "rows" })
  for _, row in ipairs(extra or {}) do rows[#rows + 1] = row end
  return rex.ui.pick{ title = title, placeholder = "Filter", confirm = "Next", items = rows }
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

-- start_from_place starts a thread in what `gad resolve` or `gad new`
-- printed, once it's somewhere New Thread can open a tab.
local start_thread -- below, with New Thread
local function start_from_place(ctx, r)
  if r.machine and r.machine ~= "" then
    return tell(r.name .. " is on " .. r.machine .. ". Starting a thread there from here comes with Move Thread")
  end
  if r.host and r.host ~= "local" then
    return tell(r.name .. " is in " .. r.host .. ". Threads there aren't supported yet")
  end
  if r.skipped and #r.skipped > 0 then
    rex.log("warn", "gad: couldn't reach " .. table.concat(r.skipped, ", ") .. "; the agent won't get it")
  end
  start_thread(ctx, r.path, r.dirs)
end

local function new_of_kind(k)
  return function(ctx)
    local name, why = rex.ui.input{ title = "New " .. k.name,
      placeholder = (k.dated and (os.date("%Y-%m-%d", os.time() + 30 * 86400) .. " Name: the day it is, then a name"))
        or (k.match and ("Name (matches " .. k.match .. ")")) or "Name", confirm = "Next" }
    if name == nil then return stop(why) end
    name = trim(name)
    if name == "" then return end
    local args = { "new", k.name, name }
    if k.machine then args[#args + 1] = "--machine"; args[#args + 1] = k.machine end
    if k.severities and #k.severities > 0 then
      local items = {}
      for _, s in ipairs(k.severities) do items[#items + 1] = { id = tostring(s), title = "Sev " .. s } end
      local sev
      sev, why = rex.ui.pick{ title = name, placeholder = "Severity", confirm = "Create", items = items }
      if sev == nil then return stop(why) end
      args[#args + 1] = "--sev"; args[#args + 1] = sev
    end
    start_from_place(ctx, gad_json(args, 120))
  end
end

-- What each fix runs.
local function apply_fix(fix, key, check)
  if fix == "ignore" then return gad({ "ignore", key, check }) end
  if fix == "close" then return tell(trim(gad({ "close", key }))) end
  if fix == "updated" or fix == "done" or fix == "park" or fix == "open" then return gad({ fix, key }) end
end

local function tidy()
  local findings = gad_json({ "check", "--json" }, 120)
  if #findings == 0 then
    rex.ui.pick{ title = "Tidy Up", items = { { id = "ok", title = "Nothing to tidy up" } } }
    return
  end
  local rows, by = {}, {}
  for i, f in ipairs(findings) do
    local id = tostring(i)
    by[id] = f
    rows[#rows + 1] = { id = id, title = f.name, subtitle = f.text, detail = f.check, icon = "folder" }
  end
  local picked, why = rex.ui.pick{ title = "Tidy Up · " .. #findings, placeholder = "Filter", confirm = "Next", items = rows }
  if picked == nil then return stop(why) end
  local f = by[picked]
  local items = {}
  for _, x in ipairs(f.fixes) do items[#items + 1] = { id = x.id, title = x.title } end
  local fix
  fix, why = rex.ui.pick{ title = f.name .. ": " .. f.text, confirm = "Do it", items = items }
  if fix == nil then return stop(why) end
  apply_fix(fix, f.key, f.check)
end

-- Today's Board: overdue and due soon (kinds with due dates), unfinished
-- work, then this week's. Picking one opens a thread in it.
local function today(ctx)
  local rows = gad_json({ "board", "--json" }, 120)
  if #rows == 0 then return tell("Nothing on the board today") end
  local key, why = rex.ui.pick{ title = "Today", placeholder = "Filter", confirm = "New Thread", items = rows }
  if key == nil then return stop(why) end
  start_from_place(ctx, gad_json({ "resolve", key }, 120))
end

local function manage()
  local key, why = pick_place("Manage Places", { "rows", "--all" })
  if key == nil then return stop(why) end
  local items = {
    { id = "note", title = "Describe…", subtitle = "A one-line note: what is this?" },
    { id = "tag", title = "Tags…", subtitle = "+tag adds, -tag removes" },
    { id = "park", title = "Park", subtitle = "Keep it, out of the way" },
    { id = "open", title = "Reopen" },
    { id = "close", title = "Close", subtitle = "Out of the picker; nothing is deleted" },
    { id = "sev", title = "Severity…", subtitle = "For kinds with due dates" },
    { id = "updated", title = "I've just sent an update", subtitle = "The next one is due from now" },
  }
  local what
  what, why = rex.ui.pick{ title = "Manage", confirm = "Next", items = items }
  if what == nil then return stop(why) end
  if what == "note" then
    local current = trim(gad({ "note", key }))
    local text
    text, why = rex.ui.input{ title = "Describe", value = current, placeholder = "What is this?", confirm = "Save" }
    if text == nil then return stop(why) end
    if trim(text) == "" then gad({ "note", key, "--clear" }) else gad({ "note", key, "--", trim(text) }) end
  elseif what == "tag" then
    local text
    text, why = rex.ui.input{ title = "Tags", placeholder = "+work -old", confirm = "Save" }
    if text == nil then return stop(why) end
    local args = { "tag", key, "--" }
    for t in text:gmatch("%S+") do args[#args + 1] = t end
    gad(args)
  elseif what == "sev" then
    local n
    n, why = rex.ui.input{ title = "Severity", placeholder = "1, 2, 3…", confirm = "Save" }
    if n == nil then return stop(why) end
    gad({ "sev", key, trim(n) })
  elseif what == "close" then
    local sure
    sure, why = rex.ui.pick{ title = "Close it?", confirm = "Choose", items = {
      { id = "keep", title = "Keep it open" },
      { id = "close", title = "Close it", subtitle = "Out of the picker. Nothing is deleted" } } }
    if sure ~= "close" then return stop(why) end
    tell(trim(gad({ "close", key })))
  else
    gad({ what, key })
  end
end

local function shell()
  local key, why = pick_place("Open Shell in")
  if key == nil then return stop(why) end
  local places = gad_json({ "ls", "--json" })
  for _, p in ipairs(places) do
    if p.key == key then
      if p.owner then fail(p.name .. " is on " .. p.owner .. "; a shell there isn't supported yet") end
      if p.host ~= "local" then fail("a shell in " .. p.host .. " isn't supported yet") end
      local s, err = rex.call("session.create", { label = p.name, initial_windows = { {
        window_label = "shell",
        layout = rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = { cwd = p.path } },
      } } })
      if s == nil then fail(err) end
      rex.client.queue("session.select", { session_id = s.session_id })
      return
    end
  end
end

---------------------------------------------------------------------------
-- New Thread (in Rex)
---------------------------------------------------------------------------

local NEW_TOPIC, OTHER_FOLDER = "\0topic", "\0other"

-- start_thread asks for a topic (a Rex session: the one you're in first, or
-- a new one), a place when dir is nil (the one used last first, or any
-- folder) and an agent (Claude Code first), then opens a tab in that session
-- running the agent in the folder, with dirs as extra folders it may use, and
-- shows it.
start_thread = function(ctx, dir, dirs)
  if ctx ~= nil and ctx.server ~= nil then
    fail("the session is on " .. ctx.server .. "; New Thread works on this machine for now")
  end
  local topics = gad_json({ "threads", "topics", "--current", (ctx and ctx.session_id) or "" }, 20)
  topics[#topics + 1] = { id = NEW_TOPIC, title = "New Topic…", subtitle = "A new Rex session", icon = "plus" }
  local topic, why = rex.ui.pick{ title = "New Thread", placeholder = "Topic", confirm = "Next", items = topics }
  if topic == nil then return stop(why) end
  local args = { "threads", "new" }
  if topic == NEW_TOPIC then
    local name
    name, why = rex.ui.input{ title = "New Topic", placeholder = "Topic name", confirm = "Next" }
    if name == nil then return stop(why) end
    name = trim(name)
    if name == "" then return end
    args[#args + 1] = "--topic"; args[#args + 1] = name
  else
    args[#args + 1] = "--session"; args[#args + 1] = topic
  end
  if dir == nil then
    local places = gad_json({ "threads", "places" }, 60)
    places[#places + 1] = { id = OTHER_FOLDER, title = "Other Folder…", subtitle = "Any folder on this machine", icon = "plus" }
    dir, why = rex.ui.pick{ title = "New Thread", placeholder = "Place", confirm = "Next", items = places }
    if dir == nil then return stop(why) end
    if dir == OTHER_FOLDER then
      dir, why = browse(nil, "New Thread in…", "Use")
      if dir == nil then return stop(why) end
    end
  end
  local agent
  agent, why = rex.ui.pick{ title = "New Thread", placeholder = "Agent", confirm = "Start",
    items = gad_json({ "threads", "agents" }, 10) }
  if agent == nil then return stop(why) end
  args[#args + 1] = "--dir"; args[#args + 1] = dir
  args[#args + 1] = "--agent"; args[#args + 1] = agent
  for _, d in ipairs(dirs or {}) do args[#args + 1] = "--add-dir"; args[#args + 1] = d end
  local r = gad_json(args, 30)
  rex.client.queue("session.select", { session_id = r.session_id, window_id = r.window_id })
end

local function new_rex_thread(ctx) start_thread(ctx, nil, nil) end

---------------------------------------------------------------------------
-- Go to Thread
---------------------------------------------------------------------------

-- caller_label is the label of the Rex app that ran the action, such as
-- "iPad": the name another host's server knows it by.
local function caller_label(ctx)
  if not (ctx and ctx.client_id) then return nil end
  local ok, r = pcall(rex.call, "client.list", {})
  if not ok or type(r) ~= "table" then return nil end
  for _, c in ipairs(r.clients or r) do
    if c.client_id == ctx.client_id then return c.info and c.info.label end
  end
  return nil
end

-- go_to_thread lists the agent threads in Rex tabs on every host, newest
-- first, and shows the one picked. A thread on this server opens directly;
-- one on another host goes through that host's server.
local function go_to_thread(ctx)
  local listing = gad_json({ "threads", "--rows" }, 60)
  for _, w in ipairs(listing.warnings or {}) do rex.log("warn", "gad: " .. w) end
  local rows = listing.rows or {}
  if #rows == 0 then return tell("No agent threads are running in Rex tabs") end
  local picked, why = rex.ui.pick{ title = "Go to Thread", placeholder = "Filter by title, topic or machine",
    confirm = "Go", items = rows }
  if picked == nil then return stop(why) end
  local t = rex.json.decode(picked)
  if t.host == nil or t.host == "" then
    rex.client.queue("session.select", { session_id = t.session_id, window_id = t.window_id })
    return
  end
  local label = caller_label(ctx)
  if label == nil then fail("Can't tell which Rex app asked, so can't show a thread on " .. t.host) end
  gad({ "threads", "go", "--host", t.host, "--client", label, "--session", t.session_id, "--window", t.window_id }, 30)
end

---------------------------------------------------------------------------
-- Move Thread
---------------------------------------------------------------------------

-- show_there brings a tab up in the app that asked: directly on this
-- server, or through the other host's server.
local function show_there(ctx, host, session_id, window_id)
  if host == nil or host == "" then
    rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
    return
  end
  local label = caller_label(ctx)
  if label then pcall(gad, { "threads", "go", "--host", host, "--client", label, "--session", session_id, "--window", window_id }, 30) end
end

-- move_thread carries a thread to another machine: a tab in the topic's
-- session there resumes it from Atuin, then the original tab closes if you
-- say so (two live copies would split the conversation).
local function move_thread(ctx)
  local listing = gad_json({ "threads", "--rows" }, 60)
  local rows = listing.rows or {}
  if #rows == 0 then return tell("No agent threads are running in Rex tabs") end
  local picked, why = rex.ui.pick{ title = "Move Thread", placeholder = "Which thread", confirm = "Next", items = rows }
  if picked == nil then return stop(why) end
  local t = rex.json.decode(picked)
  local machines = {}
  for _, m in ipairs(gad_json({ "threads", "machines" }, 20)) do
    if m.id ~= t.machine then machines[#machines + 1] = m end
  end
  local to
  to, why = rex.ui.pick{ title = "Move to", placeholder = "Machine", confirm = "Move", items = machines }
  if to == nil then return stop(why) end
  local args = { "threads", "move", "--window", t.window_id, "--to", to }
  if t.host and t.host ~= "" then args[#args + 1] = "--host"; args[#args + 1] = t.host end
  local m = gad_json(args, 120)
  for _, w in ipairs(m.warnings or {}) do rex.log("warn", "gad: " .. w) end
  local close
  close, why = rex.ui.pick{ title = "Moved to " .. to .. ". Close the tab here?", confirm = "Choose", items = {
    { id = "close", title = "Close it", subtitle = "The conversation goes on there; nothing is deleted" },
    { id = "keep", title = "Keep it open", subtitle = "Two live copies split into branches if both go on" } } }
  if close == "close" then
    local cargs = { "threads", "close", "--session", t.session_id, "--window", t.window_id }
    if t.host and t.host ~= "" then cargs[#cargs + 1] = "--host"; cargs[#cargs + 1] = t.host end
    gad(cargs, 30)
  end
  show_there(ctx, m.host, m.session_id, m.window_id)
  if m.warnings and #m.warnings > 0 then tell(m.warnings[1]) end
end

-- tidy_threads offers tabs worth archiving; archiving closes the tab and
-- keeps the conversation.
local function tidy_threads(ctx)
  local listing = gad_json({ "threads", "tidy", "--rows" }, 60)
  local rows = listing.rows or {}
  if #rows == 0 then return tell("No threads need tidying") end
  local picked, why = rex.ui.pick{ title = "Tidy Up Threads", placeholder = "Archive which thread", confirm = "Archive", items = rows }
  if picked == nil then return stop(why) end
  local t = rex.json.decode(picked)
  local args = { "threads", "close", "--session", t.session_id, "--window", t.window_id }
  if t.host and t.host ~= "" then args[#args + 1] = "--host"; args[#args + 1] = t.host end
  gad(args, 30)
  tell("Archived: the tab is closed, and atuin resume brings the conversation back")
end

---------------------------------------------------------------------------
-- Think (Dreaming)
---------------------------------------------------------------------------

local NEW_SUBJECT, NEW_TALK, BRING_IN = "\0new-subject", "\0new-talk", "\0bring-in"

-- bring_in finds an earlier conversation by its words and links it to a
-- subject, so it's listed and continued there.
local function bring_in(key)
  local words, why = rex.ui.input{ title = "Bring In a Conversation", placeholder = "Words from it: what you talked about", confirm = "Search" }
  if words == nil then return stop(why) end
  local args = { "find", "--rows", "--" }
  for w in words:gmatch("%S+") do args[#args + 1] = w end
  local rows = gad_json(args, 60)
  if #rows == 0 then return tell("No conversation has all of those words") end
  local conv
  conv, why = rex.ui.pick{ title = "Bring In", placeholder = "Which conversation", confirm = "Bring In", items = rows }
  if conv == nil then return stop(why) end
  gad({ "link", key, conv })
  return conv
end

-- think picks a subject (or a new one), then a conversation in it to
-- continue (or a new one), and opens it in the Dreaming topic. Every
-- conversation in a subject's folder is indexed by Atuin, so any of them
-- can be picked back up.
local function think(ctx)
  local rows = gad_json({ "think" }, 30)
  rows[#rows + 1] = { id = NEW_SUBJECT, title = "New Subject…", subtitle = "Something new to think about together", icon = "plus" }
  local key, why = rex.ui.pick{ title = "Think", placeholder = "What about", confirm = "Next", items = rows }
  if key == nil then return stop(why) end
  local conv = NEW_TALK
  if key == NEW_SUBJECT then
    local name
    name, why = rex.ui.input{ title = "New Subject", placeholder = "AI and work, what a good life is…", confirm = "Start" }
    if name == nil then return stop(why) end
    name = trim(name)
    if name == "" then return end
    key = gad_json({ "new", "dream", name }, 30).path
  else
    local talks = gad_json({ "talks", key, "--rows" }, 30)
    table.insert(talks, 1, { id = NEW_TALK, title = "New Conversation", subtitle = "Claude reads the notes and where you left off first", icon = "plus" })
    talks[#talks + 1] = { id = BRING_IN, title = "Bring In a Conversation…", subtitle = "An earlier one, from anywhere, found by its words", icon = "tray.and.arrow.down" }
    conv, why = rex.ui.pick{ title = "Think", placeholder = "Continue which conversation", confirm = "Open", items = talks }
    if conv == nil then return stop(why) end
    if conv == BRING_IN then
      conv = bring_in(key)
      if conv == nil then return end
    end
  end
  local r
  if conv == NEW_TALK then
    r = gad_json({ "threads", "new", "--topic", "Dreaming", "--dir", key, "--agent", "claude" }, 30)
  else
    r = gad_json({ "threads", "resume", "--topic", "Dreaming", "--dir", key, "--conv", conv }, 30)
  end
  rex.client.queue("session.select", { session_id = r.session_id, window_id = r.window_id })
end

---------------------------------------------------------------------------
-- The manager
---------------------------------------------------------------------------

-- manager opens the manager page (gad ui: places, threads, today, Tidy Up
-- and the config) in a pane beside the one you're in, starting its server
-- if it isn't running. Threads it starts are shown in the app that asked.
local function open_page(ctx, page)
  if ctx ~= nil and ctx.server ~= nil then
    fail("the session is on " .. ctx.server .. "; the manager runs on this machine")
  end
  local args = { "ui" }
  if page then args[#args + 1] = "--page"; args[#args + 1] = page end
  local label = caller_label(ctx)
  if label then args[#args + 1] = "--app"; args[#args + 1] = label end
  if not (ctx and ctx.block_id) then
    args[#args + 1] = "--print"
    return tell("The manager is at " .. trim(gad(args, 30)))
  end
  local argv = { find_tools().gad }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { env = { REX_BLOCK = ctx.block_id }, timeout = 30 })
  if r == nil then fail(err) end
  if not r.ok then fail(trim(r.stderr ~= "" and r.stderr or r.stdout):gsub("^gad:%s*", "")) end
end

local function manager(ctx) open_page(ctx, nil) end

-- surface opens the Surface: weather, airports and Rex, kept current.
local function surface(ctx) open_page(ctx, "surface") end

---------------------------------------------------------------------------
-- agentpad (github.com/travelingflwr/agentpad): the drawn board and chat
---------------------------------------------------------------------------

-- find_agentpad is where `make install` and Homebrew put agentpad, or nil.
local function find_agentpad()
  if is_windows then return nil end
  for _, p in ipairs({ home .. "/.local/bin/agentpad", "/opt/homebrew/bin/agentpad", "/usr/local/bin/agentpad",
    "/home/linuxbrew/.linuxbrew/bin/agentpad" }) do
    local r = rex.exec({ "test", "-x", p }, { stdout = false, stderr = false })
    if r and r.ok then return p end
  end
  return nil
end

local function here(ctx, what)
  if ctx ~= nil and ctx.server ~= nil then
    fail("the session is on " .. ctx.server .. "; " .. what .. " shows this machine's agents")
  end
  if not (ctx and ctx.session_id and ctx.block_id) then fail("open " .. what .. " from a Rex pane") end
end

local function agentpad_pane(argv, label, cwd)
  return rex.layout.block{ flavor = "com.superlogical.terminal.shell", label = label,
    options = { command = argv, login = false, cwd = cwd } }
end

-- close_labelled closes the pane with that label in the tab you're in, and
-- says whether there was one.
local function close_labelled(session, label)
  local view, err = rex.call("session.view", { session_id = session })
  if not view then fail(err) end
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.window_id == view.active_window_id and w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.label == label then
          local done, why = rex.call("block.close", { session_id = session, block_id = b.block_id })
          if not done then fail(why) end
          return true
        end
      end
    end
  end
  return false
end

-- agent_board floats the board over the tab, or closes it. The label and the
-- place are the ones `agentpad float` uses, so each closes the other's.
local function agent_board(bin)
  return function(ctx)
    here(ctx, "Agent Board")
    if close_labelled(ctx.session_id, "Agents") then return end
    local made, why = rex.call("session.new_layer", { session_id = ctx.session_id, focus = true,
      bounds = { 0.66, 0.05, 0.32, 0.6 }, layout = agentpad_pane({ bin, "board" }, "Agents", home) })
    if not made then fail(why) end
  end
end

-- agent_activity opens the activity view beside this pane, or closes the one
-- this tab has.
local function agent_activity(bin)
  return function(ctx)
    here(ctx, "Agent Activity")
    if close_labelled(ctx.session_id, "Activity") then return end
    local made, why = rex.call("session.new_split", { session_id = ctx.session_id, anchor_id = ctx.block_id,
      direction = "horizontal", side = "after", ratio = 0.62, focus = true,
      layout = agentpad_pane({ bin, "activity" }, "Activity", home) })
    if not made then fail(why) end
  end
end

-- agent_chat asks for a place and opens Claude Code there as a drawn chat, in
-- a new tab of this session.
local function agent_chat(bin)
  return function(ctx)
    here(ctx, "Agent Chat")
    local places = gad_json({ "threads", "places" }, 60)
    places[#places + 1] = { id = OTHER_FOLDER, title = "Other Folder…", subtitle = "Any folder on this machine", icon = "plus" }
    local dir, why = rex.ui.pick{ title = "Agent Chat", placeholder = "Place", confirm = "Start", items = places }
    if dir == nil then return stop(why) end
    if dir == OTHER_FOLDER then
      dir, why = browse(nil, "Agent Chat in…", "Use")
      if dir == nil then return stop(why) end
    end
    local name = dir:match("([^/]+)/*$") or "Chat"
    local made, err = rex.call("session.new_window", { session_id = ctx.session_id, window_label = name,
      layout = agentpad_pane({ bin, "chat", dir }, nil, dir) })
    if not made then fail(err) end
  end
end

---------------------------------------------------------------------------
-- The panel (gadwall_panel.lua): who needs you, and your work, in one block
---------------------------------------------------------------------------

local PANEL, PANEL_COLUMNS = "gadwall.rex.panel", 40

-- Where gad keeps its state, as stateDir in config.go has it.
local function state_dir()
  local d = getenv("GAD_STATE_DIR")
  if d then return expand(d) end
  if is_windows and getenv("LOCALAPPDATA") then return expand(getenv("LOCALAPPDATA")) .. "/gadwall" end
  if getenv("XDG_STATE_HOME") then return expand(getenv("XDG_STATE_HOME")) .. "/gadwall" end
  return home .. "/.local/state/gadwall"
end

local function panel_block(ctx, floating)
  return { block = { flavor = PANEL, label = "Gadwall", options = { session = ctx.session_id, panel = floating,
    client = floating and ctx.client_id or nil, gad = find_tools().gad, state = state_dir() } } }
end

-- The panel's width as a part of the window: about PANEL_COLUMNS on any screen.
local function panel_width(session, window, view)
  local block, part
  local function first(node)
    if not node or block then return end
    if node.block_id then
      block, part = node.block_id, node.rect and node.rect[3] or 1
      return
    end
    if node.split then first(node.split.before); first(node.split.after) end
  end
  for _, w in ipairs(view.windows or {}) do
    if w.window_id == window then
      for _, l in ipairs(w.layers or {}) do if l.kind == "tiled" then first(l.layout) end end
    end
  end
  local size = block and rex.call("com.superlogical.terminal.size", { session_id = session, block_id = block })
  if type(size) ~= "table" or (size.columns or 0) < 1 or (part or 0) <= 0 then return 0.25 end
  return math.max(0.15, math.min(0.95, PANEL_COLUMNS / (size.columns / part)))
end

-- panel floats the panel over the left of the tab, or closes it.
local function panel(ctx)
  local session = ctx.session_id
  if not session then fail("open Gadwall from a Rex window") end
  local view, err = rex.call("session.view", { session_id = session })
  if not view then fail(err) end
  local here = false
  for _, w in ipairs(view.windows or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.kind == "floating" and l.blocks or {}) do
        if b.flavor == PANEL then
          -- One at a time: a panel left in another tab goes too.
          rex.call("session.close_layer", { session_id = session, layer_id = l.layer_id })
          here = here or w.window_id == view.active_window_id
        end
      end
    end
  end
  if here then return end
  local made, why = rex.call("session.new_layer", { session_id = session, focus = true, window_id = view.active_window_id,
    bounds = { 0, 0, panel_width(session, view.active_window_id, view), 1 }, layout = panel_block(ctx, true) })
  if not made then fail(why) end
end

-- panel_dock docks the panel at the left or right edge of the tab, moves it
-- there (it keeps its timelines, unless panes are stacked there), or closes it if that's where it is.
local function panel_dock(side)
  return function(ctx)
    local session = ctx.session_id
    if not session then fail("open Gadwall from a Rex window") end
    local view, err = rex.call("session.view", { session_id = session })
    if not view then fail(err) end
    local root, docked
    for _, w in ipairs(view.windows or {}) do
      if w.window_id == view.active_window_id then
        for _, l in ipairs(w.layers or {}) do
          if l.kind == "tiled" then
            root = l.layout
            for _, b in ipairs(l.blocks or {}) do if b.flavor == PANEL then docked = b.block_id end end
          end
        end
      end
    end
    if not root then fail("there's no pane here to dock beside") end

    -- The pane furthest to that side, and the side the panel is on now.
    local edge, edge_x, edge_height, at
    local function visit(node)
      if node.block_id then
        local x = node.rect[1] + node.rect[3] / 2
        if node.block_id == docked then at = x
        elseif not edge or (side == "left" and x < edge_x) or (side == "right" and x > edge_x) then
          edge, edge_x, edge_height = node.block_id, x, node.rect[4]
        end
      elseif node.split then visit(node.split.before); visit(node.split.after) end
    end
    visit(root)

    local width = math.min(0.5, panel_width(session, view.active_window_id, view))
    local place = { session_id = session, direction = "horizontal", side = side == "left" and "before" or "after",
      ratio = side == "left" and width or 1 - width }
    local done, why
    if docked and (not edge or (side == "left") == (at < edge_x)) then
      done, why = rex.call("block.close", { session_id = session, block_id = docked })
    elseif docked and edge_height > 0.99 then
      place.block_id, place.anchor_block_id = docked, edge
      done, why = rex.call("session.move_block", place)
    else
      place.anchor_id, place.layout, place.focus = root.block_id or root.split.split_id, panel_block(ctx, false), false
      done, why = rex.call("session.new_split", place)
      -- Rex moves a pane only beside another pane, which would leave the panel
      -- as short as that one; beside a stack, a new panel takes its place.
      if done and docked then done, why = rex.call("block.close", { session_id = session, block_id = docked }) end
    end
    if not done then fail(why) end
  end
end

---------------------------------------------------------------------------
-- Registering
---------------------------------------------------------------------------

local function action(name, title, description, keywords, run, category)
  rex.action{ name = name, title = title, description = description, category = category,
    keywords = keywords, run = run }
end

action("gad_new_rex_thread", "New Thread…", "An agent in a new tab of a topic's session, in a place's folder",
  "gad thread new agent claude codex opencode topic session tab project start", new_rex_thread, "Threads")
action("gad_go_thread", "Go to Thread…", "Agent threads in Rex tabs on every machine, newest first; jump to one",
  "gad thread threads agent claude codex go jump switch find topic session tab", go_to_thread, "Threads")
action("gad_move_thread", "Move Thread…", "Carry a thread to another machine: it resumes there from Atuin",
  "gad thread move machine mallard nova carry resume atuin", move_thread, "Threads")
action("gad_tidy_threads", "Tidy Up Threads…", "Archive tabs: a conversation open twice, a closed or parked place, quiet ones",
  "gad thread tidy archive close quiet stale twin", tidy_threads, "Threads")
action("gad_think", "Think…", "Dreaming: continue a conversation about big things, or start one",
  "gad think dream dreaming conversation deep talk ai society aspiration", think, "Threads")
action("gad_today", "Today's Board…", "What's overdue, due soon, unfinished and active this week; pick one to start a thread",
  "gad today board due overdue unfinished week dashboard agenda", today, "Gadwall")
action("gad_tidy", "Tidy Up…", "What's stale, unreachable or overdue, with a fix for each",
  "gad project case clean stale overdue unreachable", tidy, "Gadwall")
action("gad_manage", "Manage Places…", "Describe, tag, park, close or reopen a place",
  "gad project case note describe tag park close reopen severity", manage, "Gadwall")
action("gad_manager", "Open Manager…", "Places, threads, today, Tidy Up and the config, in a page beside this pane",
  "gad manager gui page dashboard places threads manage edit config kinds", manager, "Gadwall")
action("gad_surface", "Open Surface…", "Weather for your places, your airports, and Rex news Claude picked, kept current",
  "gad surface weather aviation metar taf airport rex news proactive cards", surface, "Gadwall")
action("gad_shell", "Open Shell in…", "A shell session in a project's or case's folder",
  "gad shell terminal session project case folder", shell, "Gadwall")

-- agentpad's views, when it's installed.
local agentpad = find_agentpad()
if agentpad then
  action("gad_agent_board", "Agent Board", "Every agent as a card, floating over this tab; again to close it",
    "gad agentpad agents board float cards claude status", agent_board(agentpad), "Agents")
  action("gad_agent_activity", "Agent Activity", "Who needs you, what's working, and your plan usage, beside this pane; again to close it",
    "gad agentpad agents activity needs usage context plan approve", agent_activity(agentpad), "Agents")
  action("gad_agent_chat", "Agent Chat…", "Claude Code as a drawn chat, in a place's folder",
    "gad agentpad agent chat claude conversation surface", agent_chat(agentpad), "Agents")
end

-- Rex before server 1.1 has no Lua blocks, so no panel.
if rex.plugin then
  rex.plugin{ name = "gadwall", module = "gadwall_panel" }
  action("gad_panel", "Show or Hide the Panel", "Who needs you now, today, threads, places and Tidy Up, floating over this tab",
    "gad panel agents now today board sidebar status blocked", panel, "Gadwall")
  action("gad_panel_right", "Show or Hide the Panel on the Right", "Docked at the right of this tab, in a pane of its own",
    "gad panel agents dock split beside right", panel_dock("right"), "Gadwall")
  action("gad_panel_left", "Show or Hide the Panel on the Left", "Docked at the left of this tab, in a pane of its own",
    "gad panel agents dock split beside left", panel_dock("left"), "Gadwall")
end

-- A New <Kind>… action for each kind that's created from a template.
local ok, kinds = pcall(gad_json, { "kinds", "--json" }, 20)
if ok and type(kinds) == "table" then
  for _, k in ipairs(kinds) do
    if k.create then
      -- gsub's results go into locals: a gsub inside a ".." expression has
      -- made Rex's Lua (gopher-lua) panic before.
      local id = k.name:gsub("%W", "_")
      local title = k.name:gsub("^%l", string.upper)
      local on = ""
      if k.machine then
        local mid = k.machine:gsub("%W", "_")
        id = mid .. "_" .. id
        on = " on " .. k.machine
      end
      action("gad_new_" .. id, "New " .. title .. on .. "…",
        "Create a " .. k.name .. on .. " from its template and start a thread in it",
        "gad new create " .. k.name .. " " .. k.plural, new_of_kind(k), "Gadwall")
    end
  end
else
  rex.log("warn", "gad: can't run gad (" .. tostring(kinds) .. "); install it to " .. find_tools().gad)
end

local function bind_key(key)
  if bound_key ~= nil then pcall(rex.unbind, bound_key) end
  bound_key = nil
  if key then rex.bind(key, "gad_new_rex_thread"); bound_key = key end
end

local function bind_board_key(key)
  if bound_board_key ~= nil then pcall(rex.unbind, bound_board_key) end
  bound_board_key = nil
  if key then rex.bind(key, "gad_today"); bound_board_key = key end
end

-- The panel's keys, by option name.
local PANEL_KEYS = { panel_key = "gad_panel", panel_right_key = "gad_panel_right", panel_left_key = "gad_panel_left" }

local function bind_panel_key(option, key)
  if bound_panel[option] then pcall(rex.unbind, bound_panel[option]) end
  bound_panel[option] = nil
  if key and rex.plugin then rex.bind(key, PANEL_KEYS[option]); bound_panel[option] = key end
end

function M.setup(opts)
  opts = opts or {}
  for option in pairs(PANEL_KEYS) do
    if opts[option] ~= nil then bind_panel_key(option, opts[option]) end
  end
  if opts.board_key ~= nil then bind_board_key(opts.board_key) end
  if opts.bin ~= nil then config.bin = opts.bin; tools = nil end
  if opts.key ~= nil then bind_key(opts.key) end
  return M
end

bind_key(config.key)
bind_board_key(config.board_key)
for option in pairs(PANEL_KEYS) do bind_panel_key(option, config[option]) end

M._internal = { find_tools = find_tools, gad = gad, start_thread = start_thread, start_from_place = start_from_place,
  tidy = tidy, manage = manage, go_to_thread = go_to_thread, new_rex_thread = new_rex_thread, today = today, browse = browse, new_folder = new_folder, apply_fix = apply_fix,
  reset = function() tools = nil end }

return M
