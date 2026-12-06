-- The host terminal's colors: its ANSI colors (those in ANSI below) and default fg/bg, read with OSC 4 / 10 / 11.
--
-- `M.colors` is the last complete answer, { [i] = "#rrggbb" for each i in ANSI, fg = "#rrggbb", bg = "#rrggbb" }, or
-- nil until the terminal answers. A `User TermColorsChanged` event fires whenever it changes.
--
-- A theme change shows up as an fg/bg answer that differs from M.colors, which triggers a full re-read. Those answers
-- come from two places. First, nvim enables DEC mode 2031 and re-queries the background when the terminal reports a
-- light/dark switch. Second, a poll every POLL_MS catches switches the terminal does not report (see the TODO below).
--
-- TODO(agents): check whether Rex now sends a mode 2031 report on EVERY theme change (not only light/dark flips). If
-- so, nvim's re-query of the background after each report already triggers the re-read, and the poll can go.
-- - Rex feature request: https://discord.com/channels/1546797889009881158/1573904383614390272 ("Add hook for when theme
--   changes"); also search the Rex changelog for "2031".
-- - The spec says to report any palette change, e.g. the user changing the color scheme:
--   https://github.com/contour-terminal/contour/blob/master/docs/vt-extensions/color-palette-update-notifications.md
-- - Ghostty does it: https://github.com/ghostty-org/ghostty/commit/1c6adf4065ccc019aa803dbf53c732097cacff49
-- - To test: disable the poll, open nvim, switch Rex between two dark themes, and see if nvim follows.

local M = {}

M.colors = nil ---@type table<integer|string, string>?

local POLL_MS = 2000

-- The ANSI colors to read: only those palette.lua uses (1-6: red, green, yellow, blue, magenta, cyan). To also read
-- black/white (0, 7) and the bright colors (8-15), swap in the commented line.
-- local ANSI = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }
local ANSI = { 1, 2, 3, 4, 5, 6 }

local function query(code)
    return "\027]" .. code .. ";?\027\\"
end

-- One channel of an "rgb:" answer (1-4 hex digits) scaled to 0-255.
local function channel(hex)
    return math.floor(tonumber(hex, 16) --[[@as number]] / (16 ^ #hex - 1) * 255 + 0.5)
end

---@type table<integer|string, string>? answers collected so far for the full read in flight
local pending = nil
local pending_since = 0

local function read_all()
    pending = {}
    pending_since = vim.uv.now()
    local q = { query(10), query(11) }
    for _, i in ipairs(ANSI) do
        q[#q + 1] = query("4;" .. i)
    end
    vim.api.nvim_ui_send(table.concat(q))
end

local function is_complete(answer)
    for _, i in ipairs(ANSI) do
        if not answer[i] then
            return false
        end
    end
    return answer.fg ~= nil and answer.bg ~= nil
end

-- One answer from the terminal; `key` is an ANSI color number, "fg" or "bg". Answers can come in any order (Rex sends
-- fg/bg last).
local function on_answer(key, hex)
    if pending then
        pending[key] = hex
        if is_complete(pending) then
            local answer = pending
            pending = nil
            if not vim.deep_equal(answer, M.colors) then
                M.colors = answer
                vim.api.nvim_exec_autocmds("User", { pattern = "TermColorsChanged" })
            end
        end
    elseif (key == "fg" or key == "bg") and not (M.colors and M.colors[key] == hex) then
        read_all() -- the theme changed, or no full read has completed yet (Rex can drop a new pane's first fg/bg query)
    end
end

local group = vim.api.nvim_create_augroup("config_watch_term_colors", { clear = true })

vim.api.nvim_create_autocmd("TermResponse", {
    group = group,
    callback = function(ev)
        local code, r, g, b = ev.data.sequence:match("^\027%]([%d;]+);rgb:(%x+)/(%x+)/(%x+)")
        if not code then
            return -- not a color answer
        end
        local key = (code == "10" and "fg") or (code == "11" and "bg") or tonumber(code:match("^4;(%d+)$"))
        if not key then
            return
        end
        local hex = string.format("#%02x%02x%02x", channel(r), channel(g), channel(b))
        vim.schedule(function() -- TermResponse can fire in the middle of other work
            on_answer(key, hex)
        end)
    end,
})

local function start()
    read_all()
    assert(vim.uv.new_timer()):start(
        POLL_MS,
        POLL_MS,
        vim.schedule_wrap(function()
            if pending and vim.uv.now() - pending_since < POLL_MS then
                return -- a full read is still in flight
            end
            pending = nil -- (or it never completed: drop it)
            vim.api.nvim_ui_send(query(10) .. query(11))
        end)
    )
end

-- Only with a UI: a headless nvim has no terminal to ask. The TUI is usually attached before the config runs.
if #vim.api.nvim_list_uis() > 0 then
    start()
else
    vim.api.nvim_create_autocmd("UIEnter", { group = group, once = true, callback = start })
end

return M
