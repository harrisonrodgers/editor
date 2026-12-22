-- mini.misc: on entering a file's buffer, change the working directory to its project root (the nearest directory up
-- with one of these markers). The markers are nvim-rooter's defaults, which this replaced; mini.misc's own default
-- ({ ".git", "Makefile" }) would also stop at any subdirectory with a Makefile.
-- Same as mini.misc's setup_auto_root, except that it skips directory listings (:help dir): nvim gives those their own
-- buffer-local working directory (:bcd), which setup_auto_root would overwrite with the project root.
local MARKERS = { ".git", ".hg", ".svn" }

vim.api.nvim_create_autocmd("BufEnter", {
    group = vim.api.nvim_create_augroup("config_rooter", { clear = true }),
    nested = true, -- so the directory change fires DirChanged
    callback = vim.schedule_wrap(function(ev)
        if ev.buf ~= vim.api.nvim_get_current_buf() or vim.fn.isdirectory(vim.api.nvim_buf_get_name(ev.buf)) == 1 then
            return
        end
        local root = require("mini.misc").find_root(ev.buf, MARKERS)
        if root then
            vim.fn.chdir(root)
        end
    end),
})
