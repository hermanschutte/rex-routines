-- The questions of the actions, with rex.ui stubbed: each wrong answer is asked again, and the earlier answers stay.
return function(t, repo)
  t.group("actions")

  local function sh(argv)
    local r = assert(rex.exec(argv))
    assert(r.ok, r.stderr)
    return (r.stdout:gsub("\n$", ""))
  end

  local dir = sh({ "mktemp", "-d" })
  local file = dir .. "/routines.json"
  -- In `rex do`, setup{} defines the actions in this script and starts no scheduler.
  assert(loadfile(repo .. "/init.lua"))().setup{ file = file, projects = { { session = "alpha", folder = dir } } }
  local core = require("rex_routines.core")

  -- Answers the questions in turn and keeps each title it was asked with, and each question.
  local function answer(list)
    local titles, questions = {}, {}
    local input, pick = rex.ui.input, rex.ui.pick
    local function next_answer(q)
      table.insert(titles, q.title)
      table.insert(questions, q)
      return table.remove(list, 1)
    end
    rex.ui.input, rex.ui.pick = next_answer, next_answer
    return titles, function() rex.ui.input, rex.ui.pick = input, pick end, questions
  end

  t.test("add asks a wrong answer again", function()
    local titles, restore = answer({ "-x", "t1", { "p1" }, "", "hello", "7am", "0 7 * * *", "none", "☀️" })
    local r, err = rex.invoke("add_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.added, "t1")
    t.eq(titles[2], "The name cannot start with a dash")
    t.eq(titles[5], "A routine needs a prompt")
    t.ok(titles[7]:find('Cron schedule "7am": want 5 fields', 1, true), titles[7])
    t.eq(titles[8], "Model of t1")
    t.eq(titles[9], "Icon of t1")
    local saved = core.read(file)[1]
    t.eq(saved.icon, "☀️")
    t.eq(saved.model, nil, "the default leaves the field out")
    t.eq(saved.prompt, "hello")
    t.eq(saved.schedule, "0 7 * * *")
    t.eq(saved.projects[1].session, "alpha")
  end)

  t.test("other folder asks a wrong folder and session again", function()
    local titles, restore = answer({ "t2", { "other" }, "", dir .. "/x", "*", "x", "p", "",
      "other", "-m", "claude-fable-5-2", "other", string.rep("x", 33), "ok" })
    local r, err = rex.invoke("add_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.added, "t2")
    t.eq(titles[4], "A project needs a folder")
    t.eq(titles[6], "The session cannot be *, which means all projects")
    t.eq(titles[11], "The model cannot start with a dash")
    t.eq(core.read(file)[2].model, "claude-fable-5-2", "a typed model")
    t.eq(titles[14], "The icon must be a short text, such as an emoji")
    t.eq(core.read(file)[2].projects[1].session, "x")
    t.eq(core.read(file)[2].icon, "ok", "a typed icon")
  end)

  t.test("schedule asks a wrong cron line again", function()
    local titles, restore = answer({ "bad", "" })
    local r, err = rex.invoke("schedule_routine", { name = "t1" })
    restore()
    t.eq(err, nil)
    t.eq(r.schedule, nil)
    t.ok(titles[2]:find('Cron schedule "bad"', 1, true), titles[2])
    t.eq(core.read(file)[1].schedule, nil)
  end)

  t.test("a one-time start in the past is refused", function()
    local _, err = rex.invoke("add_routine", { name = "past", prompt = "p", schedule = "2020-01-01 09:00",
      projects = { { session = "alpha", folder = dir } } })
    t.ok(err and tostring(err):find("Not added: the time 2020-01-01 09:00 has passed", 1, true), tostring(err))
    t.eq(core.find(core.read(file), "past"), nil)
    local r
    r, err = rex.invoke("add_routine", { name = "later", prompt = "p", schedule = "2099-01-01 09:00",
      projects = { { session = "alpha", folder = dir } } })
    t.eq(err, nil)
    t.ok(r.next:find("2099-01-01 09:00", 1, true), r.next)
    _, err = rex.invoke("schedule_routine", { name = "later", schedule = "2020-01-01 09:00" })
    t.ok(err and tostring(err):find("has passed", 1, true), tostring(err))
    t.eq(core.find(core.read(file), "later").schedule, "2099-01-01 09:00")
    rex.invoke("delete_routine", { name = "later" })
  end)

  t.test("a one-time routine whose time passed cannot resume or get a new name", function()
    core.change(file, function(routines)
      table.insert(routines, { name = "gone", prompt = "p", schedule = "2020-01-01 09:00", paused = true,
        projects = { { session = "alpha", folder = dir } } })
    end)
    local _, err = rex.invoke("pause_routine", { name = "gone", paused = false })
    t.ok(err and tostring(err):find("Not resumed: the time 2020-01-01 09:00 has passed", 1, true), tostring(err))
    t.eq(core.find(core.read(file), "gone").paused, true)
    _, err = rex.invoke("edit_routine", { name = "gone", new_name = "gone2" })
    t.ok(err and tostring(err):find("Not changed: the time 2020-01-01 09:00 has passed", 1, true), tostring(err))
    t.ok(core.find(core.read(file), "gone") ~= nil, "the old name stays")
    local r
    r, err = rex.invoke("edit_routine", { name = "gone", prompt = "q" })
    t.eq(err, nil)
    t.eq(r.name, "gone")
    rex.invoke("delete_routine", { name = "gone" })
  end)

  t.test("add reads an empty icon and color as none", function()
    local r, err = rex.invoke("add_routine", { name = "t8", prompt = "p", projects = { dir }, icon = "", color = "" })
    t.eq(err, nil)
    t.eq(r.added, "t8")
    local saved = core.find(core.read(file), "t8")
    t.eq(saved.icon, nil)
    t.eq(saved.color, nil)
  end)

  t.test("add and edit set replace, and edit turns it off", function()
    local _, err = rex.invoke("add_routine", { name = "t9", prompt = "p", projects = { dir }, replace = true })
    t.eq(err, nil)
    t.eq(core.find(core.read(file), "t9").replace, true)
    local titles, restore = answer({ "t9", "replace" })
    _, err = rex.invoke("edit_routine")
    restore()
    t.eq(err, nil)
    t.eq(titles[2], "Edit t9")
    t.eq(core.find(core.read(file), "t9").replace, nil, "off leaves the field out")
    rex.invoke("edit_routine", { name = "t9", replace = true })
    t.eq(core.find(core.read(file), "t9").replace, true)
    rex.invoke("delete_routine", { name = "t9" })
  end)

  t.test("add and edit set the model, and the default removes it", function()
    local _, err = rex.invoke("add_routine", { name = "m1", prompt = "p", projects = { dir }, model = "opus" })
    t.eq(err, nil)
    t.eq(core.find(core.read(file), "m1").model, "opus")
    local titles, restore, questions = answer({ "m1", "model", "fable" })
    _, err = rex.invoke("edit_routine")
    restore()
    t.eq(err, nil)
    t.eq(titles[3], "Model of m1")
    t.eq(questions[2].items[5].title .. "|" .. questions[2].items[5].subtitle, "Model|opus")
    t.eq(core.find(core.read(file), "m1").model, "fable")
    _, restore = answer({ "m1", "model", "none" })
    rex.invoke("edit_routine")
    restore()
    t.eq(core.find(core.read(file), "m1").model, nil)
    rex.invoke("delete_routine", { name = "m1" })
  end)

  t.test("an agent without {model} takes no model", function()
    local _, err = rex.invoke("add_routine", { name = "m2", prompt = "p", projects = { dir }, agent = "codex",
      model = "opus" })
    t.ok(err and tostring(err):find("Not added: m2 has the model opus, but its agent command has no {model}", 1, true),
      tostring(err))
    rex.invoke("add_routine", { name = "m2", prompt = "p", projects = { dir }, agent = "codex" })
    _, err = rex.invoke("edit_routine", { name = "m2", model = "opus" })
    t.ok(err and tostring(err):find("Not changed: m2 has the model opus", 1, true), tostring(err))
    local _, restore, questions = answer({ "m2" })
    rex.invoke("edit_routine")
    restore()
    for _, item in ipairs(questions[2].items) do t.ok(item.id ~= "model", "edit offers no model") end
    -- The agent can lose its {model} after the routine got a model. Edit can then still remove the model.
    core.change(file, function(routines) core.find(routines, "m2").model = "opus" end)
    _, restore, questions = answer({ "m2", "model", "none" })
    _, err = rex.invoke("edit_routine")
    restore()
    t.eq(err, nil)
    t.eq(questions[2].items[5].id, "model")
    t.eq(core.find(core.read(file), "m2").model, nil)
    rex.invoke("delete_routine", { name = "m2" })
  end)

  t.test("edit asks for the routine, a field and its new value", function()
    local titles, restore = answer({ "t1", "icon", "🧪" })
    local r, err = rex.invoke("edit_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.name, "t1")
    t.eq(table.concat(titles, " / "), "Edit routine / Edit t1 / Icon of t1")
    t.eq(core.find(core.read(file), "t1").icon, "🧪")
  end)

  t.test("edit shows the current projects as chosen", function()
    local titles, restore, questions = answer({ "projects", { "p1", "other" }, dir .. "/y", "y" })
    local r, err = rex.invoke("edit_routine", { name = "t1" })
    restore()
    t.eq(err, nil)
    t.eq(titles[2], "Projects of t1")
    t.eq(questions[2].items[1].selected, true, "alpha, a project of t1")
    t.eq(questions[2].items[2].selected, nil, "x, a project of t2 only")
    local saved = core.find(core.read(file), "t1")
    t.eq(#saved.projects, 2)
    t.eq(saved.projects[2].session, "y")
  end)

  t.test("edit asks a name that another routine has again", function()
    local titles, restore = answer({ "name", "T2", "t1" })
    local r, err = rex.invoke("edit_routine", { name = "t1" })
    restore()
    t.eq(err, nil)
    t.eq(titles[3], "There is a routine t2 already")
    t.eq(r.name, "t1")
  end)

  t.test("edit with arguments asks nothing", function()
    local r, err = rex.invoke("edit_routine", { name = "t1", icon = "", color = "cyan", schedule = "0 7 * * 1-5" })
    t.eq(err, nil)
    local saved = core.find(core.read(file), "t1")
    t.eq(saved.icon, nil, "an empty icon removes it")
    t.eq(saved.color, "cyan")
    t.eq(saved.schedule, "0 7 * * 1-5")
    t.eq(saved.prompt, "hello", "the other fields stay")
    rex.invoke("pause_routine", { name = "t1" })
    rex.invoke("edit_routine", { name = "t1", schedule = "" })
    t.eq(core.find(core.read(file), "t1").paused, nil, "without a schedule, it is not paused")
    local _, bad = rex.invoke("edit_routine", { name = "t1", color = "pink" })
    t.ok(tostring(bad):find("Not changed: t1: the color must be one of", 1, true), tostring(bad))
    local _, taken = rex.invoke("edit_routine", { name = "t1", new_name = "T2" })
    t.ok(tostring(taken):find("there is a routine t2 already", 1, true), tostring(taken))
  end)

  -- The same actions with a second place: the host "box", a stub that keeps its routines in `there`. They are called
  -- directly, because this script already defines actions with these names.
  local here = dir .. "/here.json"
  -- box.down is its error when it does not answer. It is a field, because after a caught error Rex's Lua no longer
  -- shares a changed local between two functions.
  local there, sent, box = {}, {}, {}
  box.call = function(method, q)
    t.eq(method, "client.action")
    table.insert(sent, q)
    if box.down then return nil, box.down end
    local a = q.args
    t.eq(a.host, "local", "a host looks only at its own routines")
    if q.action == "list_routines" then
      local list = {}
      for _, r in pairs(there) do table.insert(list, r) end
      return { result = { routines = list, projects = { { session = "Alpha", folder = "/box/alpha" },
        { session = "other", folder = "/box/other" } } } }
    elseif q.action == "add_routine" then
      a.host = nil
      there[a.name] = a
      return { result = { added = a.name, next = "soon" } }
    elseif q.action == "delete_routine" then
      if there[a.name] == nil then return nil, "No routine named " .. a.name end
      there[a.name] = nil
      return { result = { deleted = a.name } }
    end
    return { result = { name = a.name } }
  end
  local server = rex.server
  rex.server = function(label)
    if label == "box" then return box end
    return server(label)
  end
  local actions, action = {}, rex.action
  rex.action = function(a) actions[a.name] = a end
  assert(loadfile(repo .. "/init.lua"))().setup{ file = here, hosts = { "box" },
    projects = { { session = "alpha", folder = dir } } }
  rex.action = action
  local function invoke(name, args)
    local ok, r = pcall(actions[name].run, {}, args or {})
    if ok then return r end
    return nil, r
  end

  t.test("add asks for the machine first", function()
    local titles, restore, questions = answer({ "box", "b1", { "p1" }, "hi", "", "none" })
    local r, err = invoke("add_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.added, "b1")
    t.eq(titles[1], "Run the new routine on")
    t.eq(questions[1].items[1].title, "This Machine")
    t.eq(questions[1].items[2].id, "box")
    t.eq(questions[3].items[1].subtitle, "/box/alpha", "the projects of box")
    t.eq(there.b1.projects[1].folder, "/box/alpha")
    t.eq(#core.read(here), 0)
  end)

  t.test("add with every argument asks nothing and adds here", function()
    local _, err = invoke("add_routine", { name = "h1", prompt = "p", schedule = "0 7 * * *",
      projects = { { session = "alpha", folder = dir } }, agent = "codex", icon = "🚀", paused = true })
    t.eq(err, nil)
    t.eq(core.find(core.read(here), "h1").paused, true)
    t.eq(there.h1, nil)
  end)

  t.test("the picks show the routines of both machines", function()
    local titles, restore, questions = answer({ "box/b1", "*" })
    local _, err = invoke("run_routine")
    restore()
    t.eq(err, nil)
    t.eq(titles[1], "Run routine")
    t.eq(questions[1].items[1].title .. "|" .. questions[1].items[1].detail, "h1|This Machine")
    t.eq(questions[1].items[2].title .. "|" .. questions[1].items[2].detail, "b1|box")
    t.eq(sent[#sent].action .. " " .. sent[#sent].args.name, "run_routine b1")
  end)

  t.test("a name is searched on both machines", function()
    invoke("schedule_routine", { name = "b1", schedule = "0 8 * * *" })
    t.eq(sent[#sent].action .. " " .. sent[#sent].args.schedule, "schedule_routine 0 8 * * *")
    invoke("add_routine", { name = "b1", prompt = "p", projects = { dir } })
    local _, both = invoke("delete_routine", { name = "b1" })
    t.ok(tostring(both):find("b1 is on local and box: give the host too", 1, true), tostring(both))
    local r = invoke("delete_routine", { name = "b1", host = "local" })
    t.eq(r.deleted, "b1")
    t.ok(there.b1, "b1 of box stays")
    local _, none = invoke("run_routine", { name = "b1", host = "nope" })
    t.ok(tostring(none):find("No host nope in the setup of rex-routines. It has local, box", 1, true), tostring(none))
  end)

  t.test("list has the host of each routine", function()
    local all = invoke("list_routines")
    t.eq(all.routines[1].name .. "|" .. all.routines[1].host, "h1|local")
    t.eq(all.routines[2].name .. "|" .. all.routines[2].host, "b1|box")
    t.eq(all.projects[#all.projects].host, "box")
    local own = invoke("list_routines", { host = "local" })
    t.eq(#own.routines, 1)
    t.eq(own.routines[1].host, nil)
  end)

  t.test("edit moves a routine and asks for its projects there", function()
    local titles, restore, questions = answer({ "local/h1", "host", "box", { "p1" } })
    local r, err = invoke("edit_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.host, "box")
    t.eq(table.concat(titles, " / "), "Edit routine / Edit h1 / Run h1 on / Projects of h1 on box")
    t.eq(questions[2].items[2].title .. "|" .. questions[2].items[2].subtitle, "Run On|This Machine")
    t.eq(questions[3].items[1].subtitle, "It runs here now")
    t.eq(questions[4].items[1].selected, true, "the project of box with the same session")
    t.eq(questions[4].items[2].selected, nil)
    local moved = there.h1
    t.eq(moved.projects[1].folder, "/box/alpha")
    t.eq(moved.schedule .. moved.agent .. moved.icon, "0 7 * * *codex🚀")
    t.eq(moved.paused, true, "a paused routine stays paused")
    t.eq(moved.next, nil)
    t.eq(#core.read(here), 0)
  end)

  t.test("edit with new_host asks nothing and takes other changes too", function()
    local r, err = invoke("edit_routine", { name = "h1", new_host = "local", new_name = "h2", projects = { dir } })
    t.eq(err, nil)
    t.eq(r.name .. "|" .. r.host, "h2|local")
    local saved = core.read(here)[1]
    t.eq(saved.name .. "|" .. saved.projects[1].folder .. "|" .. saved.schedule, "h2|" .. dir .. "|0 7 * * *")
    t.eq(saved.paused, true)
    t.eq(there.h1, nil)
    local same = invoke("edit_routine", { name = "h2", new_host = "local" })
    t.eq(same.host, "local", "it is there already")
    t.eq(#core.read(here), 1)
  end)

  t.test("a move to a machine that has the name changes nothing", function()
    there.h2 = { name = "h2", prompt = "p", projects = { { session = "other", folder = "/box/other" } } }
    local _, restore = answer({ "local/h2", "host", "box" })
    local _, err = invoke("edit_routine")
    restore()
    t.ok(tostring(err):find("Not moved: there is a routine h2 on box already", 1, true), tostring(err))
    t.eq(#core.read(here), 1)
    there.h2 = nil
  end)

  t.test("a delete that fails after the move keeps the routine", function()
    local call = box.call
    box.call = function(method, q)
      if q.action == "delete_routine" then return nil, "timed out" end
      return call(method, q)
    end
    local _, err = invoke("edit_routine", { name = "b1", new_host = "local" })
    box.call = call
    t.ok(tostring(err):find("b1 is on This Machine now, but the old one can still be on box. Delete it there: box: timed out",
      1, true), tostring(err))
    t.ok(core.find(core.read(here), "b1"))
    invoke("delete_routine", { name = "b1", host = "local" })
  end)

  t.test("a move takes the routine as it is after the questions", function()
    local titles = {}
    local pick, answers = rex.ui.pick, { "local/h2", "host", "box", { "p1" } }
    rex.ui.pick = function(q)
      table.insert(titles, q.title)
      -- Another window changes the routine while the last question is open.
      if #titles == 4 then invoke("edit_routine", { name = "h2", host = "local", prompt = "newer" }) end
      return table.remove(answers, 1)
    end
    local _, err = invoke("edit_routine")
    rex.ui.pick = pick
    t.eq(err, nil)
    t.eq(there.h2.prompt, "newer")
    t.eq(there.h2.projects[1].folder, "/box/alpha")
    answers, titles = { "box/h2", "host", "local", { "p1" } }, {}
    rex.ui.pick = function(q)
      table.insert(titles, q.title)
      if #titles == 4 then there.h2 = nil end
      return table.remove(answers, 1)
    end
    local _, gone = invoke("edit_routine")
    rex.ui.pick = pick
    t.ok(tostring(gone):find("Not moved: h2 is no longer on box", 1, true), tostring(gone))
    t.eq(core.find(core.read(here), "h2"), nil, "a deleted routine does not come back")
    invoke("add_routine", { name = "h2", prompt = "p", projects = { dir }, schedule = "0 7 * * *", paused = true })
  end)

  t.test("a move whose add loses its answer", function()
    local call, how = box.call, { adds = true }
    box.call = function(method, q)
      if q.action ~= "add_routine" then return call(method, q) end
      if how.adds then call(method, q) end
      box.down = how.down
      return nil, "timed out"
    end
    local r, err = invoke("edit_routine", { name = "h2", new_host = "box" })
    t.eq(err, nil, "box has it, so the move goes on")
    t.eq(r.host, "box")
    t.eq(core.find(core.read(here), "h2"), nil)
    invoke("edit_routine", { name = "h2", new_host = "local" })
    how.adds = false
    local _, failed = invoke("edit_routine", { name = "h2", new_host = "box" })
    t.ok(tostring(failed):find("Not moved: box: timed out", 1, true), tostring(failed))
    how.down = "no connection"
    local _, unknown = invoke("edit_routine", { name = "h2", new_host = "box" })
    box.call, box.down = call, nil
    t.ok(tostring(unknown):find("h2 is still on This Machine, but it can be on box now too", 1, true), tostring(unknown))
    t.ok(core.find(core.read(here), "h2"), "it stays here")
  end)

  t.test("a host that does not answer leaves the routines here", function()
    box.down = "no connection"
    local titles, restore, questions = answer({ "local/h2" })
    local _, err = invoke("pause_routine")
    restore()
    local _, none = invoke("run_routine", { name = "b1" })
    local all = invoke("list_routines")
    local _, unsure = invoke("delete_routine", { name = "h2" })
    local sure = invoke("schedule_routine", { name = "h2", host = "local", schedule = "0 6 * * *" })
    box.down = nil
    t.ok(tostring(unsure):find("h2 is on local, but it can be on box too: give the host", 1, true), tostring(unsure))
    t.eq(sure.schedule, "0 6 * * *", "with the host, it works")
    t.eq(err, nil)
    t.eq(titles[1], "Pause or resume routine (no answer from box)")
    t.eq(questions[1].items[1].detail, "Resume · This Machine")
    t.eq(core.find(core.read(here), "h2").paused, nil)
    t.ok(tostring(none):find("No routine named b1. Not searched: box: no connection", 1, true), tostring(none))
    t.eq(all.no_answer[1].id .. "|" .. all.no_answer[1].err, "box|box: no connection")
  end)

  t.test("host and hosts together are refused", function()
    local ok, err = pcall(assert(loadfile(repo .. "/init.lua"))().setup, { host = "a", hosts = { "b" } })
    t.eq(ok, false)
    t.ok(tostring(err):find("use host or hosts, not both", 1, true), tostring(err))
  end)
  rex.server = server
end
