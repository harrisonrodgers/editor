-- Clock: a time zone strip (one row of hours per zone, lined up
-- so each column is the same moment, with the current hour highlighted), last,
-- this and next month's calendars side by side, then the time in each zone.
-- The strip runs from midnight to 11pm in the first zone in ZONES.
-- The calendar and the "today" highlight follow the first zone in ZONES; the
-- times are listed by UTC offset, west to east.

-- { short name, tz database name, abbreviation to use when tzdata has none }
local ZONES = {
  { "SYD", "Australia/Sydney" },
  { "CHI", "America/Chicago" },
  { "UTC", "UTC" },
  { "LON", "Europe/London" },
  { "SGP", "Asia/Singapore", "SGT" }, -- tzdata gives only "+08"
  { "NYC", "America/New_York" },
}
local OFFSET_REFRESH_SECONDS = 60 -- how often to ask the system for UTC offsets (DST)

local style = {
  title = rex.tui.style { bold = true },
  dim   = rex.tui.style { fg = "#808080" },
  today = rex.tui.style { fg = "#1a1b26", bg = "#e0af68", bold = true },
  zone  = rex.tui.style { fg = "#7aa2f7" },
}

-- Hour cells of the strip, shaded by time of day. Each kind has a
-- normal style and a "now" style for the current hour's column.
local CELL_W = 3
local CELL_BG = {
  night    = "#8a9cc8", -- 23:00-05:59
  morning  = "#e4f2fb", -- 06:00-08:59
  evening  = "#b0b5bf", -- 18:00-22:59
  work     = "#fdfbe6", -- 09:00-17:59
  midnight = "#6f82b2", -- the date, in place of 12am
  now      = "#e0af68", -- the current hour's column
}
local CELL_FG = { morning = "#7f8fb8", work = "#7f8fb8", now = "#1a1b26" } -- others white
local DAY_LINE = "#1a1b26" -- the line at the end of each day, before midnight
-- Drawn as the cell's colour over the left three quarters of the last
-- character (U+258A) on a dark background, leaving its right quarter dark.
-- For thinner or thicker: "▉" leaves an eighth, "▋" three eighths.
local DAY_END_GLYPH = "▊"
local cell, day_end = {}, {}
for kind, bg in pairs(CELL_BG) do
  cell[kind] = rex.tui.style { bg = bg, fg = CELL_FG[kind] or "#ffffff", bold = true }
  day_end[kind] = rex.tui.style { bg = DAY_LINE, fg = bg }
end
local function hour_kind(h)
  if h >= 23 or h < 6 then return "night" end
  if h < 9 then return "morning" end
  if h >= 18 then return "evening" end
  return "work"
end

local DAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" } -- os.date's wday order
local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
  "August", "September", "October", "November", "December" }

local function is_leap(y) return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0 end
local function days_in(y, m)
  local d = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  if m == 2 and is_leap(y) then return 29 end
  return d[m]
end
-- Day of the week, 1 = Monday .. 7 = Sunday (Sakamoto's method).
local function weekday(y, m, d)
  local t = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }
  if m < 3 then y = y - 1 end
  local w = (y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400) + t[m] + d) % 7 -- 0 = Sunday
  return w == 0 and 7 or w
end

-- Asks date(1) for a zone's offset and abbreviation at a time (nil = now),
-- e.g. "+1100 AEDT". Returns { secs, abbr, text } or nil.
local function zone_at(z, t)
  local argv = { "env", "TZ=" .. z[2], "date" }
  if t then argv[#argv + 1] = "-d"; argv[#argv + 1] = "@" .. t end
  argv[#argv + 1] = "+%z %Z"
  local r = rex.exec(argv)
  local sign, hh, mm, abbr = (r.stdout or ""):match("([+-])(%d%d)(%d%d) (%S+)")
  if not sign then return nil end
  local secs = tonumber(hh) * 3600 + tonumber(mm) * 60
  if abbr:match("^[+-]") then abbr = z[3] or "" end
  return { secs = sign == "-" and -secs or secs, abbr = abbr, text = sign .. hh .. ":" .. mm }
end

-- Runs in a timer callback, never in draw: rex.exec waits for the command.
-- For each zone: its offset now, and its daylight and standard abbreviations,
-- from mid-January and mid-July of this year (whichever has the larger offset
-- is daylight time). A zone without daylight saving has only one.
local function refresh_offsets(self)
  local offsets = {}
  local year = os.date("!*t").year
  local jan = os.time { year = year, month = 1, day = 15, hour = 12 }
  local jul = os.time { year = year, month = 7, day = 15, hour = 12 }
  for i, z in ipairs(ZONES) do
    local o = zone_at(z)
    if o then
      local a, b = zone_at(z, jan), zone_at(z, jul)
      if a and b and a.secs ~= b.secs then
        if a.secs > b.secs then a, b = b, a end -- a: standard, b: daylight
        o.names = { b.abbr, a.abbr }
      else
        o.names = { o.abbr }
      end
      offsets[i] = o
    end
  end
  -- West to east; zones with the same offset keep their order in ZONES.
  local order = {}
  for i in ipairs(ZONES) do order[#order + 1] = i end
  table.sort(order, function(a, b)
    local oa, ob = offsets[a] and offsets[a].secs or math.huge, offsets[b] and offsets[b].secs or math.huge
    if oa ~= ob then return oa < ob end
    return a < b
  end)
  self.state.offsets = offsets
  self.state.order = order
end

local CAL_WIDTH = 20 -- "Mo Tu We Th Fr Sa Su"
local CAL_GAP = 3

-- Draws one month at x, y. today is the day to highlight, or nil.
-- Returns the row after its last week.
local function draw_calendar(frame, x, y, year, month, today)
  local t = { year = year, month = month, day = today }
  local title = MONTHS[t.month] .. " " .. t.year
  frame:print(x + math.floor((20 - #title) / 2), y, style.title(title))
  frame:print(x, y + 1, style.dim("Mo Tu We Th Fr Sa Su"))
  local col = weekday(t.year, t.month, 1)
  local row = y + 2
  local last_row = row
  for d = 1, days_in(t.year, t.month) do
    last_row = row
    local s = string.format("%2d", d)
    local cx = x + (col - 1) * 3
    if d == t.day then frame:print(cx, row, style.today(s))
    elseif col >= 6 then frame:print(cx, row, style.dim(s))
    else frame:print(cx, row, s) end
    col = col + 1
    if col > 7 then col, row = 1, row + 1 end
  end
  return last_row + 1
end

-- Draws the strip from row y. Returns the row after it.
local function draw_strip(frame, y, offsets, order, now)
  local label_w = 5
  local n = math.min(24, math.floor((frame.width - label_w - 1) / CELL_W))
  local home = offsets[1] -- the first zone in ZONES
  if n < 4 or not home or not order[1] then return y end
  -- Instant of the first column: midnight in the home zone, so its row runs
  -- 12am to 11pm, or, when fewer than 24 hours fit, a few hours before now.
  local start
  if n == 24 then
    start = now - ((now + home.secs) % 86400)
  else
    start = now - (now % 3600) - math.floor(n / 3) * 3600
  end
  local now_col = math.floor((now - start) / 3600) -- 0-based
  local x0 = 2 + label_w

  -- Names the days of a row on line ly: its first day, then each day that
  -- starts within the strip, over that midnight.
  local function day_line(ly, o)
    for k = 0, n - 1 do
      local lt = os.date("!*t", start + k * 3600 + o.secs)
      if lt.hour == 0 or (k == 0 and lt.hour ~= 23) then
        frame:print(x0 + k * CELL_W, ly, style.dim(DAYS[lt.wday]:upper()))
      end
    end
  end

  local first = true
  for _, i in ipairs(order) do
    local o = offsets[i]
    if o then
      -- The weekday line goes above the top row only.
      local label_y = first and 1 or 0
      if y + label_y + 1 > frame.height then break end
      frame:print(2, y + label_y, style.zone(ZONES[i][1]))
      -- Its UTC offset under it: "-06", or "+0530" for a part-hour offset.
      local short = o.text:gsub(":00$", ""):gsub(":", "")
      frame:print(2, y + label_y + 1, style.dim(short))
      for k = 0, n - 1 do
        local lt = os.date("!*t", start + k * 3600 + o.secs)
        local x = x0 + k * CELL_W
        local h = lt.hour
        local top, bottom, kind
        if h == 0 then
          top, bottom, kind = MONTHS[lt.month]:sub(1, 3):upper(), string.format("%2d ", lt.day), "midnight"
        else
          local h12 = h % 12 == 0 and 12 or h % 12
          top, bottom, kind = string.format("%2d ", h12), h < 12 and "am " or "pm ", hour_kind(h)
        end
        local ck = (k == now_col) and "now" or kind
        frame:print(x, y + label_y, cell[ck](top))
        frame:print(x, y + label_y + 1, cell[ck](bottom))
        if h == 23 then -- a dark line on the right edge: the day ends here
          frame:print(x + CELL_W - 1, y + label_y, day_end[ck](DAY_END_GLYPH))
          frame:print(x + CELL_W - 1, y + label_y + 1, day_end[ck](DAY_END_GLYPH))
        end
      end
      if first then day_line(y, o) end
      y = y + label_y + 2
      first = false
    end
  end
  return y
end

rex.block_type {
  name = "com.harrisonrodgers.clock.world",
  title = "World clock",
  description = "This month's calendar and the time in Sydney, Chicago, UTC, London, Singapore and New York.",

  create = function(self)
    refresh_offsets(self)
    self:every(OFFSET_REFRESH_SECONDS, function() refresh_offsets(self) end)
    self:every(1, function() self.state.tick = os.time() end) -- redraw each second
  end,

  draw = function(self, frame)
    local offsets = self.state.offsets or {}
    local now = os.time()
    local home = offsets[1] and os.date("!*t", now + offsets[1].secs) or os.date("!*t", now)

    -- Last month, this month (with today), next month: as many as fit.
    local months = {
      { home.year, home.month - 1 },
      { home.year, home.month, home.day },
      { home.year, home.month + 1 },
    }
    for _, m in ipairs(months) do
      if m[2] < 1 then m[1], m[2] = m[1] - 1, 12 end
      if m[2] > 12 then m[1], m[2] = m[1] + 1, 1 end
    end
    local fits = math.floor((frame.width - 1 + CAL_GAP) / (CAL_WIDTH + CAL_GAP))
    if fits < 3 then table.remove(months, 1) end -- drop last month first
    if fits < 2 then table.remove(months, 2) end -- then next month
    local y = draw_strip(frame, 1, offsets, self.state.order or {}, now) + 1
    local cal_y = y
    for k, m in ipairs(months) do
      y = math.max(y, draw_calendar(frame, 2 + (k - 1) * (CAL_WIDTH + CAL_GAP), cal_y, m[1], m[2], m[3]))
    end
    y = y + 1
    local name_w = 0
    for _, z in ipairs(ZONES) do name_w = math.max(name_w, #z[1]) end
    for _, i in ipairs(self.state.order or {}) do
      local z = ZONES[i]
      if y > frame.height then break end
      local o = offsets[i]
      local x = frame:print(2, y, style.zone(string.format("%-" .. name_w .. "s  ", z[1])))
      if not o then
        frame:print(x, y, style.dim("(unknown zone " .. z[2] .. ")"))
      else
        local lt = os.date("!*t", now + o.secs)
        -- Shaded like the strip's cell for this hour.
        x = frame:print(x, y, string.format("%s %02d %s ", DAYS[lt.wday], lt.day, MONTHS[lt.month]:sub(1, 3)))
        x = frame:print(x, y, cell[hour_kind(lt.hour)](os.date("! %H:%M:%S ", now + o.secs)))
        -- "AEDT/AEST": the one in effect in the normal colour, the other light.
        x = x + 2
        local names_w = 0
        for _, n in ipairs(o.names) do names_w = names_w + #n + 1 end
        for k, n in ipairs(o.names) do
          if k > 1 then x = frame:print(x, y, style.dim("/")) end
          x = frame:print(x, y, n == o.abbr and n or style.dim(n))
        end
        frame:print(x + math.max(1, 10 - names_w + 1), y, style.dim(o.text))
      end
      y = y + 1
    end
  end,
}
