-- shellRaining/hlchunk.nvim
-- Styles are functions: hlchunk calls them again on ColorScheme, so they follow palette changes.
local palette = require("config/palette")
local tint = require("config/tint")
local BLANK_TINT = 0.05 -- strength of the per-level indent backgrounds (0 = editor background, 1 = full color)

require("hlchunk").setup({
    chunk = {
        enable = false,
        use_treesitter = true,
        style = function()
            local c = palette.colors
            return {
                { fg = c.violet }, -- normal chunk
                { fg = c.red }, -- chunk containing a syntax error
            }
        end,
        textobject = "ic", -- e.g. `dic`, `vic`, `yic` operate on the current chunk
        delay = 0, -- disable animation
    },

    indent = {
        enable = false,
        -- false: take each line's indent from its whitespace. With treesitter, lines inside a multi-line string (a
        -- python docstring) get indent 0 from nvim-treesitter's indent rules, so no guides were drawn there.
        use_treesitter = false,
        chars = { "¦" },
        -- TODO: try the default and see if that looks good (it's "whitespace" from theme)
        style = function()
            return { { fg = palette.colors.fg, bg = nil } }
        end,
    },

    line_num = {
        enable = true,
        use_treesitter = true,
        style = function()
            local c = palette.colors
            return { { fg = c.fg, bg = tint(c.fg, c.bg, 0.15) } } -- must be a list of tables to accept bg
        end,
    },

    blank = {
        enable = false,
        chars = {
            "    ",
        },
        -- one background per indent level, each a tint of the color over the editor background (raise BLANK_TINT for stronger)
        style = function()
            local c = palette.colors
            local out = {}
            for _, color in ipairs({ c.green, c.blue, c.cyan, c.violet, c.magenta, c.orange, c.red }) do
                out[#out + 1] = { bg = tint(color, c.bg, BLANK_TINT) }
            end
            return out
        end,
    },
})

-- TODO: configure to preference, https://github.com/shellRaining/hlchunk.nvim
