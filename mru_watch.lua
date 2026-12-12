-- Records when the Rex app shows each tab, for the menu in mru_tabs.lua.
-- Run it for as long as Rex runs: rex do mru_watch.lua --all
--
-- It hears one server. For the sessions on another host, run a second copy
-- on this machine: rex -S HOST do mru_watch.lua --all host=NAME
-- NAME is the app's name for the host, as the session switcher shows it,
-- which can differ from HOST, the label in rex hosts.
--
-- Rex has no event for "the app is now showing this tab". But each time the
-- app shows a tab, it applies its size to that tab's terminal, and the server
-- sends terminal.size_changed with the app's client ID as owner.

local dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state"))
  .. "/rex-mru"
-- One file for each server. Must match mru_tabs.lua.
local host = rex.args and rex.args.host
local path = dir .. "/tabs" .. (host and ("-" .. tostring(host):gsub("[^%w._-]", "_")) or "") .. ".json"
local MAX_TABS = 300

rex.exec{ "mkdir", "-p", dir }

-- seen[window_id] is when the app last showed the tab, in milliseconds.
local seen = {}
do
  local f = io.open(path, "r")
  if f then
    local data = rex.json.decode(f:read("*a"))
    f:close()
    if type(data) == "table" and type(data.seen) == "table" then
      seen = data.seen
    end
  end
end

local function save()
  local ids = {}
  for id in pairs(seen) do ids[#ids + 1] = id end
  if #ids > MAX_TABS then
    table.sort(ids, function(a, b) return seen[a] > seen[b] end)
    for i = MAX_TABS + 1, #ids do seen[ids[i]] = nil end
  end
  local f = assert(io.open(path .. ".tmp", "w"))
  f:write(rex.json.encode{ seen = seen })
  f:close()
  assert(os.rename(path .. ".tmp", path))
end

local last_time = 0
local function now()
  -- os.time() counts seconds, so two tabs shown in the same second would
  -- tie. Keep the times strictly increasing.
  last_time = math.max(os.time() * 1000, last_time + 1)
  return last_time
end

-- Showing a tab resizes terminals in that tab only. Resizing the app's
-- window may resize terminals in several tabs at once, which says nothing
-- about which tab is shown. So collect the tabs resized within a short time
-- and record the change only when they are all the same tab.
local pending, timer = {}, nil

local function flush()
  local tab, count = nil, 0
  for id in pairs(pending) do
    tab, count = id, count + 1
  end
  pending, timer = {}, nil
  if count == 1 then
    seen[tab] = now()
    save()
  end
end

rex.on("terminal.size_changed", function(ctx, ev)
  -- The owner is the client whose size was applied. A program that resizes
  -- its own terminal gives a table here instead.
  if type(ev.owner) ~= "string" then return end
  local result = rex.session.describe_block{ block_id = ctx.block_id }
  local tab = result and result.block and result.block.window_id
  if not tab then return end
  pending[tab] = true
  if not timer then timer = rex.after(0.3, flush) end
end)
