-- Minimal JSON encode/decode. Arrays are Lua sequences; mark an empty table as an
-- array with json.array({}) or it is encoded as {}.
local json = {}

local array_mt = { __jsontype = "array" }
function json.array(t)
  return setmetatable(t or {}, array_mt)
end

local escapes = {
  ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
  ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

local function encode_string(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return escapes[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local function is_array(t)
  if getmetatable(t) == array_mt then return true end
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  if n == 0 then return false end
  for i = 1, n do
    if t[i] == nil then return false end
  end
  return true
end

local encode

local function encode_table(t, out)
  if is_array(t) then
    out[#out + 1] = "["
    for i = 1, #t do
      if i > 1 then out[#out + 1] = "," end
      encode(t[i], out)
    end
    out[#out + 1] = "]"
  else
    out[#out + 1] = "{"
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local first = true
    for _, k in ipairs(keys) do
      local v = t[k]
      if v == nil then v = t[tonumber(k)] end
      if v ~= nil and type(v) ~= "function" then
        if not first then out[#out + 1] = "," end
        first = false
        out[#out + 1] = encode_string(k)
        out[#out + 1] = ":"
        encode(v, out)
      end
    end
    out[#out + 1] = "}"
  end
end

encode = function(v, out)
  local tv = type(v)
  if tv == "nil" then
    out[#out + 1] = "null"
  elseif tv == "boolean" then
    out[#out + 1] = v and "true" or "false"
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      out[#out + 1] = "null"
    elseif math.floor(v) == v and math.abs(v) < 1e15 then
      out[#out + 1] = string.format("%.0f", v)
    else
      out[#out + 1] = string.format("%.17g", v)
    end
  elseif tv == "string" then
    out[#out + 1] = encode_string(v)
  elseif tv == "table" then
    encode_table(v, out)
  else
    out[#out + 1] = "null"
  end
end

function json.encode(v)
  local out = {}
  encode(v, out)
  return table.concat(out)
end

-- Decoder ---------------------------------------------------------------

local function decode_error(str, i, msg)
  error(string.format("json: %s at %d", msg, i), 0)
end

local function skip_ws(str, i)
  local _, e = str:find("^[ \n\r\t]*", i)
  return e + 1
end

local decode_value

local function utf8_char(cp)
  if cp < 0x80 then return string.char(cp) end
  if cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
  end
  if cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
  end
  return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
    0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local function decode_string(str, i)
  local out = {}
  i = i + 1
  while true do
    local c = str:sub(i, i)
    if c == "" then decode_error(str, i, "unterminated string") end
    if c == '"' then return table.concat(out), i + 1 end
    if c == "\\" then
      local n = str:sub(i + 1, i + 1)
      local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
      if map[n] then
        out[#out + 1] = map[n]
        i = i + 2
      elseif n == "u" then
        local cp = tonumber(str:sub(i + 2, i + 5), 16)
        if not cp then decode_error(str, i, "bad unicode escape") end
        i = i + 6
        if cp >= 0xD800 and cp <= 0xDBFF and str:sub(i, i + 1) == "\\u" then
          local lo = tonumber(str:sub(i + 2, i + 5), 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            i = i + 6
          end
        end
        out[#out + 1] = utf8_char(cp)
      else
        decode_error(str, i, "bad escape")
      end
    else
      local s, e = str:find('^[^"\\]+', i)
      out[#out + 1] = str:sub(s, e)
      i = e + 1
    end
  end
end

decode_value = function(str, i)
  i = skip_ws(str, i)
  local c = str:sub(i, i)
  if c == "{" then
    local obj = {}
    i = skip_ws(str, i + 1)
    if str:sub(i, i) == "}" then return obj, i + 1 end
    while true do
      i = skip_ws(str, i)
      if str:sub(i, i) ~= '"' then decode_error(str, i, "expected key") end
      local key
      key, i = decode_string(str, i)
      i = skip_ws(str, i)
      if str:sub(i, i) ~= ":" then decode_error(str, i, "expected ':'") end
      local val
      val, i = decode_value(str, i + 1)
      obj[key] = val
      i = skip_ws(str, i)
      local d = str:sub(i, i)
      if d == "}" then return obj, i + 1 end
      if d ~= "," then decode_error(str, i, "expected ',' or '}'") end
      i = i + 1
    end
  elseif c == "[" then
    local arr = json.array({})
    i = skip_ws(str, i + 1)
    if str:sub(i, i) == "]" then return arr, i + 1 end
    while true do
      local val
      val, i = decode_value(str, i)
      arr[#arr + 1] = val
      i = skip_ws(str, i)
      local d = str:sub(i, i)
      if d == "]" then return arr, i + 1 end
      if d ~= "," then decode_error(str, i, "expected ',' or ']'") end
      i = i + 1
    end
  elseif c == '"' then
    return decode_string(str, i)
  elseif str:sub(i, i + 3) == "true" then
    return true, i + 4
  elseif str:sub(i, i + 4) == "false" then
    return false, i + 5
  elseif str:sub(i, i + 3) == "null" then
    return nil, i + 4
  else
    local s, e = str:find("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if not s then decode_error(str, i, "unexpected character") end
    return tonumber(str:sub(s, e)), e + 1
  end
end

function json.decode(str)
  if type(str) ~= "string" then return nil, "not a string" end
  local ok, res = pcall(function()
    local v = decode_value(str, 1)
    return v
  end)
  if ok then return res end
  return nil, res
end

return json
