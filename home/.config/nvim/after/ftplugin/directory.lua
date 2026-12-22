-- Directory listings (:help dir, nvim's built-in file browser): no spell checking of file names, no 'list' characters.
-- [0]: only while the listing is shown in this window, so the next file opened in it gets the normal settings back.
vim.wo[0][0].spell = false
vim.wo[0][0].list = false
