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
  end)

  -- The screen without its colors.
  local function render(d, width)
    local plain = {}
    for i, line in ipairs(screen.lines(d, width)) do plain[i] = (line:gsub("\27%[[%d;?]*%a", "")) end
    return plain, table.concat(plain, "\n")
  end
  local P = { { session = "app", folder = "~/app" } }
  local data = {
    now = now, tz = "UTC", key = "shift+cmd+r", scheduler = true,
    routines = {
      { name = "triage", icon = "🧹", color = "cyan", prompt = "x", projects = P, schedule = "0 7 * * *" },
      { name = "deps", icon = "📦", prompt = "x", projects = P, schedule = "0 9 * * 1", paused = true },
      { name = "release-notes", prompt = "x", projects = P },
      { name = "review", icon = "🔎", prompt = "x", projects = P, schedule = "*/30 9-17 * * 1-5" },
    },
    runs = { triage = { at = now - 3600, by = "hand" }, review = { at = now - 86400 * 2, by = "schedule" } },
    status = { triage = { state = "working" }, review = { state = "blocked", kind = "permission" },
      deps = { state = "done" } },
  }

  t.test("the screen", function()
    local lines, text = render(data, 80)
    t.eq(lines[1], "  Routines" .. string.rep(" ", 52) .. "Tue 15 Dec 10:00")
    t.eq(lines[2], "  4 routines · 2 running · next 🔎 review in 30m")
    t.ok(text:find("  ▍ 🧹 triage +◐ working \n  ▍    daily 07:00 · next in 21h 0m %(tomorrow 07:00%)\n"
      .. "  ▍    last today 09:00 by hand\n"), text)
    t.ok(text:find("▍    Mondays 09:00 · paused · not started yet", 1, true), "a paused routine has no next start")
    t.ok(text:find("▍    release%-notes\n  ▍    by hand only · not started yet"), "no icon and no schedule")
    t.ok(text:find("● needs you · permission", 1, true))
    t.ok(text:find("*/30 9-17 * * 1-5 · next in 30m (today 10:30) · last Sun 13 Dec 10:00", 1, true),
      "a cron line without words")
    t.ok(lines[#lines]:find("^   ⇧⌘R  run     ⇧⌘P  Routines… +● scheduler running $"), lines[#lines])
    for _, line in ipairs(lines) do t.ok(screen.width(line) <= 80, "too wide: " .. line) end
  end)

  t.test("routines that do not fit scroll one routine at a time", function()
    -- The screen in `rows` rows from routine `top` on, without its colors.
    local function frame(rows, top)
      local lines, view = screen.lines(data, 80, rows, top)
      for i, line in ipairs(lines) do lines[i] = line:gsub("\27%[[%d;?]*%a", "") end
      return lines, view, table.concat(lines, "\n")
    end
    local lines, view, text = frame(15, 1)
    t.ok(#lines <= 15, #lines .. " lines")
    t.eq(view.top, 1)
    t.eq(view.up, nil)
    t.eq(lines[view.down], "  ▼ 2 more")
    t.ok(text:find("deps", 1, true) and not text:find("release-notes", 1, true), text)
    t.ok(lines[#lines]:find("↑↓  scroll", 1, true), "the keys that scroll: " .. lines[#lines])
    lines, view, text = frame(15, view.page_down)
    t.eq(view.top, 3, "a page down")
    t.eq(lines[view.up], "  ▲ 2 more")
    t.eq(view.down, nil, "the last routine shows")
    t.ok(text:find("review", 1, true), text)
    t.eq(view.page_up, 1)
    t.eq(select(2, frame(15, 99)).top, 3, "the top stops at the last page")
    t.eq(select(2, frame(15, 0)).top, 1)
    lines, view = frame(15, 2)
    t.eq(lines[view.up], "  ▲ 1 more")
    t.eq(lines[view.down], "  ▼ 1 more")
    -- With room for all, the lines are the same as without a size.
    local all = screen.lines(data, 80)
    local fit, v = screen.lines(data, 80, #all, 3)
    t.eq(table.concat(fit, "\n"), table.concat(all, "\n"))
    t.eq(v.top, 1)
    t.eq(v.down, nil)
    -- In a short tab, a routine that is taller than the room is cut, so that no line is lost at the bottom.
    local d = { order = "next" }
    for k, v in pairs(data) do d[k] = v end
    for rows = 8, 20 do
      for top = 1, 4 do
        local n = #screen.lines(d, 80, rows, top)
        t.ok(n <= rows, n .. " lines in " .. rows .. " rows from routine " .. top)
      end
    end
    -- In a narrow tab the keys that scroll go to a line of their own.
    lines = screen.lines(data, 40, 20, 1)
    for i, line in ipairs(lines) do lines[i] = line:gsub("\27%[[%d;?]*%a", "") end
    t.eq(lines[#lines - 1], "   ⇧⌘R  run     ⇧⌘P  Routines…")
    t.ok(lines[#lines]:find("^   ↑↓  scroll +● scheduler running $"), lines[#lines])
  end)

  t.test("the first line of the prompt", function()
    local d = { now = now, tz = "UTC", runs = {}, status = {}, routines = {
      { name = "inbox", prompt = "\n  /triage the\tinbox  \nthen draft replies", projects = P },
      { name = "long", prompt = string.rep("word ", 40), projects = P } } }
    local lines, text = render(d, 60)
    t.ok(text:find("▍    › /triage the inbox\n", 1, true), text)
    for _, line in ipairs(lines) do
      if line:find("› word", 1, true) then t.ok(line:find("…$") and screen.width(line) <= 60, line) end
    end
  end)

  t.test("the order by next start keeps the colors", function()
    local d = {}
    for k, v in pairs(data) do d[k] = v end
    local function line_of(lines, text)
      for _, line in ipairs(lines) do if line:find(text, 1, true) then return line end end
    end
    local by_file = screen.lines(data, 80)
    d.order = "next"
    local by_next = screen.lines(d, 80)
    local plain = table.concat(by_next, "\n"):gsub("\27%[[%d;?]*%a", "")
    local review, triage, deps, notes = plain:find("▍ 🔎 review", 1, true), plain:find("▍ 🧹 triage", 1, true),
      plain:find("▍ 📦 deps", 1, true), plain:find("▍    release-notes", 1, true)
    t.ok(review < triage and triage < deps and deps < notes, "next start first, then the file order: " .. plain)
    t.eq(line_of(by_next, "🔎 review"):match("^  (.-)▍"), line_of(by_file, "🔎 review"):match("^  (.-)▍"),
      "review keeps the color of its place in the file")
    t.ok(plain:find(" O  by next start", 1, true), plain)
    d.order = "file"
    plain = table.concat(screen.lines(d, 80), "\n"):gsub("\27%[[%d;?]*%a", "")
    t.ok(plain:find("▍ 🧹 triage", 1, true) < plain:find("▍ 🔎 review", 1, true), plain)
    t.ok(plain:find(" O  in file order", 1, true), plain)
  end)

  t.test("a one-time start shows once and its time", function()
    local d = { now = now, tz = "UTC", routines = {
      { name = "check", icon = "🔔", prompt = "x", projects = P, schedule = "2026-12-21 07:07" } }, runs = {}, status = {} }
    local lines, text = render(d, 80)
    t.eq(lines[2], "  1 routine · 0 running · next 🔔 check in 5d 21h")
    t.ok(text:find("▍    once · next in 5d 21h (Mon 21 Dec 07:07) · not started yet", 1, true), text)
  end)

  t.test("a narrow screen wraps", function()
    local lines, text = render(data, 40)
    for _, line in ipairs(lines) do t.ok(screen.width(line) <= 40, "too wide: " .. line) end
    t.ok(text:find("▍    daily 07:00\n  ▍    next in 21h 0m (tomorrow 07:00)\n", 1, true), text)
    t.eq(lines[#lines - 1], "   ⇧⌘R  run     ⇧⌘P  Routines…")
    t.eq(lines[#lines], "   ● scheduler running ")
  end)

  t.test("an empty screen", function()
    local _, text = render({ now = now, tz = "UTC", routines = {}, runs = {}, status = {} }, 80)
    t.ok(text:find("0 routines · 0 running\n", 1, true), text)
    t.ok(text:find("No routines yet. Add one with Add Routine…", 1, true))
    t.ok(text:find("\n   ⇧⌘P  Routines… +○ no scheduler$"), text)
  end)

  t.test("wide text and narrow panes", function()
    local wide = { now = now, tz = "UTC", routines = {
      { name = "日次レビュー", icon = "deploy", prompt = "x", projects = P, schedule = "0 7 * * *" } },
      runs = {}, status = { ["日次レビュー"] = { state = "blocked", kind = "permission" } }, key = "shift+cmd+r" }
    local lines = render(wide, 80)
    local row
    for i, line in ipairs(lines) do if line:find("日次レビュー", 1, true) then row = i end end
    t.eq(screen.width(lines[row]), 78, "the badge ends at the right edge")
    t.ok(lines[row]:find("^  ▍ deploy 日次レビュー"), lines[row])
    t.ok(lines[row + 1]:find("^  ▍        daily 07:00"), "the details start under the name: " .. lines[row + 1])
    for _, w in ipairs({ 30, 12 }) do
      for _, line in ipairs((render(wide, w))) do t.ok(screen.width(line) <= w, w .. " columns, too wide: " .. line) end
    end
  end)
end
