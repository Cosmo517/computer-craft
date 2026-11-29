-- version: 2
-- hudcfg: HUD settings for NavHUD (pure logic, no peripheral calls).
--
-- cfg = { elements = { [name] = { on = bool, corner = corner } },
--         colors = { route = rgb or nil, trusted = rgb or nil, stranger = rgb or nil } }
-- A nil colour means "the built-in default". Saved in hud.cfg.
-- Corners: topleft, topright, bottomleft, bottomright, and bottom (bottom
-- centre, where the messages are by default).

local hudcfg = {}

hudcfg.ELEMENTS = { "status", "card", "alerts", "radar", "messages" } -- also the stacking order in a corner
hudcfg.DEFAULT_CORNER = { status = "topleft", card = "topright", alerts = "topright", radar = "topleft",
  messages = "bottom" }
hudcfg.CORNERS = { topleft = true, topright = true, bottomleft = true, bottomright = true, bottom = true }
local ALIAS = { nav = "card", navcard = "card", msg = "messages", message = "messages", toasts = "messages",
  panel = "radar", alert = "alerts", tl = "topleft", tr = "topright", bl = "bottomleft", br = "bottomright" }
hudcfg.COLOR_KEYS = { route = true, trusted = true, stranger = true }

-- Minecraft's chat colour names (and a few common extras).
hudcfg.COLOR_NAMES = {
  black = 0x000000, dark_blue = 0x0000AA, dark_green = 0x00AA00, dark_aqua = 0x00AAAA, dark_red = 0xAA0000,
  dark_purple = 0xAA00AA, gold = 0xFFAA00, gray = 0xAAAAAA, dark_gray = 0x555555, blue = 0x5555FF,
  green = 0x55FF55, aqua = 0x55FFFF, red = 0xFF5555, light_purple = 0xFF55FF, yellow = 0xFFFF55, white = 0xFFFFFF,
  grey = 0xAAAAAA, dark_grey = 0x555555, cyan = 0x55FFFF, purple = 0xAA00AA, pink = 0xFF55FF, magenta = 0xFF55FF,
  orange = 0xFFAA00, lime = 0x00FF00,
}

local function word(s) return (tostring(s or ""):lower():gsub("[%s%-]", "")) end
local function element(s) s = word(s); s = ALIAS[s] or s; return hudcfg.DEFAULT_CORNER[s] and s or nil end
local function corner(s) s = word(s); s = ALIAS[s] or s; return hudcfg.CORNERS[s] and s or nil end

function hudcfg.new()
  local cfg = { elements = {}, colors = {} }
  for _, e in ipairs(hudcfg.ELEMENTS) do cfg.elements[e] = { on = true, corner = hudcfg.DEFAULT_CORNER[e] } end
  return cfg
end

-- "red", "dark_red", "FF5555", "#ff5555" -> 0xRRGGBB, or nil.
function hudcfg.parseColor(s)
  s = tostring(s or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
  local named = hudcfg.COLOR_NAMES[s:gsub(" ", "_")]
  if named then return named end
  local hex = s:match("^#?(%x%x%x%x%x%x)$")
  return hex and tonumber(hex, 16) or nil
end

function hudcfg.hex(rgb) return ("%06X"):format(rgb) end

function hudcfg.serialize(cfg)
  return textutils.serialize({ elements = cfg.elements, colors = cfg.colors })
end

-- Never fails: anything missing or invalid falls back to the default.
-- Returns cfg, warning (nil if the text was fine or empty).
function hudcfg.deserialize(s)
  local cfg = hudcfg.new()
  if s == nil or s == "" then return cfg end
  local t = textutils.unserialize(s)
  if type(t) ~= "table" then return cfg, "hud.cfg is unreadable, using the default HUD" end
  local bad = false
  for name, v in pairs(type(t.elements) == "table" and t.elements or {}) do
    local e = cfg.elements[name]
    if e and type(v) == "table" then
      if type(v.on) == "boolean" then e.on = v.on else bad = true end
      if corner(v.corner) then e.corner = corner(v.corner) else bad = true end
    else bad = true end
  end
  for k, v in pairs(type(t.colors) == "table" and t.colors or {}) do
    if hudcfg.COLOR_KEYS[k] and type(v) == "number" and v >= 0 and v <= 0xFFFFFF and v == math.floor(v) then
      cfg.colors[k] = v
    else bad = true end
  end
  return cfg, bad and "hud.cfg has invalid entries, using defaults for those" or nil
end

local function parts(cfg)
  local t = {}
  for _, e in ipairs(hudcfg.ELEMENTS) do
    local v = cfg.elements[e]
    t[#t + 1] = ("%s %s %s"):format(e, v.on and "on" or "off", v.corner)
  end
  local c = {}
  for _, k in ipairs({ "route", "trusted", "stranger" }) do
    c[#c + 1] = k .. " " .. (cfg.colors[k] and hudcfg.hex(cfg.colors[k]) or "default")
  end
  return t, c
end

-- One line (chat).
function hudcfg.listText(cfg)
  local t, c = parts(cfg)
  return "HUD: " .. table.concat(t, ", ") .. ". Colours: " .. table.concat(c, ", ") .. "."
end

-- Three short lines (HUD messages, at most 60 characters each): status, card
-- and alerts; radar and messages; colours. Corners are shortened (tl, tr, ...).
local SHORT = { topleft = "tl", topright = "tr", bottomleft = "bl", bottomright = "br", bottom = "bottom" }
function hudcfg.listLines(cfg)
  local t = {}
  for _, e in ipairs(hudcfg.ELEMENTS) do
    local v = cfg.elements[e]
    t[e] = ("%s %s %s"):format(e, v.on and "on" or "off", SHORT[v.corner])
  end
  local _, c = parts(cfg)
  return { t.status .. ", " .. t.card .. ", " .. t.alerts, t.radar .. ", " .. t.messages, table.concat(c, ", ") }
end

hudcfg.USAGE = "Usage: !hud | !hud <status|card|alerts|radar|messages> on|off | !hud move <element> " ..
  "<topleft|topright|bottomleft|bottomright|bottom> | !hud color <route|trusted|stranger> <name|RRGGBB|default> | !hud reset"

-- Apply a "!hud ..." argument string. Returns changed(bool), reply text.
function hudcfg.command(cfg, rest)
  local a = {}
  for w in tostring(rest or ""):gmatch("%S+") do a[#a + 1] = w end
  local sub = (a[1] or ""):lower()
  if sub == "" or sub == "list" then return false, hudcfg.listText(cfg) end
  if sub == "reset" then
    local d = hudcfg.new()
    cfg.elements, cfg.colors = d.elements, d.colors
    return true, "HUD reset to the defaults."
  end
  if sub == "move" then
    local e, c = element(a[2]), corner(table.concat(a, "", 3))
    if not e or not c or #a < 3 then return false, hudcfg.USAGE end
    cfg.elements[e].corner = c
    return true, ("HUD: %s moved to %s."):format(e, c)
  end
  if sub == "color" or sub == "colour" then
    local k = (a[2] or ""):lower()
    if not hudcfg.COLOR_KEYS[k] or not a[3] then return false, hudcfg.USAGE end
    local v = table.concat(a, " ", 3)
    if v:lower() == "default" then cfg.colors[k] = nil; return true, "HUD: " .. k .. " colour back to default." end
    local rgb = hudcfg.parseColor(v)
    if not rgb then return false, "Unknown colour '" .. v .. "'. Use a name (red, aqua, gold...) or RRGGBB." end
    cfg.colors[k] = rgb
    return true, ("HUD: %s colour %s."):format(k, hudcfg.hex(rgb))
  end
  local e = element(a[1])
  local onoff = (a[2] or ""):lower()
  if e and #a == 2 and (onoff == "on" or onoff == "off") then
    cfg.elements[e].on = onoff == "on"
    return true, ("HUD: %s %s."):format(e, onoff)
  end
  return false, hudcfg.USAGE
end

---------------------------------------------------------------------------
-- Layout
---------------------------------------------------------------------------
-- Elements are boxes (w x h, padding included). Boxes in the same corner
-- stack in ELEMENTS order: downward from the top edge, upward from `bottom`
-- pixels above the bottom edge (clear of the hotbar, hearts and food).
-- boxes[name] = { w, h } for each element to draw. Returns
-- pos[name] = { x, y, ax, ay }: box top-left in pixels relative to the anchor (ax, ay).
function hudcfg.layout(cfg, boxes, bottom)
  local used = {}
  local pos = {}
  for _, name in ipairs(hudcfg.ELEMENTS) do
    local b = boxes[name]
    if b then
      local c = cfg.elements[name].corner
      local off = used[c] or 0
      local ax = (c == "topright" or c == "bottomright") and 1 or (c == "bottom" and 0.5 or 0)
      local top = c == "topleft" or c == "topright"
      local x
      if ax == 1 then x = -b.w elseif ax == 0.5 then x = -math.floor(b.w / 2) else x = 0 end
      local y = top and off or (-bottom - off - b.h)
      pos[name] = { x = x, y = y, ax = ax, ay = top and 0 or 1 }
      used[c] = off + b.h
    end
  end
  return pos
end

return hudcfg
