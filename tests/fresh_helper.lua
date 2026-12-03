-- Runs one label.set in its own process, as a separate helper invocation.
-- Usage: HOME=<dir> lua tests/fresh_helper.lua <session> <live label> <slot> <value>
-- Prints the result status, the live label and the number of Rex renames.
-- Pass --exit-on-list as the fifth argument to exit while holding the lock.

local root = arg[0]:match("^(.*)/tests/[^/]+$") or "."
package.path = root .. "/?.lua;" .. root .. "/tests/?.lua;" .. package.path

local session, live, slot, value = arg[1], arg[2], arg[3], arg[4]
local stub = require("stub_rex").install({ labels = { [session] = live } })
if arg[5] == "--exit-on-list" then
  rex.call = function()
    print("writer exited while reading Rex")
    os.exit(0)
  end
end
local result, err = require("label").set(session, slot, value)
if result == nil then
  io.stderr:write(err, "\n")
  os.exit(1)
end
print(result.status .. "|" .. stub.labels[session] .. "|" .. #stub.set_calls)
