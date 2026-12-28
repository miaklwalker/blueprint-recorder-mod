-- Play this: the website asks this game to start a seeded run. The mod asks the server
-- every few seconds; when there's a run waiting it shows it, and only starts it if the
-- player presses Start. Nothing else ever changes the game.
local play = {}

local POLL_EVERY = 5
local STAKES = { "White Stake", "Red Stake", "Green Stake", "Black Stake", "Blue Stake",
  "Purple Stake", "Orange Stake", "Gold Stake" }

play.offer = nil
local next_poll = 0
local asking = false
local shown_id = nil

local function now() return love.timer.getTime() end

local function stake_index(name)
  for i, s in ipairs(STAKES) do
    if s == name then return i end
  end
  return nil
end

local function deck_exists(name)
  for _, back in ipairs((G.P_CENTER_POOLS and G.P_CENTER_POOLS.Back) or {}) do
    if back.name == name then return true end
  end
  return false
end

-- Whether the offer can be started here, and why not.
local function problem(offer)
  if type(offer.seed) ~= "string" or not offer.seed:match("^[A-Z0-9]+$") or #offer.seed > 8 then return "the seed isn't valid" end
  if not deck_exists(offer.deck) then return "this game has no " .. tostring(offer.deck) end
  if not stake_index(offer.stake) then return "this game has no " .. tostring(offer.stake) end
  return nil
end

local function answer(offer, started)
  BPR.net.request("POST", "/api/recorder/play/" .. offer.id, { started = started and true or false }, true, function() end)
end

local function close()
  if G.OVERLAY_MENU and play.offer then G.FUNCS.exit_overlay_menu() end
  play.offer = nil
end

function play.start(offer)
  G.GAME.viewed_back = Back(get_deck_from_name(offer.deck))
  G.FUNCS.start_run(nil, { stake = stake_index(offer.stake), seed = offer.seed })
end

local function text(str, scale, colour)
  return { n = G.UIT.T, config = { text = str, scale = scale or 0.4, colour = colour or G.C.UI.TEXT_LIGHT } }
end

local function row(nodes, pad)
  return { n = G.UIT.R, config = { align = "cm", padding = pad or 0.1 }, nodes = nodes }
end

-- Testing aid: BPR_PLAY_AUTOANSWER=start or decline presses that button once the offer shows.
local autoanswer = os.getenv("BPR_PLAY_AUTOANSWER")

local function show(offer)
  local bad = problem(offer)
  BPR.log("offering " .. offer.deck .. " / " .. offer.stake .. " / " .. offer.seed .. (bad and (" (can't: " .. bad .. ")") or ""))
  local in_run = G.STAGE == G.STAGES.RUN
  local contents = {
    row({ text("Blueprint", 0.6, G.C.WHITE) }),
    row({ text("Start this run?", 0.45) }, 0.05),
    row({ text(offer.deck .. " · " .. offer.stake, 0.5, G.C.GOLD) }, 0.05),
    row({ text("Seed " .. offer.seed, 0.5, G.C.GOLD) }, 0.05),
  }
  if bad then
    contents[#contents + 1] = row({ text("Can't start it: " .. bad .. ".", 0.35, G.C.RED) })
  elseif in_run then
    contents[#contents + 1] = row({ text("This leaves the run you're in. It continues from its last save.", 0.32) })
  end
  local buttons = {}
  if not bad then
    buttons[#buttons + 1] = UIBox_button({ label = { "Start" }, button = "bpr_play_start", minw = 2.6, minh = 0.7, scale = 0.45, colour = G.C.GREEN, col = true })
  end
  buttons[#buttons + 1] = UIBox_button({ label = { bad and "OK" or "Not now" }, button = "bpr_play_decline", minw = 2.6, minh = 0.7, scale = 0.45, colour = G.C.RED, col = true })
  contents[#contents + 1] = { n = G.UIT.R, config = { align = "cm", padding = 0.15 }, nodes = buttons }

  G.SETTINGS.paused = true
  G.FUNCS.overlay_menu({
    definition = { n = G.UIT.ROOT, config = { align = "cm", padding = 0.2, colour = G.C.BLACK, r = 0.15, minw = 7, emboss = 0.05 }, nodes = contents },
    config = { no_esc = true },
  })
  if autoanswer == "start" or autoanswer == "decline" then
    G.E_MANAGER:add_event(Event({ trigger = "after", delay = 1, blocking = false, blockable = false, func = function()
      G.FUNCS[autoanswer == "start" and "bpr_play_start" or "bpr_play_decline"]()
      return true
    end }))
  end
end

G.FUNCS.bpr_play_start = function()
  local offer = play.offer
  if not offer or problem(offer) then return close() end
  answer(offer, true)
  close()
  BPR.log("starting " .. offer.deck .. " / " .. offer.stake .. " / " .. offer.seed .. " from the website")
  play.start(offer)
end

G.FUNCS.bpr_play_decline = function()
  local offer = play.offer
  if offer then answer(offer, false) end
  close()
end

-- Only show an offer where an overlay can sit: on the menu, or in a run between moves.
local function can_show()
  if G.OVERLAY_MENU or (G.CONTROLLER and G.CONTROLLER.locked) then return false end
  if G.STAGE == G.STAGES.MAIN_MENU then return G.MAIN_MENU_UI ~= nil end
  if G.STAGE == G.STAGES.RUN then
    local s = G.STATE
    return s == G.STATES.BLIND_SELECT or s == G.STATES.SHOP or s == G.STATES.SELECTING_HAND or s == G.STATES.GAME_OVER
  end
  return false
end

function play.update()
  if not BPR.linked() then return end
  if play.offer and not shown_id and can_show() then
    shown_id = play.offer.id
    show(play.offer)
  end
  if asking or play.offer or now() < next_poll then return end
  next_poll = now() + POLL_EVERY
  asking = true
  BPR.net.request("GET", "/api/recorder/play", nil, true, function(status, data)
    asking = false
    if BPR.debug and status ~= 204 then BPR.log("play poll: " .. tostring(status)) end
    if status ~= 200 or type(data) ~= "table" or type(data.id) ~= "string" then return end
    if data.id == shown_id then return end
    data.seed = tostring(data.seed or ""):upper()
    data.deck = tostring(data.deck or "")
    data.stake = tostring(data.stake or "")
    play.offer = data
    shown_id = nil
  end)
end

return play
