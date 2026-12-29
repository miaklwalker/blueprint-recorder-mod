-- Wraps the game's own action functions. Every wrapper calls the original with the
-- same arguments and returns its results unchanged; recording runs in pcall so a
-- mistake here can never break the game.
local cards = BPR.cards
local rec = BPR.rec
local json = BPR.json
local hooks = {}

local function safe(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then BPR.log(label .. " hook failed: " .. tostring(err)) end
  return ok and err or nil
end

-- wrap(tbl, name, before, after): before(...) returns a capture passed to after(cap, ret, ...).
local function wrap(tbl, name, before, after)
  local orig = tbl[name]
  if type(orig) ~= "function" then
    BPR.log("cannot hook " .. name)
    return
  end
  tbl[name] = function(...)
    local cap
    if rec.cur then safe("flush", rec.flush) end
    if before and rec.cur then cap = safe(name, before, ...) end
    local r = { orig(...) }
    if after and rec.cur then safe(name, after, cap, r[1], ...) end
    return unpack(r)
  end
end

local function blind_key(on_deck)
  if on_deck == "Small" then return "smallBlind" end
  if on_deck == "Big" then return "bigBlind" end
  return "bossBlind"
end

local function money() return G.GAME.dollars end

-- Death turns the left card into the right one; the game sorts by position.
local function targets_of(consumable)
  local list
  if consumable and consumable.ability and consumable.ability.name == "Death" then
    list = cards.sorted_highlighted(G.hand)
  else
    list = (G.hand and G.hand.highlighted) or {}
  end
  if #list == 0 then return nil end
  return cards.list(list)
end

function hooks.install()
  -- New run, or a saved run continued.
  local start_run = Game.start_run
  Game.start_run = function(self, args, ...)
    -- The run being left, before the new one replaces G.GAME.
    if rec.cur then safe("drain", rec.drain) end
    local r = { start_run(self, args, ...) }
    safe("start_run", rec.on_start_run, args)
    return unpack(r)
  end

  -- Blinds ---------------------------------------------------------------
  wrap(G.FUNCS, "select_blind", function(e)
    if not G.blind_select then return end
    rec.cur.pending_blind = { blind = blind_key(G.GAME.blind_on_deck) }
    rec.cur.eval_rows = {}
  end)

  wrap(G.FUNCS, "skip_blind", function(e)
    local tag_ui = e and e.UIBox and e.UIBox:get_UIE_by_ID("tag_container")
    local tag = tag_ui and tag_ui.config and tag_ui.config.ref_table
    local fields = {
      ante = G.GAME.round_resets.ante,
      blind = blind_key(G.GAME.blind_on_deck or "Small"),
      tag = cards.trunc(tag and tag.name or "?"),
    }
    rec.later(function() rec.emit("blind_skip", fields) end, nil, "blind_skip")
  end)

  -- Rounds ----------------------------------------------------------------
  wrap(G.FUNCS, "discard_cards_from_highlighted", function(e, hook)
    local list = cards.sorted_highlighted(G.hand)
    if #list == 0 then return end
    local fields = { cards = cards.list(list, true) }
    if hook then fields.via = "The Hook" end
    rec.later(function()
      rec.emit("discard", fields)
      rec.checkpoint({})
    end, nil, "discard")
  end)

  wrap(G.FUNCS, "play_cards_from_highlighted", function(e)
    local list = cards.sorted_highlighted(G.hand)
    if #list == 0 then return end
    local cur = rec.cur
    local played = cards.list(list)
    local before = G.GAME.chips or 0
    local want = cur.played_count + 1
    rec.later(function()
      local total = G.GAME.chips or 0
      local fields = { cards = played, hand = cards.trunc(G.GAME.last_hand_played or "?") }
      local score = cards.number(total) and cards.number(before) and (cards.number(total) - cards.number(before))
      if cards.naninf(total) or cards.naninf(score) then
        -- naninf: JSON has no number for it, so it's sent as a flag.
        fields.naninf = true
      elseif cards.finite(score) and cards.finite(cards.number(total)) then
        fields.score = math.max(0, score)
        fields.total = math.max(0, cards.number(total))
      end
      rec.emit("play", fields)
      rec.checkpoint({ played = played })
    end, function()
      return cur.played_count >= want and G.STATE ~= G.STATES.HAND_PLAYED and G.STATE ~= G.STATES.DRAW_TO_HAND
    end, "play")
  end)

  -- Cash-out lines as the round evaluation adds them.
  local add_row = add_round_eval_row
  add_round_eval_row = function(config, ...)
    if rec.cur and type(config) == "table" then
      safe("eval_row", function()
        local name = tostring(config.name or "")
        if name == "bottom" then return end
        local label
        if name == "blind1" then label = "Blind"
        elseif name == "hands" then label = "Remaining Hands"
        elseif name == "discards" then label = "Remaining Discards"
        elseif name == "interest" then label = "Interest"
        elseif name:find("^joker") and config.card then label = cards.name(config.card)
        elseif name:find("^tag") and config.tag and config.tag.name then label = config.tag.name
        else label = name end
        local rows = rec.cur.eval_rows
        rows[#rows + 1] = { label = cards.trunc(label), amount = tonumber(config.dollars) or 0 }
      end)
    end
    return add_row(config, ...)
  end

  wrap(G.FUNCS, "cash_out", function(e)
    if not G.round_eval then return end
    local cur = rec.cur
    local rows = cur.eval_rows or {}
    cur.eval_rows = {}
    rec.later(function()
      rec.emit("round_end", { won = true, cashOut = json.array(rows), money = money() })
      cur.in_round = false
      cur.hand = {}
      rec.checkpoint({})
    end, function() return G.STATE == G.STATES.SHOP end, "round_end")
  end)

  local win = win_game
  win_game = function(...)
    local r = { win(...) }
    if rec.cur then
      local cur = rec.cur
      safe("win_game", function()
        -- Taken now: the win screen pauses the game, and if the player leaves it before it
        -- settles, this is sent on the way out, when G.GAME may already be another run's.
        local ante, round = G.GAME.round_resets.ante, G.GAME.round
        rec.later(function()
          if cur.ended then return end
          rec.emit("run_end", { won = true, ante = ante, round = round })
          cur.ended = true
        end, nil, "run_end")
      end)
    end
    return unpack(r)
  end

  -- Shop ------------------------------------------------------------------
  wrap(G.FUNCS, "reroll_shop", function(e)
    local cost = G.GAME.current_round.reroll_cost or 0
    if (G.GAME.current_round.free_rerolls or 0) > 0 then cost = 0 end
    local cur = rec.cur
    rec.later(function()
      if not G.shop_jokers then return end
      cur.shop_items = {}
      for i, c in ipairs(G.shop_jokers.cards) do cur.shop_items[i] = c end
      rec.emit("reroll", { cost = cost, money = money(), items = cards.items(G.shop_jokers.cards, true) })
    end, nil, "reroll")
  end)

  wrap(G.FUNCS, "buy_from_shop", function(e)
    local c = e and e.config and e.config.ref_table
    if not c then return end
    local cur = rec.cur
    return {
      card = c,
      slot = cards.index_of(cur.shop_items, c) or cards.index_of(c.area and c.area.cards, c),
      item = cards.item(c, true),
      use = e.config.id == "buy_and_use",
    }
  end, function(cap, ret)
    if not cap or ret == false then return end
    local cur = rec.cur
    if cap.use then cur.buy_and_use = cap.card end
    rec.later(function()
      rec.emit("buy", { slot = cap.slot, item = cap.item, money = money() })
      rec.checkpoint({})
    end, nil, "buy")
  end)

  wrap(G.FUNCS, "use_card", function(e, mute, nosave)
    local card = e and e.config and e.config.ref_table
    if not card or not card.ability then return end
    local cur = rec.cur
    local area = card.area
    local set = card.ability.set
    local cap = { card = card, area = area, item = cards.item(card, set == "Booster" or set == "Voucher") }
    if set == "Booster" then
      cap.kind = "pack_open"
      cap.slot = cards.index_of(cur.shop_packs, card)
      cap.size = card.ability.extra or 1
    elseif set == "Voucher" then
      cap.kind = "voucher"
    elseif G.pack_cards and area == G.pack_cards then
      cap.kind = "pack_pick"
      cap.index = cards.index_of(cur.pack_list, card) or cards.index_of(area.cards, card)
      if card.ability.consumeable then cap.targets = targets_of(card) end
    elseif area == G.consumeables or (cur.buy_and_use and cur.buy_and_use == card) then
      cap.kind = "use"
      cap.targets = targets_of(card)
      cur.buy_and_use = nil
    end
    return cap
  end, function(cap)
    if not cap or not cap.kind then return end
    -- The game refused (no room): the card is still where it was.
    if cap.area and cap.card.area == cap.area then return end
    local cur = rec.cur
    local name = cap.item.name
    if cap.kind == "pack_open" then
      rec.later(function()
        if not (G.pack_cards and G.pack_cards.cards) then return BPR.log("pack closed before it was recorded") end
        cur.pack_list = {}
        for i, c in ipairs(G.pack_cards.cards) do cur.pack_list[i] = c end
        cur.pack_name = name
        rec.emit("pack_open", {
          slot = cap.slot,
          item = cap.item,
          money = money(),
          choices = G.GAME.pack_choices or 1,
          contents = cards.items(G.pack_cards.cards),
        })
      end, function()
        return G.pack_cards and G.pack_cards.cards and #G.pack_cards.cards >= cap.size
      end, "pack_open")
    elseif cap.kind == "voucher" then
      rec.later(function()
        rec.emit("voucher", { item = cap.item, money = money() })
      end, nil, "voucher")
    elseif cap.kind == "pack_pick" then
      rec.later(function()
        rec.emit("pack_pick", { index = cap.index, item = cap.item, targets = cap.targets })
        local via = name
        if cap.item.kind == "playing" or cap.item.kind == "joker" then via = cur.pack_name end
        rec.checkpoint({ via = via })
      end, nil, "pack_pick")
    elseif cap.kind == "use" then
      rec.later(function()
        rec.emit("use", { item = cap.item, targets = cap.targets, money = money() })
        rec.checkpoint({ via = name })
      end, nil, "use")
    end
  end)

  wrap(G.FUNCS, "skip_booster", function(e)
    rec.later(function() rec.emit("pack_skip", {}) end, nil, "pack_skip")
  end)

  wrap(G.FUNCS, "sell_card", function(e)
    local c = e and e.config and e.config.ref_table
    if not c then return end
    local fields = { item = cards.item(c), amount = c.sell_cost or 0 }
    rec.later(function()
      fields.money = money()
      rec.emit("sell", fields)
      rec.checkpoint({})
    end, nil, "sell")
  end)

  wrap(G.FUNCS, "toggle_shop", function(e)
    if not G.shop then return end
    local cur = rec.cur
    local fields = {
      jokers = cards.items(G.jokers.cards),
      consumables = cards.items(G.consumeables.cards),
      money = money(),
    }
    rec.later(function()
      rec.emit("shop_exit", fields)
      cur.in_shop = false
      local ids = {}
      for _, j in ipairs(G.jokers.cards) do ids[#ids + 1] = tostring(j.sort_id) end
      cur.jokers_sig = table.concat(ids, ",")
    end, nil, "shop_exit")
  end)
end

return hooks
