-- rex-routines: saved prompts for coding agents in Rex, started by hand or on a schedule.
-- https://github.com/hermanschutte/rex-routines
--
-- In ~/.config/rex/init.lua:
--
--   require("rex-routines").setup{}
--
-- A routine has a name, a first prompt and one or more projects (a folder and a Rex session). It starts the agent
-- with the prompt in the folder of each project, in a tab of the project's session. A routine with a schedule (a
-- cron line) also starts on its own. See README.md for the options.

-- The folder of this file. Standard Lua puts "@" before the path; Rex does not.
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.-)[^/]*$")
local clock = assert(loadfile(here .. "clock.lua"))()
local cron = assert(loadfile(here .. "cron.lua"))(clock)
local core = assert(loadfile(here .. "core.lua"))(clock, cron)

local M = {}

-- A question without an answer ends the action. Only a cancel ends it quietly.
local function answered(value, why)
  if value == nil and why ~= "cancelled" then error("No answer: " .. tostring(why), 0) end
  return value
end

local function trim(text)
  return (text:match("^%s*(.-)%s*$"))
end

-- Asks with rex.ui.input until check (which returns nil, or what is wrong) passes. A wrong answer is asked again, so
-- the earlier answers stay. Returns the answer without spaces at its ends, or nil after a cancel.
local function ask(q, check)
  while true do
    local value = answered(rex.ui.input(q))
    if value == nil then return nil end
    value = trim(value)
    local bad = check(value)
    if bad == nil then return value end
    q = { title = bad, placeholder = q.placeholder, value = value }
  end
end

local SCHEDULE_HINT = "Minute hour day month weekday: 0 7 * * 1-5 is 07:00 on weekdays. 2026-12-24 09:00 starts once. "
  .. "Empty: only by hand"

-- An empty schedule is no schedule.
local function bad_schedule(v)
  if v == "" then return nil end
  local s, err = cron.parse(v)
  if s == nil then return "Cron " .. err end
end

-- The icons that Add Routine and Edit Routine offer. The word after each is for the filter.
local ICONS = {
  { "☀️", "Morning" }, { "🌙", "Evening" }, { "🔎", "Review" }, { "🧪", "Tests" }, { "🐛", "Bugs" },
  { "🚀", "Release" }, { "📦", "Dependencies" }, { "🔒", "Security" }, { "📝", "Writing" }, { "📈", "Growth" },
  { "📊", "Report" }, { "💳", "Payments" }, { "📥", "Inbox" }, { "🧹", "Clean-up" }, { "🔔", "Alerts" },
}

-- Asks for the icon of a routine: one of ICONS, none, or a typed one. Returns "" for none, or nil after a cancel.
local function choose_icon(name, current)
  local items = { { id = "none", title = "No Icon", subtitle = "Only the name" } }
  for _, e in ipairs(ICONS) do table.insert(items, { id = e[1], title = e[1] .. "  " .. e[2] }) end
  table.insert(items, { id = "other", title = "Other Icon…", subtitle = "Type an emoji or a short text", icon = "plus" })
  local id = answered(rex.ui.pick{ title = "Icon of " .. name, placeholder = "Filter icons", items = items })
  if id == "none" then return "" end
  if id ~= "other" then return id end
  return ask({ title = "Icon of " .. name, placeholder = "An emoji or a short text. Empty: no icon", value = current or "" },
    function(v) return v ~= "" and core.bad_icon(v) and ("The icon " .. core.bad_icon(v)) or nil end)
end

-- Asks for the color of a routine in the routines view. Returns "" for the color of its place, or nil after a cancel.
local function choose_color(name)
  local items = { { id = "none", title = "By Place", subtitle = "The color of its place in the list" } }
  for _, c in ipairs(core.COLORS) do table.insert(items, { id = c, title = c:sub(1, 1):upper() .. c:sub(2) }) end
  local id = answered(rex.ui.pick{ title = "Color of " .. name, placeholder = "Filter colors", items = items })
  if id == "none" then return "" end
  return id
end

-- The models that Add Routine and Edit Routine offer: aliases of Claude Code for the latest model of each kind.
local MODELS = { "fable", "opus", "sonnet", "haiku" }

-- Asks for the model of a routine: the default, one of MODELS, or a typed one. Returns "" for the default, or nil
-- after a cancel.
local function choose_model(name, default, current)
  local items = { { id = "none", title = "Default",
    subtitle = default ~= "default" and default or "The agent's default model" } }
  for _, m in ipairs(MODELS) do
    table.insert(items, { id = m, title = m:sub(1, 1):upper() .. m:sub(2), subtitle = "The latest " .. m })
  end
  table.insert(items, { id = "other", title = "Other Model…", subtitle = "Type the name of a model", icon = "plus" })
  local id = answered(rex.ui.pick{ title = "Model of " .. name, placeholder = "Filter models", items = items })
  if id == "none" then return "" end
  if id ~= "other" then return id end
  return ask({ title = "Model of " .. name, placeholder = "Such as claude-fable-5-2. Empty: the default",
    value = current or "" },
    function(v) return v ~= "" and core.bad_model(v) and ("The model " .. core.bad_model(v)) or nil end)
end

-- Asks for the projects of a routine: a pick of the known projects, with the current ones chosen, and Other Folder…
-- for a new one. Returns the projects, or nil after a cancel.
local function choose_projects(name, known, current)
  local items, by_id = {}, {}
  for i, p in ipairs(known) do
    local chosen
    for _, c in ipairs(current or {}) do
      if c.session:lower() == p.session:lower() and c.folder == p.folder then chosen = true end
    end
    by_id["p" .. i] = p
    table.insert(items, { id = "p" .. i, title = p.session, subtitle = p.folder, icon = "folder", selected = chosen })
  end
  table.insert(items, { id = "other", title = "Other Folder…", subtitle = "Type a folder and a session name",
    icon = "plus" })
  local chosen = { "other" }
  if #items > 1 then
    chosen = answered(rex.ui.pick{ title = "Projects of " .. name, placeholder = "Filter projects", items = items,
      multiple = true, confirm = "Use these projects" })
    if chosen == nil then return nil end
  end
  local projects = {}
  for _, id in ipairs(chosen) do
    if id == "other" then
      local folder = ask({ title = "Folder for " .. name, placeholder = "Such as ~/code/app" },
        function(v) return v == "" and "A project needs a folder" or nil end)
      if folder == nil then return nil end
      local session = ask({ title = "Session for " .. folder, value = folder:gsub("/+$", ""):match("[^/]*$") },
        function(v) return core.bad_session(v) and ("The session " .. core.bad_session(v)) end)
      if session == nil then return nil end
      table.insert(projects, { session = session, folder = folder })
    else
      table.insert(projects, by_id[id])
    end
  end
  return projects
end

local function checked(o, routines)
  local err = core.check_all(routines)
  if err then error(o.file .. ": " .. err, 0) end
  return routines
end

local function read_checked(o)
  return checked(o, core.read(o.file))
end

-- The projects that Add Routine offers: those of the `projects` option, then those of the routines.
local function projects_of(o, routines)
  local list, seen = {}, {}
  local extra = o.projects
  if type(extra) == "function" then extra = extra() end
  local function add(p)
    if type(p) == "table" and type(p.session) == "string" and type(p.folder) == "string" then
      local key = p.session:lower() .. "\n" .. p.folder
      if not seen[key] then
        seen[key] = true
        table.insert(list, { session = p.session, folder = p.folder })
      end
    end
  end
  for _, p in ipairs(extra or {}) do add(p) end
  for _, r in ipairs(routines) do
    for _, p in ipairs(r.projects) do add(p) end
  end
  return list
end

-- Each routine with its next run, and the projects to choose from. `model` is the model of routines without their own,
-- when the agent of routines without their own takes one.
local function list_local(o)
  local routines = read_checked(o)
  local now = os.time()
  for _, r in ipairs(routines) do r.next = core.next_run(o, r, now) end
  return { routines = routines, projects = projects_of(o, routines),
    model = core.takes_model({}, o.agent) and o.model or nil }
end

local function run_local(o, args)
  local r = core.find(read_checked(o), args.name)
  if r == nil then error("No routine named " .. args.name, 0) end
  local session_id = core.run(o, r, args.project, true)
  -- For the routines view. The routine runs also when the record fails.
  local ok, err = pcall(core.record_run, o, r.name, "hand")
  if not ok then io.stderr:write("rex-routines: ", tostring(err), "\n") end
  return { session_id = session_id }
end

-- The shell in the tab of the routines view. view.lua runs in the Rex server, so it cannot read the tab itself. This
-- shell gives it the tab's block (REX_BLOCK), and sends what you type in the tab, and the mouse reports, to the FIFO
-- $1, which the view reads. Ctrl-C still stops the view.
local VIEW = [[
fifo=$1 rex=$2 script=$3 args=$4
rm -f "$fifo" && mkfifo -m 600 "$fifo" || exit 1
trap 'rm -f "$fifo"; exit' HUP INT TERM
stty -icanon -echo
cat </dev/tty >"$fifo" &
reader=$!
"$rex" --autostart=false do "$script" --args "${args%?},\"block\":\"$REX_BLOCK\"}"
kill "$reader" 2>/dev/null
rm -f "$fifo"
]]

-- Opens the routines view (view.lua) in the tab Routines of the session routines. When the view there runs and
-- started with this config load, it focuses that tab. Otherwise it opens a new view and closes the old tabs, so that
-- the view uses the current options and code.
local function show_local(o)
  local session_id
  for _, x in ipairs((core.cli(o, nil, { "ls", "--json" }) or {}).sessions or {}) do
    if type(x.label) == "string" and x.label:lower() == "routines" then session_id = x.session_id end
  end
  local old = {}
  if session_id then
    for _, w in ipairs((core.cli(o, nil, { "window", "ls", "-s", session_id, "--json" }) or {}).windows or {}) do
      if type(w.label) == "string" and w.label:lower() == "routines" then table.insert(old, w.window_id) end
    end
  end
  -- The view writes view.json each time it draws (every 5 seconds).
  local f, beat = io.open(o.state_dir .. "/view.json", "r"), nil
  if f then
    local ok, data = pcall(rex.json.decode, f:read("*a"))
    f:close()
    beat = ok and type(data) == "table" and data or nil
  end
  if #old > 0 and beat and beat.loaded == o.loaded and type(beat.at) == "number" and os.time() - beat.at < 15 then
    table.sort(old)
    core.cli(o, nil, { "window", "focus", "-s", session_id, old[#old] })
    return { session_id = session_id }
  end
  -- Each view has its own FIFO, because the old view stops only after the new one starts.
  local fifo = string.format("%s/keys.%d.%d", o.state_dir, os.time(), math.random(0, 999999))
  local args = assert(rex.json.encode({ file = o.file, state_dir = o.state_dir, rex = o.rex, tz = o.tz, key = o.key,
    loaded = o.loaded, keys = fifo }))
  local result = { session_id = core.open_tab(o, "routines", "Routines",
    { "sh", "-c", VIEW, "sh", fifo, o.rex, here .. "view.lua", args }, true) }
  for _, id in ipairs(old) do core.cli(o, nil, { "window", "close", "-s", session_id, id }) end
  return result
end

-- The projects of the arguments. A folder alone is a project whose session is named after the folder.
local function project_list(list)
  local projects = {}
  for _, p in ipairs(list) do
    if type(p) == "string" then p = { session = p:gsub("/+$", ""):match("[^/]*$"), folder = p } end
    table.insert(projects, p)
  end
  return projects
end

local function add_local(o, args)
  local projects = project_list(args.projects or {})
  local r = {
    name = type(args.name) == "string" and trim(args.name) or args.name,
    prompt = args.prompt,
    projects = projects,
    agent = args.agent,
    model = args.model ~= "" and args.model or nil,
    icon = args.icon ~= "" and args.icon or nil,
    color = args.color ~= "" and args.color or nil,
    schedule = args.schedule ~= "" and args.schedule or nil,
    tz = args.tz ~= "" and args.tz or nil,
    replace = args.replace or nil,
  }
  -- A routine without a schedule has nothing to pause.
  if r.schedule ~= nil and args.paused then r.paused = true end
  local err = core.check(r) or core.lost_model(r, o.agent) or core.passed(o, r, os.time())
  if err then error("Not added: " .. err, 0) end
  return core.change(o.file, function(routines)
    local old = core.find(routines, r.name)
    if old then error("Not added: there is a routine " .. old.name .. " already", 0) end
    table.insert(routines, r)
    return { added = r.name, next = core.next_run(o, r, os.time()) }
  end)
end

local function delete_local(o, args)
  return core.change(o.file, function(routines)
    local r, i = core.find(routines, args.name)
    if r == nil then error("No routine named " .. args.name, 0) end
    table.remove(routines, i)
    -- A new routine with this name starts without a last start. The routine is gone also when this fails.
    local ok, err = pcall(core.forget_run, o, r.name)
    if not ok then io.stderr:write("rex-routines: ", tostring(err), "\n") end
    return { deleted = r.name }
  end)
end

-- Changes the fields of a routine that the arguments give. An empty text removes a schedule, a time zone, a model,
-- an icon or a color.
local function change_fields(r, args)
  if args.new_name ~= nil then r.name = trim(args.new_name) end
  if args.projects ~= nil then r.projects = project_list(args.projects) end
  if args.prompt ~= nil then r.prompt = args.prompt end
  if args.schedule ~= nil then r.schedule = args.schedule ~= "" and args.schedule or nil end
  -- A routine without a schedule has nothing to pause.
  if r.schedule == nil then r.paused = nil end
  if args.tz ~= nil then r.tz = args.tz ~= "" and args.tz or nil end
  if args.model ~= nil then r.model = args.model ~= "" and args.model or nil end
  if args.icon ~= nil then r.icon = args.icon ~= "" and args.icon or nil end
  if args.color ~= nil then r.color = args.color ~= "" and args.color or nil end
  if args.replace ~= nil then r.replace = args.replace or nil end
end

local function edit_local(o, args)
  return core.change(o.file, function(routines)
    local r = core.find(checked(o, routines), args.name)
    if r == nil then error("No routine named " .. args.name, 0) end
    local old = r.name
    change_fields(r, args)
    for _, other in ipairs(routines) do
      if other ~= r and other.name:lower() == r.name:lower() then
        error("Not changed: there is a routine " .. other.name .. " already", 0)
      end
    end
    local err = core.check(r) or core.lost_model(r, o.agent)
      or ((args.schedule ~= nil or args.tz ~= nil or r.name ~= old) and core.passed(o, r, os.time())) or nil
    if err then error("Not changed: " .. err, 0) end
    if r.name ~= old then
      -- The routine changes also when the record fails.
      local ok, e = pcall(core.rename_run, o, old, r.name)
      if not ok then io.stderr:write("rex-routines: ", tostring(e), "\n") end
    end
    return { name = r.name, next = core.next_run(o, r, os.time()) }
  end)
end

local function schedule_local(o, args)
  return core.change(o.file, function(routines)
    local r = core.find(checked(o, routines), args.name)
    if r == nil then error("No routine named " .. args.name, 0) end
    -- An empty schedule removes it. A routine without a schedule has nothing to pause.
    r.schedule = args.schedule ~= "" and args.schedule or nil
    if args.tz ~= nil then r.tz = args.tz ~= "" and args.tz or nil end
    if r.schedule == nil then r.paused = nil end
    local err = core.check(r) or core.passed(o, r, os.time())
    if err then error("Not changed: " .. err, 0) end
    return { name = r.name, schedule = r.schedule, next = core.next_run(o, r, os.time()) }
  end)
end

local function pause_local(o, args)
  return core.change(o.file, function(routines)
    local r = core.find(checked(o, routines), args.name)
    if r == nil then error("No routine named " .. args.name, 0) end
    if r.schedule == nil then error(r.name .. " has no schedule", 0) end
    local paused = args.paused
    if paused == nil then paused = not r.paused end
    r.paused = paused or nil
    local err = not paused and core.passed(o, r, os.time())
    if err then error("Not resumed: " .. err, 0) end
    return { name = r.name, paused = paused, next = core.next_run(o, r, os.time()) }
  end)
end

-- Stops the scheduler (scheduler.lua) that runs, then with run = 1 starts a new one in the background with `rex do`.
-- A lock lets one starter at a time do this, so two config loads at the same time leave one scheduler. After 5 s, a
-- lock is left from a starter that died. The config loads before the server listens, so it waits for the server.
local STARTER = [[
rex=$1 script=$2 state=$3 run=$4 args=$5
exec >>"$state/scheduler.log" 2>&1 </dev/null
i=0
until mkdir "$state/lock" 2>/dev/null; do
  i=$((i + 1))
  [ "$i" = 50 ] && rmdir "$state/lock"
  [ "$i" -lt 100 ] || { echo "rex-routines: cannot lock $state/lock"; exit 1; }
  sleep 0.1
done
old=$(cat "$state/scheduler.pid" 2>/dev/null)
if [ -n "$old" ] && ps -p "$old" -o args= 2>/dev/null | grep -qF scheduler.lua; then kill "$old"; fi
if [ "$run" = 1 ]; then echo $$ >"$state/scheduler.pid"; else rm -f "$state/scheduler.pid"; fi
rmdir "$state/lock"
[ "$run" = 1 ] || exit 0
i=0
until "$rex" --autostart=false ls >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 60 ] || { echo "rex-routines: no Rex server after 60 s, so no schedules"; exit 1; }
  sleep 1
done
# The rex CLI writes "running: 1 timer; Ctrl-C to stop" when the scheduler starts, and "Error: interrupted" when a
# config load stops it. A filter keeps these two lines out of the log. Other errors still reach it.
fifo="$state/stderr.$$"
rm -f "$fifo" && mkfifo -m 600 "$fifo" || exit 1
{ rm -f "$fifo"; exec grep --line-buffered -v -x -E 'running: [0-9]+ timers?; Ctrl-C to stop|Error: interrupted'; } <"$fifo" &
exec "$rex" --autostart=false do "$script" --args "$args" 2>"$fifo"
]]

-- Each config load in the Rex server stops the scheduler that runs, and starts a new one when run is true.
local function scheduler(o, run)
  -- `rex config check` and `rex do` with this config load this file too. Only the server starts or stops schedulers.
  local parent = rex.exec({ "sh", "-c", 'ps -p "$PPID" -o args=' })
  if parent == nil or not parent.stdout:find(" server run", 1, true) then return end
  if run then
    local made = rex.exec({ "sh", "-c", 'mkdir -p "$1" && chmod 700 "$1"', "sh", o.state_dir })
    if made == nil or not made.ok then
      io.stderr:write("rex-routines: no schedules, because the folder ", o.state_dir, " cannot be made: ",
        made and made.stderr or "", "\n")
      return
    end
  else
    local f = io.open(o.state_dir .. "/scheduler.pid")
    if f == nil then return end
    f:close()
  end
  local args = assert(rex.json.encode({ file = o.file, state_dir = o.state_dir, rex = o.rex, tz = o.tz, agent = o.agent,
    model = o.model }))
  local h, err = rex.exec.start({ "sh", "-c", STARTER, "sh", o.rex, here .. "scheduler.lua", o.state_dir,
    run and "1" or "0", args }, { detach = true })
  if h == nil then io.stderr:write("rex-routines: the scheduler did not start: ", tostring(err), "\n") end
end

-- Options, all optional:
--   file       the routines file (~/.config/rex/routines.json)
--   agent      the agent command when a routine has none
--              ("claude --model {model} --name {name} -- {prompt}")
--   model      the model of routines without their own ("default", which is the default model of Claude Code)
--   tz         the time zone of schedules without one, such as "Europe/Berlin" (the server's own)
--   projects   a list of { session = ..., folder = ... } for Add Routine, or a function that returns one
--   key        a shortcut for Run Routine, such as "shift+cmd+r" (none)
--   host       a label from `rex hosts`: keep the routines on that host and start them there
--   hosts      a list of labels from `rex hosts`: keep routines here and on those hosts; each runs its own
--   scheduler  false: no schedules on this server
--   rex        the rex CLI (found where Rex installs it)
function M.setup(opts)
  local o = core.options(opts)
  o.state_dir = core.state_dir -- not an option: each config load must find the scheduler that runs
  -- Each config load has its own value, so that Show Routines replaces a view from an earlier load.
  o.loaded = os.time() .. "-" .. math.random(1000000000)
  if o.tz ~= nil then assert(clock.get(o.tz)) end

  -- The machines that keep routines: this one and each of `hosts`, or with `host` only that host. `id` is the `host`
  -- argument of the actions, and "local" is always the first one.
  if o.host ~= nil and o.hosts ~= nil then error("rex-routines: use host or hosts, not both", 0) end
  local places = { { id = o.host or "local", title = o.host or "This Machine", host = o.host } }
  for _, h in ipairs(o.hosts or {}) do table.insert(places, { id = h, title = h, host = h }) end
  local function place_of(id)
    if id == nil or id == "local" then return places[1] end
    local ids = {}
    for _, p in ipairs(places) do
      if p.id:lower() == id:lower() then return p end
      table.insert(ids, p.id)
    end
    error("No host " .. id .. " in the setup of rex-routines. It has " .. table.concat(ids, ", "), 0)
  end

  -- On a host, the questions are asked here and the action runs there with every answer. The Rex app names the
  -- servers it is connected to, so in the app the call goes over its open connection (rex.server). A request that
  -- names no servers, such as `rex do` in a terminal, uses the rex CLI, which opens a new connection each time.
  -- Returns the result, or nil and an error. Rex stops an action after 30 seconds, so a host that is too slow must
  -- fail before that. The reads of several hosts share the time, so that the list still shows the other machines.
  local read_limit = math.max(1, math.min(10, math.floor(20 / math.max(1, #places - 1))))
  local function on_host(host, name, args)
    -- A host with hosts of its own must look only at its own routines.
    local sent = { host = "local" }
    for k, v in pairs(args) do sent[k] = v end
    local listed, server = pcall(rex.server, host)
    if listed then
      local r, err = server.call("client.action", { action = name, args = sent })
      if r == nil then return nil, host .. ": " .. tostring(err) end
      return r.result
    end
    local text, err = rex.json.encode(sent)
    if text == nil then return nil, tostring(err) end
    local limit = name == "list_routines" and read_limit or 20
    local ok, r = pcall(core.cli, o, host, { "do", name, "--args", text }, limit)
    if not ok then return nil, tostring(r) end
    return r
  end
  -- Runs an action on a place: fn here, or the action `name` on a host. Returns the result, or nil and an error.
  local function attempt(place, name, args, fn)
    if place.host then return on_host(place.host, name, args) end
    local ok, r = pcall(fn, o, args)
    if not ok then return nil, tostring(r) end
    return r
  end
  local function perform(place, name, args, fn)
    local r, err = attempt(place, name, args, fn)
    if err then error(err, 0) end
    return r
  end
  local function data(place)
    return perform(place, "list_routines", {}, list_local) or {}
  end
  -- The data of every place, or only of the place `id`, as a list of { place, data }. With several places, a host
  -- that does not answer is left out, so that the others work without it: `missing` then has its ID and the error.
  local function read_places(id)
    if id ~= nil or #places == 1 then
      local place = place_of(id)
      return { { place = place, data = data(place) } }, {}
    end
    local list, missing = {}, {}
    for _, p in ipairs(places) do
      local d, err = attempt(p, "list_routines", {}, list_local)
      if err and p.host == nil then error(err, 0) end
      if err then table.insert(missing, { id = p.id, err = err })
      else table.insert(list, { place = p, data = d or {} }) end
    end
    return list, missing
  end

  -- The place of the routine that the arguments name, or nil when every place must be searched for it.
  local function named_place(args)
    if args.name ~= nil and (args.host ~= nil or #places == 1) then return place_of(args.host) end
  end
  -- The routine that the arguments name, or else a pick of the routines. q has the title of the pick, the error when
  -- there is nothing to pick, and item(r), which returns the subtitle and detail of a routine or nil to leave it out.
  -- Returns the routine, its place and the data of that place, or nil after a cancel.
  local function choose_routine(args, q)
    local list, missing = read_places(args.host)
    local errors, ids = "", {}
    for _, m in ipairs(missing) do
      errors = errors .. ". Not searched: " .. m.err
      table.insert(ids, m.id)
    end
    if args.name ~= nil then
      local found, where = {}, {}
      for _, e in ipairs(list) do
        local r = core.find(e.data.routines or {}, args.name)
        if r then
          table.insert(found, { r, e.place, e.data })
          table.insert(where, e.place.id)
        end
      end
      if #found == 0 then error("No routine named " .. args.name .. errors, 0) end
      if #found > 1 then
        error(args.name .. " is on " .. table.concat(where, " and ") .. ": give the host too", 0)
      end
      -- The caller can mean the routine of that name on a machine that did not answer.
      if #missing > 0 then
        error(args.name .. " is on " .. where[1] .. ", but it can be on " .. table.concat(ids, " and ")
          .. " too: give the host" .. errors, 0)
      end
      return found[1][1], found[1][2], found[1][3]
    end
    local items, by_id = {}, {}
    for _, e in ipairs(list) do
      for _, r in ipairs(e.data.routines or {}) do
        local subtitle, detail = q.item(r)
        if subtitle then
          -- Two places can have a routine of the same name.
          local id = r.name
          if #places > 1 then
            id = e.place.id .. "/" .. r.name
            detail = (detail and (detail .. " · ") or "") .. e.place.title
          end
          by_id[id] = { r, e.place, e.data }
          table.insert(items, { id = id, title = r.name, icon = "clock", subtitle = subtitle, detail = detail })
        end
      end
    end
    if #items == 0 then error(q.empty .. errors, 0) end
    local title = q.title .. (#ids > 0 and (" (no answer from " .. table.concat(ids, ", ") .. ")") or "")
    local id = answered(rex.ui.pick{ title = title, placeholder = "Filter routines", items = items })
    if id == nil then return nil end
    return by_id[id][1], by_id[id][2], by_id[id][3]
  end
  -- Asks for a place. Returns it, or nil after a cancel.
  local function choose_place(title, current)
    local items = {}
    for _, p in ipairs(places) do
      table.insert(items, { id = p.id, title = p.title, icon = p.host and "server" or "terminal",
        subtitle = p == current and "It runs here now" or nil })
    end
    local id = answered(rex.ui.pick{ title = title, items = items })
    return id and place_of(id)
  end

  -- Moves a routine to another place, with the changes of Edit Routine. It is added there before it is deleted here,
  -- and a delete that fails undoes nothing: it can have worked with only its answer lost. So no failure loses it.
  local function move(name, from, to, changes)
    -- Read it again, because it can have changed while the questions were open.
    local r = core.find(data(from).routines or {}, name)
    if r == nil then error("Not moved: " .. name .. " is no longer on " .. from.title, 0) end
    local old = r.name
    r.next = nil
    change_fields(r, changes)
    local function on_target()
      local d, err = attempt(to, "list_routines", {}, list_local)
      return d and core.find(d.routines or {}, r.name), err
    end
    local there, err = on_target()
    if err then error("Not moved: " .. err, 0) end
    if there then error("Not moved: there is a routine " .. there.name .. " on " .. to.title .. " already", 0) end
    local added
    added, err = attempt(to, "add_routine", r, add_local)
    if err then
      -- The add can have worked with only its answer lost.
      local lost
      added, lost = on_target()
      if lost then
        error(old .. " is still on " .. from.title .. ", but it can be on " .. to.title .. " now too. Look there first: "
          .. err, 0)
      end
      if added == nil then error("Not moved: " .. err, 0) end
    end
    local _
    _, err = attempt(from, "delete_routine", { name = old }, delete_local)
    if err then
      error(r.name .. " is on " .. to.title .. " now, but the old one can still be on " .. from.title
        .. ". Delete it there: " .. err, 0)
    end
    return { name = r.name, host = to.id, next = added and added.next }
  end

  -- Shows a session after a key or the palette. The app shows a session only when it is on the server of the
  -- action's session. A CLI client cannot show one, and `rex do` then fails.
  local function select(ctx, place, result)
    if place.host == nil and (ctx.origin == "key" or ctx.origin == "palette") and ctx.server == nil
      and result and result.session_id then
      rex.client.queue("session.select", { session_id = result.session_id })
    end
    return result
  end

  rex.action{
    name        = "run_routine",
    title       = "Run Routine…",
    category    = "Routines",
    description = "Start a routine: its agent with its first prompt, in a tab in the session of each of its projects.",
    keywords    = "routine agent claude prompt start",
    args        = { name = "string?", project = "string?", host = "string?" },
    run         = function(ctx, args)
      local name, project, place = args.name, args.project, named_place(args)
      if place == nil or project == nil then
        local r
        r, place = choose_routine(args, { title = "Run routine", empty = "No routines yet. Add one with Add Routine…",
          item = core.describe })
        if r == nil then return end
        name = r.name
        -- One project, or "*" for all of them. Ask only when the routine has several.
        if project == nil and #r.projects > 1 then
          local items = { { id = "*", title = "All " .. #r.projects .. " projects", icon = "star" } }
          for _, p in ipairs(r.projects) do
            table.insert(items, { id = p.session, subtitle = p.folder, icon = "folder" })
          end
          project = answered(rex.ui.pick{ title = "Run " .. r.name .. " in", items = items })
          if project == nil then return end
        end
      end
      return select(ctx, place, perform(place, "run_routine", { name = name, project = project or "*" }, run_local))
    end,
  }

  rex.action{
    name        = "add_routine",
    title       = "Add Routine…",
    category    = "Routines",
    description = "Add a routine: a name, its projects, a first prompt and, if you like, a schedule and an icon.",
    keywords    = "routine agent claude prompt new schedule cron host machine",
    args        = { name = "string?", projects = "array?", prompt = "string?", schedule = "string?", tz = "string?",
                    agent = "string?", model = "string?", icon = "string?", color = "string?",
                    paused = "boolean?", host = "string?", replace = "boolean?" },
    run         = function(ctx, args)
      -- Each answer that the arguments leave out is asked. The host, the schedule, the model and the icon are asked
      -- only when something else was.
      local asked = args.name == nil or args.projects == nil or args.prompt == nil
      local place = place_of(args.host)
      if args.host == nil and asked and #places > 1 then
        place = choose_place("Run the new routine on")
        if place == nil then return end
      end

      local name = args.name or ask({ title = "New routine", placeholder = "Name, such as morning-triage" },
        function(v) return core.bad_name(v) and ("The name " .. core.bad_name(v)) end)
      if name == nil then return end
      name = trim(name)

      local projects, model = args.projects, args.model
      local d = asked and data(place) or {}
      if projects == nil then
        local old = core.find(d.routines or {}, name)
        if old then error("Not added: there is a routine " .. old.name .. " already", 0) end
        projects = choose_projects(name, d.projects or {})
        if projects == nil then return end
        if #projects == 0 then error("Not added: a routine needs a project", 0) end
      end

      local prompt = args.prompt or ask({ title = "First prompt of " .. name, placeholder = "Such as /morning-triage" },
        function(v) return v == "" and "A routine needs a prompt" or nil end)
      if prompt == nil then return end

      local schedule = args.schedule
      if schedule == nil and asked then
        schedule = ask({ title = "Cron schedule of " .. name, placeholder = SCHEDULE_HINT }, bad_schedule)
        if schedule == nil then return end
      end

      -- An agent command without {model} takes no model.
      if model == nil and asked and args.agent == nil and d.model then
        model = choose_model(name, d.model)
        if model == nil then return end
      end

      local icon = args.icon
      if icon == nil and asked then
        icon = choose_icon(name)
        if icon == nil then return end
      end

      return perform(place, "add_routine", { name = name, projects = projects, prompt = prompt, schedule = schedule,
        tz = args.tz, agent = args.agent, model = model, icon = icon, color = args.color, paused = args.paused,
        replace = args.replace }, add_local)
    end,
  }

  rex.action{
    name        = "edit_routine",
    title       = "Edit Routine…",
    category    = "Routines",
    description = "Change a routine: its name, machine, projects, first prompt, schedule, model, icon or color.",
    keywords    = "routine change rename edit icon emoji color prompt projects schedule host machine move replace",
    args        = { name = "string?", new_name = "string?", projects = "array?", prompt = "string?",
                    schedule = "string?", tz = "string?", model = "string?", icon = "string?", color = "string?",
                    host = "string?", new_host = "string?", replace = "boolean?" },
    run         = function(ctx, args)
      local changes = { new_name = args.new_name, projects = args.projects, prompt = args.prompt,
        schedule = args.schedule, tz = args.tz, model = args.model, icon = args.icon,
        color = args.color, replace = args.replace }
      local name, place, to = args.name, named_place(args), args.new_host and place_of(args.new_host)
      local asks = next(changes) == nil and to == nil
      -- What the arguments leave out is asked: the routine, then one field and its new value. A move needs the routine.
      if place == nil or asks or to ~= nil then
        local r, d
        r, place, d = choose_routine(args, { title = "Edit routine", empty = "No routines yet. Add one with Add Routine…",
          item = core.describe })
        if r == nil then return end
        name = r.name
        if asks then
          local where = {}
          for _, p in ipairs(r.projects) do table.insert(where, p.session) end
          local fields = {
            { id = "name", title = "Name", subtitle = r.name, icon = "tag" },
            { id = "projects", title = "Projects", subtitle = table.concat(where, ", "), icon = "folder" },
            { id = "prompt", title = "First Prompt", subtitle = r.prompt, icon = "document" },
            { id = "schedule", title = "Schedule", icon = "clock",
              subtitle = r.schedule and (core.words(r.schedule) or r.schedule) or "by hand only" },
            { id = "icon", title = "Icon", subtitle = r.icon or "none", icon = "star" },
            { id = "color", title = "Color", subtitle = r.color or "by place", icon = "gear" },
            { id = "replace", title = "Replace Done Tabs", icon = "terminal",
              subtitle = r.replace and "on: a new start closes the earlier tabs whose agents are done" or "off" },
          }
          -- An agent command without {model} takes no model. A model that it had before can still be removed.
          if r.model ~= nil or r.agent == nil and d.model or core.takes_model(r) then
            table.insert(fields, 5, { id = "model", title = "Model", subtitle = r.model or "default", icon = "gear" })
          end
          if #places > 1 then
            table.insert(fields, 2, { id = "host", title = "Run On", subtitle = place.title, icon = "server" })
          end
          local field = answered(rex.ui.pick{ title = "Edit " .. r.name, items = fields })
          if field == nil then return end
          if field == "name" then
            changes.new_name = ask({ title = "New name of " .. r.name, value = r.name }, function(v)
              if core.bad_name(v) then return "The name " .. core.bad_name(v) end
              local other = core.find(d.routines, v)
              if other and other ~= r then return "There is a routine " .. other.name .. " already" end
            end)
          elseif field == "host" then
            to = choose_place("Run " .. r.name .. " on", place)
            if to == nil or to == place then return end
            local there = data(to)
            if core.find(there.routines or {}, r.name) then
              error("Not moved: there is a routine " .. r.name .. " on " .. to.title .. " already", 0)
            end
            -- The folders differ on each machine. The projects there with the same sessions are chosen at first.
            local same = {}
            for _, mine in ipairs(r.projects) do
              for _, p in ipairs(there.projects or {}) do
                if mine.session:lower() == p.session:lower() then
                  table.insert(same, p)
                  break
                end
              end
            end
            changes.projects = choose_projects(r.name .. " on " .. to.title, there.projects or {}, same)
            if changes.projects and #changes.projects == 0 then error("Not moved: a routine needs a project", 0) end
          elseif field == "projects" then
            changes.projects = choose_projects(r.name, d.projects or {}, r.projects)
            if changes.projects and #changes.projects == 0 then error("Not changed: a routine needs a project", 0) end
          elseif field == "prompt" then
            changes.prompt = ask({ title = "First prompt of " .. r.name, value = r.prompt },
              function(v) return v == "" and "A routine needs a prompt" or nil end)
          elseif field == "schedule" then
            changes.schedule = ask({ title = "Cron schedule of " .. r.name, value = r.schedule or "",
              placeholder = SCHEDULE_HINT }, bad_schedule)
          elseif field == "model" then
            changes.model = choose_model(r.name, d.model or "default", r.model)
          elseif field == "icon" then
            changes.icon = choose_icon(r.name, r.icon)
          elseif field == "replace" then
            changes.replace = not r.replace
          else
            changes.color = choose_color(r.name)
          end
          if next(changes) == nil then return end
        end
        if to ~= nil and to ~= place then return move(r.name, place, to, changes) end
        if next(changes) == nil then return { name = r.name, host = place.id, next = r.next } end
      end
      changes.name = name
      return perform(place, "edit_routine", changes, edit_local)
    end,
  }

  rex.action{
    name        = "delete_routine",
    title       = "Delete Routine…",
    category    = "Routines",
    description = "Delete a routine. The tabs it started keep running.",
    keywords    = "routine remove",
    args        = { name = "string?", host = "string?" },
    run         = function(ctx, args)
      local name, place = args.name, named_place(args)
      if place == nil then
        local r
        r, place = choose_routine(args, { title = "Delete routine", empty = "There are no routines",
          item = core.describe })
        if r == nil then return end
        name = r.name
        if args.name == nil then
          local which = name .. (#places > 1 and (" on " .. place.title) or "")
          local sure = answered(rex.ui.pick{ title = "Delete " .. which .. "? The tabs it started keep running.",
            items = { { id = "delete", title = "Delete " .. name }, { id = "keep", title = "Keep " .. name } } })
          if sure ~= "delete" then return end
        end
      end
      return perform(place, "delete_routine", { name = name }, delete_local)
    end,
  }

  rex.action{
    name        = "schedule_routine",
    title       = "Schedule Routine…",
    category    = "Routines",
    description = "Give a routine a schedule, change its schedule, or remove it.",
    keywords    = "routine schedule cron time",
    args        = { name = "string?", schedule = "string?", tz = "string?", host = "string?" },
    run         = function(ctx, args)
      local name, schedule, place = args.name, args.schedule, named_place(args)
      if place == nil or schedule == nil then
        local r
        r, place = choose_routine(args, { title = "Schedule routine", empty = "No routines yet. Add one with Add Routine…",
          item = function(r)
            return r.next == nil and "no schedule" or r.next == "paused" and (r.schedule .. " · paused")
              or (r.schedule .. " · next " .. r.next)
          end })
        if r == nil then return end
        name = r.name
        if schedule == nil then
          schedule = ask({ title = "Cron schedule of " .. r.name, value = r.schedule or "", placeholder = SCHEDULE_HINT },
            bad_schedule)
          if schedule == nil then return end
        end
      end
      return perform(place, "schedule_routine", { name = name, schedule = schedule, tz = args.tz }, schedule_local)
    end,
  }

  rex.action{
    name        = "pause_routine",
    title       = "Pause or Resume Routine…",
    category    = "Routines",
    description = "Stop the schedule of a routine, or start it again. You can still start it by hand.",
    keywords    = "routine schedule cron pause resume",
    args        = { name = "string?", paused = "boolean?", host = "string?" },
    run         = function(ctx, args)
      local name, place = args.name, named_place(args)
      if place == nil then
        local r
        r, place = choose_routine(args, { title = "Pause or resume routine", empty = "No routine has a schedule",
          item = function(r)
            if r.schedule == nil then return nil end
            return r.schedule .. (r.paused and " · paused" or (" · next " .. tostring(r.next))),
              r.paused and "Resume" or "Pause"
          end })
        if r == nil then return end
        name = r.name
      end
      return perform(place, "pause_routine", { name = name, paused = args.paused }, pause_local)
    end,
  }

  rex.action{
    name        = "show_routines",
    title       = "Show Routines",
    category    = "Routines",
    description = "Open the routines view: each routine with its schedule, its next and last start, and its agent's status.",
    keywords    = "routine view dashboard status overview",
    args        = { host = "string?" },
    run         = function(ctx, args)
      local place = place_of(args.host)
      if args.host == nil and #places > 1 then
        place = choose_place("Show the routines of")
        if place == nil then return end
      end
      return select(ctx, place, perform(place, "show_routines", {}, show_local))
    end,
  }

  rex.action{
    name        = "list_routines",
    title       = "List Routines",
    category    = "Routines",
    description = "Return every routine with its next run, and the projects Add Routine offers. For scripts and agents.",
    keywords    = "routine list json",
    args        = { host = "string?" },
    run         = function(ctx, args)
      local list, missing = read_places(args.host)
      if #list == 1 and #missing == 0 then return list[1].data end
      -- With several places, each routine and each project has its host.
      local out = { routines = {}, projects = {} }
      for _, e in ipairs(list) do
        for _, key in ipairs({ "routines", "projects" }) do
          for _, x in ipairs(e.data[key] or {}) do
            x.host = e.place.id
            table.insert(out[key], x)
          end
        end
      end
      if #missing > 0 then out.no_answer = missing end
      return out
    end,
  }

  if o.key then rex.bind(o.key, "run_routine") end
  -- Each config load stops the scheduler that runs, so a config with host or scheduler = false has none.
  scheduler(o, o.host == nil and o.scheduler ~= false)
end

return M
