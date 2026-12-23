-- Agents: an overview of the coding agents (Claude Code and others) running in
-- this Rex server's terminals, from the status they report (OSC 7501). This
-- session's agents come first.
--
--   j/k or up/down  move    o or enter  show the agent's pane    r  refresh now
--
-- A "done" row is filled with colour until you have been in the agent's pane. After
-- that it's "seen", this plugin's own state, which still reads "done" but isn't filled.
-- Rex tells plugins which pane has the focus, but not whether you're at the screen.
--
-- A block's own callbacks (create, keys, on) can only reach the block's session.
-- The plugin's rex.on handlers and rex.after/rex.every timers can reach them all
-- (needs Rex 1.1.0-preview.3), so everything that calls the Rex API runs in those.

-- Status changes and closed panes arrive as events. This catches the rest, such as
-- new titles and moved tabs, and updates the ages.
local REFRESH_SECONDS = 10

local style = {
  title = rex.tui.style { bold = true },
  dim   = rex.tui.style { fg = "#808080" },
  error = rex.tui.style { fg = "#f7768e", bold = true },
}

local STATE_COLORS = {
  working = "#7aa2f7", -- blue
  done    = "#9ece6a", -- green
  seen    = "#9ece6a", -- the same green, but see QUIET
  blocked = "#e0af68", -- yellow
  error   = "#f7768e", -- red
  idle    = "#a0a0a0", -- grey
}
-- These have nothing for you to do, so only the state's name is coloured, not the row.
local QUIET = { working = true, seen = true, idle = true }
local state_style, row_style = {}, {} -- the name in the colour, and dark text on it
for state, color in pairs(STATE_COLORS) do
  state_style[state] = rex.tui.style { fg = color }
  row_style[state] = rex.tui.style { fg = "#1a1b26", bg = color, bold = true }
end
local MARKER = "▶" -- beside the selected row
local INDENT = 2 -- the marker's column and a space

-- "2026-12-21T11:25:05.56Z" -> seconds ago, or nil.
local function age(updated_at)
  if not updated_at then return nil end
  local t = rex.time.parse(updated_at)
  if not t then return nil end
  local s = math.max(0, math.floor(rex.time.now() - t))
  if s < 60 then return s .. "s" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  return math.floor(s / 3600) .. "h"
end

local open_blocks = {} -- this plugin's blocks, as keys
local latest -- the last finished collect()

-- Adds one session's agents to found.agents, by tab, and where each of its blocks
-- is to found.places. Returns false if the session can't be read.
local function collect_session(session_id, found)
  local view = rex.session.view({ session_id = session_id })
  local listed = rex.session.list_blocks({ session_id = session_id })
  if not view or not listed then return false end
  for _, w in ipairs(view.windows or {}) do
    if w.window_id == view.active_window_id then found.focus[session_id] = w.focused_block_id end
  end
  local window_index = {}
  for i, w in ipairs(view.windows or {}) do window_index[w.window_id] = i end
  local agents = {}
  for _, b in ipairs(listed.blocks or {}) do
    found.places[b.block_id] = { session_id = session_id, window_id = b.window_id }
    if b.creator_name == "com.superlogical.terminal" then
      local h = rex.block(b.block_id)
      local status = h and h:call("program_status", {})
      local records = status and status.records or {}
      local title = #records > 0 and (h:call("title", {}) or {}).title or ""
      for _, rec in ipairs(records) do
        agents[#agents + 1] = {
          block_id = b.block_id,
          session_id = session_id,
          session = view.label or "",
          window = window_index[b.window_id],
          window_id = b.window_id,
          state = STATE_COLORS[rec.state] and rec.state or "idle",
          title = title ~= "" and title or b.label or "",
          updated_at = rec.updated_at,
        }
      end
    end
  end
  table.sort(agents, function(a, b)
    if (a.window or 0) ~= (b.window or 0) then return (a.window or 0) < (b.window or 0) end
    return a.block_id < b.block_id
  end)
  table.move(agents, 1, #agents, #found.agents + 1, found.agents)
  return true
end

-- Each session has a focused pane, so the one you're in is taken to be the focused pane
-- of the session where the focus last moved. Going back to a session without moving its
-- focus goes unnoticed, except when that's in one of this plugin's blocks (see on.focus).
local current_session
local seen = {} -- the finished work you've seen, as done_key() = true

local function done_key(a) return a.block_id .. " " .. tostring(a.updated_at) end

-- Works out which agents' finished work you've seen, and marks it in found.agents.
local function mark_seen(found)
  for session_id, block_id in pairs(found.focus) do
    if latest and latest.focus[session_id] ~= block_id then current_session = session_id end
  end
  if not found.focus[current_session or ""] then -- just started, or that session is gone
    local block = next(open_blocks)
    local place = block and found.places[block.id]
    current_session = place and place.session_id
  end
  local current = current_session and found.focus[current_session]
  local still = {}
  for _, a in ipairs(found.agents) do
    if a.state == "done" and (seen[done_key(a)] or a.block_id == current) then
      still[done_key(a)] = true
      a.state = "seen"
    end
  end
  -- Forget the rest, unless a session couldn't be read: its agents are only missing for now.
  if found.failed then
    for key in pairs(seen) do still[key] = true end
  end
  seen = still
end

-- Gives a block the latest agents, its own session's first.
local function show_latest(self)
  local place = latest.places[self.id]
  local own, others = {}, {}
  for _, a in ipairs(latest.agents) do
    local list = place and a.session_id == place.session_id and own or others
    list[#list + 1] = a
  end
  self.cache.agents = table.move(others, 1, #others, #own + 1, own)
  self.cache.failed = latest.failed
  self.state.seen = seen -- for after a plugin restart
  self:redraw()
end

-- Reads every session, then updates every open block. Another collect can start
-- while this one waits for a call, so an older one never replaces a newer one's result.
local started = 0
local function collect()
  if not next(open_blocks) then return end
  started = started + 1
  local found = { number = started, agents = {}, places = {}, focus = {}, failed = false }
  local listed = rex.call("session.list", {})
  if not listed then found.failed = true end
  for _, s in ipairs((listed or {}).sessions or {}) do
    if not collect_session(s.session_id, found) then found.failed = true end
  end
  if latest and latest.number > found.number then return end
  mark_seen(found)
  latest = found
  for block in pairs(open_blocks) do show_latest(block) end
end

-- Collects in a moment, once for a burst of events. Works from any callback.
local scheduled = false
local function refresh()
  if scheduled then return end
  scheduled = true
  rex.after(0.1, function()
    scheduled = false
    collect()
  end)
end

rex.on("terminal.program_status_changed", refresh)
rex.on("terminal.program_status_removed", refresh)
rex.on("block_closed", refresh)
rex.on("session_view_changed", refresh) -- the focus moved, among others
rex.every(REFRESH_SECONDS, collect)

-- The row of the selected agent, or 1 when it's gone.
local function selected_row(self)
  for i, a in ipairs(self.cache.agents or {}) do
    if a.block_id == self.state.selected_id then return i end
  end
  return 1
end

local function move(delta)
  return function(self)
    local agents = self.cache.agents or {}
    if #agents == 0 then return end
    self.cache.notice = nil
    self.state.selected_id = agents[(selected_row(self) - 1 + delta) % #agents + 1].block_id
  end
end

-- A short message for a failed attempt to show an agent's tab.
local function focus_error(err)
  err = tostring(err)
  if err:find("accepting actions", 1, true) or err:find("Remote Control", 1, true) then
    return "Can't switch tabs: turn on Remote Control in Rex's Settings > General."
  end
  return "Can't switch tabs: " .. err
end

-- Shows the agent's pane. If it's in another tab or session, asks the app that owns
-- this block to show that tab first, because the app doesn't follow the server's active
-- tab. That needs the app's Remote Control setting on; if it fails, the focus stays put.
-- Returns an error message if it fails.
local function show_agent(block_id, a)
  local place = latest.places[block_id]
  local listed = place and rex.session.list_blocks({ session_id = place.session_id })
  local owner, own_window
  for _, b in ipairs((listed or {}).blocks or {}) do
    if b.block_id == block_id then owner, own_window = b.owner, b.window_id end
  end
  if owner and a.window_id ~= own_window then
    local ok, err = rex.client.perform({
      client_id = owner,
      action = "session.select",
      args = { session_id = a.session_id, window_id = a.window_id },
    })
    if not ok then return focus_error(err) end
  end
  local ok, err = rex.session.focus_block({ session_id = a.session_id, block_id = a.block_id })
  if not ok then return focus_error(err) end
  current_session = a.session_id -- even if its focus was there already
  refresh()
end

local function focus(self)
  local a = (self.cache.agents or {})[selected_row(self)]
  if not a then return end
  self.cache.notice = nil
  rex.after(0, function()
    self.cache.notice = show_agent(self.id, a)
    if open_blocks[self] then self:redraw() end
  end)
end

-- Rex sends only the first press of a held key to a function in `keys`, and drops the
-- repeats. The `key` callback gets both, so the keys worth holding are handled there.
local HOLDABLE = {
  j = move(1), down = move(1),
  k = move(-1), up = move(-1),
}

rex.block_type {
  name = "com.harrisonrodgers.agents.overview",
  title = "Agents",
  description = "Coding agents in every session's terminals: what each is doing and whether it needs you.",

  -- Runs again after a plugin restart, with self.state restored and self.cache empty.
  create = function(self)
    open_blocks[self] = true
    for key in pairs(self.state.seen or {}) do seen[key] = true end
    refresh()
  end,
  close = function(self) open_blocks[self] = nil end, -- redrawing a closed block is an error

  on = {
    focus = function(self, ev)
      local place = ev.focused and latest and latest.places[self.id]
      if place then current_session = place.session_id end
    end,
  },

  keys = {
    o = focus, enter = focus,
    r = refresh,
  },
  key = function(self, ev)
    local run = HOLDABLE[ev.key]
    if run then run(self) end
  end,

  draw = function(self, frame)
    local agents = self.cache.agents or {}
    local body, footer = frame:cut_bottom(1)
    if self.cache.notice then
      footer:print(1, 1, style.error(rex.text.truncate(self.cache.notice, footer.width)))
    elseif self.cache.failed then
      footer:print(1, 1, style.dim(rex.text.truncate("Couldn't read every session.", footer.width)))
    else
      footer:hints {
        { key = "j/k", label = "move" },
        { key = "o/enter", label = "focus" },
        { key = "r", label = "refresh" },
      }
    end
    if #agents == 0 then
      body:print(1, 1, style.dim(self.cache.agents and "No agents are reporting a status." or "Looking for agents..."))
      return
    end

    -- A row with each session's name, then its agents.
    local rows, selected = {}, 1
    local current = selected_row(self)
    for i, a in ipairs(agents) do
      if i == 1 or a.session_id ~= agents[i - 1].session_id then rows[#rows + 1] = { session = a.session } end
      rows[#rows + 1] = { agent = a }
      if i == current then selected = #rows end
    end
    -- The title takes the spare width, which puts the age at the right edge.
    local title_w = math.max(1, body.width - INDENT - (7 + 3 + 4) - 3)
    -- Each agent is a list of one, not a row of one long list, because a list
    -- would cut the session names to the width of the state column.
    local columns = { 7, 3, title_w, { width = 4, align = "right" } }
    local function cells(a)
      return {
        state_style[a.state](a.state == "seen" and "done" or a.state),
        style.dim("w" .. tostring(a.window or "?")),
        a.title,
        style.dim(age(a.updated_at) or ""),
      }
    end
    -- Scroll just far enough to show the selected agent.
    local offset = math.max(0, selected - body.height)
    for i = offset + 1, math.min(#rows, offset + body.height) do
      local line
      line, body = body:cut_top(1)
      if rows[i].session then
        line:print(1, 1, style.title(rex.text.truncate(rows[i].session, line.width)))
      else
        local gutter, rest = line:cut_left(INDENT)
        if i == selected then gutter:print(1, 1, MARKER) end
        -- A list only fills rows that are selected, so to it, every row to fill is.
        rest:list {
          items = { rows[i].agent },
          selected = not QUIET[rows[i].agent.state] and 1 or nil,
          selected_style = row_style[rows[i].agent.state],
          columns = columns,
          row = cells,
        }
      end
    end
  end,
}
