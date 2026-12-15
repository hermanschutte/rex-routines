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

local SCHEDULE_HINT = "Minute hour day month weekday: 0 7 * * 1-5 is 07:00 on weekdays. Empty: only by hand"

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

-- Each routine with its next run, and the projects to choose from.
local function list_local(o)
  local routines = read_checked(o)
  local now = os.time()
  for _, r in ipairs(routines) do r.next = core.next_run(o, r, now) end
  return { routines = routines, projects = projects_of(o, routines) }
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
  local args = assert(rex.json.encode({ file = o.file, state_dir = o.state_dir, rex = o.rex, tz = o.tz, key = o.key,
    loaded = o.loaded }))
  local result = { session_id = core.open_tab(o, "routines", "Routines",
    { o.rex, "--autostart=false", "do", here .. "view.lua", "--args", args }, true) }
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
    icon = args.icon ~= "" and args.icon or nil,
    color = args.color ~= "" and args.color or nil,
    schedule = args.schedule ~= "" and args.schedule or nil,
    tz = args.tz ~= "" and args.tz or nil,
  }
  local err = core.check(r)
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

-- Changes the fields of a routine that the arguments give. An empty text removes a schedule, a time zone, an icon or
-- a color.
local function edit_local(o, args)
  return core.change(o.file, function(routines)
    local r = core.find(checked(o, routines), args.name)
    if r == nil then error("No routine named " .. args.name, 0) end
    local old = r.name
    if args.new_name ~= nil then
      r.name = trim(args.new_name)
      for _, other in ipairs(routines) do
        if other ~= r and other.name:lower() == r.name:lower() then
          error("Not changed: there is a routine " .. other.name .. " already", 0)
        end
      end
    end
    if args.projects ~= nil then r.projects = project_list(args.projects) end
    if args.prompt ~= nil then r.prompt = args.prompt end
    if args.schedule ~= nil then r.schedule = args.schedule ~= "" and args.schedule or nil end
    -- A routine without a schedule has nothing to pause.
    if r.schedule == nil then r.paused = nil end
    if args.tz ~= nil then r.tz = args.tz ~= "" and args.tz or nil end
    if args.icon ~= nil then r.icon = args.icon ~= "" and args.icon or nil end
    if args.color ~= nil then r.color = args.color ~= "" and args.color or nil end
    local err = core.check(r)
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
    local err = core.check(r)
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
exec "$rex" --autostart=false do "$script" --args "$args"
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
  local args = assert(rex.json.encode({ file = o.file, state_dir = o.state_dir, rex = o.rex, tz = o.tz, agent = o.agent }))
  local h, err = rex.exec.start({ "sh", "-c", STARTER, "sh", o.rex, here .. "scheduler.lua", o.state_dir,
    run and "1" or "0", args }, { detach = true })
  if h == nil then io.stderr:write("rex-routines: the scheduler did not start: ", tostring(err), "\n") end
end

-- Options, all optional:
--   file       the routines file (~/.config/rex/routines.json)
--   agent      the agent command when a routine has none ("claude --name {name} -- {prompt}")
--   tz         the time zone of schedules without one, such as "Europe/Berlin" (the server's own)
--   projects   a list of { session = ..., folder = ... } for Add Routine, or a function that returns one
--   key        a shortcut for Run Routine, such as "shift+cmd+r" (none)
--   host       a label from `rex hosts`: keep the routines on that host and start them there
--   scheduler  false: no schedules on this server
--   rex        the rex CLI (found where Rex installs it)
function M.setup(opts)
  local o = core.options(opts)
  o.state_dir = core.state_dir -- not an option: each config load must find the scheduler that runs
  -- Each config load has its own value, so that Show Routines replaces a view from an earlier load.
  o.loaded = os.time() .. "-" .. math.random(1000000000)
  if o.tz ~= nil then assert(clock.get(o.tz)) end

  -- On a host, the questions are asked here and the action runs there with every answer. The Rex app names the
  -- servers it is connected to, so in the app the call goes over its open connection (rex.server). A request that
  -- names no servers, such as `rex do` in a terminal, uses the rex CLI, which opens a new connection each time.
  local function on_host(name, args)
    local listed, server = pcall(rex.server, o.host)
    if listed then
      local r, err = server.call("client.action", { action = name, args = args })
      if r == nil then error(o.host .. ": " .. tostring(err), 0) end
      return r.result
    end
    local argv = { "do", name }
    if args ~= nil then
      local text, err = rex.json.encode(args)
      if text == nil then error(err, 0) end
      table.insert(argv, "--args")
      table.insert(argv, text)
    end
    return core.cli(o, o.host, argv)
  end
  local function data()
    if o.host then return on_host("list_routines") or {} end
    return list_local(o)
  end
  local function perform(name, args, fn)
    if o.host then return on_host(name, args) end
    return fn(o, args)
  end
  -- Shows a session after a key or the palette. The app shows a session only when it is on the server of the
  -- action's session. A CLI client cannot show one, and `rex do` then fails.
  local function select(ctx, result)
    if o.host == nil and (ctx.origin == "key" or ctx.origin == "palette") and ctx.server == nil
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
    args        = { name = "string?", project = "string?" },
    run         = function(ctx, args)
      local name, project = args.name, args.project
      if name == nil or project == nil then
        local routines = data().routines or {}
        if name == nil then
          if #routines == 0 then error("No routines yet. Add one with Add Routine…", 0) end
          local items = {}
          for _, r in ipairs(routines) do
            table.insert(items, { id = r.name, icon = "clock", subtitle = core.describe(r) })
          end
          name = answered(rex.ui.pick{ title = "Run routine", placeholder = "Filter routines", items = items })
          if name == nil then return end
        end
        local r = core.find(routines, name)
        if r == nil then error("No routine named " .. name, 0) end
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
      return select(ctx, perform("run_routine", { name = name, project = project or "*" }, run_local))
    end,
  }

  rex.action{
    name        = "add_routine",
    title       = "Add Routine…",
    category    = "Routines",
    description = "Add a routine: a name, its projects, a first prompt and, if you like, a schedule and an icon.",
    keywords    = "routine agent claude prompt new schedule cron",
    args        = { name = "string?", projects = "array?", prompt = "string?", schedule = "string?", tz = "string?",
                    agent = "string?", icon = "string?", color = "string?" },
    run         = function(ctx, args)
      -- Each answer that the arguments leave out is asked. The schedule and the icon are asked only when something
      -- else was.
      local asked = args.name == nil or args.projects == nil or args.prompt == nil
      local name = args.name or ask({ title = "New routine", placeholder = "Name, such as morning-triage" },
        function(v) return core.bad_name(v) and ("The name " .. core.bad_name(v)) end)
      if name == nil then return end
      name = trim(name)

      local projects = args.projects
      if projects == nil then
        local d = data()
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

      local icon = args.icon
      if icon == nil and asked then
        icon = choose_icon(name)
        if icon == nil then return end
      end

      return perform("add_routine", { name = name, projects = projects, prompt = prompt, schedule = schedule,
        tz = args.tz, agent = args.agent, icon = icon, color = args.color }, add_local)
    end,
  }

  rex.action{
    name        = "edit_routine",
    title       = "Edit Routine…",
    category    = "Routines",
    description = "Change the name, projects, first prompt, schedule, icon or color of a routine.",
    keywords    = "routine change rename edit icon emoji color prompt projects schedule",
    args        = { name = "string?", new_name = "string?", projects = "array?", prompt = "string?",
                    schedule = "string?", tz = "string?", icon = "string?", color = "string?" },
    run         = function(ctx, args)
      local changes = { new_name = args.new_name, projects = args.projects, prompt = args.prompt,
        schedule = args.schedule, tz = args.tz, icon = args.icon, color = args.color }
      local name = args.name
      -- What the arguments leave out is asked: the routine, then one field and its new value.
      if name == nil or next(changes) == nil then
        local d = data()
        local routines = d.routines or {}
        if name == nil then
          if #routines == 0 then error("No routines yet. Add one with Add Routine…", 0) end
          local items = {}
          for _, r in ipairs(routines) do
            table.insert(items, { id = r.name, icon = "clock", subtitle = core.describe(r) })
          end
          name = answered(rex.ui.pick{ title = "Edit routine", placeholder = "Filter routines", items = items })
          if name == nil then return end
        end
        local r = core.find(routines, name)
        if r == nil then error("No routine named " .. name, 0) end
        name = r.name
        if next(changes) == nil then
          local where = {}
          for _, p in ipairs(r.projects) do table.insert(where, p.session) end
          local field = answered(rex.ui.pick{ title = "Edit " .. r.name, items = {
            { id = "name", title = "Name", subtitle = r.name, icon = "tag" },
            { id = "projects", title = "Projects", subtitle = table.concat(where, ", "), icon = "folder" },
            { id = "prompt", title = "First Prompt", subtitle = r.prompt, icon = "document" },
            { id = "schedule", title = "Schedule", icon = "clock",
              subtitle = r.schedule and (core.words(r.schedule) or r.schedule) or "by hand only" },
            { id = "icon", title = "Icon", subtitle = r.icon or "none", icon = "star" },
            { id = "color", title = "Color", subtitle = r.color or "by place", icon = "gear" },
          } })
          if field == nil then return end
          if field == "name" then
            changes.new_name = ask({ title = "New name of " .. r.name, value = r.name }, function(v)
              if core.bad_name(v) then return "The name " .. core.bad_name(v) end
              local other = core.find(routines, v)
              if other and other ~= r then return "There is a routine " .. other.name .. " already" end
            end)
          elseif field == "projects" then
            changes.projects = choose_projects(r.name, d.projects or {}, r.projects)
            if changes.projects and #changes.projects == 0 then error("Not changed: a routine needs a project", 0) end
          elseif field == "prompt" then
            changes.prompt = ask({ title = "First prompt of " .. r.name, value = r.prompt },
              function(v) return v == "" and "A routine needs a prompt" or nil end)
          elseif field == "schedule" then
            changes.schedule = ask({ title = "Cron schedule of " .. r.name, value = r.schedule or "",
              placeholder = SCHEDULE_HINT }, bad_schedule)
          elseif field == "icon" then
            changes.icon = choose_icon(r.name, r.icon)
          else
            changes.color = choose_color(r.name)
          end
          if next(changes) == nil then return end
        end
      end
      changes.name = name
      return perform("edit_routine", changes, edit_local)
    end,
  }

  rex.action{
    name        = "delete_routine",
    title       = "Delete Routine…",
    category    = "Routines",
    description = "Delete a routine. The tabs it started keep running.",
    keywords    = "routine remove",
    args        = { name = "string?" },
    run         = function(ctx, args)
      local name = args.name
      if name == nil then
        local items = {}
        for _, r in ipairs(data().routines or {}) do
          table.insert(items, { id = r.name, icon = "clock", subtitle = core.describe(r) })
        end
        if #items == 0 then error("There are no routines", 0) end
        name = answered(rex.ui.pick{ title = "Delete routine", placeholder = "Filter routines", items = items })
        if name == nil then return end
        local sure = answered(rex.ui.pick{ title = "Delete " .. name .. "? The tabs it started keep running.",
          items = { { id = "delete", title = "Delete " .. name }, { id = "keep", title = "Keep " .. name } } })
        if sure ~= "delete" then return end
      end
      return perform("delete_routine", { name = name }, delete_local)
    end,
  }

  rex.action{
    name        = "schedule_routine",
    title       = "Schedule Routine…",
    category    = "Routines",
    description = "Give a routine a schedule, change its schedule, or remove it.",
    keywords    = "routine schedule cron time",
    args        = { name = "string?", schedule = "string?", tz = "string?" },
    run         = function(ctx, args)
      local name, schedule = args.name, args.schedule
      if name == nil or schedule == nil then
        local routines = data().routines or {}
        if name == nil then
          local items = {}
          for _, r in ipairs(routines) do
            local now = r.next == nil and "no schedule" or r.next == "paused" and (r.schedule .. " · paused")
              or (r.schedule .. " · next " .. r.next)
            table.insert(items, { id = r.name, icon = "clock", subtitle = now })
          end
          if #items == 0 then error("No routines yet. Add one with Add Routine…", 0) end
          name = answered(rex.ui.pick{ title = "Schedule routine", placeholder = "Filter routines", items = items })
          if name == nil then return end
        end
        local r = core.find(routines, name)
        if r == nil then error("No routine named " .. name, 0) end
        if schedule == nil then
          schedule = ask({ title = "Cron schedule of " .. r.name, value = r.schedule or "", placeholder = SCHEDULE_HINT },
            bad_schedule)
          if schedule == nil then return end
        end
      end
      return perform("schedule_routine", { name = name, schedule = schedule, tz = args.tz }, schedule_local)
    end,
  }

  rex.action{
    name        = "pause_routine",
    title       = "Pause or Resume Routine…",
    category    = "Routines",
    description = "Stop the schedule of a routine, or start it again. You can still start it by hand.",
    keywords    = "routine schedule cron pause resume",
    args        = { name = "string?", paused = "boolean?" },
    run         = function(ctx, args)
      local name = args.name
      if name == nil then
        local items = {}
        for _, r in ipairs(data().routines or {}) do
          if r.schedule then
            table.insert(items, { id = r.name, icon = "clock", detail = r.paused and "Resume" or "Pause",
              subtitle = r.schedule .. (r.paused and " · paused" or (" · next " .. tostring(r.next))) })
          end
        end
        if #items == 0 then error("No routine has a schedule", 0) end
        name = answered(rex.ui.pick{ title = "Pause or resume routine", placeholder = "Filter routines", items = items })
        if name == nil then return end
      end
      return perform("pause_routine", { name = name, paused = args.paused }, pause_local)
    end,
  }

  rex.action{
    name        = "show_routines",
    title       = "Show Routines",
    category    = "Routines",
    description = "Open the routines view: each routine with its schedule, its next and last start, and its agent's status.",
    keywords    = "routine view dashboard status overview",
    run         = function(ctx) return select(ctx, perform("show_routines", {}, show_local)) end,
  }

  rex.action{
    name        = "list_routines",
    title       = "List Routines",
    category    = "Routines",
    description = "Return every routine with its next run, and the projects Add Routine offers. For scripts and agents.",
    keywords    = "routine list json",
    run         = function() return data() end,
  }

  if o.key then rex.bind(o.key, "run_routine") end
  -- Each config load stops the scheduler that runs, so a config with host or scheduler = false has none.
  scheduler(o, o.host == nil and o.scheduler ~= false)
end

return M
