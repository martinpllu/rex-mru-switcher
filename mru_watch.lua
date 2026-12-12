-- Records when the Rex app shows each tab, and keeps the list of tabs, for
-- the menu in mru_tabs.lua. Run it for as long as Rex runs:
-- rex do mru_watch.lua --all
--
-- It hears one server. For the sessions on another host, run a second copy
-- on this machine: rex -S HOST do mru_watch.lua --all host=NAME
-- NAME is the app's name for the host, as the session switcher shows it,
-- which can differ from HOST, the label in rex hosts.
--
-- Rex has no event for "the app is now showing this tab". But each time the
-- app shows a tab, it applies its size to that tab's terminal, and the server
-- sends terminal.size_changed with the app's client ID as owner.
--
-- Listing a server's tabs takes a request for each session and each tab's
-- title, which adds up to a second or more on another host. So the watcher
-- keeps the list up to date from events, and the menu reads it from the file.

-- mru_tabs.lua is in the same folder as this script.
local script_dir = debug.getinfo(1, "S").source:gsub("^@", ""):match("^(.*)/[^/]*$") or "."
package.path = script_dir .. "/?.lua;" .. package.path
local mru = require("mru_tabs")

local dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state"))
  .. "/rex-mru"
-- One file for each server. Must match mru_tabs.lua.
local host = rex.args and rex.args.host
local path = dir .. "/tabs" .. (host and ("-" .. tostring(host):gsub("[^%w._-]", "_")) or "") .. ".json"
local MAX_TABS = 300
-- List every session again this often, in case an event was missed. The
-- menu stops trusting the list when it is older than mru_tabs.LIST_MAX_AGE.
local RELIST_SECONDS = 60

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

-- The tabs, as the menu shows them. order lists the session IDs in the
-- order session.list gives them. sessions[id] is { label, windows }, and
-- each window is { window_id, label, focused_block_id, block_ids }.
-- titles[block_id] is the terminal's title, or false when it has none.
local order, sessions, titles = {}, {}, {}
local listed_at = nil

local function tab_list()
  local tabs = {}
  for _, session_id in ipairs(order) do
    local session = sessions[session_id]
    for _, window in ipairs(session and session.windows or {}) do
      local title = titles[window.focused_block_id]
      tabs[#tabs + 1] = {
        window_id = window.window_id,
        session_id = session_id,
        session = session.label,
        title = (title and title ~= "") and title or window.label,
        block_ids = window.block_ids,
      }
    end
  end
  return tabs
end

local function save()
  local ids = {}
  for id in pairs(seen) do ids[#ids + 1] = id end
  if #ids > MAX_TABS then
    table.sort(ids, function(a, b) return seen[a] > seen[b] end)
    for i = MAX_TABS + 1, #ids do seen[ids[i]] = nil end
  end
  local f = assert(io.open(path .. ".tmp", "w"))
  f:write(rex.json.encode{
    seen = seen,
    tabs = listed_at and tab_list() or nil,
    listed_at = listed_at,
  })
  f:close()
  assert(os.rename(path .. ".tmp", path))
end

-- Title changes can come many times a second, such as from a program that
-- animates its title, so write the file at most twice a second.
local save_timer = nil
local function save_soon()
  if not save_timer then
    save_timer = rex.after(0.5, function()
      save_timer = nil
      save()
    end)
  end
end

local function read_session(session_id)
  local view = mru.session_view(rex, session_id)
  if not view then
    sessions[session_id] = nil
    return
  end
  local windows = {}
  for _, window in ipairs(view.windows or {}) do
    local block_ids = mru.window_block_ids(window)
    windows[#windows + 1] = {
      window_id = window.window_id,
      label = window.label,
      focused_block_id = window.focused_block_id,
      block_ids = block_ids,
    }
    local focused = window.focused_block_id
    if focused and titles[focused] == nil then
      titles[focused] = mru.block_title(rex, session_id, focused) or false
    end
  end
  sessions[session_id] = { label = view.label, windows = windows }
end

local function list_all()
  local list, err = rex.call("session.list")
  if not list then
    io.stderr:write("session.list failed: ", tostring(err), "\n")
    return
  end
  local new_order, live = {}, {}
  for _, session in ipairs(list.sessions or {}) do
    new_order[#new_order + 1] = session.session_id
    live[session.session_id] = true
    read_session(session.session_id)
  end
  for id in pairs(sessions) do
    if not live[id] then sessions[id] = nil end
  end
  order = new_order
  -- Forget the titles of blocks that are gone.
  local blocks = {}
  for _, session in pairs(sessions) do
    for _, window in ipairs(session.windows) do
      for _, id in ipairs(window.block_ids) do blocks[id] = true end
    end
  end
  for id in pairs(titles) do
    if not blocks[id] then titles[id] = nil end
  end
  listed_at = os.time()
  save()
end

-- Read again the sessions whose windows changed, a moment after the last
-- change, since one change in the app can send several events.
local changed, changed_timer = {}, nil
local function session_changed(session_id)
  if not session_id then return end
  changed[session_id] = true
  if changed_timer then return end
  changed_timer = rex.after(0.3, function()
    local ids = changed
    changed, changed_timer = {}, nil
    for id in pairs(ids) do
      if sessions[id] then read_session(id) end
    end
    save()
  end)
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

-- The tab a block is in, from the list. Saves a request for each resize.
local function block_window(block_id)
  for _, session in pairs(sessions) do
    for _, window in ipairs(session.windows) do
      for _, id in ipairs(window.block_ids) do
        if id == block_id then return window.window_id end
      end
    end
  end
end

rex.on("terminal.size_changed", function(ctx, ev)
  -- The owner is the client whose size was applied. A program that resizes
  -- its own terminal gives a table here instead.
  if type(ev.owner) ~= "string" then return end
  local tab = block_window(ctx.block_id)
  if not tab then
    local result = rex.session.describe_block{ block_id = ctx.block_id }
    tab = result and result.block and result.block.window_id
  end
  if not tab then return end
  pending[tab] = true
  if not timer then timer = rex.after(0.3, flush) end
end)

rex.on("terminal.title_changed", function(ctx, ev)
  local payload = ev.payload or ev
  titles[ctx.block_id] = payload.title or false
  -- Only the focused block's title shows in the menu.
  for _, session in pairs(sessions) do
    for _, window in ipairs(session.windows) do
      if window.focused_block_id == ctx.block_id then
        save_soon()
        return
      end
    end
  end
end)

-- Windows opened, closed, renamed or refocused.
rex.on("session_view_changed", function(ctx) session_changed(ctx.session_id) end)
rex.on("session_label_changed", function(ctx) session_changed(ctx.session_id) end)
rex.on("session_created", function() list_all() end)
rex.on("session_destroyed", function() list_all() end)

list_all()
rex.every(RELIST_SECONDS, list_all)
