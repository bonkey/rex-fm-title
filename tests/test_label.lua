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
  return real_getenv(name)
end

local function state_path(session)
  return home .. "/.local/state/rex/labels/" .. session .. ".json"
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

local function fresh_label()
  package.loaded.label = nil
  return require("label")
end

local function run_script(args)
  rex.args = args
  local chunk = assert(loadfile(root .. "/label.lua"))
  return pcall(chunk)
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
  local module_result = fresh_label().set(OTHER, "stack", "🐍")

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
  eq(result.status, "updated", "status")
  eq(stub.labels[SESSION], "007", "label")
end)

test("script reports a failure as an error", function()
  stub_rex.install({ labels = { [SESSION] = "shell" } })

  local ok, err = run_script({ session = SESSION, slot = "title", value = "x" })

  eq(ok, false, "script ran")
  eq(err, "slot must be stack, pr or base", "error")
end)

test("slots compose stack, pr, then base and keep purpose", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  write_state(SESSION, '{"purpose":"MPP-9 fix the login form"}')
  local label = fresh_label()

  label.set(SESSION, "pr", "🟢")
  label.set(SESSION, "stack", "🐍")
  local result = label.set(SESSION, "base", "Login form validation")

  eq(result.label, "🐍🟢 Login form validation", "result")
  eq(stub.labels[SESSION], "🐍🟢 Login form validation", "label")
  eq(read_state(SESSION), '{"base":"Login form validation","pr":"🟢","purpose":"MPP-9 fix the login form","stack":"🐍","written":"🐍🟢 Login form validation"}', "state")
end)

test("an empty glyph clears its slot", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍🟢 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","pr":"🟢","stack":"🐍","written":"🐍🟢 Fix login"}')

  local result = fresh_label().set(SESSION, "stack", "")

  eq(result.label, "🟢 Fix login", "result")
  eq(stub.labels[SESSION], "🟢 Fix login", "label")
  eq(read_state(SESSION), '{"base":"Fix login","pr":"🟢","written":"🟢 Fix login"}', "state")
end)

test("an explicitly empty base stays empty when glyph slots change", function()
  stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  local label = fresh_label()

  assert(label.set(SESSION, "stack", "🐍"))
  local cleared = assert(label.set(SESSION, "base", ""))
  local result = assert(label.set(SESSION, "pr", "🟢"))

  eq(cleared.label, "🐍", "cleared label")
  eq(result.label, "🐍🟢", "result")
  eq(read_state(SESSION), '{"base":"","pr":"🟢","stack":"🐍","written":"🐍🟢"}', "state")
end)

test("a missing value fails through either entry point", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')

  local result, module_err = fresh_label().set(SESSION, "stack")
  local ok, script_err = run_script({ session = SESSION, slot = "stack" })

  eq(result, nil, "module result")
  eq(ok, false, "script ran")
  eq(module_err, "value must be a string; pass it with --args to keep it one", "module error")
  eq(script_err, module_err, "script error")
  eq(#stub.set_calls, 0, "Rex renames")
  eq(read_state(SESSION), '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "state")
end)

test("an empty composed label records the Rex reset and allows later base updates", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  local label = fresh_label()

  local reset = assert(label.set(SESSION, "base", ""))
  local confirmed = read_state(SESSION)
  local repeated = assert(label.set(SESSION, "base", ""))
  local updated = assert(fresh_label().set(SESSION, "base", "Next title"))

  eq(reset.label, "quiet-meadow", "result")
  eq(confirmed, '{"base":"","written":"quiet-meadow"}', "reset state")
  eq(repeated.status, "unchanged", "repeated reset status")
  eq(#stub.set_calls, 2, "Rex renames")
  eq(updated.status, "updated", "next status")
  eq(stub.labels[SESSION], "Next title", "label")
end)

test("a rename strips the displayed prefix and preserves padded glyph slots", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  local label = fresh_label()

  local padded = assert(label.set(SESSION, "stack", "  🐍"))
  stub.labels[SESSION] = "🐍 My work"
  local result = assert(label.set(SESSION, "pr", "🟢"))

  eq(padded.label, "🐍 Fix login", "label after stripping leading whitespace")
  eq(result.label, "🐍🟢 My work", "label")
  eq(read_state(SESSION), '{"base":"My work","pr":"🟢","renamed":true,"stack":"  🐍","written":"🐍🟢 My work"}', "state")
end)

test("a rename after a padded glyph-only label keeps the glyph out of the base", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 My work" } })
  write_state(SESSION, '{"base":"","stack":"🐍 ","written":"🐍"}')

  local result = assert(fresh_label().set(SESSION, "stack", ""))

  eq(result.label, "My work", "result")
  eq(stub.labels[SESSION], "My work", "label")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"written":"My work"}', "state")
end)

test("glyphs alone when there is no base", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🟢" } })
  write_state(SESSION, '{"base":"","pr":"🟢","written":"🟢"}')

  local result = fresh_label().set(SESSION, "stack", "🐍")

  eq(result.label, "🐍🟢", "result")
  eq(stub.labels[SESSION], "🐍🟢", "label")
end)

test("repeating an update does not rename the session again", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Fix login" } })
  local label = fresh_label()

  label.set(SESSION, "stack", "🐍")
  local result = label.set(SESSION, "stack", "🐍")

  eq(result.status, "unchanged", "status")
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

    local result = fresh_label().set(SESSION, "pr", "")

    eq(read_state(SESSION):match('"base":"([^"]*)"'), case.base, "base")
    eq(read_state(SESSION):match('"renamed":(%a+)'), "true", "renamed")
    eq(result.label, case.label, "label")
  end)
end

test("the base update that discovers a rename leaves the live label alone", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 My work" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')

  local result = fresh_label().set(SESSION, "base", "Generated title")

  eq(result.status, "protected", "status")
  eq(result.label, "🐍 My work", "result")
  eq(stub.labels[SESSION], "🐍 My work", "label")
  eq(#stub.set_calls, 0, "Rex renames")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}', "state")
end)

test("glyph updates after a rename keep the person's name", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 My work" } })
  write_state(SESSION, '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}')
  local label = fresh_label()

  label.set(SESSION, "pr", "🟣")
  local result = label.set(SESSION, "base", "Generated title")

  eq(result.status, "protected", "status")
  eq(stub.labels[SESSION], "🐍🟣 My work", "label")
end)

test("a fresh helper process reads renamed=true and protects the base", function()
  stub_rex.install({ labels = {} })
  write_state(SESSION, '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}')
  local interpreter = arg[-1] or "lua5.1"

  local out = capture(string.format("HOME='%s' '%s' '%s/tests/fresh_helper.lua' '%s' '%s' base 'Generated title'",
    home, interpreter, root, SESSION, "🐍 My work"))

  eq(out, "protected|🐍 My work|0", "helper output")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"stack":"🐍","written":"🐍 My work"}', "state")
end)

test("a failed Rex write keeps the confirmed label and allows a retry", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Fix login" } })
  write_state(SESSION, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}')
  local label = fresh_label()

  local failed, err = label.set(SESSION, "pr",
    "This PR marker alone puts the session label beyond the supported length by using a complete sentence in a slot usually occupied by one glyph.")
  local kept = read_state(SESSION)
  local retried = label.set(SESSION, "pr", "🟢")

  eq(failed, nil, "failed result")
  eq(err, "label too long (status=400 code=bad_request)", "error")
  eq(kept, '{"base":"Fix login","stack":"🐍","written":"🐍 Fix login"}', "state after failure")
  eq(retried.status, "updated", "retry status")
  eq(stub.labels[SESSION], "🐍🟢 Fix login", "label after retry")
  eq(read_state(SESSION), '{"base":"Fix login","pr":"🟢","stack":"🐍","written":"🐍🟢 Fix login"}', "state")
end)

local function with_override(owner, key, override, action)
  local original = owner[key]
  owner[key] = function(...) return override(original, ...) end
  local ok, result, err = pcall(action)
  owner[key] = original
  if not ok then error(result, 0) end
  return result, err
end

test("a Rex reply failure after a successful rename leaves the update recoverable", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
  write_state(SESSION, '{"base":"Generated","written":"Generated"}')
  local label = fresh_label()

  local result, err = with_override(rex, "call", function(call, method, args)
    local reply, call_err = call(method, args)
    if method == "session.set_label" and reply then return nil, "connection closed" end
    return reply, call_err
  end, function() return label.set(SESSION, "base", "New title") end)
  local live = stub.labels[SESSION]
  local confirmed = read_state(SESSION)
  local retry = assert(fresh_label().set(SESSION, "base", "Next title"))

  eq(result, nil, "result")
  eq(err, "connection closed", "Rex error")
  eq(live, "New title", "label after reply failure")
  eq(confirmed, '{"base":"Generated","written":"Generated"}', "confirmed state")
  eq(retry.status, "updated", "retry status")
  eq(retry.label, "Next title", "retry label")
end)

local state_file_errors = {
  {
    name = "open",
    apply = function(open, path, mode)
      if mode == "r" and path == state_path(SESSION) then
        return nil, "Permission denied", 13
      end
      return open(path, mode)
    end,
    error = "Permission denied",
  },
  {
    name = "read",
    apply = function(open, path, mode)
      if mode ~= "r" or path ~= state_path(SESSION) then return open(path, mode) end
      local file = assert(open(path, mode))
      return {
        read = function() return nil, "Input/output error" end,
        close = function() return file:close() end,
      }
    end,
    error = "Input/output error",
  },
  {
    name = "write",
    apply = function(open, path, mode)
      if mode ~= "w" then return open(path, mode) end
      local file = assert(open(path, mode))
      return {
        write = function() return nil, "Disk quota exceeded" end,
        close = function() return file:close() end,
      }
    end,
    error = "Disk quota exceeded",
  },
  {
    name = "close",
    apply = function(open, path, mode)
      if mode ~= "w" then return open(path, mode) end
      local file = assert(open(path, mode))
      return {
        write = function() return true end,
        close = function()
          file:close()
          return nil, "No space left on device"
        end,
      }
    end,
    error = "No space left on device",
  },
}
for _, case in ipairs(state_file_errors) do
  test("a state file " .. case.name .. " error preserves the confirmed slots", function()
    local stub = stub_rex.install({ labels = { [SESSION] = "🐍 Generated" } })
    write_state(SESSION, '{"base":"Generated","purpose":"Work","stack":"🐍","written":"🐍 Generated"}')
    local label = fresh_label()

    local result, err = with_override(io, "open", case.apply, function()
      return label.set(SESSION, "pr", "🟢")
    end)

    eq(result, nil, "result")
    eq(err, case.error, "error")
    eq(#stub.set_calls, 0, "Rex renames")
    eq(read_state(SESSION), '{"base":"Generated","purpose":"Work","stack":"🐍","written":"🐍 Generated"}', "state")
  end)
end

test("a JSON encoding error preserves the confirmed slots", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
  write_state(SESSION, '{"base":"Generated","written":"Generated"}')
  local label = fresh_label()

  local result, err = with_override(rex.json, "encode", function()
    return nil, "cannot encode state"
  end, function() return label.set(SESSION, "pr", "🟢") end)

  eq(result, nil, "result")
  eq(err, "cannot encode state", "error")
  eq(#stub.set_calls, 0, "Rex renames")
  eq(read_state(SESSION), '{"base":"Generated","written":"Generated"}', "state")
end)

local publish_failures = {
  { base = "New title", applied = "New title" },
  { base = "", applied = "quiet-meadow" },
}
for _, case in ipairs(publish_failures) do
  test("a helper can retry a failed state publication for " .. case.applied, function()
    local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
    write_state(SESSION, '{"base":"Generated","purpose":"Work","written":"Generated"}')
    local label = fresh_label()

    local result, err = with_override(os, "rename", function(rename, from, to)
      if to == state_path(SESSION) then return nil, "Cannot publish state" end
      return rename(from, to)
    end, function() return label.set(SESSION, "base", case.base) end)
    local live = stub.labels[SESSION]
    local confirmed = read_state(SESSION)
    local interpreter = arg[-1] or "lua5.1"
    local retry = capture(string.format("HOME='%s' '%s' '%s/tests/fresh_helper.lua' '%s' '%s' base 'Next title'",
      home, interpreter, root, SESSION, live))

    eq(result, nil, "result")
    eq(err, "Cannot publish state", "error")
    eq(live, case.applied, "label after failed publication")
    eq(confirmed, '{"base":"Generated","purpose":"Work","written":"Generated"}', "confirmed state")
    eq(retry, "updated|Next title|1", "retry")
    eq(read_state(SESSION), '{"base":"Next title","purpose":"Work","written":"Next title"}', "state after retry")
  end)
end

test("a file failure while recording a reset allows the next base update", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
  write_state(SESSION, '{"base":"Generated","written":"Generated"}')
  local label = fresh_label()

  local result, err = with_override(os, "rename", function(rename, from, to)
    if stub.labels[SESSION] == "quiet-meadow" then return nil, "Cannot stage reset name" end
    return rename(from, to)
  end, function() return label.set(SESSION, "base", "") end)
  local live = stub.labels[SESSION]
  local confirmed = read_state(SESSION)
  local retry = assert(fresh_label().set(SESSION, "base", "Next title"))

  eq(result, nil, "result")
  eq(err, "Cannot stage reset name", "error")
  eq(live, "Generated", "label after rollback")
  eq(confirmed, '{"base":"Generated","written":"Generated"}', "confirmed state")
  eq(retry.label, "Next title", "retry label")
end)

-- Rex applies the reset to its own name, then the helper loses track of it.
local lost_resets = {
  {
    point = "a lost set_label reply",
    fail = function(method, reply)
      if method == "session.set_label" and reply then return true end
    end,
  },
  {
    point = "a failed readback",
    fail = function(method, reply, stub)
      if method == "session.list" and stub.labels[SESSION] == "quiet-meadow" then return true end
    end,
  },
}
for _, case in ipairs(lost_resets) do
  test("an applied reset after " .. case.point .. " allows the next base update", function()
    local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
    write_state(SESSION, '{"base":"Generated","purpose":"Work","written":"Generated"}')
    local label = fresh_label()

    local result, err = with_override(rex, "call", function(call, method, args)
      local reply, call_err = call(method, args)
      if case.fail(method, reply, stub) then return nil, "connection closed" end
      return reply, call_err
    end, function() return label.set(SESSION, "base", "") end)
    local live = stub.labels[SESSION]
    local retry = assert(fresh_label().set(SESSION, "base", "Next title"))

    eq(result, nil, "result")
    eq(err, "connection closed", "Rex error")
    eq(live, "quiet-meadow", "label after reset")
    eq(retry.status, "updated", "retry status")
    eq(stub.labels[SESSION], "Next title", "label after retry")
    eq(read_state(SESSION), '{"base":"Next title","purpose":"Work","written":"Next title"}', "state after retry")
  end)
end

test("a reset Rex did not apply is discarded by the next base update", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
  write_state(SESSION, '{"base":"Generated","written":"Generated"}')
  local label = fresh_label()
  with_override(rex, "call", function(call, method, args)
    if method == "session.set_label" then return nil, "connection closed" end
    return call(method, args)
  end, function() return label.set(SESSION, "base", "") end)

  local result = assert(fresh_label().set(SESSION, "base", "Next title"))

  eq(result.status, "updated", "status")
  eq(stub.labels[SESSION], "Next title", "label")
  eq(read_state(SESSION), '{"base":"Next title","written":"Next title"}', "state")
end)

test("a manual rename is protected after a failed state publication", function()
  local stub = stub_rex.install({ labels = { [SESSION] = "Generated" } })
  write_state(SESSION, '{"base":"Generated","written":"Generated"}')
  local label = fresh_label()
  with_override(os, "rename", function(rename, from, to)
    if to == state_path(SESSION) then return nil, "Cannot publish state" end
    return rename(from, to)
  end, function() return label.set(SESSION, "base", "New title") end)
  stub.labels[SESSION] = "My work"

  local result = assert(fresh_label().set(SESSION, "base", "Next title"))

  eq(result.status, "protected", "result")
  eq(stub.labels[SESSION], "My work", "label")
  eq(read_state(SESSION), '{"base":"My work","renamed":true,"written":"My work"}', "state")
end)

test("a fresh writer can update after the previous writer exits holding the lock", function()
  local interpreter = arg[-1] or "lua5.1"
  local command = string.format("HOME='%s' '%s' '%s/tests/fresh_helper.lua' '%s' Generated pr '🟢'",
    home, interpreter, root, SESSION)

  local abandoned = capture(command .. " --exit-on-list")
  local restarted = capture(command)

  eq(abandoned, "writer exited while reading Rex", "abandoned writer")
  eq(restarted, "updated|🟢 Generated|1", "fresh writer")
  eq(read_state(SESSION), '{"base":"Generated","pr":"🟢","written":"🟢 Generated"}', "state")
end)

test("the session stays locked while a live writer calls Rex", function()
  stub_rex.install({ labels = { [SESSION] = "Generated" } })
  local label = fresh_label()
  local lock_path = state_path(SESSION) .. ".lockfile"
  local checked

  local result = with_override(rex, "call", function(call, method, args)
    if method == "session.set_label" then
      checked = rex.exec({ "perl", "-MFcntl=LOCK_EX,LOCK_NB", "-MErrno=EWOULDBLOCK", "-e", [[
        open(my $lock, '>>', $ARGV[0]) or die $!;
        exit(flock($lock, LOCK_EX | LOCK_NB) || $! != EWOULDBLOCK ? 1 : 0);
      ]], lock_path })
    end
    return call(method, args)
  end, function() return label.set(SESSION, "pr", "🟢") end)

  eq(result.status, "updated", "update")
  eq(checked.ok, true, "second process found the lock held")
end)

test("a lock release failure is reported and the next writer can update", function()
  stub_rex.install({ labels = { [SESSION] = "Generated" } })
  local label = fresh_label()

  local result, err = with_override(rex.exec, "start", function(start, argv, opts)
    local holder = start(argv, opts)
    local wait = holder.wait
    holder.wait = function(self, seconds)
      local outcome, wait_err = wait(self, seconds)
      if seconds then return outcome, wait_err end
      return { ok = false, stderr = "close failed" }
    end
    return holder
  end, function() return label.set(SESSION, "pr", "🟢") end)
  local next_result = assert(label.set(SESSION, "stack", "🐍"))

  eq(result, nil, "result")
  eq(err, "release label lock: close failed", "error")
  eq(next_result.label, "🐍🟢 Generated", "next label")
end)

test("an unknown session is an error and writes no state", function()
  stub_rex.install({ labels = { [OTHER] = "shell" } })

  local result, err = fresh_label().set(SESSION, "stack", "🐍")

  eq(result, nil, "result")
  eq(err, "session not found: session:01a10cf3-2655-7e48-9b9c-43dd6612bef5", "error")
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
