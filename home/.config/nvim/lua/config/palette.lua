-- The color palette: the terminal's colors (watch_term_colors.lua), so nvim matches the terminal theme and follows its
-- changes, or nvim's own built-in colors until the terminal answers (or if it can't).
--
-- Keys: bg, bg_1 / bg_2 (faint / stronger background shades), dim (comments, line numbers), fg (text), and red, orange,
-- yellow, green, cyan, blue, magenta, violet. The colorscheme (colors/terminal.lua) is built from it; set the config's
-- own highlights from it with M.on_change().

local tint = require("config/tint")
local watch_term_colors = require("config/watch_term_colors")

local M = {}

M.colors = nil ---@type table<string, string>?

-- `t` has fg, bg and ANSI colors 1-6 (red, green, yellow, blue, magenta, cyan), as watch_term_colors.colors does.
local function from_ansi(t)
    local fg, bg = t.fg, t.bg
    return {
        bg = bg,
        bg_1 = tint(fg, bg, 0.06),
        bg_2 = tint(fg, bg, 0.27),
        dim = tint(fg, bg, 0.64), -- blended rather than ANSI color 8, which varies a lot between themes
        fg = fg,
        red = t[1],
        green = t[2],
        yellow = t[3],
        blue = t[4],
        magenta = t[5],
        cyan = t[6],
        orange = tint(t[1], t[3], 0.5), -- ANSI has no orange or violet: blend the neighbors
        violet = tint(t[4], t[5], 0.5),
    }
end

-- The same shape from nvim's built-in colors (the ones its default colorscheme uses), for the current 'background'.
local function nvim_builtin()
    local text, back = "Light", "Dark"
    if vim.o.background == "light" then
        text, back = back, text
    end
    local function named(name)
        return string.format("#%06x", vim.api.nvim_get_color_by_name("Nvim" .. name))
    end
    local t = { fg = named(text .. "Grey2"), bg = named(back .. "Grey2") }
    for i, color in ipairs({ "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan" }) do
        t[i] = named(text .. color)
    end
    return t
end

-- Rebuild the palette from the terminal's current colors (or the built-in ones). Called by colors/terminal.lua.
function M.update()
    M.colors = from_ansi(watch_term_colors.colors or nvim_builtin())
    return M.colors
end

-- Call `fn(colors)` now (if the colorscheme is loaded) and after every load of it. `name` identifies the caller: its
-- augroup is cleared first, so sourcing the caller again replaces the callback instead of adding another.
function M.on_change(name, fn)
    if M.colors then
        fn(M.colors)
    end
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = vim.api.nvim_create_augroup("config_palette_" .. name, { clear = true }),
        pattern = "terminal",
        callback = function()
            fn(M.colors)
        end,
    })
end

return M
