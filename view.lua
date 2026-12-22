-- The routines view. Show Routines runs it in a tab:
--
--   rex do view.lua --args '{"file": ..., "state_dir": ..., "rex": ..., "tz": ..., "key": ..., "loaded": ...,
--                            "keys": ..., "block": ...}'
--
-- Every 5 seconds it draws each routine with its schedule, its next and last start, and the status of the agents in
-- its tabs. Agents report that status to Rex themselves (Claude Code does), and Rex keeps it for each terminal.
--
-- The script runs in the Rex server, not in the tab. A shell in the tab (VIEW in init.lua) gives it the tab's block,
-- and sends the keys of the tab to the FIFO `keys`. With them you select a routine, open its tab, run it or pause it.

-- The folder of this file. Standard Lua puts "@" before the path; Rex does not.
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.-)[^/]*$")
local clock = assert(loadfile(here .. "clock.lua"))()
local cron = assert(loadfile(here .. "cron.lua"))(clock)
local core = assert(loadfile(here .. "core.lua"))(clock, cron)
local screen = assert(loadfile(here .. "screen.lua"))(core, clock, cron)

local o = core.options(rex.args)

-- The rows and columns of this tab, and the client that uses it (or used it last, or nil), from its block. The block's
-- session comes from `rex whoami`, and again when the tab moves to another session.
local session
local function size()
  local block = o.block
  if type(block) ~= "string" or block == "" then return 24, 80 end
  for _ = 1, 2 do
    if session then
      local s = rex.call("block.method", { session_id = session, block_id = block, method = "size" })
      if type(s) == "table" and tonumber(s.rows) and tonumber(s.columns) then
        return s.rows, s.columns, s.owner or type(s.desired) == "table" and s.desired[1] and s.desired[1].client_id
      end
    end
    local r = rex.exec({ o.rex, "--autostart=false", "whoami", "--json" }, { env = { REX_BLOCK = block }, timeout = 10 })
    local ok, me = pcall(rex.json.decode, r and r.ok and r.stdout or "")
    session = ok and type(me) == "table" and me.session_id or nil
  end
  return 24, 80
end

local function scheduler_runs()
  local r = rex.exec({ "sh", "-c", 'p=$(cat "$1/scheduler.pid" 2>/dev/null) && ps -p "$p" -o args= | grep -qF scheduler.lua',
    "sh", o.state_dir })
  return r ~= nil and r.ok
end

-- Calls a method of a terminal.
local function ask(sid, block, method, args)
  return rex.call("block.method", { session_id = sid, block_id = block, method = method, args = args })
end

-- The time of an RFC 3339 timestamp in UTC, or nil.
local function stamp(text)
  local y, mo, d, h, mi, s = tostring(text):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  return y and clock.timegm{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h),
    min = tonumber(mi), sec = tonumber(s) } or nil
end

-- An error record for a terminal whose program failed, or nil: the folder is not there, or the agent is not on the PATH.
-- Rex keeps such a terminal only when its program failed at once, and closes it when the program ran longer. The last
-- line of the terminal says why.
local function exit_failure(sid, block)
  local p = ask(sid, block, "process")
  local code = type(p) == "table" and type(p.last_exit) == "table" and p.last_exit.exit_code or 0
  if code == 0 then return nil end
  local screen_text, last = ask(sid, block, "format", { format = "text" }), nil
  local content = tostring(type(screen_text) == "table" and screen_text.content or "")
  for line in content:gmatch("[^\n]*%S[^\n]*") do last = line end
  return { state = "error", msg = "It stopped (" .. (p.last_exit.error or ("exit " .. code)) .. ")"
    .. (last and (": " .. last:gsub("^%s+", "")) or "") }
end

-- The status of each routine: of the panes of its tabs (each tab has the routine's name) in the session of each
-- project, the one that matters most. So an older agent that waits for you still shows after a newer start. And the tab
-- to open for each routine: the one with that status, or else its last tab.
local function statuses(routines)
  local sessions = {}
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    if type(s.label) == "string" then sessions[s.label:lower()] = s.session_id end
  end
  -- The tabs of a session. A script sees them only after it attaches to the session, as the rex CLI does. It
  -- detaches after the statuses are read, so that it does not get the session's events while it waits.
  local views = {}
  local function windows(sid)
    if sid == nil then return {} end
    if views[sid] == nil then
      local attached = rex.call("session.attach", { session_id = sid })
      views[sid] = attached and attached.view and attached.view.windows or {}
    end
    return views[sid]
  end
  local out, tabs = {}, {}
  for _, r in ipairs(routines) do
    for _, p in ipairs(r.projects) do
      local sid = sessions[p.session:lower()]
      for _, w in ipairs(windows(sid)) do
        if type(w.label) == "string" and w.label:lower() == r.name:lower() then
          local tab = { session_id = sid, window_id = w.window_id }
          if out[r.name] == nil then tabs[r.name] = tab end
          for _, layer in ipairs(w.layers or {}) do
            for _, b in ipairs(layer.blocks or {}) do
              local st = ask(sid, b.block_id, "program_status")
              local records = st and st.records or {}
              -- The status of a program can outlive it, but not while it works or waits for you.
              local top
              for _, record in ipairs(records) do top = screen.worse(top, record) end
              if top == nil or top.state == "idle" or top.state == "done" then
                local failure = exit_failure(sid, b.block_id)
                if failure then records = { failure } end
              end
              for _, record in ipairs(records) do
                record.since = stamp(record.updated_at)
                if screen.worse(out[r.name], record) == record then out[r.name], tabs[r.name] = record, tab end
              end
            end
          end
        end
      end
    end
  end
  for sid in pairs(views) do rex.call("session.detach", { session_id = sid }) end
  return out, tabs
end

-- Tells Show Routines that this view runs, and for which config load.
local function heartbeat()
  local file = o.state_dir .. "/view.json"
  local f = io.open(file .. ".tmp", "w")
  if f == nil then return end
  f:write(assert(rex.json.encode({ loaded = o.loaded, at = os.time() })), "\n")
  f:close()
  os.rename(file .. ".tmp", file)
end

-- What the last draw read: the data of the screen, or the error. And what the last frame shows where (screen.lines).
local data, failed
local view = { top = 1, names = {}, at = {}, chips = {} }

-- The name of the selected routine, and the line above the keys with the time when it goes away.
local selected, note, note_ends
local function say(text)
  note, note_ends = text, os.time() + 10
end

-- The order of the routines: "next" (in groups) or "file". The O key changes it, and the file view-order keeps it
-- for the next view.
local ORDER = o.state_dir .. "/view-order"
local order = "next"
do
  local f = io.open(ORDER, "r")
  if f then
    if f:read("*l") == "file" then order = "file" end
    f:close()
  end
end

local function frame(follow)
  if data == nil and failed == nil then return end
  if note and os.time() >= note_ends then note = nil end
  local rows, cols = size()
  local ok, lines, shown = pcall(function()
    if failed then error(failed, 0) end
    data.order, data.selected, data.note = order, selected, note
    return screen.lines(data, cols, rows, view.top, follow)
  end)
  if ok then view = shown else lines = { "", "  " .. tostring(lines) } end
  -- Draw over the last frame without clearing it first, so the view does not flicker.
  local out = { "\27[?25l\27[H" }
  for i = 1, math.min(#lines, rows) do
    table.insert(out, lines[i] .. "\27[K" .. (i < math.min(#lines, rows) and "\n" or ""))
  end
  table.insert(out, "\27[J")
  io.write(table.concat(out))
  io.flush()
end

local function draw()
  if rex.call("server.status") == nil then
    io.write("\27[?1000l\27[?1006l\27[?25h")
    io.flush()
    rex.stop(0)
    return
  end
  heartbeat()
  local ok, d = pcall(function()
    local routines = core.read(o.file)
    local err = core.check_all(routines)
    if err then error(o.file .. ": " .. err, 0) end
    local status, tabs = statuses(routines)
    return { now = os.time(), tz = o.tz, routines = routines, runs = core.read_runs(o.state_dir),
      status = status, tabs = tabs, scheduler = scheduler_runs(), key = o.key }
  end)
  if ok then data, failed = d, nil else data, failed = nil, d end
  frame()
end

-- Opens the tab of a routine: it becomes the active tab of its session, and the client that uses this view goes to it.
local function open(name)
  local tab = data and data.tabs[name]
  if tab == nil then return say(name .. " has no open tab. Press R to run it.") end
  local ok, err = rex.call("session.focus_window", { session_id = tab.session_id, window_id = tab.window_id })
  if ok == nil then return say("Could not open the tab: " .. tostring(err)) end
  local _, _, client = size()
  if type(client) ~= "string" then return say("The tab of " .. name .. " is the active tab of its session now.") end
  ok, err = rex.call("client.perform", { client_id = client, action = "session.select", args = tab,
    session_id = tab.session_id, timeout_ms = 5000 })
  if ok == nil then say("The tab of " .. name .. " is active, but this app did not go to it: " .. tostring(err)) end
end

-- An R that comes less than half a second after another one, or after a start, does nothing. So a key that you hold
-- down does not confirm its own question, and the keys that you press during a start do not start it again.
local quiet, presses = true, 0
local function hush()
  quiet, presses = false, presses + 1
  local n = presses
  rex.after(0.5, function() if n == presses then quiet = true end end)
end

-- Runs a routine in all its projects, after a second R: a key or a click by mistake must not start an agent.
local asked, asked_ends
local function run(name)
  local was_quiet = quiet
  hush()
  if not was_quiet then return end
  if asked ~= name or os.time() >= asked_ends then
    asked, asked_ends = name, os.time() + 10
    return say("Run " .. name .. " now? Press R again.")
  end
  asked = nil
  say("Starting " .. name .. "…")
  frame()
  local _, err = rex.invoke("run_routine", { name = name, project = "*", host = "local" })
  say(err and ("Not started: " .. tostring(err)) or ("Started " .. name .. "."))
  hush()
end

local function pause(name)
  local r = data and core.find(data.routines, name)
  if r == nil or r.schedule == nil then return say(name .. " has no schedule to pause.") end
  local _, err = rex.invoke("pause_routine", { name = name, paused = not r.paused, host = "local" })
  say(err and ("Not changed: " .. tostring(err)) or ((r.paused and "Resumed " or "Paused ") .. name .. "."))
end

-- The keys of the tab: ↑ and ↓ select a routine, Page Up and Page Down go one page, Home and End to the first and the
-- last. Enter opens the tab of the selected routine, R runs it and P pauses or resumes it. The mouse wheel scrolls. A
-- click on a routine selects it and opens its tab when it has one, a click on "▲ more" or "▼ more" goes one page, and a
-- click on a key at the bottom presses it. O changes the order. A piece of input can end in the middle of a key, so
-- the rest waits for the next piece.
local MOVES = { ["\27[A"] = -1, ["\27OA"] = -1, ["\27[B"] = 1, ["\27OB"] = 1 }
local PAGES = { ["\27[5~"] = "page_up", ["\27[6~"] = "page_down" }
local ENDS = { ["\27[H"] = 1, ["\27OH"] = 1, ["\27[1~"] = 1, ["\27[F"] = math.huge, ["\27OF"] = math.huge,
  ["\27[4~"] = math.huge }
local ACTIONS = { ["\r"] = open, ["\n"] = open, r = run, R = run, p = pause, P = pause }

-- Selects routine number i, or the first or the last one.
local function select_number(i)
  selected = view.names[math.max(1, math.min(i, #view.names))]
end

-- One action at a time: the keys that come while it waits for Rex do nothing.
local busy = false
local function act(fn, name)
  if busy or name == nil then return end
  busy = true
  local ok, err = pcall(fn, name)
  busy = false
  if not ok then say(tostring(err)) end
  draw()
end

local function press(key)
  if MOVES[key] then
    local at
    for i, name in ipairs(view.names) do if name == selected then at = i end end
    select_number(at and at + MOVES[key] or view.top)
    return frame(true)
  elseif PAGES[key] then
    view.top = view[PAGES[key]] or (key == "\27[5~" and 1 or #view.names)
    select_number(view.top)
    return frame(true)
  elseif ENDS[key] then
    select_number(ENDS[key])
    return frame(true)
  elseif ACTIONS[key] then
    return act(ACTIONS[key], selected)
  elseif key == "o" or key == "O" then
    order = order == "next" and "file" or "next"
    local f = io.open(ORDER, "w")
    if f then
      f:write(order, "\n")
      f:close()
    end
    view.top = 1
    return frame()
  end
  local b, col, row, kind = key:match("^\27%[<(%d+);(%d+);(%d+)([Mm])$")
  b, col, row = tonumber(b), tonumber(col), tonumber(row)
  if b and b >= 64 and b < 128 then
    view.top = view.top + (b % 4 == 0 and -1 or b % 4 == 1 and 1 or 0)
    return frame()
  elseif b and kind == "M" and b % 4 == 0 and b < 32 then
    if row == view.up or row == view.down then
      view.top = row == view.up and view.page_up or view.page_down
      return frame()
    end
    for _, c in ipairs(view.chips) do
      if c.row == row and col >= c.from and col <= c.to then return press(c.key) end
    end
    if view.at[row] then
      selected = view.at[row]
      if data and data.tabs[selected] then return act(open, selected) end
      frame(true)
    end
  end
end

local pending = ""
local function keys(piece)
  pending = pending .. piece
  while pending ~= "" do
    local key = pending:match("^\27%[<%d+;%d+;%d+[Mm]") or pending:match("^\27[%[O][%d;]*[%a~]")
    if key == nil then
      -- The start of a key that the next piece completes.
      if pending:match("^\27[%[O]?<?[%d;]*$") then break end
      key = pending:match("^[%z\1-\127\192-\255][\128-\191]*") or pending:sub(1, 1)
    end
    pending = pending:sub(#key + 1)
    press(key)
  end
end

rex.exec({ "sh", "-c", 'mkdir -p "$1" && chmod 700 "$1"', "sh", o.state_dir })
if type(o.keys) == "string" then
  -- Mouse reports for the wheel and clicks, as SGR codes. The reader of the FIFO outlives this script's top level,
  -- and stops when the shell in the tab closes the FIFO.
  io.write("\27[?1000h\27[?1006h")
  rex.exec.start({ "cat", o.keys }, { detach = true, stdout = keys })
end
-- The first frame comes after `rex do` writes that a timer runs, so it covers that line.
rex.after(0.2, draw)
rex.every(5, draw)
