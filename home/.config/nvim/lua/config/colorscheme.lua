-- The colorscheme (colors/terminal.lua: built from the terminal's colors, see palette.lua), plus overrides on top of it
-- that are re-applied whenever the palette changes.
local palette = require("config/palette")
local tint = require("config/tint")

vim.opt.termguicolors = true

-- Add attributes to a highlight group, keeping the rest of it (e.g. the theme's colors). nvim_set_hl alone replaces the
-- whole group, so merge into the group's current definition.
local function add_attributes(name, attributes)
    local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
    ---@diagnostic disable-next-line: param-type-mismatch -- nvim_get_hl's result is valid nvim_set_hl input
    vim.api.nvim_set_hl(0, name, vim.tbl_extend("force", hl, attributes))
end

palette.on_change("colorscheme", function(c)
    -- Ensure comments are always italic
    add_attributes("Comment", { italic = true })

    -- Bold the line number of the cursor line
    add_attributes("CursorLineNr", { bold = true })

    -- Visual-mode selection: a yellow highlighter, the theme's yellow blended over the background (so it stays light
    -- enough under the text in light themes and dark enough in dark ones); raise the 0.3 for a stronger highlight.
    vim.api.nvim_set_hl(0, "Visual", { bg = tint(c.yellow, c.bg, 0.3) })

    -- Inlay hints: by default the same color as comments (nvim links them to NonText). Make them fainter: the comment
    -- color blended halfway toward the background; raise the 0.5 for more contrast, lower it to fade them further.
    vim.api.nvim_set_hl(0, "LspInlayHint", { fg = tint(c.dim, c.bg, 0.5) })

    -- The symbol under the cursor and its other uses in the buffer (LSP document highlight, see lsp.lua)
    vim.api.nvim_set_hl(0, "LspReferenceText", { bg = tint(c.fg, c.bg, 0.1) })
    vim.api.nvim_set_hl(0, "LspReferenceRead", { bg = tint(c.fg, c.bg, 0.06) })
    vim.api.nvim_set_hl(0, "LspReferenceWrite", { bg = tint(c.fg, c.bg, 0.1) })

    -- Completion menu: color of the "kind" column per LSP completion item kind (see completion_convert in
    -- completion.lua)
    local kind_colors = {
        Function = c.blue,
        Method = c.blue,
        Constructor = c.blue,
        Class = c.yellow,
        Interface = c.yellow,
        Struct = c.yellow,
        Enum = c.yellow,
        TypeParameter = c.yellow,
        Variable = c.cyan,
        Field = c.cyan,
        Property = c.cyan,
        Constant = c.orange,
        Value = c.orange,
        EnumMember = c.orange,
        Unit = c.orange,
        Module = c.violet,
        File = c.violet,
        Folder = c.violet,
        Reference = c.violet,
        Keyword = c.magenta,
        Operator = c.magenta,
        Snippet = c.green,
        Text = c.dim,
        Color = c.dim,
        Event = c.dim,
        Unknown = c.dim,
    }
    for kind, color in pairs(kind_colors) do
        vim.api.nvim_set_hl(0, "CompletionKind" .. kind, { fg = color })
    end

    -- Telescope: the floats' background (NormalFloat) instead of the editor's. Telescope links its windows to Normal by
    -- default, so a picker had the same background as the code behind it and looked fully transparent. The prompt,
    -- results and preview windows (and their borders) link to these two groups.
    vim.api.nvim_set_hl(0, "TelescopeNormal", { link = "NormalFloat" })
    add_attributes("TelescopeBorder", { bg = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false }).bg })
end)

vim.cmd.colorscheme("terminal")
-- Reload it when the terminal's colors change. (Light/dark switches reload it too: nvim does that itself when it
-- updates 'background' from the terminal.) Nested, so the reload fires ColorScheme.
vim.api.nvim_create_autocmd("User", {
    group = vim.api.nvim_create_augroup("config_colorscheme", { clear = true }),
    pattern = "TermColorsChanged",
    nested = true,
    command = "colorscheme terminal",
})
