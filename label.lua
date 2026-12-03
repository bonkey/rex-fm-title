-- label.lua: compose a Rex session label from shared slots.
--
-- Three plugins share one label per session. rex-stack-icon owns the `stack`
-- slot, rex-pr-emoji owns `pr` and rex-fm-title owns `base`. The label reads
-- stack and pr glued together, one space, then base:
--
--   🐍🟢 Fix the login form
--
-- State lives in ~/.local/state/rex/labels/<session-id>.json, a JSON object
-- with the optional fields base, stack, pr, written, renamed and purpose.
-- `written` is the last label this helper confirmed in Rex. When the live
-- label differs from it, a person renamed the session: the live label, with
-- the old glyph prefix stripped, becomes the base and `renamed` turns true,
-- so later base updates leave that name alone.
--
-- As a module (Lua 5.1, inside a Rex script or init.lua):
--
--   local label = require("label")
--   local result, err = label.set(session_id, "stack", "🐍")
--
-- As a script:
--
--   rex do label.lua session=<id> slot=<stack|pr|base> value=<text>
--   rex do label.lua --args '{"session":"<id>","slot":"base","value":"42"}'
--
-- Use --args for a value Rex would otherwise read as a number or boolean.
--
-- Each update holds an advisory lock on <state file>.lockfile, released by
-- the operating system when the holder exits.

local M = {}

local SLOTS = { stack = true, pr = true, base = true }
local ENOENT = 2

-- Rex owns the child's stdin pipe. EOF releases the lock even if Rex is
-- killed. Keep the lock file in place so every writer locks the same inode.
local HOLD_LOCK = [[
use Fcntl qw(LOCK_EX);
open(my $lock, '>>', $ARGV[0]) or die "open label lock: $!\n";
flock($lock, LOCK_EX) or die "acquire label lock: $!\n";
$| = 1;
print "locked\n" or die "report label lock: $!\n";
defined(read(STDIN, my $byte, 1)) or die "wait for label lock release: $!\n";
close($lock) or die "release label lock: $!\n";
]]

-- Lua's byte patterns recognize ASCII whitespace. Rex also trims the
-- non-ASCII Unicode White_Space characters.
local function unicode_space(character)
  return character and (character == "\194\133" or character == "\194\160"
    or character == "\225\154\128" or character:match("^\226\128[\128-\138\168\169\175]$")
    or character == "\226\129\159" or character == "\227\128\128")
end

local function trim_start(s)
  local start = 1
  while true do
    start = s:match("^%s*()", start)
    local character = s:match("^([\194-\227][\128-\191]+)", start)
    if not unicode_space(character) then return s:sub(start) end
    start = start + #character
  end
end

local function trim(s)
  s = trim_start(s)
  while true do
    s = s:gsub("%s+$", "")
    local character = s:match("([\194-\227][\128-\191]+)$")
    if not unicode_space(character) then return s end
    s = s:sub(1, -#character - 1)
  end
end

local function glyphs(state)
  return (state.stack or "") .. (state.pr or "")
end

-- The label Rex shows for these slots. Rex trims whitespace from labels, so
-- the composed label is trimmed the same way to compare equal to the live one.
local function compose(state)
  local prefix, base = trim_start(glyphs(state)), state.base or ""
  if prefix ~= "" and base ~= "" then
    return trim(prefix .. " " .. base)
  end
  return trim(prefix .. base)
end

local function state_dir()
  local home = os.getenv("HOME")
  if home == nil or home == "" then return nil, "HOME is not set" end
  return home .. "/.local/state/rex/labels"
end

local function run(argv)
  local r, err = rex.exec(argv)
  if r == nil then return nil, err end
  if not r.ok then
    return nil, table.concat(argv, " ") .. ": " .. trim(r.stderr or "")
  end
  return true
end

local function stop_lock(holder)
  holder:kill()
  holder:wait(1)
end

local function acquire(path)
  local output = ""
  local holder, err = rex.exec.start({ "perl", "-e", HOLD_LOCK, path }, {
    stdin = true,
    stdout = function(chunk) output = output .. chunk end,
  })
  if holder == nil then return nil, err end

  for _ = 1, 100 do
    local result, wait_err = holder:wait(0.05)
    if result then return nil, "label lock stopped before acquisition: " .. trim(result.stderr or "") end
    if wait_err ~= "timeout" then
      stop_lock(holder)
      return nil, wait_err
    end
    if output == "locked\n" then return holder end
  end
  stop_lock(holder)
  return nil, "label lock busy: " .. path
end

local function release(holder)
  local called, closed, err = pcall(holder.close_stdin, holder)
  if not called or closed == false or err ~= nil then
    stop_lock(holder)
    return nil, "release label lock: " .. tostring(err or closed)
  end
  local result, wait_err = holder:wait()
  if result == nil then return nil, wait_err end
  if not result.ok then return nil, "release label lock: " .. trim(result.stderr or "") end
  return true
end

local function read_state(path)
  local f, err, errno = io.open(path, "r")
  if f == nil then
    if errno == ENOENT then return false end
    return nil, err
  end
  local text, read_err = f:read("*a")
  local closed, close_err = f:close()
  if text == nil then return nil, read_err end
  if not closed then return nil, close_err end
  local ok, state = pcall(rex.json.decode, text)
  if not ok or type(state) ~= "table" then
    return nil, "unreadable label state: " .. path
  end
  return state
end

local function save_state(path, state, tmp)
  local encoded, encode_err = rex.json.encode(state)
  if encoded == nil then return nil, encode_err end

  tmp = tmp or path .. ".tmp"
  local f, err = io.open(tmp, "w")
  if f == nil then return nil, err end
  local written, write_err = f:write(encoded)
  local closed, close_err = f:close()
  if not written or not closed then
    os.remove(tmp)
    return nil, write_err or close_err
  end
  local renamed, rerr = os.rename(tmp, path)
  if not renamed then
    os.remove(tmp)
    return nil, rerr
  end
  return true
end

local function live_label(session_id)
  local list, err = rex.call("session.list", {})
  if list == nil then return nil, err end
  for _, s in ipairs(list.sessions or list) do
    if s.session_id == session_id then return s.label or "" end
  end
  return nil, "session not found: " .. session_id
end

local function write_label(session_id, label)
  local attached, err = rex.call("session.attach", { session_id = session_id })
  if attached == nil then return nil, err end
  local result
  result, err = rex.call("session.set_label", { session_id = session_id, label = label })
  if result == nil then return nil, err end
  return true
end

-- A live label that differs from the one written last is a person's rename.
-- Their name becomes the base, without the glyphs this helper put in front.
-- Match the glyphs as Rex displayed them, trimmed, followed by whitespace.
local function adopt_rename(state, live)
  local prefix = trim(glyphs(state))
  local base = live
  if prefix ~= "" and live:sub(1, #prefix) == prefix then
    base = live:sub(#prefix + 1):match("^%s+(.+)$") or live
  end
  state.base = base
  state.renamed = true
  state.written = live
end

-- Journal the candidate before changing Rex, with the live label it
-- replaces. A fresh helper settles the journal against the live label.
local function apply_label(path, session_id, state, live)
  local pending, tmp = path .. ".pending", path .. ".tmp"
  local journal = { state = state, replaces = live }
  local saved, err = save_state(pending, journal, tmp)
  if not saved then return nil, err end

  local applied, write_err = write_label(session_id, state.written)
  -- A lost reply can follow an applied rename. Leave the candidate for the
  -- next live-label comparison and keep the confirmed file intact.
  if not applied then return nil, write_err end

  if state.written == "" then
    state.written, err = live_label(session_id)
    if state.written == nil then return nil, err end
    saved, err = save_state(pending, journal, tmp)
    if not saved then
      -- The server chose the reset name. If it cannot be journaled, restore
      -- the old label while Rex still shows the reset name.
      local current, restore_err = live_label(session_id)
      if current == state.written and current ~= live then
        local _, rollback_err = write_label(session_id, live)
        restore_err = rollback_err
      end
      if restore_err then return nil, err .. "; " .. restore_err end
      return nil, err
    end
  end

  saved, err = save_state(path, state, tmp)
  if not saved then return nil, err end
  return os.remove(pending)
end

-- The state an unfinished publication left in Rex, or nil when Rex does not
-- show it. A reset journals an empty label: any change from the label it
-- replaces is the name the server restored, which the helper then owns.
local function settle_journal(journal, live)
  local state = journal.state
  if type(state) ~= "table" then return nil end
  if state.written == "" and journal.replaces ~= nil and live ~= journal.replaces then
    state.written = live
  end
  if state.written == live then return state end
  return nil
end

local function update(path, session_id, slot, value)
  local state, err = read_state(path)
  if state == nil then return nil, err end
  state = state or {}
  local pending_path = path .. ".pending"
  local pending, pending_err = read_state(pending_path)
  if pending == nil then return nil, pending_err end

  local live
  live, err = live_label(session_id)
  if live == nil then return nil, err end

  if pending then
    local settled = settle_journal(pending, live)
    if settled then
      local published, publish_err = save_state(path, settled)
      if not published then return nil, publish_err end
      state = settled
    end
    local removed, remove_err = os.remove(pending_path)
    if not removed then return nil, remove_err end
  end

  if state.written ~= nil and state.written ~= live then
    adopt_rename(state, live)
  elseif state.base == nil then
    state.base = live
  end

  if slot == "base" and state.renamed then
    local ok, serr = save_state(path, state)
    if not ok then return nil, serr end
    return { status = "protected", label = live }
  end

  local already_reset = state.written == live and compose(state) == ""
  state[slot] = value
  if slot ~= "base" and value == "" then state[slot] = nil end
  local label = compose(state)
  local status = "unchanged"
  if label == "" and already_reset then label = live end
  state.written = label
  local ok, save_err
  if label ~= live then
    ok, save_err = apply_label(path, session_id, state, live)
    status = "updated"
  else
    ok, save_err = save_state(path, state)
  end
  if not ok then return nil, save_err end
  return { status = status, label = state.written }
end

-- Set one slot of a session's label and apply the composed label in Rex.
-- Returns { status = "updated" | "unchanged" | "protected", label = ... },
-- or nil and an error message.
function M.set(session_id, slot, value)
  if type(session_id) ~= "string" or session_id == ""
    or session_id:find("/") ~= nil or session_id:sub(1, 1) == "." then
    return nil, "session must be a session ID"
  end
  if not SLOTS[slot] then
    return nil, "slot must be stack, pr or base"
  end
  if type(value) ~= "string" then
    return nil, "value must be a string; pass it with --args to keep it one"
  end

  local dir, err = state_dir()
  if dir == nil then return nil, err end
  local ok, derr = run({ "mkdir", "-p", dir })
  if not ok then return nil, derr end

  local path = dir .. "/" .. session_id .. ".json"
  local holder, lerr = acquire(path .. ".lockfile")
  if not holder then return nil, lerr end

  local done, result, uerr = pcall(update, path, session_id, slot, value)
  local released, release_err = release(holder)
  if not done then result, uerr = nil, tostring(result) end
  if not released then
    if uerr then return nil, uerr .. "; " .. release_err end
    return nil, release_err
  end
  return result, uerr
end

-- `require` passes the module name; `rex do` passes no name, or a path.
local modname = ...
local is_script = type(modname) ~= "string" or modname:find("/") ~= nil
  or modname:find("%.lua$") ~= nil
if is_script and rex ~= nil and type(rex.args) == "table" then
  local result, err = M.set(rex.args.session, rex.args.slot, rex.args.value)
  if result == nil then error(err, 0) end
  return result
end

return M
