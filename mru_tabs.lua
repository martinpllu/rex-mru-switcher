-- A menu of every tab in every session on every server, most recently used
-- first. Load it from ~/.config/rex/init.lua with require("mru_tabs").setup().
--
-- mru_watch.lua records when the app shows each tab. A tab the app has never
-- shown, such as one a script created, is placed by when it was created.
--
-- The action always runs on the app's own machine, even when the tab it was
-- opened from is on another server. Its API calls go to the server of that
-- tab, which `ctx.server` names: a host label, or nil for the app's own.
-- From a tab on another server, the action has no API handle for the app's
-- own server, so it reaches that server by running the rex command.

local M = {}

local state_dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state"))
  .. "/rex-mru"

local function log(...)
  if not M.debug then return end
  local f = io.open(state_dir .. "/debug.log", "a")
  if not f then return end
  local parts = { os.date("%H:%M:%S") }
  for i = 1, select("#", ...) do
    local value = select(i, ...)
    parts[#parts + 1] = type(value) == "table" and (rex.json.encode(value) or "?")
      or tostring(value)
  end
  f:write(table.concat(parts, " "), "\n")
  f:close()
end

-- The file a watcher keeps for one server. Must match mru_watch.lua.
local function state_path(label)
  if not label then return state_dir .. "/tabs.json" end
  return state_dir .. "/tabs-" .. label:gsub("[^%w._-]", "_") .. ".json"
end

-- The menu uses the tabs a watcher listed when the list is at most this many
-- seconds old. The watcher lists every session again each minute.
M.LIST_MAX_AGE = 180

-- What a watcher keeps for one server: `seen`, and `tabs` if its list is
-- recent enough to use.
local function read_state(label)
  local f = io.open(state_path(label), "r")
  if not f then return {} end
  local data = rex.json.decode(f:read("*a"))
  f:close()
  if type(data) ~= "table" then return {} end
  local fresh = type(data.listed_at) == "number"
    and os.time() - data.listed_at <= M.LIST_MAX_AGE
  return {
    seen = type(data.seen) == "table" and data.seen or {},
    tabs = fresh and type(data.tabs) == "table" and data.tabs or nil,
  }
end

-- Rex IDs are UUIDv7, whose first 48 bits are the creation time in
-- milliseconds.
local function created_ms(id)
  local a, b = id:match("^%a+:(%x%x%x%x%x%x%x%x)%-(%x%x%x%x)%-")
  return a and tonumber(a .. b, 16) or 0
end

-- The rex command. The action's PATH may not include it, so look in the
-- places Rex installs it, then fall back to PATH. setup{ rex = PATH }
-- overrides this.
local function rex_bin()
  if M.rex_path then return M.rex_path end
  local candidates = {
    os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex/RexServer"
      .. "/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/opt/homebrew/bin/rex",
    "/usr/local/bin/rex",
  }
  for _, path in ipairs(candidates) do
    local f = io.open(path, "r")
    if f then
      f:close()
      return path
    end
  end
  return "rex"
end

-- Run Lua on the app's own server with the rex command, and return what
-- the code returns. For when the action was opened from a tab on another
-- server, where `rex` and rex.server() reach only the other servers.
local function run_local(code, args)
  local argv = {
    "env", "-u", "REX_SERVER", "-u", "REX_SESSION", "-u", "REX_BLOCK",
    rex_bin(), "--autostart=false", "do", "-e", code, "--json",
    "--args", rex.json.encode(args or {}),
  }
  local result = rex.exec(argv)
  if not result or not result.ok then
    log("rex do failed", result and result.code, result and result.stderr)
    return nil
  end
  return rex.json.decode(result.stdout)
end

-- The servers to list, each as { label, api }. `api` has the same `call`
-- and `block.call` as `rex`, and is nil for the app's own server when the
-- action can reach it only through run_local.
local function servers(ctx)
  local list = { { label = ctx.server, api = rex } }
  if ctx.server then list[#list + 1] = { label = nil, api = nil } end
  for _, label in ipairs(rex.servers()) do
    if label ~= ctx.server then
      list[#list + 1] = { label = label, api = rex.server(label) }
    end
  end
  return list
end

-- Most session methods work only on a connection attached to the session,
-- and attaching returns the view too.
function M.session_view(api, session_id)
  local view = api.call("session.view", { session_id = session_id })
  if view then return view end
  local attached, err = api.call("session.attach", { session_id = session_id })
  if not attached then log("attach failed", session_id, err) end
  return attached and attached.view
end

-- A terminal's title, or nil if it has none.
function M.block_title(api, session_id, block_id)
  local result = api.block.call("com.superlogical.terminal", "title", {
    session_id = session_id,
    block_id = block_id,
  })
  local title = result and result.title
  if title and title ~= "" then return title end
end

-- Every block in a window from session.view, floating layers included.
function M.window_block_ids(window)
  local ids = {}
  for _, layer in ipairs(window.layers or {}) do
    for _, block in ipairs(layer.blocks or {}) do ids[#ids + 1] = block.block_id end
  end
  return ids
end

-- Whether someone named the tab. Rex's default label is "Window " and the
-- last 8 characters of the window's ID.
function M.has_own_label(window)
  local label, id = window.label, window.window_id
  return label ~= nil and label ~= "" and not (id and label == "Window " .. id:sub(-8))
end

-- The tab's name as the app shows it: the label someone gave it, otherwise
-- its terminal's title, otherwise the default label.
function M.tab_name(window, title)
  if M.has_own_label(window) then return window.label end
  if title and title ~= "" then return title end
  return window.label
end

local function tab_title(api, session_id, window)
  if M.has_own_label(window) then return window.label end
  return M.tab_name(window, M.block_title(api, session_id, window.focused_block_id))
end

-- Every tab on one server, except the active tab of the session
-- `current_session_id`. Each has `window_id`, `session_id`, `session` and
-- `title`. run_local calls this on the app's own server, so it must not use
-- anything only the action has.
function M.server_tabs(api, current_session_id)
  local tabs = {}
  local list, err = api.call("session.list")
  if not list then log("session.list failed", err) end
  for _, session in ipairs(list and list.sessions or {}) do
    local view = M.session_view(api, session.session_id)
    local current = session.session_id == current_session_id
      and view and view.active_window_id
    for _, window in ipairs(view and view.windows or {}) do
      if window.window_id ~= current then
        tabs[#tabs + 1] = {
          window_id = window.window_id,
          session_id = session.session_id,
          session = session.label,
          title = tab_title(api, session.session_id, window),
        }
      end
    end
  end
  return tabs
end

-- The app's own server's tabs, through run_local.
local function own_server_tabs()
  return run_local([[
    package.path = rex.args.path
    return require("mru_tabs").server_tabs(rex)
  ]], { path = package.path }) or {}
end

-- Every tab except the one the menu was opened from, most recent first.
-- Each has `window_id`, `session_id`, `session`, `server`, `title`,
-- `visited` and `time`.
function M.tabs(ctx)
  local tabs = {}
  for _, server in ipairs(servers(ctx)) do
    local state = read_state(server.label)
    local seen = state.seen or {}
    local list, from = state.tabs, "watcher"
    if list and server.label == ctx.server then
      -- Leave out the tab the menu was opened from.
      local kept = {}
      for _, tab in ipairs(list) do
        local current = false
        for _, id in ipairs(tab.block_ids or {}) do
          if id == ctx.block_id then current = true end
        end
        if not current then kept[#kept + 1] = tab end
      end
      list = kept
    elseif not list then
      -- No watcher, or it has stopped: ask the server.
      from = "server"
      if server.api then
        local current = server.label == ctx.server and ctx.session_id or nil
        list = M.server_tabs(server.api, current)
      else
        list = own_server_tabs()
      end
    end
    log("server", server.label or "(own)", "tabs", #list, "from", from)
    for _, tab in ipairs(list) do
      tab.server = server.label
      tab.block_ids = nil
      tab.visited = seen[tab.window_id] ~= nil
      tab.time = seen[tab.window_id] or created_ms(tab.window_id)
      tabs[#tabs + 1] = tab
    end
  end
  table.sort(tabs, function(a, b) return a.time > b.time end)
  return tabs
end

-- This app's client on another server. The app connects to each server
-- separately, under a different client ID on each, so match it by the
-- device label it reports. With no match, use the server's only app.
local function app_client(api, ctx)
  local own
  if ctx.server then
    own = run_local([[return rex.call("client.list")]])
  else
    own = rex.call("client.list")
  end
  local label
  for _, client in ipairs(own and own.clients or {}) do
    if client.client_id == ctx.client_id then label = client.info.label end
  end
  local list, err = api.call("client.list")
  if not list then log("client.list failed", err) return nil end
  local apps = {}
  for _, client in ipairs(list.clients or {}) do
    if client.info and client.info.kind == "app" then
      if label and client.info.label == label then return client.client_id end
      apps[#apps + 1] = client.client_id
    end
  end
  return #apps == 1 and apps[1] or nil
end

-- Show the tab in the app. A tab on another server goes through the app's
-- client there, which needs Remote Control turned on in the app's settings.
local function select_tab(ctx, tab)
  local args = { session_id = tab.session_id, window_id = tab.window_id }
  -- rex.client.queue hands the action to the app on its own server, which
  -- doesn't know another server's sessions. So queue only tabs on the app's
  -- own server, and only when the menu was opened there.
  if not tab.server and not ctx.server then
    rex.client.queue("session.select", args)
    return
  end
  if not tab.server then
    -- ctx.client_id is the app's client on its own server.
    local result = rex.exec{
      "env", "-u", "REX_SERVER", "-u", "REX_SESSION", "-u", "REX_BLOCK",
      rex_bin(), "--autostart=false", "-C", ctx.client_id, "do", "session.select",
      "--args", rex.json.encode(args),
    }
    if not result or not result.ok then
      log("local select failed", result and result.code, result and result.stderr)
    end
    return
  end
  local api = rex.server(tab.server)
  local client_id = app_client(api, ctx)
  if not client_id then
    log("no app client on", tab.server)
    return
  end
  local ok, err = api.call("client.perform", {
    client_id = client_id,
    action = "session.select",
    args = args,
  })
  if not ok then log("client.perform failed", tab.server, err) end
end

local function run(ctx)
  log("run", ctx, "servers", rex.servers())
  local tabs = M.tabs(ctx)
  local items, by_id = {}, {}
  for _, tab in ipairs(tabs) do
    by_id[tab.window_id] = tab
    items[#items + 1] = {
      id = tab.window_id,
      title = tab.title,
      subtitle = tab.server and (tab.server .. " · " .. tab.session) or tab.session,
      icon = tab.server and "server" or "terminal",
      detail = not tab.visited and "new" or nil,
    }
  end
  log("showing menu", #items)
  local id, why, detail = rex.ui.pick{
    title = "Recent tabs",
    placeholder = "Filter tabs",
    items = items,
  }
  local tab = id and by_id[id]
  log("picked", tab or why, detail)
  if not tab then return end
  select_tab(ctx, tab)
end

function M.setup(opts)
  opts = opts or {}
  M.debug = opts.debug
  M.rex_path = opts.rex
  rex.action{
    name = "mru_tabs",
    title = "Recent Tabs…",
    description = "Switch to a tab in any session, most recently used first.",
    keywords = "mru recent tab session switch history",
    -- Not wrapped in pcall: rex.ui.pick refuses to prompt from inside one.
    run = run,
  }
  local key = opts.key
  if key == nil then key = "cmd+\\" end
  if key then rex.bind(key, "mru_tabs") end
end

return M
