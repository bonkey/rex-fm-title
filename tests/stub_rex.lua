-- A stand-in for the Rex Lua API, so label.lua runs without a Rex server.
--
-- install{ labels = { [session_id] = label } } sets the global `rex` and
-- returns the stub. `stub.labels` holds the live session labels,
-- `stub.set_calls` records every successful session.set_label call and
-- `stub.sleeps` counts the pauses label.lua asked for. rex.exec runs its argv
-- for real, as Rex does, except `sleep`, which returns at once so a test never
-- waits on a real timer.

local json = require("json")

local M = {}

local function quote(word)
  return "'" .. word:gsub("'", "'\\''") .. "'"
end

function M.install(opts)
  local stub = { labels = opts.labels, set_calls = {}, sleeps = 0 }

  local function exec(argv)
    if argv[1] == "sleep" then
      stub.sleeps = stub.sleeps + 1
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end
    local words = {}
    for i, word in ipairs(argv) do words[i] = quote(word) end
    local code = os.execute(table.concat(words, " ") .. " 2>/dev/null")
    return { ok = code == 0, code = code, stdout = "", stderr = "" }
  end

  -- Rex trims a label, refuses one over 128 characters or with a control
  -- character, and names a session itself when given an empty label.
  local function set_label(args)
    local label = args.label:gsub("^%s+", ""):gsub("%s+$", "")
    local _, characters = label:gsub("[^\128-\191]", "")
    if characters > 128 then return nil, "label too long (status=400 code=bad_request)" end
    if label:find("%c") then return nil, "control character (status=400 code=bad_request)" end
    if label == "" then label = "quiet-meadow" end
    stub.set_calls[#stub.set_calls + 1] = { session_id = args.session_id, label = args.label }
    stub.labels[args.session_id] = label
    return {}
  end

  local function view(args)
    local label = stub.labels[args.session_id]
    if label == nil then return nil, "session_not_found" end
    return { session_id = args.session_id, label = label }
  end

  rex = {
    args = opts.args,
    exec = exec,
    json = { encode = json.encode, decode = json.decode },
    session = { view = view, set_label = set_label },
  }
  return stub
end

return M
