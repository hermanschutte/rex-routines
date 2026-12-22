-- The scheduler of rex-routines. setup{} runs it in the background each time the Rex server loads its config:
--
--   rex do scheduler.lua --args '{"file": ..., "state_dir": ..., "rex": ..., "tz": ..., "agent": ..., "model": ...}'
--
-- Every 30 seconds it reads the routines file and starts each routine whose schedule came due. Slots that passed
-- while it was not running (the machine slept, the server restarted) start the routine once. A routine with a
-- one-time schedule (a date and time) is deleted after its start. It writes what it does
-- to scheduler.log in the state folder. It stops when its server gives no status for 5 minutes, when a config load
-- stops it, and when a config load leaves rex-routines out.

-- The folder of this file. Standard Lua puts "@" before the path; Rex does not.
local here = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.-)[^/]*$")
local clock = assert(loadfile(here .. "clock.lua"))()
local cron = assert(loadfile(here .. "cron.lua"))(clock)
local core = assert(loadfile(here .. "core.lua"))(clock, cron)

local o = core.options(rex.args)
local state_file = o.state_dir .. "/state.json"

local function log(text)
  io.write(os.date("%Y-%m-%d %H:%M:%S "), text, "\n")
  io.flush()
end

local function read_state()
  local f = io.open(state_file, "r")
  if f == nil then return {} end
  local data = rex.json.decode(f:read("*a"))
  f:close()
  return type(data) == "table" and data or {}
end

local written
local function write_state(state)
  local text = "{}"
  if next(state) ~= nil then text = assert(rex.json.encode(state, { indent = true })) end
  if text == written then return end
  local f = assert(io.open(state_file .. ".tmp", "w"))
  f:write(text, "\n")
  f:close()
  assert(os.rename(state_file .. ".tmp", state_file))
  written = text
end

local problem, generation, failing_since
local function tick()
  -- A busy server can let one call time out, so only calls that fail for 5 minutes stop the scheduler.
  local status, err = rex.call("server.status")
  if status == nil then
    failing_since = failing_since or os.time()
    log("the Rex server gave no status: " .. tostring(err))
    if os.time() - failing_since >= 300 then
      log("the Rex server gave no status for 5 minutes, so the scheduler stops")
      rex.stop(0)
    end
    return
  end
  failing_since = nil
  -- A config load without setup{} cannot stop this scheduler, so after each load it checks that rex-routines is there.
  local now_generation = status.config and status.config.generation
  if now_generation ~= generation then
    generation = now_generation
    local _, err = rex.invoke("list_routines", { host = "local" })
    if err and tostring(err):find('defines no action "list_routines"', 1, true) then
      log("the config no longer loads rex-routines, so the scheduler stops")
      rex.stop(0)
    end
  end
  local ok, routines = pcall(core.read, o.file)
  local now_problem = ok and core.check_all(routines) or (not ok and tostring(routines)) or nil
  if now_problem ~= problem and now_problem then log(o.file .. ": " .. now_problem) end
  problem = now_problem
  if not ok then return end

  -- The state is written before the starts, so a start that fails is not tried again on each tick.
  local start, state = core.due(o, routines, read_state(), os.time())
  write_state(state)
  for _, s in ipairs(start) do
    local started, err = pcall(core.run, o, s.routine, nil, false)
    if started then
      log("started " .. s.routine.name .. (s.slots > 1 and (", once for " .. s.slots .. " slots that passed") or ""))
      local recorded, rerr = pcall(core.record_run, o, s.routine.name, "schedule")
      if not recorded then log("could not record the start of " .. s.routine.name .. ": " .. tostring(rerr)) end
      if cron.parse(s.routine.schedule).once then
        -- Its one start is done. A routine that got a new schedule since then stays.
        local deleted, derr = pcall(core.change, o.file, function(routines)
          local r, i = core.find(routines, s.routine.name)
          if r and r.schedule == s.routine.schedule then table.remove(routines, i) end
        end)
        if deleted then
          pcall(core.forget_run, o, s.routine.name)
          log("deleted " .. s.routine.name .. ", because its schedule had one start")
        else
          log("could not delete " .. s.routine.name .. " after its one start: " .. tostring(derr))
        end
      end
    else
      log("could not start " .. s.routine.name .. ": " .. tostring(err))
      -- For the routines view.
      local recorded, rerr = pcall(core.record_failure, o, s.routine.name, tostring(err))
      if not recorded then log("could not record the failed start of " .. s.routine.name .. ": " .. tostring(rerr)) end
    end
  end
end

log("started: routines in " .. o.file .. (o.tz and (", time zone " .. o.tz) or ", the server's time zone"))
local ok, err = pcall(tick)
if not ok then log("error: " .. tostring(err)) end
rex.every(30, tick)
