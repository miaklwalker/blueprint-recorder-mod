-- Turns game cards into the spec's Card strings and Item objects.
-- Read-only: touches nothing but plain fields on the card.
local cards = {}
local array = BPR.json.array

local RANKS = {
  ["2"] = "2", ["3"] = "3", ["4"] = "4", ["5"] = "5", ["6"] = "6", ["7"] = "7",
  ["8"] = "8", ["9"] = "9", ["10"] = "10", Jack = "J", Queen = "Q", King = "K", Ace = "A",
}
local SUITS = { Spades = "S", Hearts = "H", Diamonds = "D", Clubs = "C" }
local SEALS = { Red = "red", Blue = "blue", Gold = "gold", Purple = "purple" }
local ENHANCEMENTS = {
  m_bonus = "bonus", m_mult = "mult", m_wild = "wild", m_glass = "glass",
  m_steel = "steel", m_stone = "stone", m_gold = "gold-card", m_lucky = "lucky",
}
local EDITIONS = { foil = "foil", holo = "holographic", polychrome = "polychrome", negative = "negative" }
local KINDS = {
  Joker = "joker", Tarot = "tarot", Planet = "planet", Spectral = "spectral",
  Voucher = "voucher", Booster = "booster", Default = "playing", Enhanced = "playing",
}

local function trunc(s, n)
  s = tostring(s or "")
  n = n or 200
  if #s > n then return s:sub(1, n) end
  return s
end
cards.trunc = trunc

function cards.edition(card)
  local ed = card and card.edition
  if type(ed) ~= "table" then return nil end
  if ed.type and EDITIONS[ed.type] then return EDITIONS[ed.type] end
  for k, v in pairs(EDITIONS) do
    if ed[k] then return v end
  end
  return nil
end

function cards.is_playing(card)
  if not card or not card.ability then return false end
  local set = card.ability.set
  return set == "Default" or set == "Enhanced"
end

-- The Card string, ignoring whether it faces down.
function cards.str(card)
  if not card or not card.base then return "?" end
  local rank = RANKS[tostring(card.base.value)] or tostring(card.base.value or "?")
  local suit = SUITS[card.base.suit] or tostring(card.base.suit or "?"):sub(1, 1)
  local s = rank .. suit
  if card.seal and SEALS[card.seal] then s = s .. ":" .. SEALS[card.seal] end
  local key = card.config and card.config.center and card.config.center.key
  if key and ENHANCEMENTS[key] then s = s .. ":" .. ENHANCEMENTS[key] end
  local ed = cards.edition(card)
  if ed then s = s .. ":" .. ed end
  return s
end

-- The Card string as the player sees it: "?" when dealt face down.
function cards.shown(card)
  if card and card.facing == "back" then return "?" end
  return cards.str(card)
end

function cards.list(list, shown)
  local out = {}
  for i = 1, math.min(#(list or {}), 60) do
    out[#out + 1] = shown and cards.shown(list[i]) or cards.str(list[i])
  end
  return array(out)
end

function cards.kind(card)
  local set = card and card.ability and card.ability.set
  return KINDS[set] or (set and set:lower()) or "joker"
end

function cards.name(card)
  if cards.is_playing(card) then
    local c = card.config and card.config.card
    if c and c.name then return trunc(c.name) end
    return cards.str(card)
  end
  local center = card and card.config and card.config.center
  return trunc((center and center.name) or (card and card.ability and card.ability.name) or "?")
end

-- Item object. with_cost adds the card's price.
function cards.item(card, with_cost)
  local it = { name = cards.name(card), kind = cards.kind(card) }
  if it.kind == "playing" then it.card = cards.str(card) end
  local ed = cards.edition(card)
  if ed then it.edition = ed end
  if with_cost and type(card.cost) == "number" then it.cost = card.cost end
  return it
end

function cards.items(list, with_cost)
  local out = {}
  for i = 1, math.min(#(list or {}), 60) do
    out[#out + 1] = cards.item(list[i], with_cost)
  end
  return array(out)
end

-- Copy of an area's highlighted cards sorted left to right, as the game sorts them.
function cards.sorted_highlighted(area)
  local out = {}
  for i, c in ipairs((area and area.highlighted) or {}) do out[i] = c end
  table.sort(out, function(a, b) return a.T.x < b.T.x end)
  return out
end

function cards.index_of(list, card)
  for i, c in ipairs(list or {}) do
    if c == card then return i end
  end
  return nil
end

-- Scores --------------------------------------------------------------------

-- A score as a plain number. Score mods can make it a table; read those through tostring.
function cards.number(x)
  if type(x) == "number" then return x end
  if type(x) == "table" then return tonumber(tostring(x)) end
  return nil
end

function cards.finite(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

-- What the game shows as naneinf: the score ran past what a number can hold.
function cards.naninf(x)
  if type(x) == "table" then return false end
  return type(x) == "number" and not cards.finite(x)
end

return cards
