-- Finding and showing panes, for the plugins that load it with
--   local panes = require("plugins.shared.panes")
--
-- These reach every session, so call them from a rex.after/rex.every timer or a rex.on
-- handler, not from a block's own callbacks, which can only reach the block's session.
--
-- `rex config reload` doesn't notice a change to this file. After one, restart each plugin
-- that loads it: rex api call server.plugin_restart '{"name":"agents"}'

local panes = {}

-- Every session's blocks, each with its session_id added. Blocks of a session that can't
-- be read are left out.
function panes.all()
  local all = {}
  for _, s in ipairs((rex.call("session.list", {}) or {}).sessions or {}) do
    for _, b in ipairs((rex.session.list_blocks({ session_id = s.session_id }) or {}).blocks or {}) do
      b.session_id = s.session_id
      all[#all + 1] = b
    end
  end
  return all
end

-- One block as list_blocks gives it, or nil.
function panes.find(session_id, block_id)
  local listed = session_id and rex.session.list_blocks({ session_id = session_id })
  for _, b in ipairs((listed or {}).blocks or {}) do
    if b.block_id == block_id then
      b.session_id = session_id
      return b
    end
  end
end

-- Asks the app that shows the pane `from` to perform an action. Returns an error message
-- if it fails. `from` is a block from all() or find().
function panes.ask_app(from, action, args)
  if not from or not from.owner then return "No Rex app is showing this pane." end
  local ok, err = rex.client.perform({ client_id = from.owner, action = action, args = args })
  if ok then return end
  err = tostring(err)
  if err:find("accepting actions", 1, true) or err:find("Remote Control", 1, true) then
    return "The app refused: turn on Remote Control in Rex's Settings > General."
  end
  return "The app refused: " .. err
end

-- Shows the pane `to`, a table with its session_id, window_id and block_id. If it's in
-- another tab or session than `from`, asks the app to show that tab first, because the app
-- doesn't follow the server's active tab. If that fails, the focus stays put.
-- Returns an error message if it fails.
function panes.show(from, to)
  if from and from.owner and to.window_id ~= from.window_id then
    local err = panes.ask_app(from, "session.select", { session_id = to.session_id, window_id = to.window_id })
    if err then return err end
  end
  local ok, err = rex.session.focus_block({ session_id = to.session_id, block_id = to.block_id })
  if not ok then return "Can't show that pane: " .. tostring(err) end
end

-- Opens a new pane with `block`, a table with its flavor, options and so on, in the tab of the
-- pane `own`. Splits the biggest terminal there, as own may be too small to share. `all` is
-- every block, from all(). Returns an error message if it fails.
function panes.split(own, all, block)
  local anchor, area, columns, rows = own.block_id, 0, 0, 1
  for _, b in ipairs(all) do
    if b.creator_name == "com.superlogical.terminal" and b.window_id == own.window_id then
      local h = rex.block(b.block_id)
      local size = h and h:call("size", {}) or {}
      local w, r = size.columns or 0, size.rows or 0
      if w * r > area then anchor, area, columns, rows = b.block_id, w * r, w, r end
    end
  end
  local ok, err = rex.session.new_split({
    session_id = own.session_id,
    anchor_id = anchor,
    -- Side by side if it's wide, else below. A character is about twice as tall as it is wide.
    direction = columns > rows * 2.5 and "horizontal" or "vertical",
    side = "after",
    focus = true,
    layout = { block = block },
  })
  if not ok then return "Couldn't open a pane: " .. tostring(err) end
end

return panes
