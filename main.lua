-- Blueprint Recorder: records a run and sends it to blueprint as it happens.
BPR = {}
BPR.mod = SMODS.current_mod
BPR.path = SMODS.current_mod.path
BPR.version = SMODS.current_mod.version or "0.2.0"
BPR.config = SMODS.current_mod.config
BPR.DEFAULT_SERVER = "https://api.blueprintseedanalyzer.app"
BPR.debug = os.getenv("BPR_DEBUG") == "1"

function BPR.log(msg)
  -- Never pass the recorder key to this.
  if sendInfoMessage then sendInfoMessage(tostring(msg), "BlueprintRecorder") else print("[BPR] " .. tostring(msg)) end
end

local function load(name)
  return assert(SMODS.load_file("src/" .. name .. ".lua"))()
end

BPR.json = load("json")
BPR.cards = load("cards")
BPR.store = load("store")
BPR.net = load("net")
BPR.rec = load("recorder")
BPR.hooks = load("hooks")
BPR.ui = load("ui")
BPR.play = load("play")

for k, v in pairs({ key = "", key_id = "", user = "", server = BPR.DEFAULT_SERVER, record = true }) do
  if BPR.config[k] == nil then BPR.config[k] = v end
end

-- The test server is no longer offered: a game set to it moves to production and is
-- linked again there, since its key only works on the test server.
local OLD_TEST_SERVER = "https://api-dev.blueprintseedanalyzer.app"
BPR.moved_from_test = BPR.config.server == OLD_TEST_SERVER
if BPR.moved_from_test then
  BPR.config.server = BPR.DEFAULT_SERVER
  BPR.config.key = ""
  BPR.config.key_id = ""
  BPR.config.user = ""
  SMODS.save_mod_config(BPR.mod)
  BPR.ui.state.message = "Now on the live server: make a new link code to link this game again."
end

function BPR.save_config()
  SMODS.save_mod_config(BPR.mod)
end

function BPR.linked()
  return type(BPR.config.key) == "string" and BPR.config.key ~= ""
end

function BPR.unlink(why)
  BPR.config.key = ""
  BPR.config.key_id = ""
  BPR.config.user = ""
  BPR.save_config()
  BPR.ui.state.message = why == "Not linked" and "" or (why or "")
  BPR.log("not linked")
end

function BPR.link(code)
  BPR.net.request("POST", "/api/recorder/redeem", {
    code = code,
    name = ("Balatro on " .. (os.getenv("COMPUTERNAME") or os.getenv("HOSTNAME") or "this computer")):sub(1, 60),
    modVersion = BPR.version,
  }, false, function(status, data)
    if status == 200 and type(data) == "table" and type(data.key) == "string" then
      BPR.config.key = data.key
      BPR.config.key_id = tostring(data.keyId or "")
      BPR.config.user = tostring(type(data.user) == "table" and data.user.name or "")
      BPR.save_config()
      BPR.ui.state.code = ""
      BPR.ui.state.message = "Linked."
      BPR.log("linked as " .. BPR.config.user)
      BPR.net.retry_now()
      BPR.rec.ensure_started()
    elseif type(data) == "table" and data.code == "invalid_code" then
      BPR.ui.state.message = "That code is unknown, used or expired. Make a new one."
    elseif type(data) == "table" and data.code == "rate_limited" then
      BPR.ui.state.message = "Too many tries. Wait a few minutes."
    elseif status == 0 then
      BPR.ui.state.message = "Could not reach the server."
    else
      BPR.ui.state.message = "Linking failed (" .. tostring(status) .. ")."
    end
  end)
end

function BPR.check_link()
  if not BPR.linked() then return end
  BPR.net.request("GET", "/api/recorder/me", nil, true, function(status, data)
    if status == 200 and type(data) == "table" and type(data.user) == "table" then
      BPR.config.user = tostring(data.user.name or BPR.config.user)
      BPR.save_config()
    end
    -- 401 is handled by net (forget the key); other failures keep the key.
  end)
end

function BPR.on_events_sent(run_id, data) end

-- Testing aids: BPR_SERVER points the mod at another server for this session;
-- BPR_LINK_CODE redeems a code at start-up when not linked.
BPR.server_override = os.getenv("BPR_SERVER")
if BPR.server_override == "" then BPR.server_override = nil end

BPR.store.load()
BPR.net.init()
BPR.hooks.install()
BPR.ui.install()

local env_code = os.getenv("BPR_LINK_CODE")
if env_code and env_code ~= "" and not BPR.linked() then
  BPR.link(env_code:upper():gsub("[^A-Z0-9]", ""))
else
  BPR.check_link()
end

-- Testing aid: BPR_UI_SELFTEST=1 opens the settings page once on the main menu.
local selftest = os.getenv("BPR_UI_SELFTEST") == "1"
local function ui_selftest()
  if not selftest or not G.STAGE or G.STAGE ~= G.STAGES.MAIN_MENU or not G.MAIN_MENU_UI then return end
  selftest = false
  SMODS.LAST_SELECTED_MOD_TAB = "config"
  local ok, err = pcall(G.FUNCS["openModUI_" .. BPR.mod.id], {})
  BPR.log("settings page self-test: " .. (ok and "opened" or ("failed: " .. tostring(err))))
end

local love_update = love.update
love.update = function(dt, ...)
  local r = { love_update(dt, ...) }
  local ok, err = pcall(function()
    BPR.rec.tick()
    BPR.rec.update()
    BPR.play.update()
    BPR.net.update()
    BPR.store.update()
    BPR.ui.update()
    ui_selftest()
  end)
  if not ok then BPR.log("update failed: " .. tostring(err)) end
  return unpack(r)
end

local love_draw = love.draw
love.draw = function(...)
  local r = { love_draw(...) }
  pcall(BPR.ui.draw_badge)
  return unpack(r)
end

local love_quit = love.quit
love.quit = function(...)
  pcall(BPR.store.write_now)
  if love_quit then return love_quit(...) end
end

BPR.log("loaded " .. BPR.version .. ", " .. BPR.store.count() .. " events waiting")
