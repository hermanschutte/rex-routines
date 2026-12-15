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

local function read_checked(o)
  local routines = core.read(o.file)
  local err = core.check_all(routines)
  if err then error(o.file .. ": " .. err, 0) end
  return routines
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
  return { session_id = core.run(o, r, args.project) }
end

local function add_local(o, args)
  local routines = core.read(o.file)
  local projects = {}
  for _, p in ipairs(args.projects or {}) do
    -- A folder alone is a project whose session is named after the folder.
    if type(p) == "string" then p = { session = p:gsub("/+$", ""):match("[^/]*$"), folder = p } end
    table.insert(projects, p)
  end
  local r = {
    name = type(args.name) == "string" and trim(args.name) or args.name,
    prompt = args.prompt,
    projects = projects,
    agent = args.agent,
    schedule = args.schedule ~= "" and args.schedule or nil,
    tz = args.tz ~= "" and args.tz or nil,
  }
  local err = core.check(r)
  if err then error("Not added: " .. err, 0) end
  local old = core.find(routines, r.name)
  if old then error("Not added: there is a routine " .. old.name .. " already", 0) end
  table.insert(routines, r)
  core.write(o.file, routines)
  return { added = r.name, next = core.next_run(o, r, os.time()) }
end

local function delete_local(o, args)
  local routines = core.read(o.file)
  local r, i = core.find(routines, args.name)
  if r == nil then error("No routine named " .. args.name, 0) end
  table.remove(routines, i)
  core.write(o.file, routines)
  return { deleted = r.name }
end

local function schedule_local(o, args)
  local routines = read_checked(o)
  local r = core.find(routines, args.name)
  if r == nil then error("No routine named " .. args.name, 0) end
  -- An empty schedule removes it. A routine without a schedule has nothing to pause.
  r.schedule = args.schedule ~= "" and args.schedule or nil
  if args.tz ~= nil then r.tz = args.tz ~= "" and args.tz or nil end
  if r.schedule == nil then r.paused = nil end
  local err = core.check(r)
  if err then error("Not changed: " .. err, 0) end
  core.write(o.file, routines)
  return { name = r.name, schedule = r.schedule, next = core.next_run(o, r, os.time()) }
end

local function pause_local(o, args)
  local routines = read_checked(o)
  local r = core.find(routines, args.name)
  if r == nil then error("No routine named " .. args.name, 0) end
  if r.schedule == nil then error(r.name .. " has no schedule", 0) end
  local paused = args.paused
  if paused == nil then paused = not r.paused end
  r.paused = paused or nil
  core.write(o.file, routines)
  return { name = r.name, paused = paused, next = core.next_run(o, r, os.time()) }
end

-- Runs the scheduler (scheduler.lua) in the background with `rex do`. A config reload starts it again, so it stops
-- the copy that runs. The config loads before the server listens, so it waits for the server.
local STARTER = [[
rex=$1 script=$2 state=$3 args=$4
mkdir -p "$state" && chmod 700 "$state" || exit 1
exec >>"$state/scheduler.log" 2>&1 </dev/null
old=$(cat "$state/scheduler.pid" 2>/dev/null)
if [ -n "$old" ] && ps -p "$old" -o args= 2>/dev/null | grep -qF -- "$script"; then kill "$old"; fi
echo $$ >"$state/scheduler.pid"
i=0
until "$rex" --autostart=false ls >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 60 ] || { echo "rex-routines: no Rex server after 60 s, so no schedules"; exit 1; }
  sleep 1
done
exec "$rex" --autostart=false do "$script" --args "$args"
]]

local function start_scheduler(o)
  -- `rex config check` loads this file too. It must not start a scheduler.
  local parent = rex.exec({ "sh", "-c", 'ps -p "$PPID" -o args=' })
  if parent and parent.stdout:find(" config check", 1, true) then return end
  local args = assert(rex.json.encode({ file = o.file, state_dir = o.state_dir, rex = o.rex, tz = o.tz, agent = o.agent }))
  local h, err = rex.exec.start({ "sh", "-c", STARTER, "sh", o.rex, here .. "scheduler.lua", o.state_dir, args },
    { detach = true })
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
--   state_dir  where the scheduler keeps its state and log (~/.local/state/rex-routines)
function M.setup(opts)
  local o = core.options(opts)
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
      local result = perform("run_routine", { name = name, project = project or "*" }, run_local)
      -- Show the session after a key or the palette. The app shows a session only when it is on the server of the
      -- action's session. A CLI client cannot show one, and `rex do` then fails.
      if o.host == nil and (ctx.origin == "key" or ctx.origin == "palette") and ctx.server == nil
        and result and result.session_id then
        rex.client.queue("session.select", { session_id = result.session_id })
      end
      return result
    end,
  }

  rex.action{
    name        = "add_routine",
    title       = "Add Routine…",
    category    = "Routines",
    description = "Add a routine: a name, its projects, a first prompt and, if you like, a schedule.",
    keywords    = "routine agent claude prompt new schedule cron",
    args        = { name = "string?", projects = "array?", prompt = "string?", schedule = "string?", tz = "string?",
                    agent = "string?" },
    run         = function(ctx, args)
      -- Each answer that the arguments leave out is asked. The schedule is asked only when something else was.
      local asked = args.name == nil or args.projects == nil or args.prompt == nil
      local name = args.name or answered(rex.ui.input{ title = "New routine", placeholder = "Name, such as morning-triage" })
      if name == nil then return end
      name = trim(name)

      local projects = args.projects
      if projects == nil then
        local d = data()
        local old = core.find(d.routines or {}, name)
        if old then error("Not added: there is a routine " .. old.name .. " already", 0) end
        local items, by_id = {}, {}
        for i, p in ipairs(d.projects or {}) do
          by_id["p" .. i] = p
          table.insert(items, { id = "p" .. i, title = p.session, subtitle = p.folder, icon = "folder" })
        end
        table.insert(items, { id = "other", title = "Other Folder…", subtitle = "Type a folder and a session name",
          icon = "plus" })
        local chosen = { "other" }
        if #items > 1 then
          chosen = answered(rex.ui.pick{ title = "Projects of " .. name, placeholder = "Filter projects", items = items,
            multiple = true, confirm = "Use these projects" })
          if chosen == nil then return end
        end
        projects = {}
        for _, id in ipairs(chosen) do
          if id == "other" then
            local folder = answered(rex.ui.input{ title = "Folder for " .. name, placeholder = "Such as ~/code/app" })
            if folder == nil then return end
            folder = trim(folder)
            local session = answered(rex.ui.input{ title = "Session for " .. folder,
              value = folder:gsub("/+$", ""):match("[^/]*$") })
            if session == nil then return end
            table.insert(projects, { session = trim(session), folder = folder })
          else
            table.insert(projects, by_id[id])
          end
        end
        if #projects == 0 then error("Not added: a routine needs a project", 0) end
      end

      local prompt = args.prompt or answered(rex.ui.input{ title = "First prompt of " .. name,
        placeholder = "Such as /morning-triage" })
      if prompt == nil then return end

      local schedule = args.schedule
      if schedule == nil and asked then
        schedule = answered(rex.ui.input{ title = "Cron schedule of " .. name,
          placeholder = "Minute hour day month weekday: 0 7 * * 1-5 is 07:00 on weekdays. Empty: only by hand" })
        if schedule == nil then return end
        schedule = trim(schedule)
      end

      return perform("add_routine", { name = name, projects = projects, prompt = prompt, schedule = schedule,
        tz = args.tz, agent = args.agent }, add_local)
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
          schedule = answered(rex.ui.input{ title = "Cron schedule of " .. r.name, value = r.schedule or "",
            placeholder = "Minute hour day month weekday: 0 7 * * 1-5 is 07:00 on weekdays. Empty: only by hand" })
          if schedule == nil then return end
          schedule = trim(schedule)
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
    name        = "list_routines",
    title       = "List Routines",
    category    = "Routines",
    description = "Return every routine with its next run, and the projects Add Routine offers. For scripts and agents.",
    keywords    = "routine list json",
    run         = function() return data() end,
  }

  if o.key then rex.bind(o.key, "run_routine") end
  if o.host == nil and o.scheduler ~= false then start_scheduler(o) end
end

return M
