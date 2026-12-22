local core = require("rex_routines.core")

return function(t)
  t.group("core")

  local function routine(extra)
    local r = { name = "triage", prompt = "/triage", projects = { { session = "app", folder = "~/code/app" } } }
    for k, v in pairs(extra or {}) do r[k] = v end
    return r
  end

  local function sh(argv)
    local r = assert(rex.exec(argv))
    assert(r.ok, r.stderr)
    return (r.stdout:gsub("\n$", ""))
  end

  t.test("a correct routine passes", function()
    t.eq(core.check(routine()), nil)
    t.eq(core.check(routine{ schedule = "0 7 * * 1-5", tz = "Africa/Johannesburg", paused = true, agent = "codex" }), nil)
    t.eq(core.check(routine{ replace = true }), nil)
    t.eq(core.check(routine{ model = "claude-fable-5-2" }), nil)
  end)

  t.test("wrong routines fail", function()
    local function fails(want, r)
      local err = core.check(r)
      t.ok(err and err:find(want, 1, true), string.format("want an error with %q, got %s", want, tostring(err)))
    end
    fails("must be an object", "x")
    fails("name of a routine is empty", routine{ name = " " })
    fails("cannot start with a dash", routine{ name = "-x" })
    fails("control characters", routine{ name = "a\nb" })
    fails("unknown field sechdule", routine{ sechdule = "@daily" })
    fails("needs a prompt", routine{ prompt = "" })
    fails("needs a project", routine{ projects = {} })
    fails("needs a session and a folder", routine{ projects = { { session = "app" } } })
    fails("session of ~/x cannot start with a dash", routine{ projects = { { session = "-app", folder = "~/x" } } })
    fails("session of ~/x cannot be *", routine{ projects = { { session = "*", folder = "~/x" } } })
    fails("two projects in the session App",
      routine{ projects = { { session = "app", folder = "~/a" }, { session = "App", folder = "~/b" } } })
    fails("want 5 fields", routine{ schedule = "every day" })
    fails("bad time zone", routine{ tz = "../etc" })
    fails("unknown time zone", routine{ tz = "Mars/Olympus" })
    fails("paused must be true or false", routine{ paused = "yes" })
    fails("replace must be true or false", routine{ replace = "yes" })
    fails("the model is empty", routine{ model = "" })
    fails("the model cannot start with a dash", routine{ model = "--x" })
    fails("agent must be a command", routine{ agent = "" })
    t.eq(core.check_all({ routine(), routine{ name = "TRIAGE" } }), "there are two routines named TRIAGE")
  end)

  t.test("find ignores case and broken entries", function()
    local r, i = core.find({ "broken", routine() }, "Triage")
    t.eq(i, 2)
    t.eq(r.name, "triage")
  end)

  t.test("the command goes to the folder and passes the prompt as one argument", function()
    local dir = sh({ "mktemp", "-d" }) .. "/a folder"
    sh({ "mkdir", dir })
    local r = routine{ prompt = [[it's "$HOME" -x; `no`]] }
    local out = sh(core.command(r, dir, [[printf '%s|%s|%s' "$PWD" {name} {prompt}]]))
    t.eq(out, sh({ "sh", "-c", 'cd "$1" && pwd', "sh", dir }) .. "|triage|" .. r.prompt)
    -- Without {prompt}, the prompt is the last argument.
    t.eq(sh(core.command(r, dir, [[printf '%s|']])), r.prompt .. "|")
    -- ~ is the home folder of the machine that runs the tab.
    t.eq(sh(core.command(r, "~", [[printf '%s' "$PWD" #]])), sh({ "sh", "-c", 'cd && pwd' }))
    t.eq(core.command(r, dir, "claude --name {name} -- {prompt}")[3]:match("exec (.*)$"),
      'claude --name "$3" -- "$2"')
    -- Not a login shell: Rex gives the tab your login environment already, and `sh -l` can change PATH.
    t.eq(core.command(r, dir, "claude")[2], "-c")
  end)

  t.test("the command passes the model of the routine, or else the default", function()
    local agent = "printf '%s|' {model} {name}"
    t.eq(sh(core.command(routine(), "/", agent)), "default|triage|/triage|")
    t.eq(sh(core.command(routine(), "/", agent, "opus")), "opus|triage|/triage|")
    t.eq(sh(core.command(routine{ model = "a b$HOME" }, "/", agent, "opus")), "a b$HOME|triage|/triage|")
    t.eq(core.command(routine(), "/", core.options().agent)[3]:match("exec (.*)$"),
      'claude --model "$4" --name "$3" -- "$2"')
    -- A model that the agent does not take is an error, not a start with some other model.
    local ok, err = pcall(core.command, routine{ model = "fable" }, "/", "codex {prompt}")
    t.ok(not ok and err:find("triage has the model fable, but its agent command has no {model}", 1, true), tostring(err))
    t.eq(core.lost_model(routine{ model = "fable", agent = "x {model}" }, "codex"), nil)
    t.eq(core.lost_model(routine(), "codex"), nil)
  end)

  t.test("the file reads and writes", function()
    local file = sh({ "mktemp", "-d" }) .. "/routines.json"
    t.eq(#core.read(file), 0, "no file is no routines")
    core.write(file, {})
    t.eq(sh({ "cat", file }), "[]")
    core.write(file, { routine{ schedule = "@daily" } })
    local back = core.read(file)
    t.eq(back[1].name, "triage")
    t.eq(back[1].projects[1].folder, "~/code/app")
    t.eq(back[1].schedule, "@daily")
  end)

  t.test("the file is readable only by you, and a symlink stays one", function()
    local dir = sh({ "mktemp", "-d" })
    local file = dir .. "/routines.json"
    core.write(file, { routine() })
    t.eq(sh({ "sh", "-c", 'ls -l "$1" | cut -c1-10', "sh", file }), "-rw-------")
    sh({ "mkdir", dir .. "/dotfiles" })
    sh({ "mv", file, dir .. "/dotfiles/routines.json" })
    sh({ "ln", "-s", dir .. "/dotfiles/routines.json", file })
    core.write(file, { routine(), routine{ name = "two" } })
    t.ok(rex.exec({ "test", "-L", file }).ok, "the symlink stays")
    t.eq(#core.read(dir .. "/dotfiles/routines.json"), 2, "its target has the new routines")
  end)

  t.test("a file that is not a list fails", function()
    local file = sh({ "mktemp", "-d" }) .. "/routines.json"
    for _, text in ipairs({ '{"routines": []}', '{"1": {"name": "x"}, "routines": []}', '"x"' }) do
      local f = io.open(file, "w")
      f:write(text)
      f:close()
      local ok, err = pcall(core.read, file)
      t.ok(not ok and tostring(err):find("not a list of routines", 1, true), text .. ": " .. tostring(err))
    end
  end)

  t.test("change writes what fn changes, and an error changes nothing", function()
    local file = sh({ "mktemp", "-d" }) .. "/routines.json"
    t.eq(core.change(file, function(routines) table.insert(routines, routine()) return "added" end), "added")
    t.eq(#core.read(file), 1)
    local ok, err = pcall(core.change, file, function(routines)
      table.insert(routines, routine{ name = "two" })
      error("no", 0)
    end)
    t.eq(ok, false)
    t.eq(err, "no")
    t.eq(#core.read(file), 1, "nothing written")
    t.ok(io.open(file .. ".lock") == nil, "the lock is gone")
    t.eq(core.change(file, function() return "again" end), "again", "the next change gets the lock")
  end)

  t.test("due: a new routine waits for its next slot", function()
    local o = core.options{}
    local now = t.at(2026, 12, 15, 9, 0)
    local start, state = core.due(o, { routine{ schedule = "*/15 * * * *" } }, {}, now)
    t.eq(#start, 0)
    t.eq(state.triage, now)
  end)

  t.test("due: slots that passed start the routine once", function()
    local o = core.options{}
    local now = t.at(2026, 12, 15, 9, 0)
    local start, state = core.due(o, { routine{ schedule = "*/15 * * * *" } }, { triage = now - 3600 }, now)
    t.eq(#start, 1)
    t.eq(start[1].slots, 4)
    t.eq(state.triage, now)
    start = core.due(o, { routine{ schedule = "*/15 * * * *" } }, { triage = now }, now + 60)
    t.eq(#start, 0, "nothing until the next slot")
  end)

  t.test("due: paused routines and routines without a schedule leave the state", function()
    local o = core.options{}
    local now = t.at(2026, 12, 15, 9, 0)
    local routines = { routine{ schedule = "@hourly", paused = true }, routine{ name = "manual" } }
    local start, state = core.due(o, routines, { triage = now - 7200, manual = now - 7200 }, now)
    t.eq(#start, 0)
    t.eq(next(state), nil)
  end)

  t.test("due and next_run use the time zone of the routine, else the tz option", function()
    local now = os.time{ year = 2026, month = 12, day = 15, hour = 12, min = 0, sec = 0 }
    -- 07:00 in Johannesburg is 05:00 UTC.
    local at5 = now - (now % 86400) + 5 * 3600
    local r = routine{ schedule = "0 7 * * *", tz = "Africa/Johannesburg" }
    t.eq(#core.due(core.options{}, { r }, { triage = at5 - 30 }, at5 + 10), 1)
    t.eq(#core.due(core.options{}, { r }, { triage = at5 - 30 }, at5 - 10), 0)
    t.ok(core.next_run(core.options{}, r, at5):find("07:00 Africa/Johannesburg", 1, true))
    r.tz = nil
    t.ok(core.next_run(core.options{ tz = "Africa/Johannesburg" }, r, at5):find("07:00 Africa/Johannesburg", 1, true))
    r.paused = true
    t.eq(core.next_run(core.options{}, r, at5), "paused")
    r.schedule = nil
    t.eq(core.next_run(core.options{}, r, at5), nil)
  end)

  t.test("due: a one-time start starts once, also when the scheduler did not see it before", function()
    local o = core.options{}
    local now = t.at(2026, 12, 21, 9, 7)
    local r = routine{ schedule = "2026-12-21 09:07" }
    t.eq(core.check(r), nil)
    local start, state = core.due(o, { r }, {}, now - 60)
    t.eq(#start, 0, "not before its time")
    start, state = core.due(o, { r }, state, now + 30)
    t.eq(#start, 1)
    start, state = core.due(o, { r }, {}, now + 3600)
    t.eq(#start, 1, "a time that passed while the scheduler was off")
    start = core.due(o, { r }, state, now + 7200)
    t.eq(#start, 0, "one start only")
  end)

  t.test("passed: a one-time start must be after now", function()
    local o = core.options{}
    local now = t.at(2026, 12, 18, 12, 0)
    t.eq(core.passed(o, routine{ schedule = "2026-12-21 09:07" }, now), nil)
    t.eq(core.passed(o, routine{ schedule = "2026-12-18 11:59" }, now), "the time 2026-12-18 11:59 has passed")
    t.eq(core.passed(o, routine{ schedule = "0 7 * * *" }, now), nil, "a cron line")
    t.eq(core.passed(o, routine(), now), nil, "no schedule")
    t.ok(core.next_run(o, routine{ schedule = "2026-12-21 09:07" }, now):find("2026-12-21 09:07", 1, true))
    t.eq(core.next_run(o, routine{ schedule = "2026-12-18 11:59" }, now), "never")
  end)

  t.test("describe", function()
    local r = routine{ projects = { { session = "a", folder = "~/a" }, { session = "b", folder = "~/b" } } }
    t.eq(core.describe(r), "/triage in a, b")
    r.next = "Wed 2026-12-16 07:00"
    t.eq(core.describe(r), "/triage in a, b · next Wed 2026-12-16 07:00")
    r.next = "paused"
    t.eq(core.describe(r), "/triage in a, b · paused")
  end)
end
