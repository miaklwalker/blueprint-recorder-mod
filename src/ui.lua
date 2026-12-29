-- The mod's settings page and the small in-game status badge.
local ui = {}

ui.state = { code = "", status = "Not linked", message = "" }

ui.SERVERS = {
  { label = "Production", url = "https://api.blueprintseedanalyzer.app" },
  { label = "Local", url = "http://127.0.0.1:8787" },
}

function ui.status_text()
  if not BPR.linked() then return "Not linked" end
  local waiting = BPR.store.count()
  if BPR.net.offline and waiting > 0 then return "Offline, " .. waiting .. " waiting" end
  if not BPR.config.record then return "Linked as " .. (BPR.config.user or "?") .. " (recording off)" end
  if BPR.rec.recording() then
    if waiting > 0 then return "Recording, " .. waiting .. " waiting" end
    return "Recording"
  end
  return "Linked as " .. (BPR.config.user ~= "" and BPR.config.user or "?")
end

function ui.update()
  ui.state.status = ui.status_text()
end

local function server_index()
  local url = BPR.config.server
  for i, s in ipairs(ui.SERVERS) do
    if s.url == url then return i end
  end
  return nil
end

local function text(str, scale, colour)
  return { n = G.UIT.T, config = { text = str, scale = scale or 0.4, colour = colour or G.C.UI.TEXT_LIGHT } }
end

local function row(nodes, pad)
  return { n = G.UIT.R, config = { align = "cm", padding = pad or 0.1 }, nodes = nodes }
end

function ui.config_tab()
  local options = {}
  for i, s in ipairs(ui.SERVERS) do options[i] = s.label end
  local current = server_index()
  if not current then
    options[#options + 1] = "Custom"
    current = #options
  end

  return { n = G.UIT.ROOT, config = { align = "cm", padding = 0.15, colour = G.C.BLACK, r = 0.1, minw = 9 }, nodes = {
    row({ text("Blueprint Recorder", 0.55, G.C.WHITE) }),
    row({ { n = G.UIT.T, config = { ref_table = ui.state, ref_value = "status", scale = 0.45, colour = G.C.GOLD } } }),
    row({ text("Make a link code on blueprintseedanalyzer.app (Link your game), then enter it here.", 0.3) }, 0.02),
    row({
      create_text_input({
        ref_table = ui.state, ref_value = "code", max_length = 12, all_caps = true,
        prompt_text = "LINK CODE", w = 4, h = 0.7, text_scale = 0.45, id = "bpr_code",
      }),
      { n = G.UIT.C, config = { minw = 0.15 } },
      UIBox_button({ label = { "Paste" }, button = "bpr_paste", minw = 1.3, minh = 0.6, scale = 0.35, colour = G.C.BLUE, col = true }),
    }),
    row({
      UIBox_button({ label = { "Link" }, button = "bpr_link", minw = 2.2, minh = 0.6, scale = 0.4, colour = G.C.GREEN, col = true }),
      { n = G.UIT.C, config = { minw = 0.2 } },
      UIBox_button({ label = { "Unlink" }, button = "bpr_unlink", minw = 2.2, minh = 0.6, scale = 0.4, colour = G.C.RED, col = true }),
    }),
    row({ { n = G.UIT.T, config = { ref_table = ui.state, ref_value = "message", scale = 0.32, colour = G.C.UI.TEXT_LIGHT } } }, 0.02),
    row({
      create_toggle({ label = "Record runs", ref_table = BPR.config, ref_value = "record", callback = function(on)
        BPR.save_config()
        if on then BPR.rec.ensure_started() end
      end }),
    }),
    row({
      create_option_cycle({
        label = "Server", options = options, current_option = current, opt_callback = "bpr_server",
        w = 4.5, scale = 0.8, colour = G.C.BLUE,
      }),
    }),
  } }
end

function ui.install()
  BPR.mod.config_tab = ui.config_tab

  G.FUNCS.bpr_paste = function(e)
    local clip = (G.F_LOCAL_CLIPBOARD and G.CLIPBOARD) or love.system.getClipboardText() or ""
    local code = clip:upper():gsub("[^A-Z0-9]", ""):sub(1, 12)
    -- Steamodded names the box by the id it was made with; plain Balatro calls every one
    -- "text_input".
    local box = e.UIBox and (e.UIBox:get_UIE_by_ID("bpr_code") or e.UIBox:get_UIE_by_ID("text_input"))
    if not box then
      ui.state.code = code
      return
    end
    G.CONTROLLER.text_input_hook = box.children[1].children[1]
    for _ = 1, 12 do G.FUNCS.text_input_key({ key = "right" }) end
    for _ = 1, 12 do G.FUNCS.text_input_key({ key = "backspace" }) end
    for i = 1, #code do G.FUNCS.text_input_key({ key = code:sub(i, i) }) end
    G.FUNCS.text_input_key({ key = "return" })
  end

  G.FUNCS.bpr_link = function(e)
    local code = (ui.state.code or ""):upper():gsub("[^A-Z0-9]", "")
    if #code < 8 then
      ui.state.message = "Enter the code from the website first."
      return
    end
    ui.state.message = "Linking..."
    BPR.link(code)
  end

  G.FUNCS.bpr_unlink = function(e)
    BPR.unlink("Not linked")
    ui.state.message = "Unlinked. Revoke the key on the website to remove it there too."
  end

  G.FUNCS.bpr_server = function(args)
    local s = ui.SERVERS[args.to_key]
    if s then
      BPR.config.server = s.url
      BPR.save_config()
      BPR.net.retry_now()
    end
  end
end

-- Badge ------------------------------------------------------------------------

local font
function ui.draw_badge()
  if not G or not G.STAGE then return end
  local status = ui.state.status
  font = font or love.graphics.newFont(13)
  local w, h = love.graphics.getDimensions()
  local label = "Blueprint: " .. status
  local tw = font:getWidth(label)
  local x, y = 8, h - 24
  love.graphics.push("all")
  love.graphics.origin()
  love.graphics.setFont(font)
  love.graphics.setColor(0, 0, 0, 0.45)
  love.graphics.rectangle("fill", x - 4, y - 3, tw + 18, 20, 4, 4)
  local dot = { 0.6, 0.6, 0.6, 0.9 }
  if status:find("^Recording") then dot = { 0.95, 0.3, 0.3, 0.95 }
  elseif status:find("^Offline") then dot = { 0.95, 0.7, 0.2, 0.95 }
  elseif status:find("^Linked") then dot = { 0.3, 0.8, 0.4, 0.95 } end
  love.graphics.setColor(dot)
  love.graphics.circle("fill", x + 4, y + 7, 4)
  love.graphics.setColor(1, 1, 1, 0.85)
  love.graphics.print(label, x + 12, y)
  love.graphics.pop()
end

return ui
