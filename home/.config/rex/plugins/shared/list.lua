-- The look of a list, for the plugins that load it with
--   local list = require("plugins.shared.list")
--
-- The selected row is a grey bar, faint so that the text keeps its colours. It's meant for
-- a light terminal background: text without a colour is the terminal's own, so black there.
-- After changing this file, restart the plugins that load it (see panes.lua).

local list = {}

local BAR = "#ececec"
local COLORS = {
  dim       = "#808080",
  blue      = "#7aa2f7",
  bold_blue = "#7aa2f7",
  yellow    = "#e0af68",
  green     = "#5f9e2f", -- not too light, as thin text is hard to read
  amber     = "#b07d1a", -- likewise
  orange    = "#ff9e64",
  red       = "#f7768e",
}
local BOLD = { bold_blue = true, green = true, amber = true, orange = true, red = true }

-- A tint is a soft colour behind the whole pane: green, orange or red. The bar is a stronger
-- shade of it, and some text is darker, to stay readable.
local TINTS = {
  green  = { background = "#e2f3d3", bar = "#c8e5ae" },
  orange = { background = "#ffe5c7", bar = "#ffcf97" },
  red    = { background = "#ffdbe1", bar = "#ffbcc8" },
}
local ON_TINT = {
  dim = "#666666", blue = "#2e5cb8", bold_blue = "#2e5cb8", green = "#3a6d14", amber = "#8a5a00", orange = "#b34d00",
  red = "#b3203f",
}

local function make(background, on_tint)
  local look = {
    text = rex.tui.style { bg = background, fg = on_tint and "#1a1b26" or nil },
    title = rex.tui.style { bg = background, fg = on_tint and "#1a1b26" or nil, bold = true },
  }
  for name, color in pairs(COLORS) do
    look[name] = rex.tui.style { fg = on_tint and ON_TINT[name] or color, bg = background, bold = BOLD[name] }
  end
  return look
end

local plain, selected = { none = make(nil) }, { none = make(BAR) }
for name, tint in pairs(TINTS) do
  plain[name], selected[name] = make(tint.background, true), make(tint.bar, true)
end

-- The styles for text on a tint, or on the terminal's background if tint is nil: text, title
-- and the names in COLORS.
function list.look(tint) return plain[tint or "none"] end

-- Starts a line of the pane, filling it with the tint, or with the bar if it's selected.
-- Returns the styles for text on it.
function list.start(line, is_selected, tint)
  local look = (is_selected and selected or plain)[tint or "none"]
  if is_selected or tint then line:print(1, 1, look.text((" "):rep(line.width))) end
  return look
end

-- Like frame:hints, but on a tint.
function list.hints(line, hints, tint)
  if not tint then return line:hints(hints) end
  local look, x = list.start(line, false, tint), 1
  for i, hint in ipairs(hints) do
    local separator = i > 1 and " · " or ""
    if x - 1 + rex.text.width(separator .. hint.key .. " " .. hint.label) > line.width then return end
    x = line:print(x, 1, look.dim(separator))
    x = line:print(x, 1, look.title(hint.key))
    x = line:print(x, 1, look.dim(" " .. hint.label))
  end
end

-- Cuts text to a width, ending it with "…" if any is lost.
function list.cut(text, width)
  if rex.text.width(text) <= width then return text end
  return rex.text.truncate(text, width - 1) .. "…"
end

return list
