-- Agents: an overview of the coding agents (Claude Code and others) running in
-- this Rex server's terminals, from the status they report (OSC 7501). This
-- session's agents come first.
--
--   j/k or up/down  move    o  open the agent's pane
--
-- When an agent fails, is blocked or finishes, the selection moves to it and the whole pane
-- takes its colour, so you can see that from afar and press o.
--
-- A "done" agent becomes "idle" once you have been in its pane.
-- Rex tells plugins which pane has the focus, but not whether you're at the screen.
--
-- A block's own callbacks (create, keys, on) can only reach the block's session.
-- The plugin's rex.on handlers and rex.after/rex.every timers can reach them all
-- (needs Rex 1.1.0-preview.3), so everything that calls the Rex API runs in those.

local panes = require("plugins.shared.panes")
local list = require("plugins.shared.list")

-- Status changes and closed panes arrive as events. This catches the rest, such as
-- new titles and moved tabs.
local REFRESH_SECONDS = 10

-- The age turns orange when two thirds of the prompt cache's lifetime has gone (40 minutes
-- of an hour), and red at five sixths (50 minutes). lifetime is nil if it isn't known.
local function age_color(seconds, lifetime)
  if lifetime and seconds >= lifetime * 5 / 6 then return "red" end
  if lifetime and seconds >= lifetime * 2 / 3 then return "orange" end
  return "dim"
end

-- All bold but idle.
local STATE_COLORS = { working = "bold_blue", done = "green", blocked = "amber", error = "red", idle = "text" }
local INDENT = 2 -- under the session's name

-- "35m", or "exp" once the prompt cache has expired. lifetime is nil if it isn't known.
local function age_text(s, lifetime)
  if not s then return "" end
  if lifetime and s >= lifetime then return "exp" end
  if s < 60 then return s .. "s" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  return math.floor(s / 86400) .. "d"
end

-- Claude Code's prompt cache lasts for a time from the start of the last request that used
-- it. The status it reports to Rex doesn't have that, and changes without a request, such
-- as when you dismiss a question. Its session files do: they log each request's start, and
-- each reply's cache use. This reads just those lines, from the end of the file.
local READ_REQUESTS = [[
tail -c 4000000 "$1" | jq -rR 'fromjson? |
  if .type == "api-request" and (.querySource // "" | startswith("repl_main_thread")) then "request \(.timestamp)"
  elif .type == "assistant" and .isSidechain != true and .message.usage.cache_creation then
    .message.usage.cache_creation | "cached \(.ephemeral_1h_input_tokens // 0) \(.ephemeral_5m_input_tokens // 0)"
  else empty end' | tail -n 100
]]
local CLAUDE_DIR = os.getenv("CLAUDE_CONFIG_DIR") or rex.fs.home_dir() .. "/.config/claude"
local requests = {} -- by file: { reported, at, lifetime, new }

-- What a Claude Code session's file says about its requests, as a table with:
--   at        when the last one started, or nil if it isn't known
--   lifetime  how long its cache lasts, in seconds, or nil
--   new       true if there hasn't been one
-- Reads the file again only when reported, the time of the agent's last status, changes.
-- Claude Code reports one as it works and when it stops, so nothing is missed for long.
local function last_request(cwd, session, reported)
  local projects = CLAUDE_DIR .. "/projects"
  local path = projects .. "/" .. cwd:gsub("[^%w]", "-") .. "/" .. session .. ".jsonl"
  -- The file is created by the first message.
  if not rex.fs.stat(path) then return { new = rex.fs.stat(projects) ~= nil } end
  local known = requests[path]
  if known and known.reported == reported then return known end

  local r = rex.exec({ "sh", "-c", READ_REQUESTS, "sh", path }, { timeout = 5 })
  if not r or r.code ~= 0 then return known or {} end -- try again next time
  local found = { reported = reported, new = r.stdout == "" }
  for line in r.stdout:gmatch("[^\n]+") do
    local at = line:match("^request (.+)")
    local hour, five_minutes = line:match("^cached (%d+) (%d+)")
    if at then found.at = rex.time.parse(at)
    elseif hour and tonumber(hour) > 0 then found.lifetime = 3600
    elseif five_minutes and tonumber(five_minutes) > 0 then found.lifetime = 300 end
  end
  requests[path] = found
  return found
end

-- The folder and session ID of the Claude Code running as process pid in a terminal, from
-- the command it gives Rex to resume it with.
local function claude_session(terminal, pid)
  for _, rec in ipairs((terminal:call("program_resume_records", {}) or {}).records or {}) do
    if rec.program == "claude" and (rec.owner or {}).pid == pid then
      local session = table.concat(rec.command or {}, " "):match("%-%-resume (%x+%-[%x%-]+)")
      if session and rec.cwd then return rec.cwd, session end
    end
  end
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
        local cwd, session
        if rec.app == "claude-code" then cwd, session = claude_session(h, (rec.owner or {}).pid) end
        local request = cwd and last_request(cwd, session, rec.updated_at) or {}
        agents[#agents + 1] = {
          -- A pane can have several agents, such as one and its subagents.
          id = table.concat({ b.block_id, tostring((rec.owner or {}).pid), rec.id or "" }, " "),
          index = #agents + 1,
          block_id = b.block_id,
          session_id = session_id,
          session = view.label or "",
          window = window_index[b.window_id],
          window_id = b.window_id,
          state = STATE_COLORS[rec.state] and rec.state or "idle",
          title = title ~= "" and title or b.label or "",
          message = rec.msg or "", -- what it's doing, or needs from you
          updated_at = rec.updated_at,
          request_at = request.at,
          cache_lifetime = request.lifetime,
          new = request.new and rec.state == "idle",
        }
      end
    end
  end
  table.sort(agents, function(a, b)
    if (a.window or 0) ~= (b.window or 0) then return (a.window or 0) < (b.window or 0) end
    if a.block_id ~= b.block_id then return a.block_id < b.block_id end
    return a.index < b.index -- as Rex lists them: an agent before its subagents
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
      a.state = "idle"
    end
  end
  -- Forget the rest, unless a session couldn't be read: its agents are only missing for now.
  if found.failed then
    for key in pairs(seen) do still[key] = true end
  end
  seen = still
end

-- The states that need you, most urgent first.
local URGENT = { "error", "blocked", "done" }
-- The colour behind the whole pane when an agent in that state is selected. As the selection
-- moves to an agent that needs you, this is also what gets your attention.
local TINTS = { error = "red", blocked = "orange", done = "green" }

-- The agent that needs you most, the latest to report it if there are several, or nil if
-- none does.
local function most_urgent(agents)
  for _, state in ipairs(URGENT) do
    local last
    for _, a in ipairs(agents) do
      -- These times are all in the same format, so they sort as text.
      if a.state == state and (not last or (a.updated_at or "") > (last.updated_at or "")) then last = a end
    end
    if last then return last end
  end
end

-- Selects the agent that needs you most when that becomes a different one, so that o opens
-- it. In between, the selection stays where you move it until you leave the pane (see
-- on.focus), and this waits while you're moving it.
local MOVING_SECONDS = 5
local function select_urgent(self)
  local a = most_urgent(self.cache.agents)
  local key = a and a.id .. " " .. a.state
  if key == self.cache.urgent then return end
  if a and self.cache.moved_at and rex.time.now() - self.cache.moved_at < MOVING_SECONDS then return end
  self.cache.urgent = key
  if a then self.state.selected_id = a.id end
end

-- Gives a block the latest agents, its own session's first.
local function show_latest(self)
  local place = latest.places[self.id]
  local own, others = {}, {}
  for _, a in ipairs(latest.agents) do
    local group = place and a.session_id == place.session_id and own or others
    group[#group + 1] = a
  end
  self.cache.agents = table.move(others, 1, #others, #own + 1, own)
  self.cache.failed = latest.failed
  select_urgent(self)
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
rex.every(1, function() -- the ages count up by themselves
  for block in pairs(open_blocks) do block:redraw() end
end)

-- The row of the selected agent, or 1 when it's gone.
local function selected_row(self)
  for i, a in ipairs(self.cache.agents or {}) do
    if a.id == self.state.selected_id then return i end
  end
  return 1
end

local function move(delta)
  return function(self)
    local agents = self.cache.agents or {}
    if #agents == 0 then return end
    self.cache.notice, self.cache.moved_at = nil, rex.time.now()
    self.state.selected_id = agents[(selected_row(self) - 1 + delta) % #agents + 1].id
  end
end

-- Shows the agent's pane. Returns an error message if it fails.
local function show_agent(block_id, a)
  local place = latest.places[block_id]
  local err = panes.show(place and panes.find(place.session_id, block_id), a)
  if err then return err end
  current_session = a.session_id -- even if its focus was there already
  refresh()
end

local function open_agent(self)
  local a = (self.cache.agents or {})[selected_row(self)]
  if not a then return end
  self.cache.notice = nil
  rex.after(0, function()
    self.cache.notice = show_agent(self.id, a)
    if open_blocks[self] then self:redraw() end
  end)
end

local STATE_W, AGE_W = 7, 3 -- "working" and "59m"
local MESSAGE_MIN = 12 -- leave the message out if there's less room than this

-- Draws "  working w2 Title message        5s".
local function draw_agent(line, a, window_w, is_selected, tint)
  local look = list.start(line, is_selected, tint)
  local x = 1 + INDENT
  line:print(x, 1, look[STATE_COLORS[a.state]](a.state))
  x = x + STATE_W + 1
  line:print(x, 1, look.text("w" .. tostring(a.window or "?")))
  x = x + window_w + 1

  local room = line.width - AGE_W - x -- for the title and the message, with a space after
  local title_max = room
  if a.message ~= "" and room * 0.4 >= MESSAGE_MIN then title_max = math.floor(room * 0.6) end
  local title = list.cut(a.title, math.max(1, title_max))
  line:print(x, 1, look.text(title))
  local title_w = rex.text.width(title)
  local message_room = room - title_w - 1
  if a.message ~= "" and message_room >= MESSAGE_MIN then
    line:print(x + title_w + 1, 1, look.dim(list.cut(a.message, message_room)))
  end

  -- Since its last request to Claude if that's known, else since it last reported a status.
  local since = a.request_at or a.updated_at and rex.time.parse(a.updated_at)
  local s = since and math.max(0, math.floor(rex.time.now() - since))
  local lifetime = a.request_at and a.cache_lifetime
  local ago = a.new and "new" or age_text(s, lifetime)
  line:print(line.width - #ago + 1, 1, look[age_color(s or 0, lifetime)](ago))
end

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
      if ev.focused then
        local place = latest and latest.places[self.id]
        if place then current_session = place.session_id end
      elseif self.cache.agents then
        -- Back to the agent that needs you most, so that the pane has its colour.
        self.cache.urgent, self.cache.moved_at = nil, nil
        select_urgent(self)
      end
    end,
  },

  -- repeats: also run while the key is held.
  methods = {
    select_next = {
      title = "Select Next Agent", description = "Move the selection down, or from the last one to the first.",
      keys = { "j", "down" }, repeats = true, run = move(1),
    },
    select_previous = {
      title = "Select Previous Agent", description = "Move the selection up, or from the first one to the last.",
      keys = { "k", "up" }, repeats = true, run = move(-1),
    },
    open_agent = {
      title = "Open Agent's Pane", description = "Show the pane of the selected agent.",
      keys = "o", run = open_agent,
    },
  },

  draw = function(self, frame)
    local agents = self.cache.agents or {}
    local current = selected_row(self)
    local tint = agents[current] and TINTS[agents[current].state]
    local look = list.look(tint)
    local body, footer = frame:cut_bottom(1)
    if self.cache.notice then
      list.start(footer, false, tint)
      footer:print(1, 1, look.red(list.cut(self.cache.notice, footer.width)))
    elseif self.cache.failed then
      list.start(footer, false, tint)
      footer:print(1, 1, look.dim(list.cut("Couldn't read every session.", footer.width)))
    else
      list.hints(footer, {
        { key = "j/k", label = "move" },
        { key = "o", label = "open" },
      }, tint)
    end
    if #agents == 0 then
      body:print(1, 1, look.dim(self.cache.agents and "No agents are reporting a status." or "Looking for agents..."))
      return
    end

    -- A row with each session's name, then its agents.
    local rows, selected = {}, 1
    for i, a in ipairs(agents) do
      if i == 1 or a.session_id ~= agents[i - 1].session_id then rows[#rows + 1] = { session = a.session } end
      rows[#rows + 1] = { agent = a }
      if i == current then selected = #rows end
    end
    local window_w = 2
    for _, a in ipairs(agents) do window_w = math.max(window_w, #tostring(a.window or "?") + 1) end
    -- Scroll just far enough to show the selected agent.
    local offset = math.max(0, selected - body.height)
    for i = offset + 1, math.min(#rows, offset + body.height) do
      local line
      line, body = body:cut_top(1)
      if rows[i].session then
        list.start(line, false, tint)
        line:print(1, 1, look.title(list.cut(rows[i].session, line.width)))
      else
        draw_agent(line, rows[i].agent, window_w, i == selected, tint)
      end
    end
    while tint and body.height > 0 do -- the empty lines below
      local line
      line, body = body:cut_top(1)
      list.start(line, false, tint)
    end
  end,
}
