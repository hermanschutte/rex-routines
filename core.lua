-- The parts that the actions (init.lua) and the scheduler (scheduler.lua) share: the routines file, the checks, how
-- a routine starts, and which scheduled routines are due. Load it with loadfile(path)(clock, cron).

local clock, cron = ...

local M = {}

local home = os.getenv("HOME") or ""

-- The settings and where the files are, from the options of setup{}.
function M.options(opts)
  local config = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local state = os.getenv("XDG_STATE_HOME") or (home .. "/.local/state")
  local o = {
    file = config .. "/rex/routines.json",
    state_dir = state .. "/rex-routines",
    agent = "claude --name {name} -- {prompt}",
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

-- Runs the rex CLI, on host (a label from `rex hosts` or an address) or on this machine's server for nil, and returns
-- the JSON it prints, or nil when it prints nothing.
function M.cli(o, host, argv)
  local cmd = { o.rex }
  if host then
    table.insert(cmd, "-S")
    table.insert(cmd, host)
  end
  for _, a in ipairs(argv) do table.insert(cmd, a) end
  local r, err = rex.exec(cmd, { timeout = 60 })
  if r == nil then error("rex: " .. tostring(err), 0) end
  if not r.ok then
    local text = r.stderr ~= "" and r.stderr or r.stdout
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
  if type(data) ~= "table" then error(file .. ": " .. tostring(derr or "not a list of routines"), 0) end
  return data
end

-- Writes the routines to the file, through a temporary file so a failure leaves the old file.
function M.write(file, routines)
  local text, err = "[]", nil
  if #routines > 0 then text, err = rex.json.encode(routines, { indent = true }) end
  if text == nil then error(err, 0) end
  local f, ferr = io.open(file .. ".tmp", "w")
  if f == nil then error(ferr, 0) end
  f:write(text, "\n")
  f:close()
  local ok, rerr = os.rename(file .. ".tmp", file)
  if not ok then error(rerr, 0) end
end

local KEYS = { name = true, prompt = true, projects = true, agent = true, schedule = true, tz = true, paused = true }

-- Names go to the rex CLI as arguments, so they cannot start with a dash.
local function bad_name(text)
  if type(text) ~= "string" or text:match("^%s*$") then return "is empty" end
  if text:sub(1, 1) == "-" then return "cannot start with a dash" end
  if text:find("%c") then return "cannot hold control characters" end
end

-- Checks one routine. Returns nil when it is correct, or what is wrong.
function M.check(r)
  if type(r) ~= "table" then return "a routine must be an object" end
  local bad = bad_name(r.name)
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
    bad = bad_name(p.session)
    if bad then return what .. "the session of " .. p.folder .. " " .. bad end
    -- A start in one project names it by its session.
    if sessions[p.session:lower()] then return what .. "two projects in the session " .. p.session end
    sessions[p.session:lower()] = true
  end
  if r.agent ~= nil and (type(r.agent) ~= "string" or r.agent:match("^%s*$")) then
    return what .. "the agent must be a command"
  end
  if r.schedule ~= nil then
    local s, err = cron.parse(r.schedule)
    if s == nil then return what .. "cron " .. err end
  end
  if r.tz ~= nil then
    local c, err = clock.get(r.tz)
    if c == nil then return what .. err end
  end
  if r.paused ~= nil and type(r.paused) ~= "boolean" then return what .. "paused must be true or false" end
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

-- The command of a routine's tab: go to the folder, then run the agent. In the agent command, {prompt} and {name}
-- are the prompt and the routine's name, each as one argument. Without {prompt}, the prompt goes last.
-- `sh -l`, because the server's environment often lacks the PATH of a login.
function M.command(r, folder, agent)
  local cmd = (r.agent or agent):gsub("{name}", '"$3"')
  local n
  cmd, n = cmd:gsub("{prompt}", '"$2"')
  if n == 0 then cmd = cmd .. ' "$2"' end
  local script = 'd=$1; case $d in "~"|"~/"*) d=$HOME${d#"~"};; esac; cd -- "$d" && exec ' .. cmd
  return { "sh", "-lc", script, "sh", folder, r.prompt, r.name }
end

-- Opens a tab named tab that runs argv, in the session with that label (in any case) on this machine's server. It
-- creates the session when there is none. Returns the session's ID.
function M.open_tab(o, label, tab, argv)
  local session_id
  for _, x in ipairs((M.cli(o, nil, { "ls", "--json" }) or {}).sessions or {}) do
    if type(x.label) == "string" and x.label:lower() == label:lower() then session_id = x.session_id end
  end
  local cmd
  if session_id == nil then
    cmd = { "new", label, "--window", tab, "--json", "--" }
  else
    cmd = { "window", "new", "-s", session_id, tab, "--json", "--" }
  end
  for _, a in ipairs(argv) do table.insert(cmd, a) end
  local created = M.cli(o, nil, cmd)
  return session_id or (created and created.session_id)
end

-- Starts a routine: a tab named after it in the session of each project, or only of the project whose session is
-- `only` ("*" or nil for all). Returns the ID of the last session.
function M.run(o, r, only)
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
    session_id = M.open_tab(o, p.session, r.name, M.command(r, p.folder, o.agent))
  end
  return session_id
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
-- the scheduler was off (a sleep, a restart) start the routine once. Returns the routines to start, with how many of
-- their slots passed, and the new state. A paused routine or one without a schedule leaves the state, so it starts
-- counting again when it comes back.
function M.due(o, routines, state, now)
  local start, next_state = {}, {}
  for _, r in ipairs(routines) do
    if M.check(r) == nil and r.schedule ~= nil and not r.paused then
      local last = state[r.name]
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
