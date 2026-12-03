-- A stand-in for the Rex Lua API, so label.lua runs without a Rex server.
--
-- install{ labels = { [session_id] = label } } sets the global `rex` and
-- returns the stub. `stub.labels` holds the live session labels,
-- `stub.set_calls` records every successful session.set_label call.
-- rex.exec runs its argv for real, as Rex does.

local json = require("json")

local M = {}

local function quote(word)
  return "'" .. word:gsub("'", "'\\''") .. "'"
end

local function command(argv)
  local words = {}
  for i, word in ipairs(argv) do words[i] = quote(word) end
  return table.concat(words, " ")
end

local function exec(argv)
  local code = os.execute(command(argv) .. " 2>/dev/null")
  return { ok = code == 0, code = code, stdout = "", stderr = "" }
end

-- Run the real lock holder. A pipe carries its readiness notification so a
-- test can wait for that event directly, without a polling delay.
local function start(argv, opts)
  local template = os.getenv("HOME") .. "/child.XXXXXX"
  local mktemp = assert(io.popen("mktemp -d " .. quote(template)))
  local dir = assert(mktemp:read("*l"))
  mktemp:close()
  local ready, stderr, status = dir .. "/ready", dir .. "/stderr", dir .. "/status"
  assert(exec({ "mkfifo", ready }).ok)
  local input = assert(io.popen(command(argv) .. " >" .. quote(ready) .. " 2>" .. quote(stderr)
    .. "; echo $? >" .. quote(status), "w"))
  local output = assert(io.open(ready, "r"))
  local line = output:read("*l")
  output:close()
  if line then opts.stdout(line .. "\n") end

  local holder = {}
  function holder:close_stdin()
    input:close()
    input = nil
  end
  function holder:wait(seconds)
    if seconds and line and input then return nil, "timeout" end
    if input then self:close_stdin() end
    local status_file = assert(io.open(status))
    local code = status_file:read("*n")
    status_file:close()
    local error_file = assert(io.open(stderr))
    local err = error_file:read("*a")
    error_file:close()
    assert(exec({ "rm", "-r", dir }).ok)
    return { ok = code == 0, code = code, stderr = err }
  end
  return holder
end

function M.install(opts)
  local stub = { labels = opts.labels, set_calls = {} }

  local methods = {
    ["session.list"] = function()
      local sessions = {}
      for id, label in pairs(stub.labels) do
        sessions[#sessions + 1] = { session_id = id, label = label }
      end
      return { sessions = sessions }
    end,
    ["session.attach"] = function(args)
      if stub.labels[args.session_id] == nil then return nil, "session_not_found" end
      return {}
    end,
    ["session.set_label"] = function(args)
      local label = args.label:gsub("^%s+", ""):gsub("%s+$", "")
      label = label:gsub("^\194\160%s*", ""):gsub("%s*\194\160$", "")
      local _, characters = label:gsub("[^\128-\191]", "")
      if characters > 128 then return nil, "label too long (status=400 code=bad_request)" end
      if label:find("%c") then return nil, "control character (status=400 code=bad_request)" end
      if label == "" then label = "quiet-meadow" end
      stub.set_calls[#stub.set_calls + 1] = { session_id = args.session_id, label = args.label }
      stub.labels[args.session_id] = label
      return {}
    end,
  }

  rex = {
    args = opts.args,
    exec = setmetatable({ start = start }, { __call = function(_, argv) return exec(argv) end }),
    json = { encode = json.encode, decode = json.decode },
    call = function(method, args)
      return methods[method](args)
    end,
  }
  return stub
end

return M
