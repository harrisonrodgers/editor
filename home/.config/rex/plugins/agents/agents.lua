-- Agents: an overview of the coding agents (Claude Code and others) running in
-- this Rex server's terminals, from the status they report (OSC 7501). This
-- session's agents come first and update at once; other sessions' are polled.
--
--   j/k or up/down  move    enter  focus the agent's pane    r  refresh now

-- Status changes arrive as events. This also catches closed panes and updates the ages.
-- Other sessions' agents only update this often.
local REFRESH_SECONDS = 10

local style = {
  title    = rex.tui.style { bold = true },
  dim      = rex.tui.style { fg = "#808080" },
  working  = rex.tui.style { fg = "#e0af68", bold = true },
  blocked  = rex.tui.style { fg = "#f7768e", bold = true },
  error    = rex.tui.style { fg = "#1a1b26", bg = "#f7768e", bold = true },
  done     = rex.tui.style { fg = "#73daca", bold = true },
  idle     = rex.tui.style { fg = "#9ece6a" },
  other    = rex.tui.style { fg = "#7aa2f7" },
}

local function state_style(state)
  return style[state] or style.other
end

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

-- Lists the agents in one session, by tab. It is Lua source because it runs in
-- two places: in this plugin for its own session, and in `rex do` for the
-- others, since Rex doesn't let a block read another session's panes.
local COLLECT = [[
local own_id = ...
local view = rex.session.view({}) or {}
local window_index = {}
for i, w in ipairs(view.windows or {}) do window_index[w.window_id] = i end
local agents = {}
for _, b in ipairs((rex.session.list_blocks({}) or {}).blocks or {}) do
  if b.creator_name == "com.superlogical.terminal" and b.block_id ~= own_id then
    local h = rex.block(b.block_id)
    local status = h:call("program_status", {})
    for _, rec in ipairs((status and status.records) or {}) do
      local title = (h:call("title", {}) or {}).title or ""
      agents[#agents + 1] = {
        block_id = b.block_id,
        session_id = view.session_id,
        session = view.label or "",
        window = window_index[b.window_id],
        window_id = b.window_id,
        state = rec.state or "?",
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
return { session_id = view.session_id, agents = agents }
]]
-- Inside the plugin, rex is this file's global, so pass it on to the chunk.
local collect = setfenv(assert(loadstring(COLLECT, "=collect")), getfenv(1))

-- This session's agents, then the other sessions'.
local function merge(self)
  local agents = {}
  for _, list in ipairs { self.cache.own or {}, self.cache.others or {} } do
    for _, a in ipairs(list) do agents[#agents + 1] = a end
  end
  self.cache.agents = agents
end

-- These run in a timer, event or key callback, never in draw: they call the Rex API.
local function refresh_own(self)
  local r = collect(self.id)
  self.cache.session_id, self.cache.own = r.session_id, r.agents
  merge(self)
end

local function refresh_others(self)
  local others, failed = {}, false
  local listed = rex.call("session.list", {})
  if not listed then failed = true end
  for _, s in ipairs((listed or {}).sessions or {}) do
    if s.session_id ~= self.cache.session_id then
      local r = rex.exec({ "rex", "do", "-s", s.session_id, "--json", "-e", COLLECT }, { timeout = 5 })
      local ok, data = pcall(rex.json.decode, r and r.code == 0 and r.stdout or "")
      if ok and type(data) == "table" then
        for _, a in ipairs(data.agents or {}) do others[#others + 1] = a end
      else
        failed = true
      end
    end
  end
  self.cache.others, self.cache.others_failed = others, failed
  merge(self)
end

local function refresh(self)
  refresh_own(self)
  refresh_others(self)
end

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
  elseif err:find("a block cannot call", 1, true) then
    return "Can't switch tabs: this Rex version doesn't let plugins control the app."
  end
  return "Can't switch tabs: " .. err
end

-- Focuses the agent's pane on the server, if it's in this session (a block can't
-- change others). If it's in another tab or session, also asks the
-- app that owns this pane to show that tab, because the app doesn't follow the server's active tab.
-- Rex 1.1.0-snapshot.3642 refuses client.perform from a block. If a later
-- version allows it, the app also needs its Remote Control setting on.
local function focus(self)
  local a = (self.cache.agents or {})[selected_row(self)]
  if not a then return end
  self.cache.notice = nil
  local ok, err = true, nil
  if a.session_id == self.cache.session_id then
    ok, err = rex.session.focus_block({ block_id = a.block_id })
  end
  if ok then
    local owner, own_window
    for _, b in ipairs((rex.session.list_blocks({}) or {}).blocks or {}) do
      if b.block_id == self.id then owner, own_window = b.owner, b.window_id end
    end
    if a.window_id == own_window then return end -- already in this tab
    if not owner then return end -- no app to ask
    ok, err = rex.client.perform({
      client_id = owner,
      action = "session.select",
      args = { session_id = a.session_id, window_id = a.window_id },
    })
  end
  if not ok then self.cache.notice = focus_error(err) end
end

rex.block_type {
  name = "com.harrisonrodgers.agents.overview",
  title = "Agents",
  description = "Coding agents in every session's terminals: what each is doing and whether it needs you.",

  -- Runs again after a plugin restart, with self.state restored and self.cache empty.
  create = function(self)
    refresh(self)
    self:every(REFRESH_SECONDS, function() refresh(self) end)
  end,

  on = {
    ["terminal.program_status_changed"] = refresh_own,
    ["terminal.program_status_removed"] = refresh_own,
  },

  keys = {
    j = move(1), down = move(1),
    k = move(-1), up = move(-1),
    enter = focus,
    r = refresh,
  },

  draw = function(self, frame)
    local agents = self.cache.agents or {}
    local body, footer = frame:cut_bottom(1)
    if self.cache.notice then
      footer:print(1, 1, style.blocked(rex.text.truncate(self.cache.notice, footer.width)))
    elseif self.cache.others_failed then
      footer:print(1, 1, style.dim(rex.text.truncate("Couldn't read every session.", footer.width)))
    else
      footer:hints {
        { key = "j/k", label = "move" },
        { key = "enter", label = "focus" },
        { key = "r", label = "refresh" },
      }
    end
    if #agents == 0 then
      body:print(1, 1, style.dim("No agents are reporting a status."))
      return
    end

    -- A row with each session's name, then its agents.
    local rows, selected, title_w = {}, 1, 1
    local current = selected_row(self)
    for i, a in ipairs(agents) do
      if i == 1 or a.session_id ~= agents[i - 1].session_id then rows[#rows + 1] = { session = a.session } end
      rows[#rows + 1] = { agent = a }
      if i == current then selected = #rows end
      title_w = math.max(title_w, rex.text.width(a.title))
    end
    -- The age follows the longest title, or sits at the right edge if that's nearer.
    title_w = math.max(1, math.min(title_w, body.width - (8 + 3 + 4) - 3))
    -- Each agent is a list of one, not a row of one long list, because a list
    -- would cut the session names to the width of the state column.
    local columns = { 8, 3, title_w, { width = 4, align = "right" } }
    local function cells(a)
      return {
        state_style(a.state)(a.state),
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
        line:list { items = { rows[i].agent }, selected = i == selected and 1 or nil, columns = columns, row = cells }
      end
    end
  end,
}
