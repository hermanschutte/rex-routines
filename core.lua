-- The parts that the actions (init.lua) and the scheduler (scheduler.lua) share: the routines file, the checks, how
-- a routine starts, and which scheduled routines are due. Load it with loadfile(path)(clock, cron).

local clock, cron = ...

local M = {}

local home = os.getenv("HOME") or ""

-- The folder of the scheduler's pid, state and log. It is fixed, so each config load finds the scheduler that runs.
M.state_dir = (os.getenv("XDG_STATE_HOME") or (home .. "/.local/state")) .. "/rex-routines"

-- The settings and where the files are, from the options of setup{}.
function M.options(opts)
  local config = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local o = {
    file = config .. "/rex/routines.json",
    state_dir = M.state_dir,
    agent = "claude --model {model} --name {name} -- {prompt}",
    model = "default",
  }
  for k, v in pairs(opts or {}) do o[k] = v end
  o.rex = o.rex or M.find_rex()
  return o
end

-- The rex CLI. The Rex server often runs without your shell's PATH, so look in the places Rex installs it first.
function M.find_rex()
  for _, path in ipairs({
    home .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    home .. "/.local/bin/rex",
    "/opt/homebrew/bin/rex",
    "/usr/local/bin/rex",
    "/usr/bin/rex",
  }) do
    local f = io.open(path, "r")
    if f then
      f:close()
      return path
    end
  end
  return "rex"
end

-- Runs a shell script with arguments. Fails with its error output when it fails.
local function sh(script, ...)
  local r, err = rex.exec({ "sh", "-c", script, "sh", ... })
  if r == nil then error(tostring(err), 0) end
  if not r.ok then error((r.stderr:gsub("%s+$", "")), 0) end
  return r.stdout
end

-- Runs the rex CLI, on host (a label from `rex hosts` or an address) or on this machine's server for nil, and returns
-- the JSON it prints, or nil when it prints nothing. It never starts a server: a routine must not start Rex again.
-- It fails after `limit` seconds, or after a minute.
function M.cli(o, host, argv, limit)
  limit = limit or 60
  local cmd = { o.rex, "--autostart=false" }
  if host then
    table.insert(cmd, "-S")
    table.insert(cmd, host)
  end
  for _, a in ipairs(argv) do table.insert(cmd, a) end
  local r, err = rex.exec(cmd, { timeout = limit })
  if r == nil then error("rex: " .. tostring(err), 0) end
  if not r.ok then
    local text = r.stderr ~= "" and r.stderr or r.stdout
    if r.code == -1 and text == "" then text = "no answer in " .. limit .. " seconds" end
    error((host or "rex") .. ": " .. (text:gsub("^Error: ", ""):gsub("%s+$", "")), 0)
  end
  if r.stdout:match("^%s*$") then return nil end
  local data, derr = rex.json.decode(r.stdout)
  if data == nil then error("rex: " .. tostring(derr), 0) end
  return data
end

-- The routines in the file, as a list. No file is no routines.
function M.read(file)
  local f, err = io.open(file, "r")
  if f == nil then
    if err:lower():find("no such file", 1, true) then return {} end
    error(err, 0)
  end
  local text = f:read("*a")
  f:close()
  if text:match("^%s*$") then return {} end
  local data, derr = rex.json.decode(text)
  -- A list has only the keys 1 to n. An object, such as {"routines": []}, is not one.
  local n = 0
  if type(data) == "table" then for _ in pairs(data) do n = n + 1 end end
  if type(data) ~= "table" or n ~= #data then error(file .. ": " .. tostring(derr or "not a list of routines"), 0) end
  return data
end

-- Writes the routines to the file, through a temporary file so a failure leaves the old file. The file is readable
-- only by you, because prompts can be private, and a symlink stays a symlink: the new text goes to its target.
function M.write(file, routines)
  local text, err = "[]", nil
  if #routines > 0 then text, err = rex.json.encode(routines, { indent = true }) end
  if text == nil then error(err, 0) end
  local tmp = file .. ".tmp"
  sh('rm -f "$1" && umask 077 && : >"$1"', tmp)
  local f, ferr = io.open(tmp, "w")
  if f == nil then error(ferr, 0) end
  f:write(text, "\n")
  f:close()
  sh('f=$2; if [ -L "$f" ]; then f=$(realpath "$f") || exit 1; fi; mv -f "$1" "$f"', tmp, file)
end

-- Runs fn while it holds the lock (a folder), so one change at a time runs. After 5 s, a lock is left from a crash.
local function locked(lock, fn)
  sh([[
i=0
until mkdir "$1" 2>/dev/null; do
  i=$((i + 1))
  [ "$i" = 50 ] && rmdir "$1" 2>/dev/null
  [ "$i" -lt 100 ] || { echo "cannot lock $1" >&2; exit 1; }
  sleep 0.1
done]], lock)
  local ok, result = pcall(fn)
  os.remove(lock)
  if not ok then error(result, 0) end
  return result
end

-- Changes the routines in the file: fn changes the list that it gets, and change returns what fn returns. Two
-- changes at the same time both stay.
function M.change(file, fn)
  return locked(file .. ".lock", function()
    local routines = M.read(file)
    local r = fn(routines)
    M.write(file, routines)
    return r
  end)
end

-- The last start of each routine, from runs.json in the state folder: { [name] = { at = time, by = "hand" or
-- "schedule" } }. A start by the scheduler that failed adds failed = { at = time, err = text }, until the next start.
function M.read_runs(dir)
  local f = io.open(dir .. "/runs.json", "r")
  if f == nil then return {} end
  local data = rex.json.decode(f:read("*a"))
  f:close()
  return type(data) == "table" and data or {}
end

-- Records that a routine started now, by "hand" or by "schedule".
local function change_runs(o, fn)
  local file = o.state_dir .. "/runs.json"
  locked(file .. ".lock", function()
    local runs = M.read_runs(o.state_dir)
    fn(runs)
    local f = assert(io.open(file .. ".tmp", "w"))
    f:write(assert(rex.json.encode(runs, { indent = true })), "\n")
    f:close()
    assert(os.rename(file .. ".tmp", file))
  end)
end

function M.record_run(o, name, by)
  sh('mkdir -p "$1" && chmod 700 "$1"', o.state_dir)
  change_runs(o, function(runs) runs[name] = { at = os.time(), by = by } end)
end

-- Records that the scheduler could not start a routine, and why. The last start stays.
function M.record_failure(o, name, err)
  change_runs(o, function(runs)
    runs[name] = runs[name] or {}
    runs[name].failed = { at = os.time(), err = err }
  end)
end

-- Removes the record of a deleted routine, so that a new routine with its name shows no last start.
function M.forget_run(o, name)
  local f = io.open(o.state_dir .. "/runs.json", "r")
  if f == nil then return end
  f:close()
  change_runs(o, function(runs) runs[name] = nil end)
end

-- Moves the record of a renamed routine to its new name, so that the view keeps its last start.
function M.rename_run(o, old, new)
  local f = io.open(o.state_dir .. "/runs.json", "r")
  if f == nil then return end
  f:close()
  change_runs(o, function(runs)
    local run = runs[old]
    runs[old] = nil
    runs[new] = run
  end)
end

local KEYS = { name = true, prompt = true, projects = true, agent = true, schedule = true, tz = true, paused = true,
  icon = true, color = true, replace = true, model = true }

-- The colors of the routines view, in the order that routines without a color get them. They are the theme's own
-- colors, so the view is readable in light and dark themes.
M.COLORS = { "yellow", "blue", "cyan", "green", "magenta", "red" }

-- Names go to the rex CLI as arguments, so they cannot start with a dash. Returns nil, or what is wrong.
function M.bad_name(text)
  if type(text) ~= "string" or text:match("^%s*$") then return "is empty" end
  if text:sub(1, 1) == "-" then return "cannot start with a dash" end
  if text:find("%c") then return "cannot hold control characters" end
end

-- A model goes to the agent as an argument, so the rules of a name apply. Returns nil, or what is wrong.
M.bad_model = M.bad_name

-- Whether the agent command of a routine takes a model. `agent` is the command of routines without their own.
function M.takes_model(r, agent)
  return (r.agent or agent or ""):find("{model}", 1, true) ~= nil
end

-- What is wrong when a routine has a model that its agent does not take, or nil.
function M.lost_model(r, agent)
  if r.model ~= nil and not M.takes_model(r, agent) then
    return r.name .. " has the model " .. r.model .. ", but its agent command has no {model}"
  end
end

-- An icon for the routines view. Returns nil, or what is wrong.
function M.bad_icon(text)
  if type(text) ~= "string" or text == "" or #text > 32 or text:find("%c") then
    return "must be a short text, such as an emoji"
  end
end

-- A session name. Run Routine uses * for all the projects of a routine.
function M.bad_session(text)
  return M.bad_name(text) or (text == "*" and "cannot be *, which means all projects") or nil
end

-- Checks one routine. Returns nil when it is correct, or what is wrong.
function M.check(r)
  if type(r) ~= "table" then return "a routine must be an object" end
  local bad = M.bad_name(r.name)
  if bad then return "the name of a routine " .. bad end
  local what = r.name .. ": "
  for k in pairs(r) do
    if not KEYS[k] then return what .. "unknown field " .. tostring(k) end
  end
  if type(r.prompt) ~= "string" or r.prompt == "" then return what .. "it needs a prompt" end
  if type(r.projects) ~= "table" or #r.projects == 0 then return what .. "it needs a project" end
  local sessions = {}
  for _, p in ipairs(r.projects) do
    if type(p) ~= "table" or type(p.folder) ~= "string" or p.folder == "" then
      return what .. "each project needs a session and a folder"
    end
    bad = M.bad_session(p.session)
    if bad then return what .. "the session of " .. p.folder .. " " .. bad end
    -- A start in one project names it by its session.
    if sessions[p.session:lower()] then return what .. "two projects in the session " .. p.session end
    sessions[p.session:lower()] = true
  end
  if r.agent ~= nil and (type(r.agent) ~= "string" or r.agent:match("^%s*$")) then
    return what .. "the agent must be a command"
  end
  if r.model ~= nil and M.bad_model(r.model) then return what .. "the model " .. M.bad_model(r.model) end
  if r.schedule ~= nil then
    local s, err = cron.parse(r.schedule)
    if s == nil then return what .. "cron " .. err end
  end
  if r.tz ~= nil then
    local c, err = clock.get(r.tz)
    if c == nil then return what .. err end
  end
  if r.paused ~= nil and type(r.paused) ~= "boolean" then return what .. "paused must be true or false" end
  if r.replace ~= nil and type(r.replace) ~= "boolean" then return what .. "replace must be true or false" end
  if r.icon ~= nil and M.bad_icon(r.icon) then return what .. "the icon " .. M.bad_icon(r.icon) end
  if r.color ~= nil then
    local known = false
    for _, c in ipairs(M.COLORS) do known = known or r.color == c end
    if not known then return what .. "the color must be one of " .. table.concat(M.COLORS, ", ") end
  end
end

-- Checks every routine and that no two names are the same in any case. Returns nil, or what is wrong.
function M.check_all(routines)
  local seen = {}
  for _, r in ipairs(routines) do
    local err = M.check(r)
    if err then return err end
    if seen[r.name:lower()] then return "there are two routines named " .. r.name end
    seen[r.name:lower()] = true
  end
end

function M.find(routines, name)
  for i, r in ipairs(routines) do
    if type(r) == "table" and type(r.name) == "string" and r.name:lower() == name:lower() then return r, i end
  end
end

-- The command of a routine's tab: go to the folder, then run the agent. In the agent command, {prompt}, {name} and
-- {model} are the prompt, the routine's name and its model (or else `model`), each as one argument. Without {prompt},
-- the prompt goes last.
-- Rex runs a tab's command in the login environment of your shell, so `sh -c` gets the PATH of your own tabs.
function M.command(r, folder, agent, model)
  local lost = M.lost_model(r, agent)
  if lost then error(lost, 0) end
  local cmd = (r.agent or agent):gsub("{name}", '"$3"'):gsub("{model}", '"$4"')
  local n
  cmd, n = cmd:gsub("{prompt}", '"$2"')
  if n == 0 then cmd = cmd .. ' "$2"' end
  local script = 'd=$1; case $d in "~"|"~/"*) d=$HOME${d#"~"};; esac; cd -- "$d" && exec ' .. cmd
  return { "sh", "-c", script, "sh", folder, r.prompt, r.name, r.model or model or "default" }
end

-- The ID of the session with that label (in any case) on this machine's server, or nil.
local function session_of(o, label)
  local session_id
  for _, x in ipairs((M.cli(o, nil, { "ls", "--json" }) or {}).sessions or {}) do
    if type(x.label) == "string" and x.label:lower() == label:lower() then session_id = x.session_id end
  end
  return session_id
end

-- The tabs named tab in the session with that label whose agents are done: each pane of the tab reports a status, and
-- every status is done. A tab with an agent that works, waits for you or failed stays, and so does a tab with a pane
-- that reports nothing, such as a shell. Returns the IDs of the tabs.
function M.done_tabs(o, label, tab)
  local session_id = session_of(o, label)
  if session_id == nil then return {} end
  local done = {}
  for _, w in ipairs((M.cli(o, nil, { "session", "inspect", session_id, "--json" }) or {}).windows or {}) do
    if type(w.label) == "string" and w.label:lower() == tab:lower() then
      local all, panes = true, 0
      for _, layer in ipairs(w.layers or {}) do
        for _, b in ipairs(layer.blocks or {}) do
          panes = panes + 1
          local st = M.cli(o, nil, { "block", "call", "-s", session_id, "-b", b.block_id, "program_status" }) or {}
          local records = st.records or {}
          if #records == 0 then all = false end
          for _, record in ipairs(records) do all = all and record.state == "done" end
        end
      end
      if all and panes > 0 then table.insert(done, w.window_id) end
    end
  end
  return done
end

-- Opens a tab named tab that runs argv, in the session with that label (in any case) on this machine's server. It
-- creates the session when there is none. With focus false, the active tab of the session stays active. Returns the
-- session's ID.
function M.open_tab(o, label, tab, argv, focus)
  local session_id = session_of(o, label)
  local cmd
  if session_id == nil then
    cmd = { "new", label, "--window", tab, "--json", "--" }
  else
    cmd = { "window", "new", "-s", session_id, tab, "--focus=" .. tostring(focus), "--json", "--" }
  end
  for _, a in ipairs(argv) do table.insert(cmd, a) end
  local created = M.cli(o, nil, cmd)
  return session_id or (created and created.session_id)
end

-- Starts a routine: a tab named after it in the session of each project, or only of the project whose session is
-- `only` ("*" or nil for all). A start by hand (focus true) makes each new tab active. The scheduler (focus false)
-- leaves the active tabs, so a routine that starts while you type does not get your keys. Returns the ID of the last
-- session.
function M.run(o, r, only, focus)
  local projects = r.projects
  if only ~= nil and only ~= "*" then
    projects = {}
    for _, p in ipairs(r.projects) do
      if p.session:lower() == only:lower() then projects = { p } end
    end
    if #projects == 0 then error(r.name .. " has no project " .. only, 0) end
  end
  local session_id
  for _, p in ipairs(projects) do
    -- With replace, the earlier tabs of the routine whose agents are done close after the new tab opens. Each one is
    -- found before, so that the new tab is not one of them. When the statuses cannot be read, no tab closes.
    local done = {}
    if r.replace then
      local ok, found = pcall(M.done_tabs, o, p.session, r.name)
      if ok then done = found end
    end
    session_id = M.open_tab(o, p.session, r.name, M.command(r, p.folder, o.agent, o.model), focus)
    for _, id in ipairs(done) do pcall(M.cli, o, nil, { "window", "close", "-s", session_id, id }) end
  end
  return session_id
end

-- What is wrong with a one-time schedule whose time is not after `now`, or nil. A new schedule, a resume and a new name
-- need this check. The scheduler starts a one-time routine that is new to its state also when its time has passed, and
-- a pause or a new name takes a routine out of that state. After its one start, the scheduler deletes the routine.
function M.passed(o, r, now)
  local s = r.schedule and cron.parse(r.schedule)
  if not (s and s.once) then return nil end
  local c = clock.get(r.tz or o.tz)
  if c and cron.next(s, now, c) == nil then return "the time " .. r.schedule .. " has passed" end
end

-- The next run of a routine after `now`, as text in the time zone of its schedule, or nil when it has no schedule.
function M.next_run(o, r, now)
  if r.schedule == nil then return nil end
  if r.paused then return "paused" end
  local s = cron.parse(r.schedule)
  local c, err = clock.get(r.tz or o.tz)
  if c == nil then return err end
  return cron.format(cron.next(s, now, c), c) or "never"
end

local DAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local WEEKLY = { [0] = "Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays" }
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

local function members(set, lo, hi)
  local list = {}
  for i = lo, hi do if set[i] then table.insert(list, i) end end
  return list
end

-- n when the set is lo, lo + n, lo + 2n ... to the end of a cycle of size `cycle` (n > 1 and n divides it), else nil.
local function step(set, lo, cycle)
  local list = members(set, lo, lo + cycle - 1)
  if #list < 2 or list[1] ~= lo then return nil end
  local n = list[2] - list[1]
  if n < 2 or cycle % n ~= 0 or #list ~= cycle / n then return nil end
  for i, v in ipairs(list) do if v ~= lo + (i - 1) * n then return nil end end
  return n
end

-- A schedule in words, such as "weekdays 09:00", "Mondays 07:00", "every 15 minutes" or "once on 2026-12-24 09:00", or
-- nil when it has no short form.
function M.words(expr)
  local s = cron.parse(expr)
  if s and s.once then
    local o = s.once
    return string.format("once on %04d-%02d-%02d %02d:%02d", o.year, o.month, o.day, o.hour, o.min)
  end
  if s == nil or #members(s.month, 1, 12) ~= 12 then return nil end
  local minutes, hours = members(s.minute, 0, 59), members(s.hour, 0, 23)
  -- Each day of the month, and each day of the week. Without a * field, a day matches either field (as cron.lua
  -- does), so one full field means every day.
  local all_dom, all_dow = #members(s.dom, 1, 31) == 31, #members(s.dow, 0, 6) == 7
  if not (s.dom_star or s.dow_star) and (all_dom or all_dow) then all_dom, all_dow = true, true end
  if #minutes == 1 and #hours == 1 then
    local at = string.format("%02d:%02d", hours[1], minutes[1])
    if all_dom and all_dow then return "daily " .. at end
    if all_dom then
      local days = members(s.dow, 0, 6)
      local key = table.concat(days, ",")
      if key == "1,2,3,4,5" then return "weekdays " .. at end
      if key == "0,6" then return "weekends " .. at end
      if #days == 1 then return WEEKLY[days[1]] .. " " .. at end
      local names = {}
      for _, d in ipairs(days) do table.insert(names, DAYS[d]) end
      return table.concat(names, ", ") .. " " .. at
    end
    local days = members(s.dom, 1, 31)
    if all_dow and #days == 1 then return "monthly on day " .. days[1] .. " " .. at end
    return nil
  end
  if not (all_dom and all_dow) then return nil end
  if #hours == 24 then
    if #minutes == 60 then return "every minute" end
    local n = step(s.minute, 0, 60)
    if n then return "every " .. n .. " minutes" end
    if #minutes == 1 then return minutes[1] == 0 and "hourly" or string.format("hourly at :%02d", minutes[1]) end
  end
  local n = step(s.hour, 0, 24)
  if #minutes == 1 and n then
    return "every " .. n .. " hours" .. (minutes[1] == 0 and "" or string.format(" at :%02d", minutes[1]))
  end
  return nil
end

-- A length of time as "1d 23h", "23h 54m" or "12m", rounded up to the minute.
function M.span(seconds)
  local m = math.max(0, math.ceil(seconds / 60))
  local d, h = math.floor(m / 1440), math.floor(m % 1440 / 60)
  if d > 0 then return d .. "d " .. h .. "h" end
  if h > 0 then return h .. "h " .. (m % 60) .. "m" end
  return (m % 60) .. "m"
end

-- A time as "Mon 07 Dec 09:00", in clock c's time zone.
function M.date_text(t, c)
  local d = c.date(t)
  return string.format("%s %02d %s %02d:%02d", DAYS[d.wday - 1], d.day, MONTHS[d.month], d.hour, d.min)
end

-- A time as "today 09:00", "tomorrow 09:00", "yesterday 09:00" or "Mon 07 Dec 09:00", in clock c's time zone.
function M.day_time(t, now, c)
  local d, n = c.date(t), c.date(now)
  local days = (clock.timegm{ year = d.year, month = d.month, day = d.day }
    - clock.timegm{ year = n.year, month = n.month, day = n.day }) / 86400
  local at = string.format("%02d:%02d", d.hour, d.min)
  if days == 0 then return "today " .. at end
  if days == 1 then return "tomorrow " .. at end
  if days == -1 then return "yesterday " .. at end
  local text = string.format("%s %02d %s", DAYS[d.wday - 1], d.day, MONTHS[d.month])
  if d.year ~= n.year then text = text .. " " .. d.year end
  return text .. " " .. at
end

-- One line about a routine, for the pickers.
function M.describe(r)
  local where = {}
  for _, p in ipairs(r.projects) do table.insert(where, p.session) end
  local text = r.prompt .. " in " .. table.concat(where, ", ")
  if r.next then text = text .. " · " .. (r.next == "paused" and "paused" or ("next " .. r.next)) end
  return text
end

-- Which scheduled routines are due at `now`. `state` holds, for each scheduled routine, the time up to which its
-- slots are handled. A routine new to the state starts from now, so adding it starts nothing. Slots that passed while
-- the scheduler was off (a sleep, a restart) start the routine once. A one-time schedule new to the state starts from
-- the beginning, so its time starts it also when the scheduler did not see it before. Returns the routines to start,
-- with how many of their slots passed, and the new state. A paused routine or one without a schedule leaves the
-- state, so it starts counting again when it comes back.
function M.due(o, routines, state, now)
  local start, next_state = {}, {}
  for _, r in ipairs(routines) do
    if M.check(r) == nil and r.schedule ~= nil and not r.paused then
      local last = state[r.name]
      if last == nil and cron.parse(r.schedule).once then last = 0 end
      next_state[r.name] = last or now
      local c = last and clock.get(r.tz or o.tz)
      if c then
        local slot, count = cron.due(cron.parse(r.schedule), last, now, nil, c)
        if slot then
          table.insert(start, { routine = r, slots = count })
          next_state[r.name] = now
        end
      end
    end
  end
  return start, next_state
end

return M
