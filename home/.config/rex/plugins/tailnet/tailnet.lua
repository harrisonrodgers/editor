-- Tailnet: the devices on this machine's Tailscale network, the online ones first, with how
-- each is reached and which of them run Rex.
--
--   j/k or up/down  move    g/G  first/last    click, wheel  select
--   s or enter  open an ssh shell on the device, in a new pane
--   x  open a Rex shell on it, in a new pane. Adds it to Rex's hosts first if need be
--   a  only add it to Rex's hosts
--   p  ping it    y  yank (copy) its name    i  show/hide its details
--   /  filter by name, owner, OS or address (esc clears it)
--   R  show only the ones with Rex    o  hide/show the offline ones    r  check again now
--
-- The devices come from the tailscale command, so that has to work on the machine that runs
-- this plugin. Rex's built-in Tailscale isn't enough: it doesn't say which devices there are.

local panes = require("plugins.shared.panes")
local list = require("plugins.shared.list")

-- Where to look for the tailscale command. The first one that exists is used. Each is a list,
-- so that it can also be a command on another machine: { "ssh", "mac", "tailscale" }.
local COMMANDS = {
  { "tailscale" },
  { "/opt/homebrew/bin/tailscale" },
  { "/usr/local/bin/tailscale" },
  { "/Applications/Tailscale.app/Contents/MacOS/Tailscale" },
}
local CHECK_SECONDS = 5
local REX_SECONDS = 60 -- how often to ask the online devices if they run Rex
local REX_TIMEOUT = 4
local AT_ONCE = 16 -- how many devices to ask at the same time
local NO_REX = { iOS = true, android = true, tvOS = true } -- systems that no Rex server runs on
local HISTORY = 8 -- how many checks the traffic graph covers

local open_blocks = {} -- this plugin's blocks, as keys
local devices -- the last results, sorted; nil until the first check
local tailnet = "" -- its name
local problem -- why the last check failed. The devices are then from the one before
local checking, checked_at, rex_checked_at = false, nil, nil
local runs_rex = {} -- by device ID
local traffic = {} -- by device ID: { total, at, rates }

local function redraw_all()
  for block in pairs(open_blocks) do block:redraw() end
end

-- What the keys asked for. The plugin's timers run one at a time, so a timer for a key would
-- wait for a check to finish. Instead the check runs these while it waits for a command.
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

local function run(command, seconds)
  local handle, err = rex.exec.start(command)
  if not handle then return nil, tostring(err) end
  local r = wait_for(handle, seconds)
  if not r then return nil, "it took too long" end
  return r
end

local command -- the one of COMMANDS that exists
local function find_command()
  for _, c in ipairs(COMMANDS) do
    local r = rex.exec({ "sh", "-c", 'command -v "$1"', "sh", c[1] }, { timeout = 5 })
    if r and r.code == 0 then return c end
  end
end

-- Runs tailscale with these arguments. Returns its result, or nil and an error.
local function tailscale(args, seconds)
  command = command or find_command()
  if not command then return nil, "there's no tailscale command on this machine" end
  -- The Mac app's program is also its command. Without a terminal it would start as the app,
  -- and never answer, unless this is set.
  local full = table.move(command, 1, #command, 3, { "env", "TAILSCALE_BE_CLI=1" })
  return run(table.move(args, 1, #args, #full + 1, full), seconds)
end

local function first_line(text) return (text or ""):match("[^\r\n]+") end

-- A time in the status, or nil if it's missing or the zero time, year 1.
local function parse_time(text)
  local t = text and rex.time.parse(text)
  return t and t > 0 and t or nil
end

local function has(text) return text ~= nil and text ~= "" end

-- How the device is reached, and the colour to show that in.
local function path_of(peer)
  if has(peer.CurAddr) then return "direct", "green" end
  if has(peer.PeerRelay) then return "peer relay", "yellow" end
  if peer.Active and has(peer.Relay) then return "relay " .. peer.Relay, "yellow" end
  return "idle", "dim"
end

-- One device of `tailscale status --json`.
local function parse_device(peer, users, suffix, is_self)
  local dns = (peer.DNSName or ""):gsub("%.$", "")
  -- A device that's shared from another tailnet keeps its full name.
  local short = suffix ~= "" and dns:sub(-#suffix - 1) == "." .. suffix and dns:sub(1, -#suffix - 2) or dns
  local tags = peer.Tags or {}
  local user = users[tostring(peer.UserID)] or {}
  local owner = tags[1] or (user.LoginName or ""):match("^[^@]+") or ""
  local path, color = path_of(peer)
  if is_self then path, color = "this device", "dim" end
  return {
    id = peer.ID or peer.PublicKey or dns,
    name = short ~= "" and short or peer.HostName or "?",
    dns = dns,
    owner = owner,
    account = user.LoginName,
    tags = tags,
    os = peer.OS or "",
    addresses = peer.TailscaleIPs or {},
    is_self = is_self,
    online = is_self or peer.Online == true,
    path = path,
    path_color = color,
    endpoint = has(peer.CurAddr) and peer.CurAddr or nil,
    last_seen = parse_time(peer.LastSeen),
    received = peer.RxBytes or 0,
    sent = peer.TxBytes or 0,
    is_exit = peer.ExitNode == true,
    offers_exit = peer.ExitNodeOption == true,
  }
end

-- Adds this check's traffic to the device's history, and sets its rates: bytes per second in
-- the last checks, the newest last.
local function add_traffic(d, now)
  local total, known = d.received + d.sent, traffic[d.id]
  local rates = known and known.rates or {}
  if known and now > known.at then
    -- The counters start again when Tailscale does.
    rates[#rates + 1] = math.max(0, total - known.total) / (now - known.at)
    if #rates > HISTORY then table.remove(rates, 1) end
  end
  d.rates = rates
  return { total = total, at = now, rates = rates }
end

-- "ssh://me@studio:22/x" -> "studio"
local function host_name(endpoint)
  local rest = endpoint:gsub("^%a[%w+.-]*://", ""):gsub("[/?#].*$", ""):gsub("^.*@", "")
  return (rest:match("^%[(.-)%]") or rest:gsub(":%d+$", "")):lower()
end

-- Sets each device's host: its entry in Rex's list of hosts, if it has one.
local function match_hosts(found)
  local by_name = {}
  for _, host in ipairs((rex.call("hosts.list", {}) or {}).hosts or {}) do
    for _, endpoint in ipairs(host.endpoints or {}) do
      local name = host_name(endpoint)
      by_name[name] = by_name[name] or host
    end
  end
  for _, d in ipairs(found) do
    d.host = by_name[d.dns:lower()] or by_name[d.name:lower()]
    for _, address in ipairs(d.addresses) do d.host = d.host or by_name[address:lower()] end
  end
end

-- This device, the online ones by name, then the offline ones, the last seen first.
local function in_order(a, b)
  if a.is_self ~= b.is_self then return a.is_self end
  if a.online ~= b.online then return a.online end
  if not a.online and a.last_seen ~= b.last_seen then return (a.last_seen or 0) > (b.last_seen or 0) end
  if a.name ~= b.name then return a.name < b.name end
  return a.id < b.id
end

-- Returns the devices and the tailnet's name, or nil and an error.
local function read_devices()
  local r, err = tailscale({ "status", "--json" }, 10)
  if not r then return nil, err end
  local ok, status = pcall(rex.json.decode, r.stdout or "")
  if not ok or type(status) ~= "table" then
    return nil, first_line(r.stderr) or "it didn't answer with JSON"
  end
  if status.BackendState ~= "Running" then
    local why = { NeedsLogin = "it's signed out", Stopped = "it's turned off", NeedsMachineAuth = "it needs approval" }
    return nil, why[status.BackendState] or "its state is " .. tostring(status.BackendState)
  end
  local network, users = status.CurrentTailnet or {}, status.User or {}
  local suffix = network.MagicDNSSuffix or status.MagicDNSSuffix or ""
  local found = {}
  if status.Self then found[1] = parse_device(status.Self, users, suffix, true) end
  for _, peer in pairs(status.Peer or {}) do
    local d = parse_device(peer, users, suffix, false)
    -- Leave out what isn't a device of anyone's: Mullvad's exit nodes, and those that are
    -- only there because something is shared with them.
    local is_mullvad = false
    for _, tag in ipairs(d.tags) do is_mullvad = is_mullvad or tag == "tag:mullvad-exit-node" end
    if not is_mullvad and not peer.ShareeNode then found[#found + 1] = d end
  end
  return found, has(suffix) and suffix or network.Name or ""
end

-- Asks the online devices whether they run Rex. Its server answers "426 Upgrade Required" to
-- a plain request for its API, without a sign-in. Only finds servers on the tailnet itself,
-- not those that are reached over ssh.
local function look_for_rex(found)
  local ask = {}
  for _, d in ipairs(found) do
    if d.online and not d.is_self and d.dns:find(".", 1, true) and not NO_REX[d.os] then ask[#ask + 1] = d end
  end
  for first = 1, #ask, AT_ONCE do
    local started = {}
    for i = first, math.min(#ask, first + AT_ONCE - 1) do
      local url = "https://" .. ask[i].dns .. "/api/control"
      started[#started + 1] = {
        id = ask[i].id,
        handle = rex.exec.start({ "curl", "-s", "-o", "/dev/null", "-m", tostring(REX_TIMEOUT), "-w", "%{http_code}", url }),
      }
    end
    for _, s in ipairs(started) do
      local r = s.handle and wait_for(s.handle, REX_TIMEOUT + 1)
      runs_rex[s.id] = r ~= nil and r.stdout == "426"
    end
  end
end

local function check()
  local found, name = read_devices()
  if not found then
    problem = "Can't ask Tailscale: " .. name .. "."
    return
  end
  problem, tailnet = nil, name
  local now, kept = rex.time.now(), {}
  for _, d in ipairs(found) do kept[d.id] = add_traffic(d, now) end
  traffic = kept -- without the devices that are gone
  match_hosts(found)
  table.sort(found, in_order)
  devices = found
  redraw_all()
  if not rex_checked_at or now - rex_checked_at >= REX_SECONDS then
    rex_checked_at = now
    look_for_rex(found)
  end
end

-- Checks in the background, once for every open block. Works from any callback.
local function refresh()
  if checking or not next(open_blocks) then return end
  checking = true
  rex.after(0, function()
    local ok, err = pcall(check) -- so that an error can't leave checking set
    if not ok then problem = "The check failed: " .. tostring(err) end
    checking, checked_at = false, rex.time.now()
    redraw_all()
  end)
end

rex.every(1, function()
  if not checked_at or rex.time.now() - checked_at >= CHECK_SECONDS then refresh() end
end)

-- "3d", for a time in the past.
local function ago(t)
  local s = math.max(0, rex.time.now() - t)
  if s < 60 then return "now" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  if s < 365 * 86400 then return math.floor(s / 86400) .. "d" end
  return math.floor(s / 86400 / 365) .. "y"
end

-- "1.2M", for a number of bytes.
local function bytes(n)
  local units, i = { "B", "K", "M", "G", "T" }, 1
  while n >= 1000 and i < #units do n, i = n / 1024, i + 1 end
  return (i > 1 and n < 10 and "%.1f%s" or "%.0f%s"):format(n, units[i])
end

local BARS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

-- The traffic of the last checks as bars, the highest one full, or "" if there was none.
local function graph(rates)
  local most, bars = 0, {}
  for _, rate in ipairs(rates) do most = math.max(most, rate) end
  if most == 0 then return "" end
  for i, rate in ipairs(rates) do bars[i] = rate == 0 and " " or BARS[math.max(1, math.ceil(rate / most * #BARS))] end
  return (" "):rep(HISTORY - #rates) .. table.concat(bars)
end

local function path_text(d)
  if d.online then return d.path end
  return "offline" .. (d.last_seen and " " .. ago(d.last_seen) or "")
end

local function rex_text(d)
  if d.host then return "★ " .. d.host.label end
  return runs_rex[d.id] and "rex" or ""
end

local function matches(d, filter)
  if filter == "" then return true end
  local text = table.concat({ d.name, d.dns, d.owner, d.account or "", d.os, table.concat(d.addresses, " "), table.concat(d.tags, " ") }, " ")
  return text:lower():find(filter:lower(), 1, true) ~= nil
end

-- The devices that a block shows.
local function shown(self)
  local found = {}
  for _, d in ipairs(devices or {}) do
    local wanted = not (self.state.hide_offline and not d.online)
      and not (self.state.only_rex and not (runs_rex[d.id] or d.host))
      and matches(d, self.state.filter or "")
    if wanted then found[#found + 1] = d end
  end
  return found
end

-- The row of the selected device in shown(), or 1 when it isn't there.
local function selected_index(self, found)
  for i, d in ipairs(found) do
    if d.id == self.state.selected then return i end
  end
  return 1
end

local function select_at(self, find)
  local found = shown(self)
  if #found == 0 then return end
  self.cache.notice = nil
  self.state.selected = found[find(selected_index(self, found), #found)].id
end

local function move(delta)
  return function(self)
    select_at(self, function(i, count) return (i - 1 + delta) % count + 1 end)
  end
end

local function say(self, text, color)
  self.cache.notice = text and { text = text, color = color or "red" }
  if open_blocks[self] then self:redraw() end
end

-- Runs fn(device, self) for the selected device, where it can reach every session and take a
-- while. Shows the message and its colour that fn returns, if any.
local function act(doing, fn)
  return function(self)
    local found = shown(self)
    local d = found[selected_index(self, found)]
    if not d then return end
    say(self, doing and doing:format(d.name), "dim")
    soon(function()
      local ok, text, color = pcall(fn, d, self)
      if ok then say(self, text, color) else say(self, "That failed: " .. tostring(text)) end
    end)
  end
end

-- The name to give to ssh, or nil if there's none that is safe on a command line.
local function ssh_name(d)
  for _, name in ipairs({ d.dns, d.addresses[1] or "" }) do
    if name:match("^%w[%w.:-]*$") then return name end
  end
end

-- Opens a terminal beside this block. Returns an error message if it fails.
local function open_terminal(self, block)
  block.flavor = "com.superlogical.terminal.shell"
  local all, own = panes.all(), nil
  for _, b in ipairs(all) do
    if b.block_id == self.id then own = b end
  end
  if not own then return "Can't find this pane." end
  return panes.split(own, all, block)
end

local open_ssh = act(nil, function(d, self)
  if d.is_self then return "That's this device." end
  local name = ssh_name(d)
  if not name then return d.name .. " has no name or address to connect to." end
  return open_terminal(self, { label = d.name, options = { command = { "ssh", name } } })
end)

-- The device's entry in Rex's hosts, which is added if need be. Returns nil and an error
-- message if it can't be.
local function ensure_host(d)
  if d.is_self then return nil, "That's this device." end
  if d.host then return d.host end
  if not d.online then return nil, d.name .. " is offline." end
  local endpoint
  if runs_rex[d.id] then
    endpoint = "https://" .. d.dns
  else
    local name = ssh_name(d)
    if not name then return nil, d.name .. " has no name or address to connect to." end
    -- A login shell, as Rex may be on the PATH only there. Can't ask for a password here.
    local r, err = run({ "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", name, 'exec "$SHELL" -lc "command -v rex"' }, 15)
    if not r then return nil, "Can't ssh to " .. d.name .. ": " .. err .. "." end
    if r.code == 255 then return nil, "Can't ssh to " .. d.name .. ": " .. (first_line(r.stderr) or "it failed") end
    if r.code ~= 0 then return nil, "There's no Rex on " .. d.name .. "." end
    endpoint = "ssh://" .. (name:find(":", 1, true) and "[" .. name .. "]" or name)
  end
  local added, err = rex.call("hosts.put", { host = { label = d.name, endpoints = { endpoint } } })
  if not added then return nil, "Can't add " .. d.name .. " to Rex's hosts: " .. tostring(err) end
  d.host = added.host
  return d.host, nil, true
end

local open_rex = act("Connecting to %s...", function(d, self)
  local host, err = ensure_host(d)
  if not host then return err end
  return open_terminal(self, { label = d.name, host = host.id })
end)

local add_host = act("Looking for Rex on %s...", function(d)
  local host, err, is_new = ensure_host(d)
  if not host then return err end
  return (is_new and "Added " or "Already there: ") .. host.label .. ". Try rex -S " .. host.label, "dim"
end)

local ping = act("Pinging %s...", function(d)
  if d.is_self then return "That's this device." end
  local address = d.addresses[1]
  if not address then return d.name .. " has no address." end
  -- The first answers can come through a relay, while a direct path is being set up.
  local r, err = tailscale({ "ping", "--c", "3", "--timeout", "2s", address }, 12)
  if not r then return "Can't ping " .. d.name .. ": " .. err .. "." end
  local via, time
  for line in (r.stdout or ""):gmatch("[^\n]+") do
    local v, t = line:match("^pong from .- via (.+) in ([%d.]+%a+)")
    if v then via, time = v, t end
  end
  if not via then return "No answer from " .. d.name .. "." end
  return ("%s answered in %s via %s"):format(d.name, time, via), "dim"
end)

local function yank(self)
  local found = shown(self)
  local d = found[selected_index(self, found)]
  if not d then return end
  local text = d.dns ~= "" and d.dns or d.addresses[1] or d.name
  self:copy(text)
  say(self, "Copied " .. text, "dim")
end

local function toggle(name)
  return function(self) self.state[name] = not self.state[name] or nil end
end

local function set_filter(self, text)
  self.state.filter = text ~= "" and text or nil
end

-- While the filter is being typed, the keys belong to it instead of to the methods.
local function not_typing(self) return not self.cache.typing end

local function filter_key(self, ev)
  if not self.cache.typing then return end
  local field = self.cache.field
  if ev.key == "enter" then
    self.cache.typing = false
  elseif ev.key == "esc" or ev.key == "escape" then
    self.cache.typing, field.text = false, ""
    set_filter(self, "")
  elseif ev.key == "down" then
    move(1)(self)
  elseif ev.key == "up" then
    move(-1)(self)
  elseif field:key(ev) then
    set_filter(self, field.text)
  end
end

-- Which optional columns fit, the most useful first.
local COLUMNS = { "rex", "owner", "address", "os", "traffic" }
local GAP = 2

-- Works out the columns' widths for a pane this wide. A column that isn't there has none.
local function layout(found, width)
  local w = { name = 4, path = 4, rex = 0, owner = 0, address = 0, os = 0, traffic = 0 }
  for _, d in ipairs(found) do
    w.name = math.max(w.name, rex.text.width(d.name))
    w.path = math.max(w.path, rex.text.width(path_text(d)))
    w.rex = math.max(w.rex, rex.text.width(rex_text(d)))
    w.owner = math.max(w.owner, rex.text.width(d.owner))
    w.address = math.max(w.address, rex.text.width(d.addresses[1] or ""))
    w.os = math.max(w.os, rex.text.width(d.os))
    if graph(d.rates) ~= "" then w.traffic = HISTORY end
  end
  w.name = math.min(w.name, math.max(8, math.floor(width * 0.4)))
  w.owner, w.rex = math.min(w.owner, 20), math.min(w.rex, 20)
  local room = width - 2 - w.name - GAP - w.path
  for _, name in ipairs(COLUMNS) do
    if w[name] > 0 and w[name] + GAP <= room then room = room - w[name] - GAP else w[name] = 0 end
  end
  return w
end

local function draw_device(line, d, w, is_selected)
  local look = list.start(line, is_selected)
  local x = 3
  local function column(width, text, style)
    if width == 0 or x > line.width then return end
    line:print(x, 1, style(list.cut(text, math.min(width, line.width - x + 1))))
    x = x + width + GAP
  end
  column(w.name, d.name, d.online and look.text or look.dim)
  column(w.owner, d.owner, look.dim)
  column(w.os, d.os, look.dim)
  column(w.address, d.addresses[1] or "", look.dim)
  column(w.path, path_text(d), d.online and look[d.path_color] or look.dim)
  column(w.traffic, graph(d.rates), look.blue)
  column(w.rex, rex_text(d), look.bold_blue)
end

-- What there is to say about a device, as a list of { name, text }.
local function details(d)
  local rate = d.rates[#d.rates] or 0
  local state = path_text(d)
  if d.online and d.endpoint then state = state .. ", " .. d.endpoint end
  if d.is_exit then state = state .. ", in use as exit node"
  elseif d.offers_exit then state = state .. ", can be an exit node" end
  local has_rex = d.host and "in Rex's hosts as " .. d.host.label .. " (" .. table.concat(d.host.endpoints or {}, ", ") .. ")"
    or runs_rex[d.id] and "yes, on the tailnet"
    or d.is_self and "this server" or "not on the tailnet; x and a also look over ssh"
  return {
    { "name", d.dns ~= "" and d.dns or d.name },
    { "address", table.concat(d.addresses, "  ") },
    { "owner", table.concat(d.tags, " ") .. (#d.tags == 0 and (d.account or "") or "") },
    { "path", state },
    { "traffic", ("%s in, %s out, %s/s now"):format(bytes(d.received), bytes(d.sent), bytes(rate)) },
    { "rex", has_rex },
  }
end

local MIN_LIST = 6 -- leave the details out if the list would get fewer lines than this

local function draw_header(self, line, found)
  local look = list.look()
  if self.cache.typing then
    local x = line:print(1, 1, look.title("Filter "))
    local _, box = line:cut_left(x - 1)
    box:field(self.cache.field)
    return
  end
  local online = 0
  for _, d in ipairs(devices or {}) do online = online + (d.online and 1 or 0) end
  local parts = { online .. "/" .. #(devices or {}) .. " online" }
  if self.state.filter then parts[#parts + 1] = "filter: " .. self.state.filter end
  if self.state.only_rex then parts[#parts + 1] = "only rex" end
  if self.state.hide_offline then parts[#parts + 1] = "offline hidden" end
  if self.state.filter or self.state.only_rex then parts[#parts + 1] = #found .. " shown" end
  local x = line:print(1, 1, look.title(list.cut(tailnet ~= "" and tailnet or "Tailnet", line.width)))
  local room = line.width - x - 1
  if devices and room > 8 then line:print(x + 2, 1, look.dim(list.cut(table.concat(parts, " · "), room))) end
end

local function draw(self, frame)
  local look = list.look()
  local found = shown(self)
  local current = selected_index(self, found)
  local header, body, footer
  header, body = frame:cut_top(1)
  body, footer = body:cut_bottom(1)
  draw_header(self, header, found)

  local notice = self.cache.notice or problem and { text = problem, color = "red" }
  if notice then
    footer:print(1, 1, look[notice.color](list.cut(notice.text, footer.width)))
  elseif self.cache.typing then
    footer:hints { { key = "enter", label = "done" }, { key = "esc", label = "clear" } }
  else
    footer:hints {
      { key = "j/k", label = "move" },
      { key = "s", label = "ssh" },
      { key = "x", label = "rex shell" },
      { key = "a", label = "add host" },
      { key = "p", label = "ping" },
      { key = "/", label = "filter" },
      { key = "y", label = "yank" },
      { key = "i", label = "details" },
      { key = "R", label = "only rex" },
      { key = "o", label = "offline" },
      { key = "r", label = "refresh" },
    }
  end

  self.cache.rows = {} -- the device on each line of the pane, for clicks
  if #found == 0 then
    local text = devices and "No devices to show." or problem and "" or "Asking Tailscale..."
    body:print(1, 1, look.dim(text))
    return
  end

  if not self.state.details_hidden then
    local lines = details(found[current])
    if body.height - #lines - 1 >= MIN_LIST then
      local box
      body, box = body:cut_bottom(#lines + 1)
      for i, l in ipairs(lines) do
        box:print(1, i + 1, look.dim(l[1]))
        if box.width > 10 then box:print(10, i + 1, look.text(list.cut(l[2], box.width - 9))) end
      end
    end
  end

  local rows, selected = {}, 1
  for i, d in ipairs(found) do
    if i == 1 or d.online ~= found[i - 1].online then rows[#rows + 1] = { title = d.online and "Online" or "Offline" } end
    rows[#rows + 1] = { device = d }
    if i == current then selected = #rows end
  end
  local w = layout(found, body.width)
  -- Scroll just far enough to show the selected device.
  local offset = math.max(0, selected - body.height)
  for i = offset + 1, math.min(#rows, offset + body.height) do
    local line
    line, body = body:cut_top(1)
    if rows[i].title then
      line:print(1, 1, look.title(rows[i].title))
    else
      self.cache.rows[i - offset + 1] = rows[i].device.id -- + 1 for the header
      draw_device(line, rows[i].device, w, i == selected)
    end
  end
end

rex.block_type {
  name = "com.harrisonrodgers.tailnet.devices",
  title = "Tailnet",
  description = "The devices on this machine's Tailscale network, how each is reached, and which run Rex.",

  create = function(self)
    open_blocks[self] = true
    self.cache.field = rex.tui.field { text = self.state.filter or "" }
    refresh()
  end,
  close = function(self) open_blocks[self] = nil end, -- redrawing a closed block is an error

  key = filter_key,
  on = {
    paste = function(self, ev)
      if not self.cache.typing then return end
      self.cache.field.text = self.cache.field.text .. (ev.text or ""):gsub("%c", "")
      set_filter(self, self.cache.field.text)
    end,
    mouse = function(self, ev)
      if ev.kind == "wheel" and (ev.dy or 0) ~= 0 then
        -- Stops at the ends, unlike the keys.
        select_at(self, function(i, count) return math.max(1, math.min(count, i + (ev.dy > 0 and 1 or -1))) end)
      elseif ev.kind == "press" and ev.button == "left" then
        local id = (self.cache.rows or {})[ev.y]
        if id then self.state.selected, self.cache.notice = id, nil end
      end
      self:redraw()
    end,
  },

  -- repeats: also run while the key is held.
  methods = {
    select_next = {
      title = "Select Next Device", description = "Move the selection down, or from the last one to the first.",
      keys = { "j", "down" }, repeats = true, when = not_typing, run = move(1),
    },
    select_previous = {
      title = "Select Previous Device", description = "Move the selection up, or from the first one to the last.",
      keys = { "k", "up" }, repeats = true, when = not_typing, run = move(-1),
    },
    select_first = {
      title = "Select First Device", description = "Move the selection to the first device.",
      keys = { "g", "home" }, when = not_typing, run = function(self) select_at(self, function() return 1 end) end,
    },
    select_last = {
      title = "Select Last Device", description = "Move the selection to the last device.",
      keys = { "G", "end" }, when = not_typing, run = function(self) select_at(self, function(_, count) return count end) end,
    },
    open_ssh = {
      title = "SSH to Device", description = "Open an ssh shell on the selected device, in a new pane.",
      keys = { "s", "enter" }, when = not_typing, run = open_ssh,
    },
    open_rex = {
      title = "Open Rex Shell on Device",
      description = "Open a shell on the selected device through its Rex server, in a new pane. Adds it to Rex's hosts if need be.",
      keys = "x", when = not_typing, run = open_rex,
    },
    add_host = {
      title = "Add Device to Rex's Hosts", description = "Add the selected device to Rex's hosts, if it runs Rex.",
      keys = "a", when = not_typing, run = add_host,
    },
    ping = {
      title = "Ping Device", description = "Ping the selected device over Tailscale.",
      keys = "p", when = not_typing, run = ping,
    },
    copy_name = {
      title = "Copy Device's Name", description = "Copy the selected device's full name to the clipboard.",
      keys = "y", when = not_typing, run = yank,
    },
    toggle_details = {
      title = "Show or Hide Device's Details", description = "Show or hide the lines about the selected device.",
      keys = "i", when = not_typing, run = toggle("details_hidden"),
    },
    toggle_only_rex = {
      title = "Show Only Devices with Rex", description = "Show only the devices that run Rex, or all of them again.",
      keys = "R", when = not_typing, run = toggle("only_rex"),
    },
    toggle_offline = {
      title = "Hide or Show Offline Devices", description = "Hide the offline devices, or show them again.",
      keys = "o", when = not_typing, run = toggle("hide_offline"),
    },
    filter = {
      title = "Filter Devices", description = "Type a part of a name, owner, OS or address to show only those devices.",
      keys = "/", when = not_typing, run = function(self) self.cache.typing, self.cache.notice = true, nil end,
    },
    clear_filter = {
      title = "Clear Filter", description = "Show every device again.",
      keys = "escape", when = not_typing,
      run = function(self)
        self.cache.field.text, self.cache.notice = "", nil
        set_filter(self, "")
      end,
    },
    refresh = {
      title = "Check Devices Again", description = "Check every device now, and look for Rex on them again.",
      keys = "r", when = not_typing,
      run = function(self)
        rex_checked_at, self.cache.notice = nil, nil
        refresh()
      end,
    },
  },

  draw = draw,
}
