-- A stand-in for the Rex Lua API, so label.lua runs without a Rex server.
--
-- install{ labels = { [session_id] = label } } sets the global `rex` and
-- returns the stub. `stub.labels` holds the live session labels,
-- `stub.set_calls` records every session.set_label call, and setting
-- `stub.reject_set` to an error message makes session.set_label fail.
-- rex.exec runs its argv for real, as Rex does.

local json = require("json")

local M = {}

local function quote(word)
  return "'" .. word:gsub("'", "'\\''") .. "'"
end

local function exec(argv)
  local words = {}
  for i, word in ipairs(argv) do words[i] = quote(word) end
  local code = os.execute(table.concat(words, " ") .. " 2>/dev/null")
  return { ok = code == 0, code = code, stdout = "", stderr = "" }
end

function M.install(opts)
  local stub = { labels = opts.labels, set_calls = {}, reject_set = nil }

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
      if stub.reject_set ~= nil then return nil, stub.reject_set end
      stub.set_calls[#stub.set_calls + 1] = { session_id = args.session_id, label = args.label }
      stub.labels[args.session_id] = args.label:gsub("^%s+", ""):gsub("%s+$", "")
      return {}
    end,
  }

  rex = {
    args = opts.args,
    exec = exec,
    json = { encode = json.encode, decode = json.decode },
    call = function(method, args)
      return methods[method](args)
    end,
  }
  return stub
end

return M
