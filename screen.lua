-- The routines view as lines of text with terminal colors, from the data that view.lua collects. It reads nothing
-- itself, so the tests can call it. Load it with loadfile(path)(core, clock, cron).

local core, clock, cron = ...

local M = {}

-- The terminal's own colors, so the view follows its theme.
local FG = { red = "91", green = "92", yellow = "93", blue = "94", magenta = "95", cyan = "96" }

local function paint(codes, text)
  return "\27[" .. codes .. "m" .. text .. "\27[0m"
end

local CHAR = "[%z\1-\127\192-\247][\128-\191]*"

-- The columns that text takes in a terminal. Emoji take two, and joiners and variation selectors take none.
function M.width(text)
  local w = 0
  for ch in text:gmatch(CHAR) do
    local b = ch:byte(1)
    local function more(i) return (ch:byte(i) or 0x80) % 0x40 end
    local cp = b
    if b >= 0xF0 then cp = ((b % 0x08) * 0x40 + more(2)) * 0x1000 + more(3) * 0x40 + more(4)
    elseif b >= 0xE0 then cp = (b % 0x10) * 0x1000 + more(2) * 0x40 + more(3)
    elseif b >= 0xC0 then cp = (b % 0x20) * 0x40 + more(2) end
    if cp == 0x200D or (cp >= 0xFE00 and cp <= 0xFE0F) then
      w = w + 0
    elseif cp >= 0x1F000 then
      w = w + 2
    else
      w = w + 1
    end
  end
  return w
end

-- Text cut to w columns, with "…" when it is longer.
local function cut(text, w)
  if M.width(text) <= w then return text end
  local out = ""
  for ch in text:gmatch(CHAR) do
    if M.width(out .. ch) > w - 1 then break end
    out = out .. ch
  end
  return out .. "…"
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
    return " ● needs you" .. (KINDS[st.kind] and (" · " .. st.kind) or "") .. " ", "97;41"
  end
  if state == "error" then return " ✕ error ", "97;41" end
  if state == "working" then return " ◐ working ", "30;43" end
  if state == "done" then return " ✓ done ", "30;42" end
  return " ○ idle ", "2"
end

-- The lines of the view for a terminal `width` columns wide. d holds:
--   now        the time
--   tz         the time zone of schedules without their own (nil: the server's)
--   routines   the routines
--   runs       the last start of each routine, by name (core.read_runs)
--   status     the program status record of each routine's newest tab, by name
--   scheduler  true when a scheduler runs for these routines
--   key        the key of Run Routine, or nil
function M.lines(d, width)
  local default = clock.get(d.tz) or clock.get(nil)
  local inner = width - 4
  local lines = {}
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

  local rows, running, first = {}, 0, nil
  for i, r in ipairs(d.routines) do
    local c = (r.tz and clock.get(r.tz)) or default
    local t = r.schedule and not r.paused and cron.next(cron.parse(r.schedule), d.now, c) or nil
    local st = d.status[r.name]
    if st and (st.state == "working" or st.state == "blocked") then running = running + 1 end
    rows[i] = { r = r, c = c, t = t, st = st }
    if t and (first == nil or t < first.t) then first = rows[i] end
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
  if #rows == 0 then
    add("")
    add("No routines yet. Add one with Add Routine…")
  end

  for i, row in ipairs(rows) do
    local r = row.r
    local color = FG[r.color or core.COLORS[(i - 1) % #core.COLORS + 1]]
    local bar = paint(color, "▍")
    local icon = r.icon or ""
    local btext, bcodes = badge(row.st)
    local bw = btext and M.width(btext) or 0
    -- The bar, a space, two columns for the icon, a space, then the name.
    local name = cut(r.name, inner - 5 - bw - 1)
    local left = bar .. " " .. icon .. string.rep(" ", math.max(0, 2 - M.width(icon))) .. " " .. paint("1;" .. color, name)
    local lw = 5 + M.width(name)
    add("")
    if btext then pair(left, lw, paint(bcodes, btext), bw) else add(left) end

    local parts = { r.schedule and (core.words(r.schedule) or r.schedule) or "by hand only" }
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
    local room, line = inner - 5, ""
    for _, p in ipairs(parts) do
      if line ~= "" and M.width(line) + 3 + M.width(p) > room then
        add(bar .. "    " .. paint("2", cut(line, room)))
        line = p
      else
        line = line == "" and p or (line .. " · " .. p)
      end
    end
    add(bar .. "    " .. paint("2", cut(line, room)))
  end

  add("")
  add(paint("2", string.rep("─", inner)))
  local hint = d.key and (" " .. d.key .. " ") or "Run Routine… in the palette"
  local left = d.key and (paint("7", hint) .. " Run Routine") or paint("2", hint)
  local lw = M.width(hint) + (d.key and 12 or 0)
  local sched = d.scheduler and " ● scheduler running " or "○ no scheduler"
  pair(left, lw, paint(d.scheduler and "30;42" or "2", sched), M.width(sched))
  return lines
end

return M
