-- Runs one label.update in its own process, as a separate helper invocation.
-- Usage: HOME=<dir> lua tests/fresh_helper.lua <session> <live label> <slot> <value>
-- Prints the result label, whether Rex was asked, the live label and the
-- number of Rex renames.

local root = arg[0]:match("^(.*)/tests/[^/]+$") or "."
package.path = root .. "/?.lua;" .. root .. "/tests/?.lua;" .. package.path

local session, live, slot, value = arg[1], arg[2], arg[3], arg[4]
local stub = require("stub_rex").install({ labels = { [session] = live } })
local result, err = require("label").update(session, slot, value)
if result == nil then
  io.stderr:write(err, "\n")
  os.exit(1)
end
print(result.label .. "|" .. tostring(result.changed) .. "|" .. stub.labels[session] .. "|" .. #stub.set_calls)
