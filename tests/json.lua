-- Minimal JSON for the stub rex.json: objects, arrays, strings, numbers,
-- booleans. Objects encode with sorted keys so state files compare as text.

local M = {}

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function encode_string(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return escapes[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local function is_array(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n > 0 and #t == n
end

function M.encode(v)
  local kind = type(v)
  if kind == "string" then return encode_string(v) end
  if kind == "number" or kind == "boolean" then return tostring(v) end
  if kind == "nil" then return "null" end
  if is_array(v) then
    local parts = {}
    for i, item in ipairs(v) do parts[i] = M.encode(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys)
  local parts = {}
  for i, k in ipairs(keys) do parts[i] = encode_string(k) .. ":" .. M.encode(v[k]) end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function utf8_char(code)
  if code < 0x80 then return string.char(code) end
  if code < 0x800 then
    return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
  end
  return string.char(0xE0 + math.floor(code / 0x1000),
    0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

function M.decode(text)
  local pos = 1

  local function fail(what)
    error("json: " .. what .. " at " .. pos, 0)
  end

  local function skip()
    pos = text:find("[^ \t\r\n]", pos) or #text + 1
  end

  local value

  local function string_value()
    local out = {}
    pos = pos + 1
    while true do
      local c = text:sub(pos, pos)
      if c == "" then fail("unterminated string") end
      if c == '"' then pos = pos + 1; return table.concat(out) end
      if c == "\\" then
        local e = text:sub(pos + 1, pos + 1)
        if e == "u" then
          out[#out + 1] = utf8_char(tonumber(text:sub(pos + 2, pos + 5), 16))
          pos = pos + 6
        else
          local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f" }
          out[#out + 1] = map[e] or e
          pos = pos + 2
        end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
  end

  local function container(close, read_item)
    local t = {}
    pos = pos + 1
    skip()
    if text:sub(pos, pos) == close then pos = pos + 1; return t end
    while true do
      read_item(t)
      skip()
      local c = text:sub(pos, pos)
      pos = pos + 1
      if c == close then return t end
      if c ~= "," then fail("expected , or " .. close) end
    end
  end

  value = function()
    skip()
    local c = text:sub(pos, pos)
    if c == "{" then
      return container("}", function(t)
        skip()
        if text:sub(pos, pos) ~= '"' then fail("expected key") end
        local k = string_value()
        skip()
        if text:sub(pos, pos) ~= ":" then fail("expected :") end
        pos = pos + 1
        t[k] = value()
      end)
    end
    if c == "[" then
      return container("]", function(t) t[#t + 1] = value() end)
    end
    if c == '"' then return string_value() end
    for word, v in pairs({ ["true"] = true, ["false"] = false }) do
      if text:sub(pos, pos + #word - 1) == word then pos = pos + #word; return v end
    end
    if text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil end
    local num = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
    if num == nil or num == "" then fail("unexpected input") end
    pos = pos + #num
    return tonumber(num)
  end

  local result = value()
  skip()
  if pos <= #text then fail("trailing input") end
  return result
end

return M
