-- mini.misc: on entering a file's buffer, change the working directory to its project root (the nearest directory up
-- with one of these markers). The markers are nvim-rooter's defaults, which this replaced; mini.misc's own default
-- ({ ".git", "Makefile" }) would also stop at any subdirectory with a Makefile.
require("mini.misc").setup_auto_root({ ".git", ".hg", ".svn" })
