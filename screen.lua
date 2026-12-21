-- The routines view as lines of text with terminal colors, from the data that view.lua collects. It reads nothing
-- itself, so the tests can call it. Load it with loadfile(path)(core, clock, cron).

local core, clock, cron = ...

local M = {}

-- The theme's own colors, so the view is readable in light and dark themes. The normal colors, not the bright
-- ones: bright yellow is hard to read on white. A badge is reverse video: its color fills it, and the text has the
-- theme's background color.
local FG = { red = "31", green = "32", yellow = "33", blue = "34", magenta = "35", cyan = "36" }
local DONE, WORKING, NEEDS_YOU = "32;7", "33;7", "31;7"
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

local RANK = { idle = 1, done = 2, working = 3, error = 4, blocked = 5 }
local KINDS = { permission = true, question = true, auth = true }

-- Of two program status records (either can be nil), the one that matters more: waiting for you, then an error, then
-- work, then done.
function M.worse(a, b)
  if a == nil then return b end
  if b == nil then return a end
  return (RANK[b.state] or 1) > (RANK[a.state] or 1) and b or a
end

-- The badge of a status record: its text and colors, or nil for no record.
local function badge(st)
  if st == nil then return nil end
  local state = RANK[st.state] and st.state or "idle"
  if state == "blocked" then
    return " ● needs you" .. (KINDS[st.kind] and (" · " .. st.kind) or "") .. " ", NEEDS_YOU
  end
  if state == "error" then return " ✕ error ", NEEDS_YOU end
  if state == "working" then return " ◐ working ", WORKING end
  if state == "done" then return " ✓ done ", DONE end
  return " ○ idle ", "2"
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
--   status     of each routine, by name: the program status record of its tabs that matters most
--   scheduler  true when a scheduler runs for these routines
--   key        the key of Run Routine, or nil
--   order      "next": the routines by their next start, and those without one after them; "file": as in the file;
--              nil: as in the file, without the key that changes the order
-- When the routines do not fit, the lines show the routines from number `top` on, and as many after it as fit.
-- Then the second result holds the routine at the top, the screen rows of "▲ more" and "▼ more" (up and down, or
-- nil), and the routine at the top one page up and one page down (page_up and page_down).
function M.lines(d, width, rows, top)
  local default = clock.get(d.tz) or clock.get(nil)
  local inner = width - 4
  -- The lines above the routines, then the lines of each routine. Each routine starts with an empty line.
  local head, blocks = {}, {}
  local lines = head
  local function add(text) table.insert(lines, "  " .. text) end
  -- Left and right text on one line, or on two when they do not fit. lw and rw are their widths without the colors.
  local function pair(left, lw, right, rw)
    if lw + 1 + rw > inner then
      add(left)
      add(right)
    else
      add(left .. string.rep(" ", inner - lw - rw) .. right)
    end
  end

  local list, running, first = {}, 0, nil
  for i, r in ipairs(d.routines) do
    local c = (r.tz and clock.get(r.tz)) or default
    local t = r.schedule and not r.paused and cron.next(cron.parse(r.schedule), d.now, c) or nil
    local st = d.status[r.name]
    if st and (st.state == "working" or st.state == "blocked") then running = running + 1 end
    list[i] = { r = r, c = c, t = t, st = st, n = i }
    if t and (first == nil or t < first.t) then first = list[i] end
  end
  if d.order == "next" then
    table.sort(list, function(a, b)
      if (a.t ~= nil) ~= (b.t ~= nil) then return a.t ~= nil end
      if a.t ~= b.t then return a.t < b.t end
      return a.n < b.n
    end)
  end

  local stamp = core.date_text(d.now, default)
  pair(paint("1", "Routines"), 8, paint("2", stamp), M.width(stamp))
  local summary = #d.routines .. (#d.routines == 1 and " routine" or " routines") .. " · " .. running .. " running"
  if first then
    summary = summary .. " · next " .. (first.r.icon and (first.r.icon .. " ") or "") .. first.r.name .. " in "
      .. core.span(first.t - d.now)
  end
  add(paint("2", cut(summary, inner)))
  add(paint("2", string.rep("─", inner)))
  if #list == 0 then
    add("")
    add("No routines yet. Add one with Add Routine…")
  end

  for i, row in ipairs(list) do
    lines = {}
    blocks[i] = lines
    local r = row.r
    -- The color of the routine's place in the file, so that it stays when the order changes.
    local color = FG[r.color or core.COLORS[(row.n - 1) % #core.COLORS + 1]]
    local bar = paint(color, "▍")
    local icon = cut(r.icon or "", 8)
    local iw = math.max(2, M.width(icon))
    local btext, bcodes = badge(row.st)
    local bw = btext and M.width(btext) or 0
    -- The bar, a space, the icon (at least two columns), a space, then the name.
    local name = cut(r.name, inner - 3 - iw - bw - 1)
    local left = bar .. " " .. icon .. string.rep(" ", iw - M.width(icon)) .. " " .. paint("1;" .. color, name)
    local lw = 3 + iw + M.width(name)
    add("")
    if btext then pair(left, lw, paint(bcodes, btext), bw) else add(left) end

    -- A one-time start that is still to come is "once": its time follows as the next start.
    local once = row.t and cron.parse(r.schedule).once
    local parts = { once and "once" or r.schedule and (core.words(r.schedule) or r.schedule) or "by hand only" }
    if r.paused then
      table.insert(parts, "paused")
    elseif row.t then
      table.insert(parts, "next in " .. core.span(row.t - d.now) .. " (" .. core.day_time(row.t, d.now, row.c) .. ")")
    end
    local run = d.runs[r.name]
    if type(run) == "table" and type(run.at) == "number" then
      table.insert(parts, "last " .. core.day_time(run.at, d.now, row.c) .. (run.by == "hand" and " by hand" or ""))
    else
      table.insert(parts, "not started yet")
    end
    -- The details under the name, wrapped at " · " to fit.
    local indent = string.rep(" ", 2 + iw)
    local room, line = inner - 3 - iw, ""
    for _, p in ipairs(parts) do
      if line ~= "" and M.width(line) + 3 + M.width(p) > room then
        add(bar .. indent .. paint("2", cut(line, room)))
        line = p
      else
        line = line == "" and p or (line .. " · " .. p)
      end
    end
    add(bar .. indent .. paint("2", cut(line, room)))
    -- The first line of the prompt that has text, without control characters.
    local prompt = ((r.prompt or ""):match("[^\n]*%S[^\n]*") or ""):gsub("%c", " "):gsub("^%s+", ""):gsub("%s+$", "")
    add(bar .. indent .. paint("2", cut("› " .. prompt, room)))
  end

  -- The lines under the routines. They start with an empty line. With scroll, they show the keys that scroll.
  local function foot(scroll)
    lines = {}
    add("")
    add(paint("2", string.rep("─", inner)))
    -- Key chips: the key of Run Routine, then the command palette, which has every action under "Routines". A chip
    -- that does not fit starts a new line.
    local left, lw = "", 0
    local function chip(key, label)
      local cap = " " .. key .. " "
      local w = M.width(cap) + 1 + M.width(label)
      if lw > 0 and lw + 4 + w > inner then
        add(left)
        left, lw = "", 0
      end
      left = left .. (lw > 0 and "    " or "") .. paint(CHIP, cap) .. " " .. paint("2", label)
      lw = lw + (lw > 0 and 4 or 0) + w
    end
    if d.key then chip(M.keycap(d.key), "run") end
    chip(M.keycap("shift+cmd+p"), "Routines…")
    if d.order then chip("O", d.order == "next" and "by next start" or "in file order") end
    if scroll then chip("↑↓", "scroll") end
    local sched = d.scheduler and " ● scheduler running " or "○ no scheduler"
    pair(left, lw, paint(d.scheduler and DONE or "2", sched), M.width(sched))
    return lines
  end

  local out, view = {}, { top = 1 }
  local function put(src, from, to)
    for i = from or 1, to or #src do table.insert(out, src[i]) end
  end
  local all, f = #head, foot(false)
  for _, b in ipairs(blocks) do all = all + #b end
  put(head)
  if rows == nil or #blocks == 0 or all + #f <= rows then
    for _, b in ipairs(blocks) do put(b) end
    put(f)
  else
    f = foot(true)
    local room = rows - #head - #f
    -- The last routine that fits in the room from routine i on, and at least routine i.
    local function last(i)
      local used, k = 0, i - 1
      while k < #blocks and used + #blocks[k + 1] <= room do
        k = k + 1
        used = used + #blocks[k]
      end
      return math.max(k, i)
    end
    local max = #blocks
    while max > 1 and last(max - 1) == #blocks do max = max - 1 end
    top = math.min(math.max(top or 1, 1), max)
    local k = last(top)
    view = { top = top, page_up = top, page_down = math.min(k + 1, max) }
    for i = 1, top - 1 do
      if last(i) >= top - 1 then
        view.page_up = i
        break
      end
    end
    -- "▲ more" and "▼ more" take the place of the empty lines above the routines and above the keys. A routine that
    -- is taller than the room shows only its first lines, so that the lines fit in the tab.
    local left = room
    for i = top, k do
      local b, from = blocks[i], 1
      if i == top and top > 1 and left > 0 then
        table.insert(out, "  " .. paint("2", "▲ " .. (top - 1) .. " more"))
        view.up = #out
        from, left = 2, left - 1
      end
      local to = math.min(#b, from + left - 1)
      put(b, from, to)
      left = left - math.max(to - from + 1, 0)
    end
    if k < #blocks then
      table.insert(out, "  " .. paint("2", "▼ " .. (#blocks - k) .. " more"))
      view.down = #out
      put(f, 2)
    else
      put(f)
    end
  end
  for i, line in ipairs(out) do out[i] = clip(line, width) end
  return out, view
end

return M
