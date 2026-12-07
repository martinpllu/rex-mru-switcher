-- A menu of every tab in every session, most recently used first.
-- Load it from ~/.config/rex/init.lua with require("mru_tabs").setup().
--
-- mru_watch.lua records when the app shows each tab. A tab the app has never
-- shown, such as one a script created, is placed by when it was created.

local M = {}

local state_path = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state"))
  .. "/rex-mru/tabs.json"

local function read_seen()
  local f = io.open(state_path, "r")
  if not f then return {} end
  local data = rex.json.decode(f:read("*a"))
  f:close()
  return type(data) == "table" and type(data.seen) == "table" and data.seen or {}
end

-- Rex IDs are UUIDv7, whose first 48 bits are the creation time in
-- milliseconds.
local function created_ms(id)
  local a, b = id:match("^%a+:(%x%x%x%x%x%x%x%x)%-(%x%x%x%x)%-")
  return a and tonumber(a .. b, 16) or 0
end

local function tab_title(session_id, window)
  local result = rex.block.call("com.superlogical.terminal", "title", {
    session_id = session_id,
    block_id = window.focused_block_id,
  })
  local title = result and result.title
  if title and title ~= "" then return title end
  return window.label
end

-- Most session methods work only on a connection attached to the session.
-- The app is attached to every session it lists. A script run with `rex do`
-- is attached only to its own, and attaching returns the view too.
local function session_view(session_id)
  local view = rex.call("session.view", { session_id = session_id })
  if view then return view end
  local attached = rex.call("session.attach", { session_id = session_id })
  return attached and attached.view
end

-- Every tab except the one the menu was opened from, most recent first.
-- Each has `window_id`, `session_id`, `session`, `title`, and `visited`.
function M.tabs(ctx)
  local seen = read_seen()
  local list = rex.call("session.list")
  local tabs = {}
  for _, session in ipairs(list and list.sessions or {}) do
    local view = session_view(session.session_id)
    local current = session.session_id == ctx.session_id and view and view.active_window_id
    for _, window in ipairs(view and view.windows or {}) do
      if window.window_id ~= current then
        tabs[#tabs + 1] = {
          window_id = window.window_id,
          session_id = session.session_id,
          session = session.label,
          title = tab_title(session.session_id, window),
          visited = seen[window.window_id] ~= nil,
          time = seen[window.window_id] or created_ms(window.window_id),
        }
      end
    end
  end
  table.sort(tabs, function(a, b) return a.time > b.time end)
  return tabs
end

local function run(ctx)
  local tabs = M.tabs(ctx)
  local items, by_id = {}, {}
  for _, tab in ipairs(tabs) do
    by_id[tab.window_id] = tab
    items[#items + 1] = {
      id = tab.window_id,
      title = tab.title,
      subtitle = tab.session,
      icon = "terminal",
      detail = not tab.visited and "new" or nil,
    }
  end
  local id = rex.ui.pick{
    title = "Recent tabs",
    placeholder = "Filter tabs",
    items = items,
  }
  local tab = id and by_id[id]
  if not tab then return end
  rex.client.queue("session.select", {
    session_id = tab.session_id,
    window_id = tab.window_id,
  })
end

function M.setup(opts)
  rex.action{
    name = "mru_tabs",
    title = "Recent Tabs…",
    description = "Switch to a tab in any session, most recently used first.",
    keywords = "mru recent tab session switch history",
    run = run,
  }
  local key = opts and opts.key
  if key == nil then key = "cmd+\\" end
  if key then rex.bind(key, "mru_tabs") end
end

return M
