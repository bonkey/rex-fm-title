-- Headless tests for label.lua: a stub Rex API and a throwaway HOME per test.
--
--   lua5.1 tests/test_label.lua
--
-- Any Lua 5.1 interpreter works, such as one built from the stock 5.1.5
-- sources. Label files go under a fresh `mktemp -d` directory in $TMPDIR,
-- removed at the end.

io.stdout:setvbuf("line")

local root = arg[0]:match("^(.*)/tests/[^/]+$") or "."
package.path = root .. "/?.lua;" .. root .. "/tests/?.lua;" .. package.path

local stub_rex = require("stub_rex")

local SESSION = "session:01a10cf3-2655-7e48-9b9c-43dd6612bef5"
local OTHER = "session:01a10d97-414b-79ee-9988-4d96d804ef90"

local function capture(command)
  local p = assert(io.popen(command))
  local out = p:read("*a")
  p:close()
  return (out:gsub("\n$", ""))
end

local temp_root = capture('mktemp -d "${TMPDIR:-/tmp}/rex-label.XXXXXX"')
local home
local real_getenv = os.getenv
os.getenv = function(name)
  if name == "HOME" then return home end
  if name == "XDG_STATE_HOME" then return nil end
  return real_getenv(name)
end

local function state_path(session)
  return home .. "/.local/state/rex/labels/" .. session .. ".json"
end

local function lock_path(session)
  return state_path(session) .. ".lock"
end

local function read_state(session)
  local f = io.open(state_path(session), "r")
  if f == nil then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function write_state(session, text)
  os.execute("mkdir -p '" .. home .. "/.local/state/rex/labels'")
  local f = assert(io.open(state_path(session), "w"))
  f:write(text)
  f:close()
end

-- Leaves the session lock as another writer would: its directory and owner.
local function hold_lock(session, owner)
  os.execute("mkdir -p '" .. lock_path(session) .. "'")
  local f = assert(io.open(lock_path(session) .. "/owner", "w"))
  f:write(owner)
  f:close()
end

local function lock_present(session)
  return capture("test -e '" .. lock_path(session) .. "' && echo present || echo absent")
end

local function fresh_label()
  package.loaded.label = nil
  return require("label")
end

local function run_script(args)
  rex.args = args
  local chunk = assert(loadfile(root .. "/label.lua"))
  local results = { pcall(chunk) }
  rex.args = nil
  return results[1], results[2]
end

local function eq(actual, expected, what)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", what or "value",
      tostring(expected), tostring(actual)), 2)
  end
end

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

test("script and module give the same label and state", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login", [OTHER] = "Fix login" } })

  local ok, script_result = run_script({ session = SESSION, slot = "stack", value = "🐍" })
  local module_result = fresh_label().update(OTHER, "stack", "🐍")

  eq(ok, true, "script ran")
  eq(script_result.label, "🐍 Fix login", "script result")
  eq(module_result.label, "🐍 Fix login", "module result")
  eq(stub.labels[SESSION], "🐍 Fix login", "script label")
  eq(stub.labels[OTHER], "🐍 Fix login", "module label")
  eq(read_state(SESSION), '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "script state")
  eq(read_state(OTHER), '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "module state")
end)

test("script keeps a value passed as a JSON string", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "shell" } })

  local ok, result = run_script({ session = SESSION, slot = "base", value = "007" })

  eq(ok, true, "script ran")
  eq(result.changed, true, "changed")
  eq(stub.labels[SESSION], "007", "label")
end)

test("script reports a failure as an error", function()
  stub_rex.install({ labels = { [SESSION] = "shell" } })

  local ok, err = run_script({ session = SESSION, slot = "title", value = "x" })

  eq(ok, false, "script ran")
  eq(err, "label: unknown slot title", "error")
end)

test("slots compose stack, pr, then base and keep purpose", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  write_state(SESSION, '{"purpose":"MPP-9 fix the login form"}')
  local label = fresh_label()

  label.update(SESSION, "pr", "🟢")
  label.update(SESSION, "stack", "🐍")
  local result = label.update(SESSION, "base", "Login form validation")

  eq(result.label, "🐍🟢 Login form validation", "result")
  eq(stub.labels[SESSION], "🐍🟢 Login form validation", "label")
  eq(read_state(SESSION), '{"base":"Login form validation","pr":"🟢","purpose":"MPP-9 fix the login form","stack":"🐍","written":"🐍🟢 Login form validation"}', "state")
end)

test("an empty glyph clears its slot", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍🟢 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","pr":"🟢","stack":"🐍","written":"🐍🟢 Fix login"}')

  local result = fresh_label().update(SESSION, "stack", "")

  eq(result.label, "🟢 Fix login", "result")
  eq(stub.labels[SESSION], "🟢 Fix login", "label")
  eq(read_state(SESSION), '{"base":"Fix login","pr":"🟢","written":"🟢 Fix login"}', "state")
end)

test("glyphs alone when there is no base", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🟢" } })
  write_state(SESSION, '{"base":"","pr":"🟢","written":"🟢"}')

  local result = fresh_label().update(SESSION, "stack", "🐍")

  eq(result.label, "🐍🟢", "result")
  eq(stub.labels[SESSION], "🐍🟢", "label")
end)

test("repeating an update does not rename the session again", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  local label = fresh_label()

  label.update(SESSION, "stack", "🐍")
  local result = label.update(SESSION, "stack", "🐍")

  eq(result.changed, false, "changed")
  eq(#stub.set_calls, 1, "Rex renames")
end)

-- A person renamed the session after the helper wrote "🐍 Fix login".
local renames = {
  { live = "🐍 My work", base = "My work", label = "🐍 My work" },
  { live = "My work", base = "My work", label = "🐍 My work" },
  { live = "🐍My work", base = "🐍My work", label = "🐍 🐍My work" },
  { live = "🟢 My work", base = "🟢 My work", label = "🐍 🟢 My work" },
  { live = "Fix 🐍 login", base = "Fix 🐍 login", label = "🐍 Fix 🐍 login" },
}
for _, case in ipairs(renames) do
  test("a rename to " .. case.live .. " becomes the protected base " .. case.base, function()
    stub_rex.install({ labels = { [SESSION] = case.live } })
    write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')

    local result = fresh_label().update(SESSION, "pr", "")

    eq(read_state(SESSION):match('"base":"([^"]*)"'), case.base, "base")
    eq(read_state(SESSION):match('"renamed":(%a+)'), "true", "renamed")
    eq(result.label, case.label, "label")
  end)
end

test("the base update that discovers a rename leaves the live label alone", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 My work" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')

  local result = fresh_label().update(SESSION, "base", "Generated title")

  eq(result.changed, false, "changed")
  eq(result.label, "🐍 My work", "result")
  eq(stub.labels[SESSION], "🐍 My work", "label")
  eq(#stub.set_calls, 0, "Rex renames")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}', "state")
end)

test("glyph updates after a rename keep the person's name", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 My work" } })
  write_state(SESSION, '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}')
  local label = fresh_label()

  label.update(SESSION, "pr", "🟣")
  local result = label.update(SESSION, "base", "Generated title")

  eq(result.changed, false, "changed")
  eq(stub.labels[SESSION], "🐍🟣 My work", "label")
end)

test("a fresh helper process reads renamed=true and protects the base", function()
  stub_rex.install({ labels = {} })
  write_state(SESSION, '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}')
  local interpreter = arg[-1] or "lua5.1"

  local out = capture(string.format("HOME='%s' XDG_STATE_HOME= '%s' '%s/tests/fresh_helper.lua' '%s' '%s' base 'Generated title'",
    home, interpreter, root, SESSION, "🐍 My work"))

  eq(out, "🐍 My work|false|🐍 My work|0", "helper output")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}', "state")
end)

test("a failed Rex write keeps the confirmed label and allows a retry", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')
  local label = fresh_label()

  local failed, err = label.update(SESSION, "pr",
    "This PR marker alone puts the session label beyond the supported length by using a complete sentence in a slot usually occupied by one glyph.")
  local kept = read_state(SESSION)
  local retried = label.update(SESSION, "pr", "🟢")

  eq(failed, nil, "failed result")
  eq(err, "label: set_label session:01a10cf3-2655-7e48-9b9c-43dd6612bef5: label too long (status=400 code=bad_request)", "error")
  eq(kept, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "state after failure")
  eq(retried.changed, true, "retry changed")
  eq(stub.labels[SESSION], "🐍🟢 Fix login", "label after retry")
  eq(read_state(SESSION), '{"base":"Fix login","pr":"🟢","stack":"🐍","written":"🐍🟢 Fix login"}', "state")
end)

test("an update releases the session lock it took", function()
  stub_rex.install({ labels = { [SESSION] = "Fix login" } })

  fresh_label().update(SESSION, "stack", "🐍")

  eq(lock_present(SESSION), "absent", "lock")
end)

test("a session locked by a live writer is reported and left as it was", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')
  hold_lock(SESSION, "9999999999 live-writer")

  local result, err = fresh_label().update(SESSION, "pr", "🟢")

  eq(result, nil, "result")
  eq(err, "label: session:01a10cf3-2655-7e48-9b9c-43dd6612bef5 is locked by another writer", "error")
  eq(stub.labels[SESSION], "🐍 Fix login", "label")
  eq(read_state(SESSION), '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "state")
  eq(lock_present(SESSION), "present", "lock")
end)

test("a lock left by a dead writer is broken and the update applies", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')
  hold_lock(SESSION, "1000000000 dead-writer")

  local result = fresh_label().update(SESSION, "pr", "🟢")

  eq(result.label, "🐍🟢 Fix login", "result")
  eq(stub.labels[SESSION], "🐍🟢 Fix login", "label")
  eq(lock_present(SESSION), "absent", "lock")
end)

test("an unknown session is an error and writes no state", function()
  stub_rex.install({ labels = {} })

  local result, err = fresh_label().update(SESSION, "stack", "🐍")

  eq(result, nil, "result")
  eq(err, "label: no session session:01a10cf3-2655-7e48-9b9c-43dd6612bef5", "error")
  eq(read_state(SESSION), nil, "state")
end)

local failures = 0
for i, t in ipairs(tests) do
  home = temp_root .. "/" .. i
  os.execute("mkdir -p '" .. home .. "'")
  local ok, err = pcall(t.fn)
  if ok then
    print("ok   " .. t.name)
  else
    failures = failures + 1
    print("FAIL " .. t.name .. "\n     " .. tostring(err))
  end
end
os.execute("rm -rf '" .. temp_root .. "'")

print(string.format("%d tests, %d failed", #tests, failures))
os.exit(failures == 0 and 0 or 1)
