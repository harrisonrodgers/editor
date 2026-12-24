-- Git: the repos under ROOTS, with the ones that need something from you first:
-- those with work to commit or push, then those on another branch, then the rest.
--
--   j/k or up/down  move
--   o  open the pane that is in the repo   s  open a shell in it, in a new pane
--   w  open its remote in the browser      r  check again now
--
-- It never fetches, so "behind" is as of the last fetch or pull.

local panes = require("plugins.shared.panes")
local list = require("plugins.shared.list")

local ROOTS = { "/host" }
local MAX_DEPTH = 5 -- how far under a root a repo's .git can be
local MAIN_BRANCHES = { main = true, master = true }
local CHECK_SECONDS = 60 -- also checks when a block gets the focus, if FOCUS_SECONDS old
local FOCUS_SECONDS = 5
local AT_ONCE = 8 -- how many repos to check at the same time

-- Prints git's status, then lines that start with "@". It takes no locks, so it can't get
-- in the way of a git command you run. That also means it can't save what it learns about
-- the files, and inode numbers under /host change between the Mac and each container. So
-- without checkStat=minimal, which ignores those, it would read every file each time.
local CHECK = [[
export GIT_OPTIONAL_LOCKS=0
cd "$1" && git -c core.checkStat=minimal status --porcelain=v2 --branch --show-stash || exit 1
echo "@remotes $(git remote | wc -l)"
echo "@unpushed $(git rev-list --count HEAD --not --remotes 2>/dev/null)"
echo "@url $(git remote get-url "$(git remote | grep -x origin || git remote | head -n 1)" 2>/dev/null)"
echo "@last $(git log -1 --format=%ct 2>/dev/null)"
]]

-- The web page of a remote, or nil if it has none, such as a remote that's a folder.
--   git@github.com:me/editor.git, ssh://git@github.com:22/me/editor.git -> https://github.com/me/editor
local function web_url(remote)
  local scheme, rest = remote:match("^(%a[%w+.-]*)://(.+)$")
  local host, path
  if scheme == "https" or scheme == "http" or scheme == "ssh" or scheme == "git" then
    host, path = rest:match("^([^/]+)/(.+)$")
    if not host then return nil end
    host = host:gsub("^.*@", "") -- a user, and maybe a password or token
    if scheme == "ssh" or scheme == "git" then host = host:gsub(":%d+$", "") end -- not the web's port
  elseif not scheme then
    host, path = remote:match("^([^/:]+):(.+)$")
    if not host then return nil end
    host = host:gsub("^.*@", "")
  else
    return nil
  end
  path = path:gsub("^/+", ""):gsub("/+$", ""):gsub("%.git$", "")
  return (scheme == "http" and "http" or "https") .. "://" .. host .. "/" .. path
end

local function parse(path, out)
  local repo = { path = path, changed = 0, new = 0, conflicts = 0, stashes = 0, behind = 0 }
  local oid, ahead, remotes, unpushed
  for line in out:gmatch("[^\n]+") do
    local kind = line:sub(1, 2)
    if kind == "1 " or kind == "2 " then repo.changed = repo.changed + 1
    elseif kind == "? " then repo.new = repo.new + 1
    elseif kind == "u " then repo.conflicts = repo.conflicts + 1
    else
      oid = oid or line:match("^# branch%.oid (%x+)")
      repo.branch = repo.branch or line:match("^# branch%.head (.+)")
      repo.stashes = tonumber(line:match("^# stash (%d+)")) or repo.stashes
      local a, b = line:match("^# branch%.ab %+(%d+) %-(%d+)")
      if a then ahead, repo.behind = tonumber(a), tonumber(b) end
      remotes = remotes or tonumber(line:match("^@remotes%s+(%d+)"))
      unpushed = unpushed or tonumber(line:match("^@unpushed (%d+)"))
      local remote = line:match("^@url (.+)")
      if remote then repo.url = web_url(remote) end
      repo.last = repo.last or tonumber(line:match("^@last (%d+)"))
    end
  end
  if repo.branch == "(detached)" then repo.branch = "detached " .. (oid or "?"):sub(1, 7) end
  repo.no_remote = remotes == 0
  -- Without an upstream branch, count the commits that are on no remote branch.
  repo.unpushed = repo.no_remote and 0 or ahead or unpushed or 0
  return repo
end

local GROUPS = { "To commit or push", "On another branch", "Up to date" }
local function group(repo)
  if repo.error or repo.changed + repo.new + repo.conflicts + repo.unpushed > 0 then return 1 end
  if not MAIN_BRANCHES[repo.branch] then return 2 end
  return 3
end

local open_blocks = {} -- this plugin's blocks, as keys
local repos -- the last results, sorted; nil until the first check
local notice -- why the repos couldn't be listed
local checking, checked_at = false, nil

local function redraw_all()
  for block in pairs(open_blocks) do block:redraw() end
end

-- What the keys asked for. The plugin's timers run one at a time, so a timer for a key would
-- wait for a check to finish. Instead the check runs these while it waits for git.
local pending = {}
local function run_pending()
  while pending[1] do table.remove(pending, 1)() end
end
local function soon(fn)
  pending[#pending + 1] = fn
  rex.after(0, run_pending)
end

-- Waits for a command from rex.exec.start. Returns its result, or nil if it took too long.
local function wait_for(handle, seconds)
  local deadline = rex.time.now() + seconds
  repeat
    local r = handle:wait(0.1)
    if r then return r end
    run_pending()
  until rex.time.now() > deadline
  handle:kill()
end

-- Returns the repos' paths, or nil and an error.
local function find_repos()
  local argv = { "fd", "--hidden", "--no-ignore", "--prune", "--max-depth", tostring(MAX_DEPTH),
    "--exclude", "node_modules", "--type", "d", "--type", "f", "^\\.git$" }
  for _, root in ipairs(ROOTS) do argv[#argv + 1] = root end
  local handle, err = rex.exec.start(argv)
  if not handle then return nil, err end
  local r = wait_for(handle, 20)
  if not r then return nil, "it took too long" end
  if r.code ~= 0 then return nil, r.stderr end
  local paths = {}
  for path in r.stdout:gmatch("[^\n]+") do paths[#paths + 1] = path:match("^(.*)/%.git/?$") end
  return paths
end

local function by_group(a, b)
  local ga, gb = group(a), group(b)
  if ga ~= gb then return ga < gb end
  if (a.last or 0) ~= (b.last or 0) then return (a.last or 0) > (b.last or 0) end
  return a.path < b.path
end

local function check()
  local paths, err = find_repos()
  if not paths then
    notice = "Couldn't look for repos: " .. tostring(err)
    return
  end
  local found = {}
  for first = 1, #paths, AT_ONCE do
    local started = {}
    for i = first, math.min(#paths, first + AT_ONCE - 1) do
      started[#started + 1] = { path = paths[i], handle = rex.exec.start({ "sh", "-c", CHECK, "sh", paths[i] }) }
    end
    for _, s in ipairs(started) do
      local r = s.handle and wait_for(s.handle, 30)
      if r and r.code == 0 then
        found[#found + 1] = parse(s.path, r.stdout)
      else
        local why = r and ((r.stderr or ""):match("fatal: ([^\n]+)") or "git failed") or "git took too long"
        found[#found + 1] = { path = s.path, error = why }
      end
    end
  end
  table.sort(found, by_group)
  repos, notice = found, nil
end

-- Checks in the background, once for every open block. Works from any callback.
local function refresh()
  if checking or not next(open_blocks) then return end
  checking = true
  redraw_all()
  rex.after(0, function()
    local ok, err = pcall(check) -- so that an error can't leave checking set
    if not ok then notice = "The check failed: " .. tostring(err) end
    checking, checked_at = false, rex.time.now()
    redraw_all()
  end)
end

-- How long until the next check by itself, counted from the end of the last one.
local function seconds_left()
  if not checked_at then return 0 end
  return math.max(0, math.ceil(checked_at + CHECK_SECONDS - rex.time.now()))
end

rex.every(1, function()
  if seconds_left() == 0 then refresh() end
  redraw_all() -- for the countdown
end)

local function age(t)
  if not t then return "" end
  local s = math.max(0, os.time() - t)
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  if s < 365 * 86400 then return math.floor(s / 86400) .. "d" end
  return math.floor(s / 86400 / 365) .. "y"
end

-- "/host/DATA/repos/calibre" -> "calibre"
local function repo_name(path) return path:match("([^/]+)$") or path end

-- What there is to say about a repo, as a list of { text, colour }.
local function notes(repo)
  if repo.error then return { { repo.error, "red" } } end
  local found = {}
  local function add(count, text, color)
    if count > 0 then found[#found + 1] = { count .. " " .. text, color } end
  end
  add(repo.conflicts, repo.conflicts == 1 and "conflict" or "conflicts", "red")
  add(repo.changed, "changed", "yellow")
  add(repo.new, "new", "yellow")
  add(repo.unpushed, "unpushed", "blue")
  add(repo.behind, "behind", "dim")
  add(repo.stashes, repo.stashes == 1 and "stash" or "stashes", "dim")
  if repo.no_remote then found[#found + 1] = { "no remote", "dim" } end
  return found
end

local AGE_W = 4

local function draw_repo(line, repo, name_w, branch_w, is_selected)
  local look = list.start(line, is_selected)
  line:print(3, 1, look.text(list.cut(repo_name(repo.path), name_w)))
  local x = 3 + name_w + 1
  if repo.branch then
    local s = MAIN_BRANCHES[repo.branch] and look.dim or look.blue
    line:print(x, 1, s(list.cut(repo.branch, branch_w)))
  end
  x = x + branch_w + 1
  local last = line.width - AGE_W - 1 -- the last column for the notes
  for i, note in ipairs(notes(repo)) do
    if i > 1 then x = x + 2 end
    local room = last - x + 1
    -- Cut the first one short if need be, and leave out others that don't fit.
    if room < 1 or (i > 1 and rex.text.width(note[1]) > room) then break end
    local text = list.cut(note[1], room)
    line:print(x, 1, look[note[2]](text))
    x = x + rex.text.width(text)
  end
  local a = age(repo.last)
  line:print(line.width - #a + 1, 1, look.dim(a))
end

-- The index of the selected repo, or 1 when it's gone.
local function selected_index(self)
  for i, repo in ipairs(repos or {}) do
    if repo.path == self.state.selected then return i end
  end
  return 1
end

local function move(delta)
  return function(self)
    if not repos or #repos == 0 then return end
    self.cache.notice = nil
    self.state.selected = repos[(selected_index(self) - 1 + delta) % #repos + 1].path
  end
end

-- Runs fn(repo, own, all) for the selected repo, and shows the message it returns, if any.
-- all is every block, from panes.all(), and own is this one.
local function act(fn)
  return function(self)
    local repo = (repos or {})[selected_index(self)]
    if not repo then return end
    soon(function()
      local all, own = panes.all(), nil
      for _, b in ipairs(all) do
        if b.block_id == self.id then own = b end
      end
      self.cache.notice = own and fn(repo, own, all) or nil
      if open_blocks[self] then self:redraw() end
    end)
  end
end

local function is_terminal(b) return b.creator_name == "com.superlogical.terminal" end

-- The repo that a folder is in: the deepest one, as a repo can be inside another.
local function repo_of(folder)
  local best
  for _, repo in ipairs(repos or {}) do
    local inside = folder == repo.path or folder:sub(1, #repo.path + 1) == repo.path .. "/"
    if inside and (not best or #repo.path > #best.path) then best = repo end
  end
  return best
end

-- Shows a pane whose program or shell is in the repo: one in this tab if there is one, else
-- in this session, else in any.
local go_to_pane = act(function(repo, own, all)
  local best, best_rank
  for _, b in ipairs(all) do
    if is_terminal(b) then
      local h = rex.block(b.block_id)
      local p = h and h:call("process", {}) or {}
      local folder = (p.foreground or {}).cwd or (p.child or {}).cwd
      local at = folder and repo_of(folder)
      if at and at.path == repo.path then
        local rank = b.window_id == own.window_id and 1 or b.session_id == own.session_id and 2 or 3
        if not best or rank < best_rank then best, best_rank = b, rank end
      end
    end
  end
  if not best then return "No pane is in " .. repo_name(repo.path) .. ". Press s for a new one." end
  return panes.show(own, best)
end)

-- Splits the biggest terminal in this tab, as this pane may be too small to share.
local open_shell = act(function(repo, own, all)
  local anchor, area, columns, rows = own.block_id, 0, 0, 1
  for _, b in ipairs(all) do
    if is_terminal(b) and b.window_id == own.window_id then
      local h = rex.block(b.block_id)
      local size = h and h:call("size", {}) or {}
      local w, r = size.columns or 0, size.rows or 0
      if w * r > area then anchor, area, columns, rows = b.block_id, w * r, w, r end
    end
  end
  local ok, err = rex.session.new_split({
    session_id = own.session_id,
    anchor_id = anchor,
    -- Side by side if it's wide, else below. A character is about twice as tall as it is wide.
    direction = columns > rows * 2.5 and "horizontal" or "vertical",
    side = "after",
    focus = true,
    layout = { block = { flavor = "com.superlogical.terminal.shell", options = { cwd = repo.path } } },
  })
  if not ok then return "Couldn't open a pane: " .. tostring(err) end
end)

local open_remote = act(function(repo, own)
  if not repo.url then return repo_name(repo.path) .. " has no remote with a web page." end
  return panes.ask_app(own, "client.url.open", { url = repo.url })
end)

rex.block_type {
  name = "com.harrisonrodgers.git.overview",
  title = "Git",
  description = "Every git repo's branch, uncommitted files and unpushed commits, the ones that need you first.",

  create = function(self)
    open_blocks[self] = true
    refresh()
  end,
  close = function(self) open_blocks[self] = nil end, -- redrawing a closed block is an error

  on = {
    focus = function(self, ev)
      if ev.focused and checked_at and rex.time.now() - checked_at > FOCUS_SECONDS then refresh() end
    end,
  },
  -- repeats: also run while the key is held.
  methods = {
    select_next = {
      title = "Select Next Repo", description = "Move the selection down, or from the last one to the first.",
      keys = { "j", "down" }, repeats = true, run = move(1),
    },
    select_previous = {
      title = "Select Previous Repo", description = "Move the selection up, or from the first one to the last.",
      keys = { "k", "up" }, repeats = true, run = move(-1),
    },
    go_to_pane = {
      title = "Go to Repo's Pane", description = "Show a pane that is in the selected repo.",
      keys = "o", run = go_to_pane,
    },
    open_shell = {
      title = "Open Shell in Repo", description = "Open a shell in the selected repo, in a new pane.",
      keys = "s", run = open_shell,
    },
    open_remote = {
      title = "Open Repo's Web Page", description = "Open the selected repo's remote in the browser.",
      keys = "w", run = open_remote,
    },
    refresh = {
      title = "Check Repos Again", description = "Check every repo now, without fetching.",
      keys = "r", run = refresh,
    },
  },

  draw = function(self, frame)
    local look = list.look()
    local body, footer = frame:cut_bottom(1)
    local lines, name_w, branch_w = {}, 1, 1
    local current, selected = selected_index(self), 1
    for i, repo in ipairs(repos or {}) do
      local g = group(repo)
      if i == 1 or g ~= group(repos[i - 1]) then lines[#lines + 1] = { title = GROUPS[g] } end
      lines[#lines + 1] = { repo = repo }
      if i == current then selected = #lines end
      name_w = math.max(name_w, rex.text.width(repo_name(repo.path)))
      branch_w = math.max(branch_w, rex.text.width(repo.branch or ""))
    end
    -- Leave some of the width for what follows the name and the branch.
    name_w = math.min(name_w, math.max(8, math.floor(body.width * 0.35)))
    branch_w = math.min(branch_w, math.max(6, math.floor(body.width * 0.25)))

    local message = self.cache.notice or notice
    if message then
      footer:print(1, 1, look.red(list.cut(message, footer.width)))
    else
      footer:hints {
        { key = "j/k", label = "move" },
        { key = "o", label = "open" },
        { key = "s", label = "shell" },
        { key = "w", label = "web" },
        { key = "r", label = checking and "refreshing..." or "refresh (auto in " .. seconds_left() .. "s)" },
      }
    end
    if #lines == 0 then
      body:print(1, 1, look.dim(repos and "No git repos under " .. table.concat(ROOTS, ", ") .. "." or "Looking for repos..."))
      return
    end
    -- Scroll just far enough to show the selected repo.
    local offset = math.max(0, selected - body.height)
    for i = offset + 1, math.min(#lines, offset + body.height) do
      local line
      line, body = body:cut_top(1)
      if lines[i].title then
        line:print(1, 1, look.title(list.cut(lines[i].title, line.width)))
      else
        draw_repo(line, lines[i].repo, name_w, branch_w, i == selected)
      end
    end
  end,
}
