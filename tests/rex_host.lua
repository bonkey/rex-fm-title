-- A stand-in for `rex do <script> --args <json>` on a host Lua (5.1 or later),
-- so the daemon tests run the real label.lua and load_config.lua without Rex.
--
--   lua tests/rex_host.lua <script> <args json> <labels file>
--
-- The labels file is JSON, {"labels": {<session id>: <live label>},
-- "renames": <count>}: rex.session.view reads the live label from it and
-- rex.session.set_label writes one back and counts the rename. rex.exec runs
-- its argv for real, except `sleep`, which returns at once. The script's
-- result is printed as JSON, as `rex do --json` prints it.

local here = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = here .. "/?.lua;" .. package.path
local json = require("json")

local script, args_text, labels_path = arg[1], arg[2], arg[3]

local function read_world()
  local file = io.open(labels_path, "r")
  if not file then
    return { labels = {}, renames = 0 }
  end
  local text = file:read("*a")
  file:close()
  local world = json.decode(text)
  world.labels = world.labels or {}
  world.renames = world.renames or 0
  return world
end

local function write_world(world)
  local file = assert(io.open(labels_path, "w"))
  file:write(json.encode(world))
  file:close()
end

local function quote(word)
  return "'" .. word:gsub("'", "'\\''") .. "'"
end

local function exec(argv)
  if argv[1] == "sleep" then
    return { ok = true, code = 0, stdout = "", stderr = "" }
  end
  local words = {}
  for i, word in ipairs(argv) do words[i] = quote(word) end
  -- Lua 5.1 returns the status, later versions true or nil first.
  local first, _, code = os.execute(table.concat(words, " ") .. " 2>/dev/null")
  local ok = first == 0 or (first == true and (code == nil or code == 0))
  return { ok = ok, code = ok and 0 or 1, stdout = "", stderr = "" }
end

rex = {
  args = json.decode(args_text),
  exec = exec,
  json = { encode = json.encode, decode = json.decode },
  session = {
    view = function(request)
      local label = read_world().labels[request.session_id]
      if label == nil then return nil, "session_not_found" end
      return { session_id = request.session_id, label = label }
    end,
    set_label = function(request)
      local world = read_world()
      world.labels[request.session_id] = request.label
      world.renames = world.renames + 1
      write_world(world)
      return {}
    end,
  },
}

local result = dofile(script)
io.write(json.encode(result == nil and {} or result), "\n")
