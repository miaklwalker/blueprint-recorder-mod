-- The send queue and per-run counters, kept on disk in the game's save folder
-- (BlueprintRecorder/), so nothing is lost when the game closes.
local json = BPR.json
local store = {}

local DIR = "BlueprintRecorder"
local QUEUE_FILE = DIR .. "/queue.json"
local RUNS_FILE = DIR .. "/runs.json"
local MAX_RUNS = 30
local MAX_QUEUE = 20000

store.queue = {}   -- { { run = clientRunId, ev = event }, ... } in send order
store.runs = {}    -- clientRunId -> { nextSeq = n, runStart = event, touched = t }
store.dirty = false
store.last_write = 0

local function read(path)
  if not love.filesystem.getInfo(path) then return nil end
  local data = love.filesystem.read(path)
  if not data then return nil end
  return json.decode(data)
end

function store.load()
  love.filesystem.createDirectory(DIR)
  local q = read(QUEUE_FILE)
  if type(q) == "table" and type(q.queue) == "table" then
    for _, item in ipairs(q.queue) do
      if type(item) == "table" and type(item.run) == "string" and type(item.ev) == "table" then
        store.queue[#store.queue + 1] = item
      end
    end
  end
  local r = read(RUNS_FILE)
  if type(r) == "table" and type(r.runs) == "table" then
    store.runs = r.runs
  end
end

function store.write_now()
  love.filesystem.createDirectory(DIR)
  love.filesystem.write(QUEUE_FILE, json.encode({ queue = json.array(store.queue) }))
  -- Keep only the most recently used runs.
  local ids = {}
  for id, run in pairs(store.runs) do ids[#ids + 1] = { id = id, t = run.touched or 0 } end
  if #ids > MAX_RUNS then
    table.sort(ids, function(a, b) return a.t > b.t end)
    for i = MAX_RUNS + 1, #ids do store.runs[ids[i].id] = nil end
  end
  love.filesystem.write(RUNS_FILE, json.encode({ runs = store.runs }))
  store.dirty = false
  store.last_write = love.timer.getTime()
end

-- Called every frame: writes at most twice a second when something changed.
function store.update()
  local gap = #store.queue > 500 and 3 or 0.5
  if store.dirty and love.timer.getTime() - store.last_write > gap then
    local ok, err = pcall(store.write_now)
    if not ok then BPR.log("could not save queue: " .. tostring(err)) end
  end
end

function store.push(run_id, ev)
  store.queue[#store.queue + 1] = { run = run_id, ev = ev }
  if #store.queue > MAX_QUEUE then table.remove(store.queue, 1) end
  store.dirty = true
end

function store.run(run_id)
  return store.runs[run_id]
end

function store.new_run(run_id)
  store.runs[run_id] = { nextSeq = 1, touched = os.time() }
  store.dirty = true
  return store.runs[run_id]
end

function store.count()
  return #store.queue
end

return store
