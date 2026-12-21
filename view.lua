-- The routines view. Show Routines runs it in a tab:
--
--   rex do view.lua --args '{"file": ..., "state_dir": ..., "rex": ..., "tz": ..., "key": ..., "loaded": ...,
--                            "keys": ..., "block": ...}'
--
-- Every 5 seconds it draws each routine with its schedule, its next and last start, and the status of the agents in
-- its tabs. Agents report that status to Rex themselves (Claude Code does), and Rex keeps it for each terminal.
--
-- The script runs in the Rex server, not in the tab. A shell in the tab (VIEW in init.lua) gives it the tab's block,
-- and sends the keys of the tab to the FIFO `keys`. When the routines do not fit, they scroll.

-- The folder of this file. Standard Lua puts "@" before the path; Rex does not.
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.-)[^/]*$")
local clock = assert(loadfile(here .. "clock.lua"))()
local cron = assert(loadfile(here .. "cron.lua"))(clock)
local core = assert(loadfile(here .. "core.lua"))(clock, cron)
local screen = assert(loadfile(here .. "screen.lua"))(core, clock, cron)

local o = core.options(rex.args)

-- The rows and columns of this tab, from its block. The block's session comes from `rex whoami`, and again when the
-- tab moves to another session.
local session
local function size()
  local block = o.block
  if type(block) ~= "string" or block == "" then return 24, 80 end
  for _ = 1, 2 do
    if session then
      local s = rex.call("block.method", { session_id = session, block_id = block, method = "size" })
      if type(s) == "table" and tonumber(s.rows) and tonumber(s.columns) then return s.rows, s.columns end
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

-- The status of each routine: of the panes of its tabs (each tab has the routine's name) in the session of each
-- project, the one that matters most. So an older agent that waits for you still shows after a newer start.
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
  local out = {}
  for _, r in ipairs(routines) do
    for _, p in ipairs(r.projects) do
      local sid = sessions[p.session:lower()]
      for _, w in ipairs(windows(sid)) do
        if type(w.label) == "string" and w.label:lower() == r.name:lower() then
          for _, layer in ipairs(w.layers or {}) do
            for _, b in ipairs(layer.blocks or {}) do
              local st = rex.call("block.method", { session_id = sid, block_id = b.block_id, method = "program_status" })
              for _, record in ipairs(st and st.records or {}) do out[r.name] = screen.worse(out[r.name], record) end
            end
          end
        end
      end
    end
  end
  for sid in pairs(views) do rex.call("session.detach", { session_id = sid }) end
  return out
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

-- What the last draw read: the data of the screen, or the error. And the routine at the top, with the screen rows of
-- "▲ more" and "▼ more", from the last frame.
local data, failed
local view = { top = 1 }

-- The order of the routines: "next" (by next start) or "file". The O key changes it, and the file view-order keeps it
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

local function frame()
  if data == nil and failed == nil then return end
  local rows, cols = size()
  local ok, lines, shown = pcall(function()
    if failed then error(failed, 0) end
    data.order = order
    return screen.lines(data, cols, rows, view.top)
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
    return { now = os.time(), tz = o.tz, routines = routines, runs = core.read_runs(o.state_dir),
      status = statuses(routines), scheduler = scheduler_runs(), key = o.key }
  end)
  if ok then data, failed = d, nil else data, failed = nil, d end
  frame()
end

-- The keys of the tab: ↑ and ↓ move one routine, Page Up and Page Down one page, Home and End to the first and the
-- last. The mouse wheel moves one routine, and a click on "▲ more" or "▼ more" one page. O changes the order, and goes
-- to the first routine. A piece of input can end in the middle of a key, so the rest waits for the next piece.
local MOVES = { ["\27[A"] = -1, ["\27OA"] = -1, ["\27[B"] = 1, ["\27OB"] = 1 }
local PAGES = { ["\27[5~"] = "page_up", ["\27[6~"] = "page_down" }
local ENDS = { ["\27[H"] = 1, ["\27OH"] = 1, ["\27[1~"] = 1, ["\27[F"] = math.huge, ["\27OF"] = math.huge,
  ["\27[4~"] = math.huge }
local pending = ""
local function keys(piece)
  pending = pending .. piece
  local moved = false
  while pending ~= "" do
    local key = pending:match("^\27%[<%d+;%d+;%d+[Mm]") or pending:match("^\27[%[O][%d;]*[%a~]")
    if key == nil then
      -- The start of a key that the next piece completes.
      if pending:match("^\27[%[O]?<?[%d;]*$") then break end
      key = pending:match("^[%z\1-\127\192-\255][\128-\191]*") or pending:sub(1, 1)
    end
    pending = pending:sub(#key + 1)
    local top = view.top
    if MOVES[key] then
      top = top + MOVES[key]
    elseif PAGES[key] then
      top = view[PAGES[key]] or top
    elseif ENDS[key] then
      top = ENDS[key]
    elseif key == "o" or key == "O" then
      order = order == "next" and "file" or "next"
      local f = io.open(ORDER, "w")
      if f then
        f:write(order, "\n")
        f:close()
      end
      top, moved = 1, true
    else
      local b, row, kind = key:match("^\27%[<(%d+);%d+;(%d+)([Mm])$")
      b, row = tonumber(b), tonumber(row)
      if b and b >= 64 and b < 128 then
        top = top + (b % 4 == 0 and -1 or b % 4 == 1 and 1 or 0)
      elseif b and kind == "M" and b % 4 == 0 and b < 32 then
        if row == view.up then top = view.page_up or top end
        if row == view.down then top = view.page_down or top end
      end
    end
    if top ~= view.top then
      view.top = top
      moved = true
    end
  end
  if moved then frame() end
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
