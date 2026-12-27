-- Sends link requests and event batches to the server from a background thread.
-- One request in flight at a time; failures back off 2s, 4s, 8s ... 60s.
local json = BPR.json
local store = BPR.store
local net = {}

local MAX_BATCH = 100
local MAX_BYTES = 250 * 1024
local TIMEOUT = 45

net.thread = nil
net.in_flight = nil      -- { id, kind, run, cb, sent_at }
net.control = {}         -- link requests waiting, sent before events
net.next_id = 0
net.wait_until = 0       -- no event sends before this time
net.fails = 0
net.batch_limit = MAX_BATCH
net.offline = false
net.not_started_tries = {}

local req_channel, resp_channel

function net.init()
  req_channel = love.thread.getChannel("bpr_request")
  resp_channel = love.thread.getChannel("bpr_response")
  req_channel:clear()
  resp_channel:clear()
  local code = NFS.read(BPR.path .. "src/net_thread.lua")
  if not code then
    BPR.log("net thread source missing")
    return
  end
  net.thread = love.thread.newThread(code)
  net.thread:start()
end

function net.base_url()
  local url = BPR.server_override or BPR.config.server or ""
  if url == "" then url = BPR.DEFAULT_SERVER end
  return (url:gsub("/+$", ""))
end

local function now() return love.timer.getTime() end

local function backoff()
  net.fails = net.fails + 1
  local delay = math.min(60, 2 ^ net.fails)
  net.wait_until = now() + delay
  net.offline = true
end

local function send(kind, method, path, body, auth, cb, extra)
  net.next_id = net.next_id + 1
  local req = {
    id = net.next_id,
    method = method,
    url = net.base_url() .. path,
    body = body,
    auth = auth,
  }
  net.in_flight = { id = req.id, kind = kind, cb = cb, sent_at = now() }
  if extra then for k, v in pairs(extra) do net.in_flight[k] = v end end
  req_channel:push(req)
end

-- Link requests (redeem, me). cb(status, decoded_body, raw_body).
function net.request(method, path, body_table, use_key, cb)
  net.control[#net.control + 1] = {
    method = method, path = path,
    body = body_table and json.encode(body_table) or nil,
    use_key = use_key, cb = cb,
  }
end

-- Events ----------------------------------------------------------------

local function run_items(run_id)
  local list = {}
  for i, item in ipairs(store.queue) do
    if item.run == run_id then list[#list + 1] = i end
  end
  return list
end

local function remove_where(pred)
  local kept = {}
  for _, item in ipairs(store.queue) do
    if not pred(item) then kept[#kept + 1] = item end
  end
  store.queue = kept
  store.dirty = true
end

-- Gives the run's queued events consecutive seq numbers from `from`.
local function renumber(run_id, from)
  local seq = from
  for _, item in ipairs(store.queue) do
    if item.run == run_id then
      item.ev.seq = seq
      seq = seq + 1
    end
  end
  local run = store.run(run_id)
  if run then run.nextSeq = seq end
  store.dirty = true
end

local function build_batch()
  local head = store.queue[1]
  if not head then return nil end
  local run_id = head.run
  local parts, bytes, max_seq = {}, 0, 0
  for _, item in ipairs(store.queue) do
    if item.run ~= run_id or #parts >= net.batch_limit then break end
    local s = json.encode(item.ev)
    if #parts > 0 and bytes + #s > MAX_BYTES then break end
    parts[#parts + 1] = s
    bytes = bytes + #s + 1
    max_seq = item.ev.seq
  end
  local body = '{"clientRunId":' .. json.encode(run_id) .. ',"events":[' .. table.concat(parts, ",") .. "]}"
  return run_id, body, #parts, max_seq
end

local function on_events_response(f, status, data, raw, retry_after)
  local run_id = f.run
  local code = type(data) == "table" and data.code or nil
  if status == 200 then
    net.fails, net.offline = 0, false
    local acked = type(data) == "table" and tonumber(data.ackedSeq) or f.max_seq
    remove_where(function(item) return item.run == run_id and item.ev.seq <= acked end)
    local run = store.run(run_id)
    if run and type(data) == "table" then
      run.runId = data.runId
      run.url = data.url
    end
    net.not_started_tries[run_id] = nil
    BPR.on_events_sent(run_id, data)
  elseif status == 401 then
    BPR.unlink("Not linked")
  elseif status == 409 and code == "seq_gap" then
    local n = tonumber(data.expectedSeq) or 1
    remove_where(function(item) return item.run == run_id and item.ev.seq < n end)
    local first = store.queue[1]
    if first and first.run == run_id and first.ev.seq ~= n then
      BPR.log("server expects seq " .. n .. ", renumbering")
      renumber(run_id, n)
    end
  elseif status == 409 and code == "run_not_started" then
    local tries = (net.not_started_tries[run_id] or 0) + 1
    net.not_started_tries[run_id] = tries
    local run = store.run(run_id)
    if tries <= 2 and run and run.runStart then
      BPR.log("server has not seen this run; sending run_start again")
      remove_where(function(item) return item.run == run_id and item.ev.type == "run_start" end)
      local start = {}
      for k, v in pairs(run.runStart) do start[k] = v end
      start.seq = 1
      table.insert(store.queue, 1, { run = run_id, ev = start })
      renumber(run_id, 1)
    else
      BPR.log("dropping events of a run the server will not start")
      remove_where(function(item) return item.run == run_id end)
    end
  elseif status == 400 and code == "bad_event" then
    local n = tonumber(data.seq)
    BPR.log("server rejected event " .. tostring(n) .. ": " .. tostring(data.error))
    if not n or n <= 1 then
      remove_where(function(item) return item.run == run_id end)
    else
      remove_where(function(item) return item.run == run_id and item.ev.seq == n end)
      for _, item in ipairs(store.queue) do
        if item.run == run_id and item.ev.seq > n then item.ev.seq = item.ev.seq - 1 end
      end
      local run = store.run(run_id)
      if run then run.nextSeq = run.nextSeq - 1 end
      store.dirty = true
    end
  elseif status == 413 then
    if net.batch_limit > 1 then
      net.batch_limit = math.max(1, math.floor(net.batch_limit / 2))
    else
      BPR.log("event too large to send; dropping it")
      local head = store.queue[1]
      if head then
        remove_where(function(item) return item == head end)
        renumber(run_id, head.ev.seq)
      end
    end
  elseif status == 429 then
    net.wait_until = now() + (tonumber(retry_after) or 30)
  elseif status == 400 then
    BPR.log("server refused a batch (" .. tostring(code) .. "); dropping it")
    remove_where(function(item) return item.run == run_id and item.ev.seq <= f.max_seq end)
  else
    backoff()
  end
end

-- Called every frame.
function net.update()
  if not req_channel then return end
  -- Collect a finished request.
  local resp = resp_channel:pop()
  while resp do
    local f = net.in_flight
    if f and resp.id == f.id then
      net.in_flight = nil
      local data = json.decode(resp.body or "")
      local status = tonumber(resp.status) or 0
      if f.kind == "events" then
        on_events_response(f, status, data, resp.body, resp.retry_after)
      else
        if status == 0 then net.offline = true else net.offline = false end
        if status == 401 and f.use_key then BPR.unlink("Not linked") end
        if f.cb then
          local ok, err = pcall(f.cb, status, data, resp.body)
          if not ok then BPR.log("callback failed: " .. tostring(err)) end
        end
      end
    end
    resp = resp_channel:pop()
  end

  if net.in_flight then
    if now() - net.in_flight.sent_at > TIMEOUT then
      -- The thread is stuck on a request; start a fresh one.
      BPR.log("request timed out")
      local f = net.in_flight
      net.in_flight = nil
      -- The old thread keeps waiting on the same channel; either may take later requests.
      net.thread = love.thread.newThread(NFS.read(BPR.path .. "src/net_thread.lua"))
      net.thread:start()
      if f.kind == "events" then backoff() elseif f.cb then pcall(f.cb, 0, nil, "timeout") end
    end
    return
  end

  -- Link requests go first.
  local c = table.remove(net.control, 1)
  if c then
    local key = c.use_key and BPR.config.key or nil
    if c.use_key and (not key or key == "") then
      if c.cb then pcall(c.cb, 401, nil, "") end
      return
    end
    send("control", c.method, c.path, c.body, key, c.cb, { use_key = c.use_key })
    return
  end

  -- Then events.
  if not BPR.linked() or #store.queue == 0 or now() < net.wait_until then return end
  local run_id, body, count, max_seq = build_batch()
  if not run_id then return end
  send("events", "POST", "/api/recorder/events", body, BPR.config.key, nil, { run = run_id, count = count, max_seq = max_seq })
end

-- After a failure, try again soon (used when the player links again).
function net.retry_now()
  net.wait_until = 0
  net.fails = 0
end

return net
