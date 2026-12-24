-- Clock: two blocks that share a list of time zones.
--
-- clock.world: a time zone strip (one row of hours per zone, lined up so each
-- column is the same moment, with the current hour highlighted), then last,
-- this and next month's calendars side by side.
-- The strip runs from midnight to 11pm in the first zone in ZONES.
--
--   h/l or left/right  shift the strip an hour earlier/later    r  reset it
--   H/L                a day earlier/later
--   n/N                next/previous clock change (daylight saving)
--   tab                hide/show the calendars
--
-- The calendars follow the first zone in ZONES. When the strip is shifted, they
-- show the months around the day it was moved to, the "viewed" day.
--
-- clock.epoch: a Unix time and what it is in each zone, by UTC offset, west to
-- east. It counts up with the current time until you type or paste another.
--
--   0-9 and -  type over it    backspace, arrows  edit it    r  back to now
--   y          yank (copy) it
--
-- The first 10 digits are seconds and any after them are a fraction, however
-- many there are: 1797943152123 is 1797943152.123.

-- { short name, tz database name, abbreviation to use when tzdata has none }
local ZONES = {
  { "SYD", "Australia/Sydney" },
  { "CHI", "America/Chicago" },
  { "UTC", "UTC" },
  { "LON", "Europe/London" },
  { "SGP", "Asia/Singapore", "SGT" }, -- tzdata gives only "+08"
  { "NYC", "America/New_York" },
}
local YEARS_AHEAD = 5 -- how many years after this one to look up clock changes for
local ZONE_CHECK_SECONDS = 60 -- how often to check for a new year, or retry a failed lookup

local style = {
  title = rex.tui.style { bold = true },
  dim   = rex.tui.style { fg = "#808080" },
  today = rex.tui.style { fg = "#1a1b26", bg = "#e0af68", bold = true },
  viewed = rex.tui.style { fg = "#1a1b26", bg = "#7aa2f7", bold = true },
  zone  = rex.tui.style { fg = "#7aa2f7" },
  error = rex.tui.style { fg = "#f7768e" },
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
-- Clock changes: an hour that repeats is red the second time, and a red line
-- marks where one was skipped. The line is on the right edge of the hour before,
-- like the end of a day, or, where that shows a date, on the left of the next.
local CHANGE = "#e5484d"
local SKIPPED_GLYPH = "▎" -- as wide as the gap DAY_END_GLYPH leaves
local change_day = rex.tui.style { fg = CHANGE, bold = true } -- in the calendars
local repeated = rex.tui.style { bg = CHANGE, fg = "#ffffff", bold = true }
local cell, day_end, skipped_after, skipped_before = {}, {}, {}, {}
for kind, bg in pairs(CELL_BG) do
  cell[kind] = rex.tui.style { bg = bg, fg = CELL_FG[kind] or "#ffffff", bold = true }
  day_end[kind] = rex.tui.style { bg = DAY_LINE, fg = bg }
  skipped_after[kind] = rex.tui.style { bg = CHANGE, fg = bg }
  skipped_before[kind] = rex.tui.style { fg = CHANGE, bg = bg }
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

-- Asks date(1) for a zone's offset and abbreviation at each of a list of times.
-- Returns a list of { t, secs, abbr, text }, or nil if it fails.
local function zone_at(z, times)
  local lines = {}
  for i, t in ipairs(times) do lines[i] = "@" .. string.format("%d", t) end
  local r = rex.exec({ "env", "TZ=" .. z[2], "date", "-f", "-", "+%s %z %Z" },
    { stdin = table.concat(lines, "\n") .. "\n", timeout = 5 })
  if not r or r.code ~= 0 then return nil end
  local out = {}
  for t, sign, hh, mm, abbr in r.stdout:gmatch("(-?%d+) ([+-])(%d%d)(%d%d) (%S+)") do
    local secs = tonumber(hh) * 3600 + tonumber(mm) * 60
    if abbr:match("^[+-]") then abbr = z[3] or "" end
    out[#out + 1] = { t = tonumber(t), secs = sign == "-" and -secs or secs, abbr = abbr, text = sign .. hh .. ":" .. mm }
  end
  return #out == #times and out or nil
end

-- A zone's offsets from the start of last year to the end of the year
-- YEARS_AHEAD from now: a list of { t, secs, abbr, text }, each in effect from t
-- until the next one's t. Finds the days when the offset changes, then the
-- quarter hour. nil on failure.
local function zone_periods(z, year)
  local first = os.time { year = year - 1, month = 1, day = 1, hour = 0 }
  local last = os.time { year = year + YEARS_AHEAD + 1, month = 1, day = 1, hour = 0 }
  local days = {}
  for t = first, last, 86400 do days[#days + 1] = t end
  local daily = zone_at(z, days)
  if not daily then return nil end
  local quarters = {}
  for i = 2, #daily do
    if daily[i].secs ~= daily[i - 1].secs then
      for q = 1, 96 do quarters[#quarters + 1] = daily[i - 1].t + q * 900 end
    end
  end
  local periods = { daily[1] }
  if #quarters == 0 then return periods end
  local fine = zone_at(z, quarters)
  if not fine then return nil end
  for _, o in ipairs(fine) do
    if o.secs ~= periods[#periods].secs then periods[#periods + 1] = o end
  end
  return periods
end

-- The period in effect at time t, and the one before it.
local function period_at(periods, t)
  for i = #periods, 2, -1 do
    if t >= periods[i].t then return periods[i], periods[i - 1] end
  end
  return periods[1]
end

-- Runs in a timer callback, never in draw: rex.exec waits for the command.
-- Looks up each zone's offsets once a year, and again if that failed.
local function refresh_zones(self)
  local year = os.date("!*t", os.time()).year
  if self.cache.zones_year ~= year then
    self.cache.zones, self.cache.zones_year = {}, year
  end
  for i, z in ipairs(ZONES) do
    self.cache.zones[i] = self.cache.zones[i] or zone_periods(z, year)
  end
end

-- The indexes of ZONES from west to east. Zones with the same offset keep their
-- order in ZONES, and those with no offset go last.
local function west_to_east(offsets)
  local order = {}
  for i in ipairs(ZONES) do order[i] = i end
  table.sort(order, function(a, b)
    local oa, ob = offsets[a] and offsets[a].secs or math.huge, offsets[b] and offsets[b].secs or math.huge
    if oa ~= ob then return oa < ob end
    return a < b
  end)
  return order
end

-- Each zone's offset now, with names: its daylight and standard abbreviations
-- (just one if it has no daylight saving). Also returns the zones' order.
local function offsets_now(zones, now)
  local offsets = {}
  for i in ipairs(ZONES) do
    if zones[i] then
      local o = period_at(zones[i], now)
      -- The other name is from the period after or before this one.
      local other
      for k, p in ipairs(zones[i]) do
        if p == o then other = zones[i][k + 1] or zones[i][k - 1] end
      end
      local names = { o.abbr }
      if other and other.secs > o.secs then names = { other.abbr, o.abbr }
      elseif other then names = { o.abbr, other.abbr } end
      offsets[i] = { secs = o.secs, abbr = o.abbr, text = o.text, names = names }
    end
  end
  return offsets, west_to_east(offsets)
end

local CAL_WIDTH = 20 -- "Mo Tu We Th Fr Sa Su"
local CAL_GAP = 3

-- A calendar day's key in the marks passed to draw_calendar.
local function day_key(year, month, day) return year * 10000 + month * 100 + day end

-- Draws one month at x, y. marks holds styles for special days, by day_key.
local function draw_calendar(frame, x, y, year, month, marks)
  local t = { year = year, month = month }
  local title = MONTHS[t.month] .. " " .. t.year
  frame:print(x + math.floor((20 - #title) / 2), y, style.title(title))
  frame:print(x, y + 1, style.dim("Mo Tu We Th Fr Sa Su"))
  local col = weekday(t.year, t.month, 1)
  local row = y + 2
  for d = 1, days_in(t.year, t.month) do
    local s = string.format("%2d", d)
    local cx = x + (col - 1) * 3
    local mark = marks[day_key(year, month, d)]
    if mark then frame:print(cx, row, mark(s))
    elseif col >= 6 then frame:print(cx, row, style.dim(s))
    else frame:print(cx, row, s) end
    col = col + 1
    if col > 7 then col, row = 1, row + 1 end
  end
end

-- The zone names' column, left of the hours: "CHI" or "-06", and a space. A zone with
-- a part-hour offset, like "+0530", would need 6.
local STRIP_LABEL_W = 4

-- Draws the strip from row y, starting at the time view_start, or around now if
-- that's nil. Returns the row after it, the time it starts at when view_start is
-- nil, and its number of columns.
local function draw_strip(frame, y, zones, offsets, order, now, view_start)
  local label_w = STRIP_LABEL_W
  local n = math.min(24, math.floor((frame.width - label_w) / CELL_W))
  local home = offsets[1] -- the first zone in ZONES
  if n < 4 or not home or not order[1] then return y end
  -- Instant of the first column: midnight in the home zone, so its row runs
  -- 12am to 11pm, or, when fewer than 24 hours fit, a few hours before now.
  local start
  if n == 24 then
    local midnight = now + home.secs - ((now + home.secs) % 86400) -- in local time
    start = midnight - home.secs
    start = midnight - period_at(zones[1], start).secs -- if the clocks changed since
  else
    start = now - (now % 3600) - math.floor(n / 3) * 3600
  end
  local base = start
  start = view_start or base
  local now_col = math.floor((now - start) / 3600) -- 0-based; may be off the strip
  local x0 = 1 + label_w

  -- Names the days of a row on line ly: its first day, then each day that
  -- starts within the strip, over that midnight. "TUE 2026-12-22", or less of
  -- it where the next day's name or the end of the strip is too close.
  local function day_line(ly, periods)
    local days = {}
    for k = 0, n - 1 do
      local t = start + k * 3600
      local lt = os.date("!*t", t + period_at(periods, t).secs)
      if lt.hour == 0 or (k == 0 and lt.hour ~= 23) then days[#days + 1] = { k = k, lt = lt } end
    end
    for i, d in ipairs(days) do
      local room = days[i + 1] and (days[i + 1].k - d.k) * CELL_W - 1 or (n - d.k) * CELL_W
      local name, lt = DAYS[d.lt.wday]:upper(), d.lt
      local text = string.format("%s %d-%02d-%02d", name, lt.year, lt.month, lt.day)
      if #text > room then text = string.format("%s %02d-%02d", name, lt.month, lt.day) end
      if #text > room then text = name:sub(1, room) end
      frame:print(x0 + d.k * CELL_W, ly, style.dim(text))
    end
  end

  local first = true
  for _, i in ipairs(order) do
    local o = offsets[i]
    if o then
      -- The weekday line goes above the top row only.
      local label_y = first and 1 or 0
      if y + label_y + 1 > frame.height then break end
      frame:print(1, y + label_y, style.zone(ZONES[i][1]))
      -- Its UTC offset under it: "-06", or "+0530" for a part-hour offset. It's
      -- the one in effect now or, when shifted, in the middle of the strip.
      local shown = view_start and period_at(zones[i], start + math.floor(n / 2) * 3600) or o
      local short = shown.text:gsub(":00$", ""):gsub(":", "")
      frame:print(1, y + label_y + 1, style.dim(short))
      local last_ck, last_h -- of the cell before
      for k = 0, n - 1 do
        local t = start + k * 3600
        local p, before = period_at(zones[i], t)
        local lt = os.date("!*t", t + p.secs)
        local x = x0 + k * CELL_W
        -- Seconds the clocks moved at the start of this cell: forward if positive.
        local change = before and t - p.t < 3600 and p.secs - before.secs or 0
        local h = lt.hour
        local top, bottom, kind
        if h == 0 then
          top, bottom, kind = MONTHS[lt.month]:sub(1, 3):upper(), string.format("%2d ", lt.day), "midnight"
        else
          local h12 = h % 12 == 0 and 12 or h % 12
          top, bottom, kind = string.format("%2d ", h12), h < 12 and "am " or "pm ", hour_kind(h)
        end
        local ck = (k == now_col) and "now" or kind
        -- A repeated hour that is also the current one keeps its lower half's colour.
        frame:print(x, y + label_y, (change < 0 and repeated or cell[ck])(top))
        frame:print(x, y + label_y + 1, (change < 0 and k ~= now_col and repeated or cell[ck])(bottom))
        if change > 0 and last_ck and last_h ~= 0 then
          frame:print(x - 1, y + label_y, skipped_after[last_ck](DAY_END_GLYPH))
          frame:print(x - 1, y + label_y + 1, skipped_after[last_ck](DAY_END_GLYPH))
        elseif change > 0 then
          -- The line replaces the space before the hour, and "am " moves over for it.
          frame:print(x, y + label_y, skipped_before[ck](SKIPPED_GLYPH))
          frame:print(x, y + label_y + 1, skipped_before[ck](SKIPPED_GLYPH))
          frame:print(x + 1, y + label_y + 1, cell[ck](bottom:sub(1, 2)))
        end
        last_ck, last_h = ck, h
        if h == 23 then -- a dark line on the right edge: the day ends here
          frame:print(x + CELL_W - 1, y + label_y, day_end[ck](DAY_END_GLYPH))
          frame:print(x + CELL_W - 1, y + label_y + 1, day_end[ck](DAY_END_GLYPH))
        end
      end
      if first then day_line(y, zones[i]) end
      y = y + label_y + 2
      first = false
    end
  end
  return y, base, n
end

-- Lists the time at, a Unix time, in each zone from row y. fraction holds the
-- digits after the second, if any.
local function draw_times(frame, y, offsets, order, at, fraction)
  -- Cut a long one short to leave room for the columns around it.
  fraction = fraction and fraction ~= "" and "." .. fraction or ""
  local room = math.max(4, frame.width - 50)
  if #fraction > room then fraction = fraction:sub(1, room - 1) .. "…" end
  local name_w = 0
  for _, z in ipairs(ZONES) do name_w = math.max(name_w, #z[1]) end
  for _, i in ipairs(order) do
    if y > frame.height then break end
    local z, o = ZONES[i], offsets[i]
    local x = frame:print(1, y, style.zone(string.format("%-" .. name_w .. "s  ", z[1])))
    if not o then
      frame:print(x, y, style.dim("(unknown zone " .. z[2] .. ")"))
    else
      local lt = os.date("!*t", at + o.secs)
      x = frame:print(x, y, string.format("%s %04d-%02d-%02d ", DAYS[lt.wday], lt.year, lt.month, lt.day))
      -- Shaded like the strip's cell for this hour. Single spaces around
      -- it, so "2026-12-22 23:51:08 AEDT" can be selected and copied.
      x = frame:print(x, y, cell[hour_kind(lt.hour)](os.date("!%H:%M:%S", at + o.secs) .. fraction)) + 1
      -- "AEDT/AEST": the one in effect in the normal colour, the other light.
      local names, names_w = o.names or { o.abbr }, 0
      for _, n in ipairs(names) do names_w = names_w + #n + 1 end
      for k, n in ipairs(names) do
        if k > 1 then x = frame:print(x, y, style.dim("/")) end
        x = frame:print(x, y, n == o.abbr and n or style.dim(n))
      end
      frame:print(x + math.max(1, 10 - names_w + 1), y, o.text)
    end
    y = y + 1
  end
end

-- self.cache.view is nil when the strip is around now. Otherwise it holds two
-- times: start, of the strip's first column, and day, on the day to show in the
-- calendars. They're absolute, so the view stays put as time passes.

-- Moves the strip and the viewed day, which starts from noon today.
local function shift_strip(self, hours)
  local base = self.cache.strip_base
  if not base then return end -- no strip: the pane is too narrow, or the lookup failed
  local view = self.cache.view
  if not view then
    local now = os.time()
    local secs = period_at(self.cache.zones[1], now).secs
    view = { start = base, day = now - (now + secs) % 86400 + 43200 }
  end
  view = { start = view.start + hours * 3600, day = view.day + hours * 3600 }
  self.cache.view = view.start ~= base and view or nil
end

-- Centres the strip on the next (1) or previous (-1) clock change in any zone.
-- Changes within a few hours of the centre count as the one already shown, so
-- Chicago's an hour after New York's isn't a separate stop.
local SAME_CHANGE = 6 * 3600
local function jump_to_change(direction)
  return function(self)
    local base, n = self.cache.strip_base, self.cache.strip_columns
    if not base then return end
    local half = math.floor(n / 2) * 3600
    local centre = (self.cache.view and self.cache.view.start or base) + half
    local best
    for _, periods in pairs(self.cache.zones or {}) do
      for k = 2, #periods do
        local away = (periods[k].t - centre) * direction
        if away > SAME_CHANGE and (not best or away < (best - centre) * direction) then best = periods[k].t end
      end
    end
    if best then self.cache.view = { start = best - (best - base) % 3600 - half, day = best } end
  end
end

-- "+3h", or "+82d" from two days on.
local function shift_text(hours)
  if math.abs(hours) < 48 then return string.format("%+dh", hours) end
  return string.format("%+dd", hours / 24)
end

rex.block_type {
  name = "com.harrisonrodgers.clock.world",
  title = "World clock",
  description = "Three months' calendars and the hours of the day in Sydney, Chicago, UTC, London, Singapore and New York.",

  create = function(self)
    refresh_zones(self)
    self:every(ZONE_CHECK_SECONDS, function() refresh_zones(self) end)
    self:every(1, function() self:redraw() end)
  end,

  -- repeats: also run while the key is held. The two block types share their methods' names
  -- in rex.bind, so no name is in both.
  methods = {
    shift_strip = {
      title = "Shift Hours", description = "Move the strip this many whole hours later, or earlier if negative.",
      args = { hours = "number" }, repeats = true,
      keys = {
        { key = "h", args = { hours = -1 }, title = "An Hour Earlier" },
        { key = "left", args = { hours = -1 }, title = "An Hour Earlier" },
        { key = "l", args = { hours = 1 }, title = "An Hour Later" },
        { key = "right", args = { hours = 1 }, title = "An Hour Later" },
        { key = "H", args = { hours = -24 }, title = "A Day Earlier" },
        { key = "L", args = { hours = 24 }, title = "A Day Later" },
      },
      run = function(self, args)
        -- Asks if run without a number, such as by a key bound without one.
        local hours = args.hours or tonumber((self:input { title = "Shift by how many hours?" }))
        if hours then shift_strip(self, math.floor(hours)) end
      end,
    },
    next_change = {
      title = "Next Clock Change", description = "Centre the strip on the next clock change in any zone.",
      keys = "n", repeats = true, run = jump_to_change(1),
    },
    previous_change = {
      title = "Previous Clock Change", description = "Centre the strip on the previous clock change in any zone.",
      keys = "N", repeats = true, run = jump_to_change(-1),
    },
    toggle_calendars = {
      title = "Toggle Calendars", description = "Hide or show the calendars.",
      keys = "tab", run = function(self) self.state.calendars_hidden = not self.state.calendars_hidden end,
    },
    reset_strip = {
      title = "Reset Strip", description = "Move the strip back to now.",
      keys = "r", run = function(self) self.cache.view = nil end,
    },
  },

  draw = function(self, full_frame)
    local view = self.cache.view
    local frame, footer = full_frame:cut_bottom(1)
    local now = os.time()
    local zones = self.cache.zones or {}
    local offsets, order = offsets_now(zones, now)
    local home = offsets[1] and os.date("!*t", now + offsets[1].secs) or os.date("!*t", now)

    local y, base, columns = draw_strip(frame, 1, zones, offsets, order, now, view and view.start)
    self.cache.strip_base, self.cache.strip_columns = base, columns -- for jump_to_change
    y = y + 1
    footer:hints {
      { key = "h/l", label = "hours" },
      { key = "H/L", label = "days" },
      { key = "n/N", label = "dst" },
      { key = "tab", label = "toggle cal" },
      { key = "r", label = view and base and "reset (" .. shift_text((view.start - base) / 3600) .. ")" or "reset" },
    }

    if self.state.calendars_hidden then return end

    -- Days to mark in the calendars, the later ones here winning.
    local marks = {}
    for _, periods in pairs(zones) do
      for k = 2, #periods do
        local c = os.date("!*t", periods[k].t + periods[k].secs)
        marks[day_key(c.year, c.month, c.day)] = change_day
      end
    end
    local viewed = home
    if view and zones[1] then
      viewed = os.date("!*t", view.day + period_at(zones[1], view.day).secs)
      local key = day_key(viewed.year, viewed.month, viewed.day)
      marks[key] = marks[key] and repeated or style.viewed -- a clock change day stays red
    end
    marks[day_key(home.year, home.month, home.day)] = style.today

    -- The month before the viewed one, that one, and the one after: as many as fit.
    local months = {
      { viewed.year, viewed.month - 1 },
      { viewed.year, viewed.month },
      { viewed.year, viewed.month + 1 },
    }
    for _, m in ipairs(months) do
      if m[2] < 1 then m[1], m[2] = m[1] - 1, 12 end
      if m[2] > 12 then m[1], m[2] = m[1] + 1, 1 end
    end
    local fits = math.floor((frame.width + CAL_GAP) / (CAL_WIDTH + CAL_GAP))
    if fits < 3 then table.remove(months, 1) end -- drop last month first
    if fits < 2 then table.remove(months, 2) end -- then next month
    -- Centred under the strip, zone names included, or as near as fits.
    local width = #months * (CAL_WIDTH + CAL_GAP) - CAL_GAP
    local x = 1
    if columns then
      x = 1 + math.floor((STRIP_LABEL_W + columns * CELL_W - width) / 2)
      x = math.max(1, math.min(x, frame.width - width + 1))
    end
    for k, m in ipairs(months) do
      draw_calendar(frame, x + (k - 1) * (CAL_WIDTH + CAL_GAP), y, m[1], m[2], marks)
    end
  end,
}

local SECONDS_DIGITS = 10 -- enough for any time from 1653 to 2286
local FRACTION_NAMES = { [0] = "seconds", [3] = "milliseconds", [6] = "microseconds", [9] = "nanoseconds" }

-- Reads typed text. Returns the time in whole seconds, the digits of its
-- fraction ("" if none) and a name for its precision, or nil if it has no digits.
-- The fraction stays text, because a number can't hold this many digits.
local function parse_epoch(text)
  local minus, digits = text:match("^(-?)0*(%d+)$")
  if not digits then return nil end
  local secs, fraction = tonumber(digits:sub(1, SECONDS_DIGITS)), digits:sub(SECONDS_DIGITS + 1)
  local name = FRACTION_NAMES[#fraction] or (#fraction == 1 and "1 decimal place" or #fraction .. " decimal places")
  if minus == "-" then
    secs = -secs
    -- Fractions count forward from a second: -1.25 is .75 after -2.
    local head, last, zeros = fraction:match("^(%d-)([1-9])(0*)$")
    if last then
      secs = secs - 1
      fraction = head:gsub("%d", function(d) return tostring(9 - tonumber(d)) end) .. (10 - tonumber(last)) .. zeros
    end
  end
  return secs, fraction, name
end

-- Sets the typed text, or nil to go back to the current time. Runs in a key,
-- paste or create callback, never in draw: it may run date(1).
local function set_typed(self, text)
  self.state.typed, self.cache.notice, self.cache.flash = text, nil, nil
  local at, fraction, precision = parse_epoch(text or "")
  if not at then
    self.cache.shown = nil
    return
  end
  -- More digits of the fraction don't change the offsets.
  local shown = self.cache.shown
  if shown and shown.at == at then
    self.cache.shown = { at = at, fraction = fraction, precision = precision, offsets = shown.offsets }
    return
  end
  -- zone_periods doesn't reach every year, so look this time up by itself.
  local offsets = {}
  for i, z in ipairs(ZONES) do
    local o = zone_at(z, { at })
    if o then offsets[i] = o[1] end
  end
  -- Set in one go, because draw can run during the lookups, and only if the text
  -- hasn't changed meanwhile.
  if self.state.typed == text then self.cache.shown = { at = at, fraction = fraction, precision = precision, offsets = offsets } end
end

-- Shows a message beside the box for a moment.
local function flash(self, text)
  self.cache.flash = text
  self:after(2, function()
    if self.cache.flash == text then self.cache.flash = nil end
    self:redraw()
  end)
end

local function yank(self)
  local text = self.state.typed or tostring(os.time())
  if not text:match("%d") then return flash(self, "Nothing to copy") end
  self:copy(text)
  flash(self, "Copied " .. (#text > 24 and #text .. " digits" or text))
end

local function epoch_key(self, ev)
  local field = self.cache.field
  local live = not self.state.typed
  if ev.text and not ev.text:match("^[%d-]$") then return end
  -- Typing replaces the current time. Any other key edits it.
  if live then field.text = ev.text and "" or tostring(os.time()) end
  local before = field.text
  if not field:key(ev) then return end
  if not field.text:match("^-?%d*$") then
    field.text = before
    if live then return end
  end
  if field.text ~= before or live then set_typed(self, field.text) end
end

rex.block_type {
  name = "com.harrisonrodgers.clock.epoch",
  title = "Epoch clock",
  description = "The Unix time, or one you type or paste, in Sydney, Chicago, UTC, London, Singapore and New York.",

  create = function(self)
    self.cache.field = rex.tui.field { text = self.state.typed or "" }
    refresh_zones(self)
    set_typed(self, self.state.typed)
    self:every(ZONE_CHECK_SECONDS, function() refresh_zones(self) end)
    self:every(1, function() self:redraw() end)
  end,

  methods = {
    reset_time = {
      title = "Back to Now", description = "Show the current time instead of a typed one.",
      keys = "r", run = function(self) set_typed(self, nil) end,
    },
    copy_time = {
      title = "Copy Unix Time", description = "Copy the Unix time to the clipboard.",
      keys = "y", run = yank,
    },
  },
  key = epoch_key,
  on = {
    paste = function(self, ev)
      -- Replaces what's there. Allows spaces around it, and 1,700,000,000 or 1_700_000_000.
      local text = (ev.text or ""):gsub("[%s,_]", "")
      if text:match("^-?%d+$") then
        self.cache.field.text = text
        set_typed(self, text)
      else
        self.cache.notice = "Can't paste that: not a whole number"
      end
    end,
  },

  draw = function(self, full_frame)
    local frame, footer = full_frame:cut_bottom(1)
    local typed = self.state.typed
    footer:hints {
      { key = "0-9", label = "type or paste a time" },
      { key = "y", label = "yank" },
      { key = "r", label = typed and "back to now" or "reset" },
    }

    local now, shown = os.time(), self.cache.shown
    -- The box grows with the number, leaving room for the text after it.
    local label_w, field_w = 7, math.max(22, math.min(#(typed or "") + 2, full_frame.width - 40))
    frame:print(1, 1, style.title("Epoch"))
    frame:print(label_w, 1, style.dim("["))
    frame:print(label_w + field_w + 1, 1, style.dim("]"))
    if typed then
      local line = frame:cut_top(1)
      local _, right = line:cut_left(label_w)
      local box = right:cut_left(field_w)
      box:field(self.cache.field)
    else
      frame:print(label_w + 1, 1, tostring(now))
    end
    local status = self.cache.notice or self.cache.flash or (typed and (shown and shown.precision or "type a whole number") or "now")
    frame:print(label_w + field_w + 3, 1, (self.cache.notice and style.error or style.dim)(status))

    local at = now
    local offsets, order
    if typed then
      if not shown then return end
      at, offsets = shown.at, shown.offsets
      order = west_to_east(offsets)
    else
      offsets, order = offsets_now(self.cache.zones or {}, now)
    end
    draw_times(frame, 3, offsets, order, at, typed and shown.fraction)
  end,
}
