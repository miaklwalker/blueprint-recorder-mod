-- Runs in its own love.thread. Takes one request at a time from bpr_request,
-- performs it and pushes the result to bpr_response. Never touches game state.
require("love.timer")

local IN = love.thread.getChannel("bpr_request")
local OUT = love.thread.getChannel("bpr_response")

local ok_https, https = pcall(require, "https")
local ok_socket, socket_http = pcall(require, "socket.http")
local ok_ltn12, ltn12 = pcall(require, "ltn12")
if ok_socket then socket_http.TIMEOUT = 20 end

local function lower_headers(h)
  local out = {}
  for k, v in pairs(h or {}) do out[string.lower(tostring(k))] = tostring(v) end
  return out
end

local function via_socket(req)
  local chunks = {}
  local headers = {}
  for k, v in pairs(req.headers or {}) do headers[k] = v end
  if req.body then headers["Content-Length"] = tostring(#req.body) end
  local r, code, resp_headers = socket_http.request({
    url = req.url,
    method = req.method,
    headers = headers,
    source = req.body and ltn12.source.string(req.body) or nil,
    sink = ltn12.sink.table(chunks),
  })
  if not r then return 0, tostring(code), {} end
  return tonumber(code) or 0, table.concat(chunks), lower_headers(resp_headers)
end

local function via_https(req)
  local opts = { method = req.method, headers = req.headers }
  if req.body then opts.data = req.body end
  local code, body, resp_headers = https.request(req.url, opts)
  return tonumber(code) or 0, body or "", lower_headers(resp_headers)
end

while true do
  local req = IN:demand()
  if type(req) == "table" and req.quit then break end
  if type(req) == "table" then
    -- Channel tables must be flat, so headers are built here.
    req.headers = { ["Accept"] = "application/json", ["User-Agent"] = "BlueprintRecorder" }
    if req.body then req.headers["Content-Type"] = "application/json" end
    if req.auth and req.auth ~= "" then req.headers["Authorization"] = "Bearer " .. req.auth end
    local is_http = req.url:sub(1, 7) == "http://"
    local ok, code, body, headers
    if is_http and ok_socket and ok_ltn12 then
      ok, code, body, headers = pcall(via_socket, req)
    elseif ok_https then
      ok, code, body, headers = pcall(via_https, req)
    elseif ok_socket and ok_ltn12 then
      ok, code, body, headers = pcall(via_socket, req)
    else
      ok, code = false, "no http library"
    end
    if ok then
      OUT:push({ id = req.id, status = code, body = body, retry_after = headers and headers["retry-after"] })
    else
      OUT:push({ id = req.id, status = 0, body = tostring(code) })
    end
  end
end
