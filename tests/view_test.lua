-- The routines view: the words of schedules, times, run records, and the lines of the screen.
local clock = require("rex_agent_scheduler.clock")
local cron = require("rex_agent_scheduler.cron")
local core = require("rex_routines.core")

return function(t, repo)
  t.group("view")
  local screen = assert(loadfile(repo .. "/screen.lua"))(core, clock, cron)
  local utc = clock.timegm
  local zone = assert(clock.from_zdump("UTC", "UTC  -9223372036854775808 = NULL\n", 0))
  local now = utc { year = 2026, month = 12, day = 15, hour = 10, min = 0 } -- a Tuesday

  local function sh(argv)
    local r = assert(rex.exec(argv))
    assert(r.ok, r.stderr)
    return (r.stdout:gsub("\n$", ""))
  end

  t.test("schedules in words", function()
    local want = {
      ["0 7 * * *"] = "daily 07:00",
      ["0 7 * * 1-5"] = "weekdays 07:00",
      ["30 9 * * 0,6"] = "weekends 09:30",
      ["0 7 * * 2"] = "Tuesdays 07:00",
      ["0 7 * * 1,4"] = "Mon, Thu 07:00",
      ["0 7 1 * *"] = "monthly on day 1 07:00",
      ["* * * * *"] = "every minute",
      ["*/15 * * * *"] = "every 15 minutes",
      ["0 * * * *"] = "hourly",
      ["5 * * * *"] = "hourly at :05",
      ["2026-12-24 09:00"] = "once on 2026-12-24 09:00",
      ["0 */6 * * *"] = "every 6 hours",
      ["30 */2 * * *"] = "every 2 hours at :30",
    }
    for expr, words in pairs(want) do t.eq(core.words(expr), words, expr) end
    -- No words: the cron line shows as it is.
    for _, expr in ipairs({ "*/7 * * * *", "0 7 1 1 *", "0 7 1 * 1", "0 7,19 * * *", "*/30 9-17 * * 1-5", "x",
      "0 7 */2 * *" }) do
      t.eq(core.words(expr), nil, expr)
    end
    -- The days follow cron: */2 is a step, and without a * field one full field means every day.
    t.eq(core.words("0 7 * * */2"), "Sun, Tue, Thu, Sat 07:00")
    t.eq(core.words("0 7 1-31 * 1-5"), "daily 07:00")
  end)

  t.test("spans round up to the minute", function()
    t.eq(core.span(-5), "0m")
    t.eq(core.span(1), "1m")
    t.eq(core.span(60), "1m")
    t.eq(core.span(23 * 3600 + 54 * 60), "23h 54m")
    t.eq(core.span(86400 + 23 * 3600 + 1), "1d 23h")
  end)

  t.test("days and times", function()
    local function at(y, mo, d, h) return utc { year = y, month = mo, day = d, hour = h, min = 0 } end
    t.eq(core.date_text(now, zone), "Tue 15 Dec 10:00")
    t.eq(core.day_time(at(2026, 12, 15, 9), now, zone), "today 09:00")
    t.eq(core.day_time(at(2026, 12, 16, 7), now, zone), "tomorrow 07:00")
    t.eq(core.day_time(at(2026, 12, 14, 22), now, zone), "yesterday 22:00")
    t.eq(core.day_time(at(2026, 12, 21, 7), now, zone), "Mon 21 Dec 07:00")
    t.eq(core.day_time(at(2027, 1, 4, 7), now, zone), "Mon 04 Jan 2027 07:00")
  end)

  t.test("icons and colors", function()
    local function routine(extra)
      local r = { name = "triage", prompt = "/triage", projects = { { session = "app", folder = "~/code/app" } } }
      for k, v in pairs(extra) do r[k] = v end
      return r
    end
    t.eq(core.check(routine { icon = "🧹", color = "cyan" }), nil)
    t.eq(core.check(routine { icon = "👨‍👩‍👧‍👦" }), nil, "one emoji of 25 bytes")
    for _, icon in ipairs({ "", "a\nb", string.rep("x", 33) }) do
      t.ok(core.check(routine { icon = icon }):find("the icon must be a short text", 1, true), icon)
    end
    t.ok(core.check(routine { icon = 5 }):find("the icon must be a short text", 1, true))
    t.ok(core.check(routine { color = "pink" }):find("the color must be one of yellow, blue, cyan", 1, true))
  end)

  t.test("run records", function()
    local dir = sh({ "mktemp", "-d" }) .. "/state"
    local o = { state_dir = dir }
    t.eq(next(core.read_runs(dir)), nil, "no file: no records")
    core.record_run(o, "triage", "hand")
    core.record_run(o, "deps", "schedule")
    local runs = core.read_runs(dir)
    t.eq(runs.triage.by, "hand")
    t.eq(runs.deps.by, "schedule")
    t.ok(math.abs(runs.triage.at - os.time()) < 5, "the time of the start")
    t.eq(sh({ "sh", "-c", 'ls -ld "$1" | cut -c1-10', "sh", dir }), "drwx------")
    t.eq(sh({ "sh", "-c", 'ls "$1"', "sh", dir }), "runs.json", "no lock or temporary file stays")
    core.record_failure(o, "deps", "no answer")
    runs = core.read_runs(dir)
    t.eq(runs.deps.failed.err, "no answer")
    t.ok(math.abs(runs.deps.failed.at - os.time()) < 5, "the time of the failure")
    t.eq(runs.deps.by, "schedule", "the last start stays")
    core.record_failure(o, "new", "no answer")
    t.eq(core.read_runs(dir).new.at, nil, "a failure is not a start")
    core.record_run(o, "deps", "schedule")
    t.eq(core.read_runs(dir).deps.failed, nil, "a start removes the failure")
    core.forget_run(o, "triage")
    t.eq(core.read_runs(dir).triage, nil, "a deleted routine has no record")
    t.eq(core.read_runs(dir).deps.by, "schedule", "the others stay")
    local none = { state_dir = sh({ "mktemp", "-d" }) .. "/none" }
    core.forget_run(none, "triage")
    t.eq(io.open(none.state_dir), nil, "no state folder: forget makes none")
    core.rename_run(o, "deps", "update-deps")
    t.eq(core.read_runs(dir).deps, nil, "a renamed routine has no record under its old name")
    t.eq(core.read_runs(dir)["update-deps"].by, "schedule", "but under its new name")
    core.rename_run(none, "deps", "update-deps")
    t.eq(io.open(none.state_dir), nil, "no state folder: rename makes none")
  end)

  t.test("keys with Mac symbols", function()
    t.eq(screen.keycap("shift+cmd+r"), "⇧⌘R")
    t.eq(screen.keycap("cmd+shift+p"), "⇧⌘P", "in the Mac order")
    t.eq(screen.keycap("ctrl+alt+k"), "⌃⌥K")
  end)

  t.test("emoji take two columns", function()
    t.eq(screen.width("🧹"), 2)
    t.eq(screen.width("⏰"), 2, "an emoji below U+1F000")
    t.eq(screen.width("☕"), 2)
    t.eq(screen.width("⌘·▍"), 3, "symbols that are not emoji")
    t.eq(screen.width("👩‍💻"), 4, "two emoji and a joiner")
    t.eq(screen.width("日次レビュー"), 12, "CJK")
    t.eq(screen.width("⚙"), 1, "a text symbol")
    t.eq(screen.width("⚙️"), 2, "the symbol with U+FE0F is an emoji")
  end)

  t.test("the status that matters most", function()
    local idle, working, blocked, err = { state = "idle" }, { state = "working" }, { state = "blocked" }, { state = "error" }
    t.eq(screen.worse(nil, nil), nil)
    t.eq(screen.worse(nil, idle), idle)
    t.eq(screen.worse(idle, working), working)
    t.eq(screen.worse(blocked, err), blocked)
    t.eq(screen.worse(working, err), err)
    t.eq(screen.worse(working, { state = "unknown" }), working)
    local old, new = { state = "done", since = 1 }, { state = "done", since = 2 }
    t.eq(screen.worse(old, new), new, "the newer of two")
    t.eq(screen.worse(new, old), new)
  end)

  local function strip(line) return (line:gsub("\27%[[%d;?]*%a", "")) end
  -- The screen without its colors, its text, and what is where.
  local function render(d, width, rows, top, follow)
    local lines, view = screen.lines(d, width, rows, top, follow)
    for i, line in ipairs(lines) do lines[i] = strip(line) end
    return lines, table.concat(lines, "\n"), view
  end
  local function with(d, extra)
    local out = {}
    for k, v in pairs(d) do out[k] = v end
    for k, v in pairs(extra) do out[k] = v end
    return out
  end
  local P = { { session = "app", folder = "~/app" } }
  local data = {
    now = now, tz = "UTC", key = "shift+cmd+r", scheduler = true,
    routines = {
      { name = "triage", icon = "🧹", color = "cyan", prompt = "x", projects = P, schedule = "0 7 * * *" },
      { name = "deps", icon = "📦", prompt = "x", projects = P, schedule = "0 9 * * 1", paused = true },
      { name = "notes", prompt = "x", projects = P },
      { name = "review", icon = "🔎", prompt = "\n  /review the\tpulls  \nthen stop", projects = P,
        schedule = "*/30 9-17 * * 1-5", model = "fable" },
      { name = "audit", icon = "🔒", prompt = "x", projects = P, schedule = "0 6 * * *" },
      { name = "report", icon = "📊", prompt = "x", projects = P, schedule = "0 8 * * *" },
      { name = "check", icon = "🔔", prompt = "x", projects = P, schedule = "2026-12-21 07:07" },
    },
    runs = { triage = { at = now - 3600, by = "hand" }, review = { at = now - 86400 * 2, by = "schedule" },
      audit = { at = now - 86400 * 3, by = "schedule", failed = { at = now - 4 * 3600, err = "rex: no answer" } },
      report = { at = now - 7200, by = "schedule" } },
    status = { triage = { state = "working", msg = "Reading the inbox" },
      review = { state = "blocked", kind = "permission", msg = "Merge #214 with a failing lint check?", since = now - 720 },
      report = { state = "done", msg = "2 things to do" } },
  }

  t.test("the groups", function()
    local lines, text, view = render(data, 60)
    t.eq(lines[1], "  Routines" .. string.rep(" ", 32) .. "Tue 15 Dec 10:00")
    t.eq(lines[2], "  ● 1 needs you  ✕ 1 failed  ◐ 1 working")
    t.eq(table.concat(view.names, " "), "review audit triage check report deps notes")
    local function row(left, right) return left .. string.rep(" ", 58 - screen.width(left) - screen.width(right)) .. right end
    t.eq(table.concat(lines, "\n", 3, #lines - 4), table.concat({
      "  ", "  NEEDS YOU", row("  🔎 review", "● waiting 12m"), "     › /review the pulls",
      "     Merge #214 with a failing lint check?",
      "  ", "  FAILED", row("  🔒 audit", "✕ failed 06:00"), "     › x", "     rex: no answer",
      "  ", "  WORKING", row("  🧹 triage", "◐ since 09:00"), "     › x", "     Reading the inbox",
      "  ", "  NEXT", row("  🔔 check", "in 5d"), "     › x",
      "  ", "  LAST 24 HOURS", row("  📊 report", "✓ 08:00"), "     › x", "     2 things to do",
      "  ", "  PAUSED OR BY HAND", row("  📦 deps", "paused"), "     › x",
      "  ", row("     notes", "by hand"), "     › x",
    }, "\n"), text)
    t.eq(view.at[5], "review", "the routine of a screen row")
    t.eq(view.at[6], "review")
    t.eq(view.at[4], nil, "a title is no routine")
    t.ok(text:find("● scheduler running", 1, true))
  end)

  t.test("a paused routine that started today is paused", function()
    local d = with(data, { routines = { with(data.routines[6], { paused = true }) } })
    local _, text = render(d, 60)
    t.ok(text:find("LAST 24 HOURS\n  📊 report +✓ paused"), text)
  end)

  t.test("a note does not move the keys", function()
    for _, size in ipairs({ { 39, 28 }, { 39, 60 }, { 80, 60 } }) do
      local d = with(data, { selected = "review" })
      local _, _, before = render(d, size[1], size[2])
      for _, note in ipairs({ "Short.", "Run a-routine-with-a-long-name now? Press R again.", string.rep("long ", 60) }) do
        local _, text, after = render(with(d, { note = note }), size[1], size[2])
        t.ok(text:find(note:sub(1, 5), 1, true), text)
        for i, c in ipairs(before.chips) do t.eq(after.chips[i].row, c.row, note) end
      end
    end
  end)

  t.test("a quiet view shows the next start", function()
    local lines, text = render(with(data, { status = {}, runs = {} }), 60)
    t.eq(lines[2], "  7 routines · next 🔎 review in 30m")
    t.ok(not text:find("NEEDS YOU", 1, true) and not text:find("FAILED", 1, true), text)
  end)

  t.test("a failed start shows with a done tab, but a question comes first", function()
    local runs = { report = { at = now - 86400, failed = { at = now - 60, err = "no answer" } },
      review = { failed = { at = now - 60, err = "no answer" } } }
    local _, text, view = render(with(data, { runs = runs }), 60)
    t.ok(text:find("✕ failed 09:59\n     › x\n     no answer", 1, true), text)
    t.eq(view.names[1], "review")
    t.ok(text:find("🔎 review +● waiting 12m"), text)
  end)

  t.test("the selected routine shows its details", function()
    local lines, text, view = render(with(data, { selected = "review" }), 60)
    t.ok(text:find("▍    */30 9-17 * * 1-5 · next today 10:30", 1, true), text)
    t.ok(text:find("last Sun 13 Dec 10:00 · model fable", 1, true), text)
    t.ok(text:find("▍    › /review the pulls", 1, true), text)
    t.eq(view.at[9], "review", "the details belong to it")
    t.ok(text:find(" ⏎  open    R  run    P  pause", 1, true), text)
    for _, c in ipairs(view.chips) do
      if c.key == "r" then t.ok(lines[c.row]:find("R  run", 1, true)) end
    end
    _, text = render(with(data, { selected = "deps" }), 60)
    t.ok(text:find("Mondays 09:00 · paused · not started yet", 1, true) and text:find("P  resume", 1, true), text)
    _, text = render(with(data, { selected = "notes" }), 60)
    t.ok(text:find("by hand only · not started yet", 1, true) and not text:find("P  pause", 1, true), text)
    _, text = render(with(data, { selected = "check" }), 60)
    t.ok(text:find("once · next Mon 21 Dec 07:07 · not started yet", 1, true), text)
    _, text = render(with(data, { selected = "triage", note = "Run triage now?" }), 60)
    t.ok(text:find("last today 09:00 by hand", 1, true) and text:find("\n  Run triage now?\n", 1, true), text)
  end)

  t.test("a click finds the key under it", function()
    local lines, _, view = render(with(data, { selected = "review" }), 39)
    for _, c in ipairs(view.chips) do
      -- The columns of the key, from the text of the row.
      local w, text = 0, ""
      for ch in lines[c.row]:gmatch("[%z\1-\127\192-\247][\128-\191]*") do
        w = w + screen.width(ch)
        if w >= c.from and w <= c.to then text = text .. ch end
      end
      local want = { ["\r"] = " ⏎  open", r = " R  run", p = " P  pause", o = " O  in groups" }
      t.eq(text, want[c.key])
    end
    t.eq(#view.chips, 4)
  end)

  t.test("file order", function()
    local lines = table.concat(screen.lines(with(data, { order = "file" }), 80), "\n")
    t.ok(lines:find("\27[1;36mtriage", 1, true) and lines:find("\27[1mreview", 1, true), "only a set color shows")
    local _, text, view = render(with(data, { order = "file" }), 80)
    t.eq(table.concat(view.names, " "), "triage deps notes review audit report check")
    t.ok(not text:find("NEEDS YOU", 1, true) and text:find(" O  in file order", 1, true), text)
  end)

  t.test("routines that do not fit scroll", function()
    local lines, text, view = render(data, 60, 16, 1)
    t.ok(#lines <= 16 and #lines >= 12, #lines .. " lines")
    t.eq(view.up, nil)
    t.eq(lines[view.down], "  ▼ 6 more")
    lines, text, view = render(data, 60, 16, view.page_down)
    t.eq(view.top, 2)
    t.eq(lines[view.up], "  ▲ 1 more")
    t.eq(view.page_up, 1)
    t.eq(select(3, render(data, 60, 16, 0)).top, 1)
    lines, text, view = render(data, 60, 16, 99)
    t.eq(view.down, nil, "the last page")
    t.ok(text:find("notes", 1, true), text)
    -- With room for all, the lines are the same as without a size.
    local all = render(data, 60)
    local fit, _, v = render(data, 60, #all, 3)
    t.eq(table.concat(fit, "\n"), table.concat(all, "\n"))
    t.eq(v.top, 1)
  end)

  t.test("no size loses a line, and the selected routine shows", function()
    for _, order in ipairs({ "next", "file" }) do
      for _, width in ipairs({ 24, 39, 80 }) do
        for rows = 10, 40 do
          for _, r in ipairs(data.routines) do
            local d = with(data, { selected = r.name, order = order })
            for _, top in ipairs({ 1, 4, 7 }) do
              local lines, text, view = render(d, width, rows, top, true)
              local where = order .. " " .. width .. "x" .. rows .. " " .. r.name .. " from " .. top
              t.ok(#lines <= rows or rows < 14, #lines .. " lines in " .. where)
              for _, line in ipairs(lines) do t.ok(screen.width(line) <= width, "too wide: " .. where .. line) end
              if rows >= 20 then
                local shown = false
                for _, name in pairs(view.at) do shown = shown or name == r.name end
                t.ok(shown, "not shown: " .. where .. "\n" .. text)
              end
            end
          end
        end
      end
    end
  end)

  t.test("a wide tab shows the schedule, and every routine its prompt", function()
    local lines, text = render(with(data, { status = {}, runs = {} }), 80)
    t.ok(text:find("🧹 triage +in 21h\n     › x +daily 07:00\n"), text)
    t.ok(text:find("🔔 check +in 5d\n     › x +Mon 21 Dec 07:07\n"), text)
    for _, width in ipairs({ 39, 60, 80 }) do
      local n = 0
      for _, line in ipairs((render(data, width))) do if line:find("› ", 1, true) then n = n + 1 end end
      t.eq(n, #data.routines, "width " .. width)
    end
  end)

  t.test("only the selected routine has a bar", function()
    local lines, _, view = render(with(data, { selected = "audit" }), 60)
    for i, line in ipairs(lines) do t.eq(line:find("▍", 1, true) ~= nil, view.at[i] == "audit", line) end
  end)

  t.test("a long name keeps its end", function()
    local d = with(data, { runs = {}, status = {}, routines = {
      { name = "morning-report-routine-check", icon = "📰", prompt = "x", projects = P, schedule = "0 6 * * *" } } })
    local _, text = render(d, 39)
    t.ok(text:find("  📰 morning%-report%-routine%-check\n     › x +in 20h\n"), text)
  end)

  t.test("a long name leaves room for the prompt, and never loses its time", function()
    local function one(prompt, selected)
      local d = with(data, { status = {}, selected = selected and "morning-report-sitespeak" or nil,
        runs = { ["morning-report-sitespeak"] = { failed = { at = now - 12 * 3600, err = "no answer" } } }, routines = {
          { name = "morning-report-sitespeak", icon = "📰", prompt = prompt, projects = P, schedule = "0 6 * * *" } } })
      return (select(2, render(d, 39)))
    end
    for _, selected in ipairs({ false, true }) do
      local text = one("/morning-report sitespeak and send it", selected)
      t.ok(text:find("sitespeak\n[ ▍]+✕ failed yesterday 22:00\n[ ▍]+› /morning%-report sitespeak"), text)
      text = one(" \n", selected)
      t.ok(text:find("sitespeak\n[ ▍]+✕ failed yesterday 22:00\n[ ▍]+no answer"), text)
    end
    -- Only the first line of the prompt is shorter, for the time at its right.
    local d = with(data, { status = {}, runs = {}, selected = "morning-report-routine-check", routines = {
      { name = "morning-report-routine-check", icon = "📰", prompt = "Look at the reports of today and mail a list",
        projects = P, schedule = "0 6 * * *" } } })
    local _, text = render(d, 39)
    t.ok(text:find("› Look at the reports of +in 20h\n▍      today and mail a list\n"), text)
  end)

  t.test("a short tab shows the details of the selected routine", function()
    local long = string.rep("word ", 40)
    local d = with(data, { selected = "review", status = { review = { state = "blocked", msg = long } },
      routines = { with(data.routines[4], { prompt = long }), data.routines[1], data.routines[2] } })
    for rows = 20, 40 do
      local _, text = render(d, 39, rows, 1, true)
      t.ok(text:find("model fable", 1, true), rows .. " rows\n" .. text)
    end
  end)

  t.test("messages wrap and hold no control characters", function()
    local d = with(data, { status = { review = { state = "blocked", msg = string.rep("word ", 40) .. "\27[31mred" } } })
    local lines, text = render(d, 39)
    local n = 0
    for _, line in ipairs(lines) do if line:find("word word", 1, true) then n = n + 1 end end
    t.eq(n, 2, "two lines for a routine that needs you")
    t.ok(text:find("…", 1, true), text)
    t.ok(not table.concat(screen.lines(d, 200), "\n"):find("\27[31mred", 1, true))
    _, text = render(with(data, { status = { review = { state = "blocked", kind = "auth" } } }), 60)
    t.ok(text:find("needs you\n     › /review the pulls\n     It waits: auth", 1, true), text)
  end)

  t.test("an empty screen", function()
    local _, text = render({ now = now, tz = "UTC", routines = {}, runs = {}, status = {} }, 80)
    t.ok(text:find("\n  0 routines\n", 1, true), text)
    t.ok(text:find("No routines yet. Add one with Add Routine…", 1, true))
    t.ok(text:find("\n   ⇧⌘P  Routines… +○ no scheduler$"), text)
  end)

  t.test("schedules without a scheduler are a failure", function()
    local _, text = render(with(data, { scheduler = false }), 80)
    t.ok(text:find("✕ no scheduler", 1, true), text)
  end)
end
