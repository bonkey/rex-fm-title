-- rex-fm-title for Rex's init.lua:
--
--   package.path = os.getenv("HOME") .. "/.config/rex/plugins/?/init.lua;" .. package.path
--   require("rex-fm-title").setup({ mode = "slug", poll_interval = 30 })
--
-- Options, each optional:
--
--   mode           "slug" (default) names a session like "login-crash-fix",
--                  "title" like "Login Crash Fix"
--   poll_interval  seconds between the daemon's passes over the sessions,
--                  30 by default, at least 5
--
-- setup writes its explicit options where the daemon reads them, over
-- ~/.config/rex/rex-fm-title/config.lua, which takes the same options. The
-- naming itself runs in daemon.py under launchd, not inside Rex.

local M = {}

-- The options config.lua takes; setup accepts the same and nothing else.
local OPTIONS = { mode = true, poll_interval = true }

local function state_dir()
  local root = os.getenv("XDG_STATE_HOME")
  if not root or root == "" then
    root = (os.getenv("HOME") or "") .. "/.local/state"
  end
  return root .. "/rex/rex-fm-title"
end

-- Replace setup-options.json whole, through a rename, so the daemon never
-- reads half a file. An empty table writes an empty object, which clears the
-- options an earlier setup left and lets config.lua and the defaults decide.
local function save_options(opts)
  local chosen, any = {}, false
  for key, value in pairs(opts) do
    if not OPTIONS[key] then
      error("rex-fm-title: unknown setup option " .. tostring(key), 3)
    end
    chosen[key], any = value, true
  end
  local dir = state_dir()
  rex.exec({ "mkdir", "-p", dir })
  local path = dir .. "/setup-options.json"
  local temporary = path .. ".tmp"
  local file, err = io.open(temporary, "w")
  if not file then
    error("rex-fm-title: " .. tostring(err), 0)
  end
  file:write(any and rex.json.encode(chosen) or "{}")
  file:close()
  local ok, rename_err = os.rename(temporary, path)
  if not ok then
    error("rex-fm-title: " .. tostring(rename_err), 0)
  end
end

function M.setup(opts)
  save_options(opts or {})
end

return M
