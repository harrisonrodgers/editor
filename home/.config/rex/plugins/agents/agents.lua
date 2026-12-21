-- Agents: an overview of the coding agents (Claude Code and others) running in
-- this Rex session's terminals, from the status they report (OSC 7501).
--
--   j/k or up/down  move    enter  focus the agent's pane    r  refresh now

local REFRESH_SECONDS = 2

local style = {
  title    = rex.tui.style { bold = true },
  dim      = rex.tui.style { fg = "#808080" },
  working  = rex.tui.style { fg = "#e0af68", bold = true },
  blocked  = rex.tui.style { fg = "#f7768e", bold = true },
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

-- Runs in a timer or key callback, never in draw: it calls the Rex API.
local function refresh(self)
  local view = rex.session.view({})
  local window_index = {}
  for i, w in ipairs(view.windows or {}) do window_index[w.window_id] = i end

  local agents = {}
  local listed = rex.session.list_blocks({})
  for _, b in ipairs(listed.blocks or {}) do
    if b.creator_name == "com.superlogical.terminal" and b.block_id ~= self.id then
      local h = rex.block(b.block_id)
      local status = h:call("program_status", {})
      for _, rec in ipairs((status and status.records) or {}) do
        local title = h:call("title", {})
        agents[#agents + 1] = {
          block_id = b.block_id,
          window = window_index[b.window_id],
          app = rec.effective_app or rec.app or "?",
          state = rec.state or "?",
          msg = rec.msg or "",
          title = (title and title.title) or b.label or "",
          updated_at = rec.updated_at,
        }
      end
    end
  end
  table.sort(agents, function(a, b)
    if (a.window or 0) ~= (b.window or 0) then return (a.window or 0) < (b.window or 0) end
    return a.block_id < b.block_id
  end)
  self.state.agents = agents
  self.state.selected = math.max(1, math.min(self.state.selected or 1, #agents))
end

local function move(delta)
  return function(self)
    local n = #(self.state.agents or {})
    if n == 0 then return end
    self.state.selected = ((self.state.selected - 1 + delta) % n) + 1
  end
end

local function focus(self)
  local a = (self.state.agents or {})[self.state.selected or 1]
  if a then rex.session.focus_block({ block_id = a.block_id }) end
end

rex.block_type {
  name = "com.harrisonrodgers.agents.overview",
  title = "Agents",
  description = "Coding agents in this session's terminals: what each is doing and whether it needs you.",

  create = function(self)
    self.state.agents = {}
    self.state.selected = 1
    refresh(self)
    self:every(REFRESH_SECONDS, function() refresh(self) end)
  end,

  keys = {
    j = move(1), down = move(1),
    k = move(-1), up = move(-1),
    enter = focus,
    r = refresh,
  },

  draw = function(self, frame)
    local agents = self.state.agents or {}
    local w = frame.width
    frame:print(1, 1, style.title("Agents"))
    frame:print(8, 1, style.dim(string.format("%d in this session   j/k move  enter focus  r refresh", #agents)))
    if #agents == 0 then
      frame:print(1, 3, style.dim("No agents are reporting a status."))
      return
    end
    local y = 3
    for i, a in ipairs(agents) do
      if y + 1 > frame.height then break end
      local sel = i == self.state.selected
      local function put(x, row, st, text)
        return frame:print(x, row, st(rex.text.truncate(text, math.max(0, w - x + 1))))
      end
      local x = put(1, y, sel and style.title or style.dim, sel and "> " or "  ")
      x = put(x, y, state_style(a.state), string.format("%-8s", a.state))
      x = put(x, y, style.dim, string.format(" w%-2s ", tostring(a.window or "?")))
      x = put(x, y, style.title, rex.text.truncate(a.title, math.max(0, w - x - 14)))
      local right = a.app .. (age(a.updated_at) and ("  " .. age(a.updated_at)) or "")
      frame:print(math.max(x + 1, w - rex.text.width(right) + 1), y, style.dim(right))
      put(14, y + 1, style.dim, rex.text.truncate(a.msg, math.max(0, w - 14)))
      y = y + 3
    end
  end,
}
