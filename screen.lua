-- The routines view as lines of text with terminal colors, from the data that view.lua collects. It reads nothing
-- itself, so the tests can call it. Load it with loadfile(path)(core, clock, cron).

local core, clock, cron = ...

local M = {}

-- The theme's own colors, so the view is readable in light and dark themes. The normal colors, not the bright
-- ones: bright yellow is hard to read on white.
local FG = { red = "31", green = "32", yellow = "33", blue = "34", magenta = "35", cyan = "36" }
local CHIP = "97;100"

local function paint(codes, text)
  return "\27[" .. codes .. "m" .. text .. "\27[0m"
end

local CHAR = "[%z\1-\127\192-\247][\128-\191]*"

-- Characters below U+1F000 that terminals show in two columns (East Asian Width W and F), as ranges: emoji, then
-- Hangul, CJK and full-width forms.
local WIDE = { 0x231A, 0x231B, 0x2329, 0x232A, 0x23E9, 0x23EC, 0x23F0, 0x23F0, 0x23F3, 0x23F3, 0x25FD, 0x25FE,
  0x2614, 0x2615, 0x2648, 0x2653, 0x267F, 0x267F, 0x2693, 0x2693, 0x26A1, 0x26A1, 0x26AA, 0x26AB, 0x26BD, 0x26BE,
  0x26C4, 0x26C5, 0x26CE, 0x26CE, 0x26D4, 0x26D4, 0x26EA, 0x26EA, 0x26F2, 0x26F3, 0x26F5, 0x26F5, 0x26FA, 0x26FA,
  0x26FD, 0x26FD, 0x2705, 0x2705, 0x270A, 0x270B, 0x2728, 0x2728, 0x274C, 0x274C, 0x274E, 0x274E, 0x2753, 0x2755,
  0x2757, 0x2757, 0x2795, 0x2797, 0x27B0, 0x27B0, 0x27BF, 0x27BF, 0x2B1B, 0x2B1C, 0x2B50, 0x2B50, 0x2B55, 0x2B55,
  0x1100, 0x115F, 0x2E80, 0xA4CF, 0xAC00, 0xD7A3, 0xF900, 0xFAFF, 0xFE30, 0xFE4F, 0xFF00, 0xFF60, 0xFFE0, 0xFFE6 }

local function wide(cp)
  if cp >= 0x1F000 then return true end
  for i = 1, #WIDE, 2 do
    if cp >= WIDE[i] and cp <= WIDE[i + 1] then return true end
  end
  return false
end

-- The columns that text takes in a terminal. Emoji and CJK take two, and joiners and variation selectors take none,
-- but U+FE0F makes the symbol before it an emoji of two columns (⚙️).
function M.width(text)
  local w, last = 0, 0
  for ch in text:gmatch(CHAR) do
    local b = ch:byte(1)
    local function more(i) return (ch:byte(i) or 0x80) % 0x40 end
    local cp = b
    if b >= 0xF0 then cp = ((b % 0x08) * 0x40 + more(2)) * 0x1000 + more(3) * 0x40 + more(4)
    elseif b >= 0xE0 then cp = (b % 0x10) * 0x1000 + more(2) * 0x40 + more(3)
    elseif b >= 0xC0 then cp = (b % 0x20) * 0x40 + more(2) end
    if cp == 0xFE0F then
      if last == 1 then w, last = w + 1, 2 end
    elseif cp == 0x200D or (cp >= 0xFE00 and cp <= 0xFE0E) then
      w = w + 0
    elseif wide(cp) then
      w, last = w + 2, 2
    else
      w, last = w + 1, 1
    end
  end
  return w
end

-- Text cut to w columns, with "…" when it is longer.
local function cut(text, w)
  if M.width(text) <= w then return text end
  if w < 1 then return "" end
  local out = ""
  for ch in text:gmatch(CHAR) do
    if M.width(out .. ch) > w - 1 then break end
    out = out .. ch
  end
  return out .. "…"
end

local CODE = "\27%[[%d;?]*%a"

-- A line with color codes, cut to w columns, so that the terminal does not wrap it. The codes take no columns.
local function clip(line, w)
  if M.width((line:gsub(CODE, ""))) <= w then return line end
  local out, plain, i = {}, "", 1
  while i <= #line do
    local code = line:match("^" .. CODE, i)
    if code then
      table.insert(out, code)
      i = i + #code
    else
      local ch = line:match("^" .. CHAR, i) or line:sub(i, i)
      plain = plain .. ch
      if M.width(plain) > w then break end
      table.insert(out, ch)
      i = i + #ch
    end
  end
  return table.concat(out) .. "\27[0m"
end

-- Text in lines of w columns, broken at spaces, and at most n lines: the last one is cut. The first line is `less`
-- columns shorter.
local function wrap(text, w, n, less)
  local out, line, full = {}, "", w
  w = w - (less or 0)
  for word in text:gmatch("%S+") do
    if line == "" then
      line = word
    elseif #out + 1 == n or M.width(line) + 1 + M.width(word) <= w then
      line = line .. " " .. word
    else
      table.insert(out, cut(line, w))
      line, w = word, full
    end
  end
  if line ~= "" then table.insert(out, cut(line, w)) end
  return out
end

local RANK = { idle = 1, done = 2, working = 3, error = 4, blocked = 5 }

-- Of two program status records (either can be nil), the one that matters more: waiting for you, then an error, then
-- work, then done. Of two that matter the same, the newer one.
function M.worse(a, b)
  if a == nil then return b end
  if b == nil then return a end
  local ra, rb = RANK[a.state] or 1, RANK[b.state] or 1
  if ra == rb then return (b.since or 0) > (a.since or 0) and b or a end
  return rb > ra and b or a
end

-- The mark of each state, before the time.
local MARKS = { blocked = "●", error = "✕", working = "◐", done = "✓", idle = "○" }

-- The colors of the states. Only what needs you is red.
local STATE = { blocked = "31", error = "31", working = "33", done = "32", idle = "2" }

-- The groups of the view, in their order.
local GROUPS = {
  { id = "blocked", title = "NEEDS YOU", codes = "1;31" },
  { id = "error", title = "FAILED", codes = "1;31" },
  { id = "working", title = "WORKING", codes = "1;2" },
  { id = "next", title = "NEXT", codes = "1;2" },
  { id = "recent", title = "LAST 24 HOURS", codes = "1;2" },
  { id = "rest", title = "PAUSED OR BY HAND", codes = "1;2" },
}

-- The time until a start, short: the hours from 10 hours on, and the days from a day on.
local function soon(s)
  if s >= 86400 then return math.floor(s / 86400) .. "d" end
  if s >= 36000 then return math.floor(s / 3600) .. "h" end
  return core.span(s)
end

-- A key such as "shift+cmd+r" with the Mac symbols, in the Mac order: ⇧⌘R.
function M.keycap(key)
  local mods, last = {}, key
  for part in key:gmatch("[^+]+") do
    last = part
    mods[part:lower()] = true
  end
  return ((mods.ctrl or mods.control) and "⌃" or "") .. ((mods.alt or mods.opt or mods.option) and "⌥" or "")
    .. (mods.shift and "⇧" or "") .. ((mods.cmd or mods.command or mods.super) and "⌘" or "") .. last:upper()
end

-- The lines of the view for a terminal `width` columns wide and `rows` high (nil: as many as it needs). d holds:
--   now        the time
--   tz         the time zone of schedules without their own (nil: the server's)
--   routines   the routines
--   runs       the last start of each routine, by name (core.read_runs)
--   status     of each routine, by name: the program status record of its tabs that matters most, with the time of the
--              report as `since`
--   scheduler  true when a scheduler runs for these routines
--   key        the key of Run Routine, or nil
--   order      "file": the routines as in the file; else in groups, with the ones that need you first
--   selected   the name of the selected routine, or nil. It has a bar, and shows its details
--   note       a text above the keys, or nil
-- When the routines do not fit, the lines show the routines from number `top` on, and as many after it as fit. With
-- follow, the top moves so that the selected routine shows.
-- The second result says what is where: the routine at the top (top), the screen rows of "▲ more" and "▼ more" (up and
-- down, or nil), the routine at the top one page up and one page down (page_up and page_down), the names of the
-- routines in their order (names), the name of the routine on each screen row (at), and the keys that you can click
-- (chips: { row, from, to, key }).
function M.lines(d, width, rows, top, follow)
  local default = clock.get(d.tz) or clock.get(nil)
  local inner = width - 4
  local lines = {}
  local function add(text) table.insert(lines, "  " .. text) end

  local list, count, first, scheduled = {}, {}, nil, false
  for i, r in ipairs(d.routines) do
    local c = (r.tz and clock.get(r.tz)) or default
    local t = r.schedule and not r.paused and cron.next(cron.parse(r.schedule), d.now, c) or nil
    local st, run = d.status[r.name], d.runs[r.name]
    if type(run) ~= "table" then run = {} end
    local state = st and (RANK[st.state] and st.state or "idle")
    local failed = type(run.failed) == "table" and type(run.failed.at) == "number" and run.failed or nil
    if failed and state ~= "blocked" then state = "error" end
    local at = type(run.at) == "number" and run.at or nil
    local group = (state == "blocked" or state == "error" or state == "working") and state
      or at and d.now - at < 86400 and "recent" or t and "next" or "rest"
    count[group] = (count[group] or 0) + 1
    list[i] = { r = r, c = c, t = t, st = st, state = state, failed = failed, at = at, group = group, n = i }
    if t and (first == nil or t < first.t) then first = list[i] end
    scheduled = scheduled or (r.schedule ~= nil and not r.paused)
  end
  local grouped = d.order ~= "file"
  if grouped then
    local place = {}
    for i, g in ipairs(GROUPS) do place[g.id] = i end
    -- In a group: the longest wait first, the next start first, the last start first, or else as in the file.
    local function key(x)
      if x.group == "blocked" then return x.st.since or 0 end
      if x.group == "next" then return x.t end
      if x.group == "recent" then return -x.at end
      return 0
    end
    table.sort(list, function(a, b)
      if a.group ~= b.group then return place[a.group] < place[b.group] end
      if key(a) ~= key(b) then return key(a) < key(b) end
      return a.n < b.n
    end)
  end

  local stamp = core.date_text(d.now, default)
  local gap = inner - 8 - M.width(stamp)
  if gap > 0 then
    add(paint("1", "Routines") .. string.rep(" ", gap) .. paint("2", stamp))
  else
    add(paint("1", "Routines"))
    add(paint("2", stamp))
  end
  -- What needs attention, as far as it fits. When nothing does, the next start.
  local summary, sw = "", 0
  for _, s in ipairs({ { "blocked", "31", "● %d needs you" }, { "error", "31", "✕ %d failed" },
    { "working", "33", "◐ %d working" } }) do
    if count[s[1]] then
      local text = s[3]:format(count[s[1]])
      local w = M.width(text) + (sw > 0 and 2 or 0)
      if sw + w <= inner then summary, sw = summary .. (sw > 0 and "  " or "") .. paint(s[2], text), sw + w end
    end
  end
  if summary == "" then
    summary = #list .. (#list == 1 and " routine" or " routines")
    if first then
      summary = summary .. " · next " .. (first.r.icon and (first.r.icon .. " ") or "") .. first.r.name .. " in "
        .. core.span(first.t - d.now)
    end
    summary = paint("2", cut(summary, inner))
  end
  add(summary)
  if #list == 0 then
    add("")
    add("No routines yet. Add one with Add Routine…")
  end
  local head = lines

  -- The lines of each routine, after an empty line. The first routine of a group has the title of the group above it.
  local blocks, names = {}, {}
  for i, x in ipairs(list) do
    lines = {}
    local r, selected = x.r, x.r.name == d.selected
    local block = { lines = lines, name = r.name, from = 1 }
    blocks[i], names[i] = block, r.name
    add("")
    if grouped and (i == 1 or list[i - 1].group ~= x.group) then
      for _, g in ipairs(GROUPS) do
        if g.id == x.group then add(paint(g.codes, g.title)) end
      end
    end
    block.from = #lines + 1

    local icon = cut(r.icon or "", 8)
    local iw = math.max(2, M.width(icon))
    local room = inner - iw - 1
    -- A line of the routine: text on the left, and text at the right edge when there is some.
    local function put(left, lw, right, rw)
      table.insert(lines, (selected and paint("36", "▍") or " ") .. " " .. left
        .. (right and string.rep(" ", inner - lw - rw) .. right or ""))
    end
    local indent = string.rep(" ", iw + 1)

    -- The state and the time that matters for the group. The day of today is left out.
    local function short(t) return (core.day_time(t, d.now, x.c):gsub("^today ", "")) end
    local right
    if x.state == "blocked" then
      right = x.st.since and ("waiting " .. core.span(d.now - x.st.since)) or "needs you"
    elseif x.failed then
      right = "failed " .. short(x.failed.at)
    elseif x.state == "error" then
      right = "error"
    elseif x.state == "working" then
      right = x.at and ("since " .. short(x.at)) or "working"
    elseif r.paused then
      right = "paused"
    elseif x.group == "recent" then
      right = short(x.at)
    elseif x.t then
      right = "in " .. soon(x.t - d.now)
    else
      right = r.schedule and "no next start" or "by hand"
    end
    if x.state then right = MARKS[x.state] .. " " .. right end
    right = cut(right, room)
    local rw = M.width(right)
    right = paint(STATE[x.state] or "2", right)

    local name = cut(r.name, room)
    local nw = iw + 1 + M.width(name)
    local left = icon .. string.rep(" ", iw - M.width(icon)) .. " "
      .. paint(r.color and "1;" .. FG[r.color] or "1", name)
    if nw + 1 + rw <= inner then
      put(left, nw, right, rw)
      -- The next line has room for the schedule in a wide tab.
      right = nil
      if r.schedule and not selected and inner >= 60 then
        right = x.t and cron.parse(r.schedule).once and core.day_time(x.t, d.now, x.c)
          or core.words(r.schedule) or r.schedule
        right = cut(right, 30)
        rw = M.width(right)
        right = paint("2", right)
      end
    else
      -- A long name keeps its line, because its end can be what tells two routines apart.
      put(left)
    end

    -- What it runs: the first line of the prompt that has text, without control characters.
    local prompt = ((r.prompt or ""):match("[^\n]*%S[^\n]*") or ""):gsub("%c", " ")
    -- The time gets its own line when the prompt has too little room next to it.
    if right and (prompt == "" or M.width(prompt) > room - rw - 4 and room - rw - 4 < 12) then
      put(indent, iw + 1, right, rw)
      right = nil
    end
    -- In a short tab, the selected routine shows less text, so that its details fit.
    local most = rows and rows < 24 and 2 or 4
    for k, line in ipairs(wrap(prompt, room - 2, selected and most or 1, right and rw + 2)) do
      local lw = iw + 3 + M.width(line)
      put(indent .. paint("2", (k == 1 and "› " or "  ") .. line), lw, k == 1 and right or nil, rw)
    end

    -- What the agent says, or why the start failed.
    local text
    if x.state ~= "blocked" and x.failed then
      text = x.failed.err
    elseif x.st then
      text = x.st.msg
      if x.state == "blocked" and (text == nil or text == "") then text = x.st.kind and ("It waits: " .. x.st.kind) end
    end
    local urgent = x.state == "blocked" or x.state == "error"
    for _, line in ipairs(wrap(tostring(text or ""):gsub("%c", " "), room, selected and most or urgent and 2 or 1)) do
      put(indent .. line)
    end

    if selected then
      local parts = { r.schedule and (core.words(r.schedule) or r.schedule) or "by hand only" }
      if r.paused then
        table.insert(parts, "paused")
      elseif x.t then
        -- A one-time start is "once": its time follows as the next start.
        if cron.parse(r.schedule).once then parts[1] = "once" end
        table.insert(parts, "next " .. core.day_time(x.t, d.now, x.c))
      end
      table.insert(parts, x.at and ("last " .. core.day_time(x.at, d.now, x.c)
        .. (d.runs[r.name].by == "hand" and " by hand" or "")) or "not started yet")
      if r.model then table.insert(parts, "model " .. r.model) end
      -- Wrapped at " · " to fit.
      local line = ""
      for _, p in ipairs(parts) do
        if line ~= "" and M.width(line) + 3 + M.width(p) > room then
          put(indent .. paint("2", cut(line, room)))
          line = p
        else
          line = line == "" and p or (line .. " · " .. p)
        end
      end
      put(indent .. paint("2", cut(line, room)))
    end
  end

  -- The lines under the routines, which start with an empty line. A key that does not fit starts a new line.
  lines = {}
  local chips = {}
  -- The note takes the place of the empty line, and of the rule when it is long. So the keys stay on their rows, and a
  -- second click at the same place finds the same key.
  local note = wrap((d.note or ""):gsub("%c", " "), inner, 2)
  add(note[1] and paint("1", note[1]) or "")
  add(note[2] and paint("1", note[2]) or paint("2", string.rep("─", math.max(inner, 0))))
  local left, lw = "", 0
  local function chip(cap, label, key)
    cap = " " .. cap .. " "
    local w = M.width(cap) + 1 + M.width(label)
    if lw > 0 and lw + 3 + w > inner then
      add(left)
      left, lw = "", 0
    end
    if lw > 0 then left, lw = left .. "   ", lw + 3 end
    if key then table.insert(chips, { row = #lines + 1, from = lw + 3, to = lw + 2 + w, key = key }) end
    left, lw = left .. paint(CHIP, cap) .. " " .. paint("2", label), lw + w
  end
  local selected
  for _, x in ipairs(list) do if x.r.name == d.selected then selected = x.r end end
  if selected then
    chip("⏎", "open", "\r")
    chip("R", "run", "r")
    if selected.schedule then chip("P", selected.paused and "resume" or "pause", "p") end
  else
    if d.key then chip(M.keycap(d.key), "run") end
    chip(M.keycap("shift+cmd+p"), "Routines…")
    if #list > 0 then chip("↑↓", "select") end
  end
  if #list > 0 then chip("O", grouped and "in groups" or "in file order", "o") end
  -- Schedules without a scheduler do not start, so that is a failure too. A scheduler that runs shows when it fits.
  local sched = d.scheduler and "● scheduler running" or scheduled and "✕ no scheduler" or "○ no scheduler"
  local sched_w = M.width(sched)
  sched = paint(not d.scheduler and scheduled and "1;31" or "2", sched)
  if lw + 2 + sched_w <= inner then
    add(left .. string.rep(" ", inner - lw - sched_w) .. sched)
  else
    add(left)
    if not d.scheduler then add(sched) end
  end
  local foot = lines

  local out, view = {}, { top = 1, names = names, at = {}, chips = chips }
  -- Adds the lines of routine i from line `from` on, at most n lines.
  local function show(i, from, n)
    local b = blocks[i]
    for k = from, math.min(#b.lines, from + n - 1) do
      table.insert(out, b.lines[k])
      if k >= b.from then view.at[#out] = b.name end
    end
  end
  for _, line in ipairs(head) do table.insert(out, line) end
  local all = #head + #foot
  for _, b in ipairs(blocks) do all = all + #b.lines end
  if rows == nil or #blocks == 0 or all <= rows then
    for i = 1, #blocks do show(i, 1, math.huge) end
  else
    local room = rows - #head - #foot
    -- "▲ more" takes the place of the empty line above the first routine.
    local function start(i) return i > 1 and 2 or 1 end
    -- The last routine that fits in the room from routine i on, next to the lines of "▲ more" and "▼ more", and at
    -- least routine i.
    local function last(i)
      local used, k = (i > 1 and 1 or 0) + #blocks[i].lines - start(i) + 1, i
      while k < #blocks and used + #blocks[k + 1].lines + (k + 1 < #blocks and 1 or 0) <= room do
        k = k + 1
        used = used + #blocks[k].lines
      end
      return k
    end
    local max = #blocks
    while max > 1 and last(max - 1) == #blocks do max = max - 1 end
    top = math.min(math.max(top or 1, 1), max)
    if follow then
      for i, name in ipairs(names) do
        if name == d.selected then
          if i < top then top = i end
          while last(top) < i do top = top + 1 end
        end
      end
    end
    local k = last(top)
    view.top, view.page_up, view.page_down = top, top, math.min(k + 1, #blocks)
    for i = 1, top - 1 do
      if last(i) >= top - 1 then
        view.page_up = i
        break
      end
    end
    local limit = #head + room - (k < #blocks and 1 or 0)
    if top > 1 and #out < limit then
      table.insert(out, "  " .. paint("2", "▲ " .. (top - 1) .. " more"))
      view.up = #out
    end
    -- A routine that is taller than the room shows only its first lines, so that the lines fit in the tab.
    for i = top, k do show(i, i == top and start(i) or 1, limit - #out) end
    if k < #blocks and room > 0 then
      table.insert(out, "  " .. paint("2", "▼ " .. (#blocks - k) .. " more"))
      view.down = #out
    end
  end
  for _, c in ipairs(chips) do c.row = c.row + #out end
  for _, line in ipairs(foot) do table.insert(out, line) end
  for i, line in ipairs(out) do out[i] = clip(line, width) end
  return out, view
end

return M
