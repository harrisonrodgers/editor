-- Configure gitsigns (https://github.com/lewis6991/gitsigns.nvim)
local palette = require("config/palette")
local tint = require("config/tint")

-- The signs are blank cells with a colored background: a palette color blended over the editor background. Staged hunks
-- (already `git add`ed) get a fainter version. Set before setup(): gitsigns derives the groups that aren't set (number
-- column, line, cursor line, ...) from these when it starts. Re-applied whenever the palette changes.
local STRENGTH = { Add = 0.22, Change = 0.14, Delete = 0.25 } -- share of the color blended over the background
local STAGED_STRENGTH = 0.5 -- share of the unstaged sign color blended over the editor background for staged hunks
palette.on_change("gitsigns", function(c)
    local base = { Add = c.green, Change = c.blue, Delete = c.orange }
    for kind, color in pairs(base) do
        local sign = tint(color, c.bg, STRENGTH[kind])
        vim.api.nvim_set_hl(0, "GitSigns" .. kind, { bg = sign })
        vim.api.nvim_set_hl(0, "GitSignsStaged" .. kind, { bg = tint(sign, c.bg, STAGED_STRENGTH) })
    end
    -- a changed line followed by deleted ones, and lines deleted at the top of the file: shown as a deletion
    for _, prefix in ipairs({ "GitSigns", "GitSignsStaged" }) do
        vim.api.nvim_set_hl(0, prefix .. "Changedelete", { link = prefix .. "Delete" })
        vim.api.nvim_set_hl(0, prefix .. "Topdelete", { link = prefix .. "Delete" })
    end
end)

local blank = {
    add = { text = " " },
    change = { text = " " },
    delete = { text = " " },
    topdelete = { text = " " },
    changedelete = { text = " " },
}

require("gitsigns").setup({
    signs = blank,
    signs_staged = blank, -- without this, staged hunks show gitsigns' default "┃" signs
    -- keys (listed on the start screen, start_screen.lua)
    on_attach = function(bufnr)
        local gitsigns = require("gitsigns")
        local function map(mode, lhs, rhs, desc)
            vim.keymap.set(mode, lhs, rhs, { silent = true, buffer = bufnr, desc = desc })
        end
        map("n", "gb", function()
            gitsigns.blame_line({ full = true })
        end, "Blame the line (full commit message)")
        map("n", "]h", function()
            gitsigns.nav_hunk("next")
        end, "Next git hunk")
        map("n", "[h", function()
            gitsigns.nav_hunk("prev")
        end, "Previous git hunk")
        map("n", "<space>hp", gitsigns.preview_hunk, "Preview the hunk (the diff in a float)")
        map("n", "<space>hs", gitsigns.stage_hunk, "Stage / unstage the hunk")
        map("n", "<space>hr", gitsigns.reset_hunk, "Reset the hunk (discard the change)")
        -- in visual mode: only the selected lines
        map("v", "<space>hs", function()
            gitsigns.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
        end, "Stage / unstage the selected lines")
        map("v", "<space>hr", function()
            gitsigns.reset_hunk({ vim.fn.line("."), vim.fn.line("v") })
        end, "Reset the selected lines")
        map("n", "<space>hd", gitsigns.diffthis, "Diff the file against the index")
    end,
})
