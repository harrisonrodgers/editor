-- Colorscheme built by mini.base16 from the terminal's colors (lua/config/palette.lua).
local tint = require("config/tint")
local c = require("config/palette").update()

require("mini.base16").setup({
    palette = {
        base00 = c.bg,
        base01 = c.bg_1, -- cursor line, status line, popup menu
        base02 = c.bg_2, -- selection
        base03 = c.dim, -- comments, line numbers
        base04 = tint(c.fg, c.bg, 0.75), -- secondary text
        base05 = c.fg,
        base06 = c.fg,
        base07 = c.fg,
        base08 = c.red, -- variables, statements
        base09 = c.orange, -- constants, numbers
        base0A = c.yellow, -- types
        base0B = c.green, -- strings
        base0C = c.cyan, -- special, regex
        base0D = c.blue, -- functions
        base0E = c.magenta, -- keywords
        base0F = c.violet, -- delimiters (mini.base16 pairs them with functions, so close to blue)
    },
})
vim.g.colors_name = "terminal"
