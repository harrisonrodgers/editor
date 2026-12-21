-- A block plugin that shows "hello world". init.lua loads it with:
--   rex.plugin { name = "hello", module = "plugins.hello.hello" }
rex.block_type {
  name = "com.harrisonrodgers.hello.hello",
  title = "Hello",
  description = "Shows hello world.",
  draw = function(self, frame)
    -- Coordinates are 1-based: (1, 1) is the top-left cell.
    frame:print(1, 1, "hello world")
  end,
}
