-- Turns what happens in the game into events. Hooks (hooks.lua) capture what they
-- need at the moment of the action and schedule a finisher with rec.later(); finishers
-- run in order once the game's event queue has settled, read the results (money,
-- new shop cards, scores) and emit events. Nothing here changes game state.
local cards = BPR.cards
local store = BPR.store
local json = BPR.json
local rec = {}

rec.cur = nil       -- the run being recorded
rec.pending = {}    -- finishers waiting for the game to settle
local SETTLE_TIMEOUT = 10

local function now() return love.timer.getTime() end

local function S(name) return G.STATES and G.STATES[name] end

-- Time and ids -------------------------------------------------------------

local clock_base = os.time()
local clock_t0 = love.timer.getTime()
function rec.now_ms()
  return math.floor((clock_base + (love.timer.getTime() - clock_t0)) * 1000)
end

-- An RNG of our own, so the game's random state is never touched.
local rng = love.math.newRandomGenerator(os.time(), math.floor(love.timer.getTime() * 1000000) % 2147483647)
function rec.uuid4()
  local hex = "0123456789abcdef"
  local out = {}
  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  for i = 1, #template do
    local c = template:sub(i, i)
    if c == "x" then
      local n = rng:random(0, 15)
      out[i] = hex:sub(n + 1, n + 1)
    elseif c == "y" then
      local n = rng:random(8, 11)
      out[i] = hex:sub(n + 1, n + 1)
    else
      out[i] = c
    end
  end
  return table.concat(out)
end

-- Game time ------------------------------------------------------------------

-- Milliseconds the run has been on screen and not paused. Kept in G.GAME, so it's in the
-- save: a continued run carries on from where it was saved, as the game itself does.
--
-- Measured with the high-resolution clock, not the frame time the game passes to
-- love.update: Balatro smooths that and caps it at 0.1 s (main.lua's dt_smooth), so a
-- hitch, a save, or a frame rate under 10 would lose time. Each frame's real time counts
-- toward the run when the frame ends in the run and not paused.
local last_clock = nil
function rec.tick()
  local clock = love.timer.getTime()
  local delta = last_clock and (clock - last_clock) or 0
  last_clock = clock
  if G.STAGE ~= (G.STAGES and G.STAGES.RUN) or not G.GAME or G.SETTINGS.paused then return end
  if delta ~= delta or delta <= 0 then return end
  G.GAME.bpr_time = (tonumber(G.GAME.bpr_time) or 0) + delta * 1000
end

function rec.game_time()
  return math.floor(tonumber(G.GAME and G.GAME.bpr_time) or 0)
end

-- Emitting -------------------------------------------------------------------

function rec.recording()
  return BPR.linked() and BPR.config.record and rec.cur ~= nil
end

function rec.emit(etype, fields)
  local cur = rec.cur
  if not cur or not BPR.linked() or not BPR.config.record then return end
  local run = store.run(cur.id)
  if not run then return end
  local ev = {}
  for k, v in pairs(fields or {}) do ev[k] = v end
  ev.seq = run.nextSeq
  ev.t = rec.now_ms()
  ev.rt = rec.game_time()
  -- When the action happened, if it was earlier than now (see rec.later).
  if rec.action_rt and rec.action_rt < ev.rt then ev.at = rec.action_rt end
  ev.type = etype
  run.nextSeq = run.nextSeq + 1
  run.touched = os.time()
  if etype == "run_start" then run.runStart = ev end
  store.push(cur.id, ev)
  if BPR.debug then BPR.log("event " .. ev.seq .. " " .. etype) end
end

-- Settling ---------------------------------------------------------------------

function rec.settled()
  if not G.E_MANAGER or not G.E_MANAGER.queues then return true end
  for _, ev in ipairs(G.E_MANAGER.queues.base or {}) do
    if ev.blocking then return false end
  end
  return true
end

-- A marker in the game's event queue: blockable (it waits for every blocking event
-- queued before it) but not blocking (it holds back nothing queued after it), and it
-- does nothing but set a flag. It re-queues itself a few times so events that the
-- earlier ones queue in turn have finished too.
local MARKER_PASSES = 3
local function add_marker(p, pass)
  if not (G.E_MANAGER and Event) then
    p.ready = true
    return
  end
  G.E_MANAGER:add_event(Event({
    trigger = "immediate",
    blocking = false,
    blockable = true,
    func = function()
      if pass < MARKER_PASSES then add_marker(p, pass + 1) else p.ready = true end
      return true
    end,
  }))
end

-- Run fn once what the game queued up to now has played out and cond() holds
-- (or after a timeout). Finishers run strictly in the order they were scheduled.
function rec.later(fn, cond, label)
  if not rec.cur then return end
  -- `rt`: the game time of the action itself. The finisher runs once the game's animations
  -- settle, seconds later for a big hand or the win screen; its events carry this as `at`.
  local p = { fn = fn, cond = cond, at = now(), rt = rec.game_time(), label = label, run = rec.cur, ready = false }
  rec.pending[#rec.pending + 1] = p
  add_marker(p, 1)
end

local last_dump = 0
local function dump_queue()
  if not BPR.debug or now() - last_dump < 3 then return end
  last_dump = now()
  local parts = {}
  for name, q in pairs(G.E_MANAGER.queues) do
    for i, ev in ipairs(q) do
      if ev.blocking then
        local info = debug.getinfo(ev.func, "S")
        parts[#parts + 1] = name .. "#" .. i .. ":" .. tostring(ev.trigger) .. "@" .. tostring(info and info.short_src) .. ":" .. tostring(info and info.linedefined)
      end
    end
  end
  BPR.log("waiting on " .. tostring(rec.pending[1].label) .. " (marker " .. tostring(rec.pending[1].ready) .. "); blocking: " .. table.concat(parts, " | "))
end

-- A new action is starting, so the earlier ones are over: run the waiting finishers
-- whose condition holds, in order, without waiting for their markers.
function rec.flush()
  while #rec.pending > 0 do
    local p = rec.pending[1]
    if p.cond and not p.cond() then return end
    table.remove(rec.pending, 1)
    if p.run == rec.cur then
      rec.action_rt = p.rt
      local ok, err = pcall(p.fn)
      rec.action_rt = nil
      if not ok then BPR.log("recording " .. tostring(p.label) .. " failed: " .. tostring(err)) end
    end
  end
end

local function run_pending()
  while #rec.pending > 0 do
    local p = rec.pending[1]
    local waited = now() - p.at
    local ready = p.ready and ((not p.cond) or p.cond())
    if not ready and waited < SETTLE_TIMEOUT then
      if waited > 3 then pcall(dump_queue) end
      return
    end
    if not ready then BPR.log("gave up waiting on " .. tostring(p.label)) end
    table.remove(rec.pending, 1)
    if p.run == rec.cur then
      rec.action_rt = p.rt
      local ok, err = pcall(p.fn)
      rec.action_rt = nil
      if not ok then BPR.log("recording " .. tostring(p.label) .. " failed: " .. tostring(err)) end
    end
  end
end

-- Leaving the run (to the menu, or into another run): whatever is still waiting on the
-- game's animations is recorded now, so the end of a run is never lost. The win screen
-- pauses the game, and a player who leaves it quickly would otherwise drop run_end.
function rec.drain()
  while #rec.pending > 0 do
    local p = table.remove(rec.pending, 1)
    if rec.cur and p.run == rec.cur then
      rec.action_rt = p.rt
      local ok, err = pcall(p.fn)
      rec.action_rt = nil
      if not ok then BPR.log("recording " .. tostring(p.label) .. " on leaving failed: " .. tostring(err)) end
    end
  end
end

-- Deck tracking ----------------------------------------------------------------

local function deck_map()
  local m = {}
  for _, c in ipairs(G.playing_cards or {}) do m[c] = cards.str(c) end
  return m
end

local function has_joker(name)
  for _, j in ipairs((G.jokers and G.jokers.cards) or {}) do
    if j.ability and j.ability.name == name then return true end
  end
  return false
end

-- Compares the deck with what was last seen and emits the differences.
-- ctx: { via = "Death", played = {card strings} }. Returns the set of new cards.
function rec.checkpoint(ctx)
  local cur = rec.cur
  if not cur then return {} end
  ctx = ctx or {}
  local old = cur.deck or {}
  local new = deck_map()
  local created = {}
  local removed = {}

  for _, c in ipairs(G.playing_cards or {}) do
    local before = old[c]
    local after = new[c]
    if before == nil then
      created[c] = true
      cur.created[c] = true
      local change, via = "add", ctx.via
      if via == "Cryptid" or via == "DNA" then change = "copy" end
      if not via then
        if ctx.played and has_joker("DNA") then
          for _, s in ipairs(ctx.played) do
            if s == after then change, via = "copy", "DNA" break end
          end
        end
        if not via and c.config and c.config.center and c.config.center.key == "m_stone" and has_joker("Marble Joker") then
          via = "Marble Joker"
        elseif not via and c.seal and has_joker("Certificate") then
          via = "Certificate"
        end
      end
      rec.emit("deck_change", { change = change, card = after, result = after, via = via })
    elseif before ~= after then
      rec.emit("deck_change", { change = "modify", card = before, result = after, via = ctx.via })
    end
  end
  for c, s in pairs(old) do
    if new[c] == nil then removed[#removed + 1] = { card = c, str = s } end
  end
  if #removed > 0 then
    table.sort(removed, function(a, b) return (a.card.sort_id or 0) < (b.card.sort_id or 0) end)
    if cur.in_round then
      local list, all_glass = {}, true
      for _, r in ipairs(removed) do
        list[#list + 1] = r.str
        if not r.str:find(":glass") then all_glass = false end
      end
      local via = ctx.via
      if not via and all_glass then via = "Glass" end
      for i = 1, #list, 60 do
        local part = {}
        for j = i, math.min(#list, i + 59) do part[#part + 1] = list[j] end
        rec.emit("destroy", { cards = part, via = via })
      end
    else
      for _, r in ipairs(removed) do
        rec.emit("deck_change", { change = "remove", card = r.str, via = ctx.via })
      end
    end
  end
  cur.deck = new
  return created
end

-- Run lifecycle ----------------------------------------------------------------

local STAKES = { "White Stake", "Red Stake", "Green Stake", "Black Stake", "Blue Stake",
  "Purple Stake", "Orange Stake", "Gold Stake" }

local function stake_name()
  local n = G.GAME.stake or 1
  local pool = G.P_CENTER_POOLS and G.P_CENTER_POOLS.Stake
  local s = pool and pool[n]
  if s and s.key and s.key:find("^stake_") and STAKES[n] then return STAKES[n] end
  if s and s.name then return s.name end
  return STAKES[n] or ("Stake " .. tostring(n))
end

local function joker_sig()
  local ids = {}
  for _, j in ipairs((G.jokers and G.jokers.cards) or {}) do ids[#ids + 1] = tostring(j.sort_id) end
  return table.concat(ids, ",")
end

local function hand_set()
  local s = {}
  for _, c in ipairs((G.hand and G.hand.cards) or {}) do s[c] = true end
  return s
end

local function new_cur(id)
  return {
    id = id,
    in_round = false,
    in_shop = false,
    deck = {},
    created = {},
    hand = {},
    jokers_sig = "",
    eval_rows = {},
    shop_items = {},
    shop_packs = {},
    pack_list = {},
    played_count = 0,
    ended = false,
  }
end

local function emit_run_start()
  rec.emit("run_start", {
    seed = cards.trunc(G.GAME.pseudorandom and G.GAME.pseudorandom.seed or ""),
    deck = cards.trunc(G.GAME.selected_back and G.GAME.selected_back.name or "Red Deck"),
    stake = stake_name(),
    gameVersion = cards.trunc(G.VERSION or VERSION or "?"),
    seeded = G.GAME.seeded and true or false,
    modVersion = BPR.version,
    money = G.GAME.dollars or 0,
  })
end

-- Starts recording the current game as a new run.
function rec.start_new(resumed)
  local id = rec.uuid4()
  G.GAME.bpr_run_id = id
  store.new_run(id)
  rec.cur = new_cur(id)
  rec.pending = {}
  local cur = rec.cur
  if resumed then
    cur.in_shop = G.STATE == S("SHOP")
    cur.in_round = G.GAME.facing_blind and true or false
  end
  rec.prev_state = G.STATE
  rec.later(function()
    emit_run_start()
    cur.deck = deck_map()
    cur.jokers_sig = joker_sig()
    if resumed then cur.hand = hand_set() end
  end, nil, "run_start")
end

-- Game:start_run has just run (a new run, or a saved one continued).
function rec.on_start_run(args)
  rec.pending = {}
  rec.cur = nil
  local saved = args and args.savetext
  if saved then
    local id = G.GAME.bpr_run_id
    local run = id and store.run(id)
    if run then
      rec.cur = new_cur(id)
      local cur = rec.cur
      run.touched = os.time()
      -- Already sent before the game closed: don't announce the shop or hand again.
      cur.in_shop = G.STATE == S("SHOP")
      cur.in_round = G.GAME.facing_blind and true or false
      rec.prev_state = G.STATE
      rec.later(function()
        cur.deck = deck_map()
        cur.hand = hand_set()
        cur.jokers_sig = joker_sig()
      end, nil, "resume")
      return
    end
    if BPR.linked() and BPR.config.record then rec.start_new(true) end
    return
  end
  G.GAME.bpr_run_id = nil
  if BPR.linked() and BPR.config.record then rec.start_new(false) end
end

-- Recording was switched on or the game was linked during a run.
function rec.ensure_started()
  if rec.cur or not G.GAME or G.STAGE ~= (G.STAGES and G.STAGES.RUN) then return end
  if not (BPR.linked() and BPR.config.record) then return end
  if G.STATE == S("GAME_OVER") then return end
  rec.start_new(true)
end

function rec.on_menu()
  rec.drain()
  rec.cur = nil
  rec.pending = {}
end

-- Watching state ---------------------------------------------------------------

rec.prev_state = nil
local jokers_changed_at = nil

local function on_state_change(from, to)
  local cur = rec.cur
  if not cur then return end
  if to == S("HAND_PLAYED") then
    cur.played_count = cur.played_count + 1
  elseif to == S("SELECTING_HAND") then
    if cur.pending_blind then
      local b = cur.pending_blind
      cur.pending_blind = nil
      rec.later(function()
        local blind = G.GAME.blind
        local fields = {
          ante = G.GAME.round_resets.ante,
          blind = b.blind,
          target = blind and blind.chips or 0,
          hands = G.GAME.current_round.hands_left,
          discards = G.GAME.current_round.discards_left,
          handSize = G.hand and G.hand.config.card_limit or 0,
          money = G.GAME.dollars,
        }
        if b.blind == "bossBlind" and blind and blind.name then fields.boss = cards.trunc(blind.name) end
        rec.emit("blind_select", fields)
        cur.in_round = true
        rec.checkpoint({})
        rec.emit("hand_dealt", { cards = cards.list(G.hand.cards, true) })
        cur.hand = hand_set()
        cur.created = {}
      end, function() return G.STATE == S("SELECTING_HAND") end, "blind_select")
    elseif cur.in_round then
      rec.later(function()
        rec.checkpoint({})
        local drawn = {}
        for _, c in ipairs(G.hand.cards) do
          if not cur.hand[c] and not cur.created[c] then drawn[#drawn + 1] = c end
        end
        if #drawn > 0 then rec.emit("draw", { cards = cards.list(drawn, true) }) end
        cur.hand = hand_set()
        cur.created = {}
      end, function() return G.STATE == S("SELECTING_HAND") end, "draw")
    end
  elseif to == S("GAME_OVER") then
    rec.later(function()
      if cur.ended then return end
      rec.checkpoint({})
      if cur.in_round then
        rec.emit("round_end", { won = false, cashOut = json.array({}), money = G.GAME.dollars })
        cur.in_round = false
      end
      rec.emit("run_end", { won = G.GAME.won and true or false, ante = G.GAME.round_resets.ante, round = G.GAME.round })
      cur.ended = true
    end, nil, "game_over")
  elseif to == S("SHOP") and not cur.in_shop then
    cur.in_shop = true
    rec.later(function()
      if not (G.shop_jokers and G.shop_booster) then return BPR.log("shop gone before it was recorded") end
      cur.shop_items = {}
      for i, c in ipairs(G.shop_jokers.cards) do cur.shop_items[i] = c end
      cur.shop_packs = {}
      for i, c in ipairs(G.shop_booster.cards) do cur.shop_packs[i] = c end
      rec.emit("shop_enter", {
        ante = G.GAME.round_resets.ante,
        money = G.GAME.dollars,
        items = json.array(cards.items(G.shop_jokers.cards, true)),
        vouchers = json.array(cards.items(G.shop_vouchers and G.shop_vouchers.cards or {}, true)),
        packs = json.array(cards.items(G.shop_booster and G.shop_booster.cards or {}, true)),
      })
      rec.checkpoint({})
    end, function()
      return G.STATE == S("SHOP") and G.STATE_COMPLETE and G.shop_jokers and G.shop_booster
    end, "shop_enter")
  end
end

local function watch_jokers()
  local cur = rec.cur
  if not cur or cur.in_shop or not G.jokers or G.STATE == S("SHOP") then
    jokers_changed_at = nil
    return
  end
  local sig = joker_sig()
  if sig == cur.jokers_sig then
    jokers_changed_at = nil
    return
  end
  jokers_changed_at = jokers_changed_at or now()
  local dragging = G.CONTROLLER and G.CONTROLLER.dragging and G.CONTROLLER.dragging.target
  if now() - jokers_changed_at > 1 and not dragging then
    cur.jokers_sig = sig
    jokers_changed_at = nil
    rec.later(function()
      cur.jokers_sig = joker_sig()
      rec.emit("jokers", { jokers = json.array(cards.items(G.jokers.cards)) })
    end, nil, "jokers")
  end
end

-- Everything held: jokers and consumables, with editions. Sent whenever it changes, so the
-- site's inventory can go by the game when the two disagree (Purple Seal, 8 Ball, Perkeo...).
local function held_sig()
  local parts = {}
  for _, area in ipairs({ G.jokers, G.consumeables }) do
    for _, c in ipairs((area and area.cards) or {}) do
      local ed = c.edition and (c.edition.type or "") or ""
      parts[#parts + 1] = tostring(c.sort_id) .. ":" .. ed
    end
    parts[#parts + 1] = "|"
  end
  return table.concat(parts, ",")
end

local held_changed_at = nil
local function watch_held()
  local cur = rec.cur
  if not cur or not G.jokers or not G.consumeables then
    held_changed_at = nil
    return
  end
  local sig = held_sig()
  if cur.held_sig == nil then
    -- First look this session: what's held now is the baseline, already sent with the run.
    cur.held_sig = sig
    return
  end
  if sig == cur.held_sig then
    held_changed_at = nil
    return
  end
  held_changed_at = held_changed_at or now()
  local dragging = G.CONTROLLER and G.CONTROLLER.dragging and G.CONTROLLER.dragging.target
  -- Settled for half a second, and not mid-drag: one event for a burst of changes.
  if now() - held_changed_at > 0.5 and not dragging then
    cur.held_sig = sig
    held_changed_at = nil
    rec.later(function()
      cur.held_sig = held_sig()
      rec.emit("held", {
        jokers = json.array(cards.items(G.jokers.cards)),
        consumables = json.array(cards.items(G.consumeables.cards)),
      })
    end, nil, "held")
  end
end

function rec.update()
  if G.STAGE ~= (G.STAGES and G.STAGES.RUN) then
    if rec.cur then rec.on_menu() end
    rec.prev_state = G.STATE
    return
  end
  if G.STATE ~= rec.prev_state then
    local from = rec.prev_state
    rec.prev_state = G.STATE
    local ok, err = pcall(on_state_change, from, G.STATE)
    if not ok then BPR.log("state watch failed: " .. tostring(err)) end
  end
  if #rec.pending == 0 then
    local ok, err = pcall(watch_jokers)
    if not ok then BPR.log("joker watch failed: " .. tostring(err)) end
  end
  if #rec.pending == 0 then
    local ok, err = pcall(watch_held)
    if not ok then BPR.log("held watch failed: " .. tostring(err)) end
  end
  run_pending()
end

return rec
