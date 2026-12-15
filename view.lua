-- The routines view. Show Routines runs it in a tab:
--
--   rex do view.lua --args '{"file": ..., "state_dir": ..., "rex": ..., "tz": ..., "key": ...}'
--
-- Every 5 seconds it draws each routine with its schedule, its next and last start, and the status of the agent in
-- its newest tab. Agents report that status to Rex themselves (Claude Code does), and Rex keeps it for each terminal.

-- The folder of this file. Standard Lua puts "@" before the path; Rex does not.
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.-)[^/]*$")
local clock = assert(loadfile(here .. "clock.lua"))()
local cron = assert(loadfile(here .. "cron.lua"))(clock)
local core = assert(loadfile(here .. "core.lua"))(clock, cron)
local screen = assert(loadfile(here .. "screen.lua"))(core, clock, cron)

local o = core.options(rex.args)

-- The rows and columns of this tab.
local function size()
  local r = rex.exec({ "sh", "-c", "stty size </dev/tty" })
  local rows, cols = (r and r.ok and r.stdout or ""):match("(%d+) (%d+)")
  return tonumber(rows) or 24, tonumber(cols) or 80
end

local function scheduler_runs()
  local r = rex.exec({ "sh", "-c", 'p=$(cat "$1/scheduler.pid" 2>/dev/null) && ps -p "$p" -o args= | grep -qF scheduler.lua',
    "sh", o.state_dir })
  return r ~= nil and r.ok
end

-- The status of each routine: of its newest tab (the tab has the routine's name) in the session of each project, the
-- one that matters most.
local function statuses(routines)
  local sessions = {}
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    if type(s.label) == "string" then sessions[s.label:lower()] = s.session_id end
  end
  -- The tabs of a session. A script sees them only after it attaches to the session, as the rex CLI does.
  local views = {}
  local function windows(sid)
    if sid == nil then return {} end
    if views[sid] == nil then
      local attached = rex.call("session.attach", { session_id = sid })
      views[sid] = attached and attached.view and attached.view.windows or {}
    end
    return views[sid]
  end
  local out = {}
  for _, r in ipairs(routines) do
    for _, p in ipairs(r.projects) do
      local sid = sessions[p.session:lower()]
      local newest
      for _, w in ipairs(windows(sid)) do
        -- Window IDs grow with time, so the largest is the newest.
        if type(w.label) == "string" and w.label:lower() == r.name:lower() and w.focused_block_id
          and (newest == nil or w.window_id > newest.window_id) then
          newest = w
        end
      end
      if newest then
        local st = rex.call("block.method",
          { session_id = sid, block_id = newest.focused_block_id, method = "program_status" })
        for _, record in ipairs(st and st.records or {}) do out[r.name] = screen.worse(out[r.name], record) end
      end
    end
  end
  return out
end

local function draw()
  if rex.call("server.status") == nil then rex.stop(0) end
  local rows, cols = size()
  local ok, lines = pcall(function()
    local routines = core.read(o.file)
    local err = core.check_all(routines)
    if err then error(o.file .. ": " .. err, 0) end
    return screen.lines({ now = os.time(), tz = o.tz, routines = routines, runs = core.read_runs(o.state_dir),
      status = statuses(routines), scheduler = scheduler_runs(), key = o.key }, cols)
  end)
  if not ok then lines = { "", "  " .. tostring(lines) } end
  -- Draw over the last frame without clearing it first, so the view does not flicker.
  local out = { "\27[?25l\27[H" }
  for i = 1, math.min(#lines, rows) do
    table.insert(out, lines[i] .. "\27[K" .. (i < math.min(#lines, rows) and "\n" or ""))
  end
  table.insert(out, "\27[J")
  io.write(table.concat(out))
  io.flush()
end

-- The first frame comes after `rex do` writes that a timer runs, so it covers that line.
rex.after(0.2, draw)
rex.every(5, draw)
