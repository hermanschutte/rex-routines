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
    local titles, restore = answer({ "-x", "t1", { "p1" }, "", "hello", "7am", "0 7 * * *", "☀️" })
    local r, err = rex.invoke("add_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.added, "t1")
    t.eq(titles[2], "The name cannot start with a dash")
    t.eq(titles[5], "A routine needs a prompt")
    t.ok(titles[7]:find('Cron schedule "7am": want 5 fields', 1, true), titles[7])
    t.eq(titles[8], "Icon of t1")
    local saved = core.read(file)[1]
    t.eq(saved.icon, "☀️")
    t.eq(saved.prompt, "hello")
    t.eq(saved.schedule, "0 7 * * *")
    t.eq(saved.projects[1].session, "alpha")
  end)

  t.test("other folder asks a wrong folder and session again", function()
    local titles, restore = answer({ "t2", { "other" }, "", dir .. "/x", "*", "x", "p", "", "other",
      string.rep("x", 33), "ok" })
    local r, err = rex.invoke("add_routine")
    restore()
    t.eq(err, nil)
    t.eq(r.added, "t2")
    t.eq(titles[4], "A project needs a folder")
    t.eq(titles[6], "The session cannot be *, which means all projects")
    t.eq(titles[11], "The icon must be a short text, such as an emoji")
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

  t.test("add reads an empty icon and color as none", function()
    local r, err = rex.invoke("add_routine", { name = "t8", prompt = "p", projects = { dir }, icon = "", color = "" })
    t.eq(err, nil)
    t.eq(r.added, "t8")
    local saved = core.find(core.read(file), "t8")
    t.eq(saved.icon, nil)
    t.eq(saved.color, nil)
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
end
