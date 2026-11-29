-- version: 2
-- NavHUD: AR waypoint navigation and base radar for CC: AR goggles.
-- Needs: an AR Controller and an Advanced Peripherals Chat Box attached to this
-- computer; optional: an Advanced Peripherals Player Detector (radar).
-- It is also the base status hub: alerts from notify.lua senders show in an
-- ALERTS goggle panel and with !alerts / !ack; an optional advanced monitor
-- shows the full hub screen (hubapp.lua, hubui.lua, hublib.lua, notify.lua;
-- without them NavHUD runs as before and says "Alerts off").
-- Run:  navhud      (see NAVHUD.md for commands)
-- Logic lives in navlib.lua / radarlib.lua (tested by navtest.lua / radartest.lua);
-- this file does peripherals, chat and drawing.
--
-- Concurrency: chat sends and player-detector calls are main-thread peripheral
-- methods that block the calling coroutine (and events reaching it meanwhile
-- are lost to it). So they run in their own coroutines (parallel.waitForAny);
-- the render/command loop never calls them.

local nav = require "navlib"
local radar = require "radarlib"
local sites = require "sitelib"
local hudcfg = require "hudcfg"
local visits = require "visitlib"
local store = require "navstore"

---------------------------------------------------------------------------
-- Tunables (all distances in blocks, colours 0xAARRGGBB)
---------------------------------------------------------------------------
local C = {
  TICK = 0.25,            -- seconds between render/record ticks
  RECORD_STEP = 4,        -- drop a node every this many blocks while recording
  MERGE_RADIUS = 2.5,     -- a new node this close to an existing one reuses it
  ACTION_RADIUS = 4,      -- reach of !wp remove, !link, !unlink
  JOIN_RANGE = 8,         -- !nav record / !dest link to your last node only if it is this close
  FAR_WARN = 15,          -- warn when the nearest node is farther than this
  ARRIVE_DIST = 3,        -- "Arrived" within this distance of the destination node
  ROUTE_SHOW = 30,        -- how much of the route ahead is drawn
  ROUTE_STEP = 2,         -- route is drawn in pieces this long (for the alpha fade)
  ROUTE_LIFT = 0.2,       -- all floor-level drawing sits this far above where you stood
                          -- (clears snow layers / carpets, whose visual top is <= feet + 0.125)
  ROUTE_RGB = 0x00FF00,   -- route colour (alpha is added per piece)
  ALPHA_NEAR = 0xFF,      -- route alpha at the player
  ALPHA_FAR = 0x40,       -- route alpha at ROUTE_SHOW blocks
  LOOKAHEAD = 5,          -- direction cue aims at the route point this far ahead
  SKIP_WIDTH = 2,         -- skip the first node if you are within this of the first edge, past it
  START_WINDOW = 10,      -- start-node candidates: nodes within (nearest distance + this)...
  START_MAX_CAND = 8,     -- ...at most this many of them...
  START_EDGE_WIDTH = 3,   -- ...plus both ends of any link you are within this distance of (sideways)
  START_HYSTERESIS = 3,   -- keep last tick's start node unless another is cheaper by more than this
  DRAW_RANGE = 100,       -- don't draw 3D things farther than this (renderer limit ~100)
  MARKER_TEXT_UP = 2.2,   -- destination label height above its node
  MARKER_POLE = 4,        -- destination pole height
  MARKER_COLOR = 0xFF00FF00,
  MARKER_TEXT_COLOR = 0xFFFFFFFF,
  FOLLOW_LEG_RGB = 0x55FFFF, -- !nav player: colour of the final straight leg to the player
  FOLLOW_NODE_RANGE = 15, -- !nav player: route only if a reachable node is this close to them
  FOLLOW_WAIT = 30,       -- !nav player: seconds to wait for a player who went offline / changed dimension
  FOLLOW_LABEL_UP = 2.5,  -- !nav player: name tag height above their feet
  EDIT_RANGE = 40,        -- edit view shows nodes this close to the viewer
  EDIT_MAX = 300,         -- max elements drawn by the edit view
  EDIT_BOX = 0.4,         -- node box size in edit view
  EDIT_REBUILD_MOVE = 4,  -- rebuild the edit view after the viewer moves this far
  EDIT_NODE_COLOR = 0xFFFFFF00,
  EDIT_DEST_COLOR = 0xFF00FFFF,
  EDIT_EDGE_COLOR = 0xFFFFFFFF,
  EDIT_TEXT_COLOR = 0xFFFFFFFF,
  CARD_BG = 0x90000000,
  CARD_TITLE = 0xFFFFFF55,
  CARD_TEXT = 0xFFFFFFFF,
  CARD_CUE = 0xFF55FF55,
  CARD_WARN = 0xFFFFAA00,
  STATUS_COLOR = 0xFFFFFFFF,
  REC_COLOR = 0xFFFF5555,
  EDIT_COLOR = 0xFFFFFF00,
  CHAT_PREFIX = "NavHUD",
  CHAT_MAX_QUEUE = 2,     -- chat replies waiting for the Chat Box cooldown (newest kept)
  CHAT_EXPIRE_SECS = 4,   -- a chat reply not sent within this long is dropped (the HUD toast has it)
  CHAT_TRY_SECS = 0.5,    -- at most one send attempt this often
  HELP_GIVE_UP_SECS = 20, -- stop sending help if the chat box keeps refusing a line this long
  CHAT_DEDUPE_SECS = 0.5, -- the same message from the same player within this time is a duplicate event
  TOAST_SECS = 6,         -- HUD message lifetime
  TOAST_LINES = 3,        -- HUD messages shown at once (newest)
  TOAST_CHARS = 60,       -- HUD message max length
  TOAST_BG = 0x90000000,
  TOAST_COLOR = 0xFFFFFFFF,
  TOAST_BOTTOM = 52,      -- pixels above the screen bottom (clears the hotbar and hearts);
                          -- everything moved to a bottom corner (!hud move) sits this high too
  DB_NAME = "nav.db",
  BACKUPS = 3,            -- nav.db.bak1..bak3, rotated on every start
  UNDO_MAX = 20,          -- undo steps kept (memory only, shared by everyone)
  CHECK_LINK_RANGE = 6,   -- !nav check suggests links between pieces closer than this
  CHECK_MAX_SUGGEST = 5,
  SAVE_RETRY_SECS = 30,   -- after a failed save, try again this often
  -- radar (player detector)
  RADAR_DB_NAME = "radar.db",
  HUD_CFG_NAME = "hud.cfg", -- !hud settings
  VISITS_DB_NAME = "visits.db", -- visit log (newest 200 entries)
  LOG_SHOW = 3,           -- !log: entries shown on screen
  LOG_PRINT = 20,         -- !log: entries printed on the computer
  RADAR_POLL = 1,         -- seconds between detector polls (all online players)
  RADAR_LINES = 6,        -- panel player lines, then "+N more"
  ZONE_MIN = 5,           -- !base set radius limits
  ZONE_MAX = 500,
  ZONE_HYST = 3,          -- a player must be this far outside a zone to count as having left
  ALERT_COOLDOWN = 60,    -- seconds before the same player can trigger another alert
  ESP_NEAR_EDGE = 20,     -- ESP works when the viewer is in a zone or this close to its edge
  ESP_RANGE = 100,
  ESP_MAX = 8,
  ESP_START = 1.5,        -- ESP line starts this far from the viewer, toward the target
  ESP_BODY = 1.0,         -- line height above feet (waist/chest)
  ESP_LABEL_UP = 2.3,     -- name label height above the target's feet
  RADAR_BG = 0x90000000,
  RADAR_HEADER = 0xFFFFFF55,
  RADAR_TRUSTED = 0xFFFFFFFF,
  RADAR_STRANGER = 0xFFFF5555,
  RADAR_NOTE = 0xFFAAAAAA,
  ESP_TRUSTED = 0xFF55FF55,
  ESP_STRANGER = 0xFFFF5555,
  -- alerts panel (base status hub)
  ALERT_TITLE = 0xFFFFFF55,
  ALERT_CRIT = 0xFFFF5555,
  ALERT_WARN = 0xFFFFAA00,
}

---------------------------------------------------------------------------
-- Peripherals
---------------------------------------------------------------------------
local ar = peripheral.find("ar_controller")
if not ar then
  error("NavHUD: no ar_controller found. Place the AR Controller next to this computer.", 0)
end

local function findChatBox()
  local cb = peripheral.find("chat_box")
  if cb then return cb, peripheral.getName(cb) end
  for _, name in ipairs(peripheral.getNames()) do
    local t = peripheral.getType(name)
    if type(t) == "string" and t:lower():find("chat") then return peripheral.wrap(name), name end
  end
  return nil
end
local chatBox, chatBoxName = findChatBox()

-- Advanced Peripherals player detector (optional). Found again later if attached later.
local function findDetector()
  local d = peripheral.find("player_detector")
  if d then return d, peripheral.getName(d) end
  for _, name in ipairs(peripheral.getNames()) do
    local t = peripheral.getType(name)
    if type(t) == "string" and (t:lower():find("player") or t:lower():find("detector")) then
      return peripheral.wrap(name), name
    end
  end
  return nil
end
local detector, detectorName = findDetector()

-- nav.db and radar.db live next to this program.
local progDir = (shell and fs.getDir(shell.getRunningProgram())) or ""
local DB = fs.combine(progDir, C.DB_NAME)
local RADAR_DB = fs.combine(progDir, C.RADAR_DB_NAME)
local HUD_CFG = fs.combine(progDir, C.HUD_CFG_NAME)
local VISITS_DB = fs.combine(progDir, C.VISITS_DB_NAME)

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------
local graph                 -- navlib graph
local savedVersion          -- graph.version at the last save
local players = {}          -- [lowerName] = { last = nodeId, recording = bool }
local navState = nil        -- { user = lowerName, name = chatName, destKey = .., display = .. }
local editMode = false
local editUser = nil        -- lowerName of who turned edit view on (used if nobody navigates)
local editUserName = nil    -- the same player's chat name (for replies)
local outbox = {}           -- pending chat replies (at most CHAT_MAX_QUEUE)
local helpQueue = {}        -- help lines waiting to be sent, chat only, to whoever asked
local toasts = {}           -- HUD messages: { text, expires }
local drawn = {}            -- ids drawn by the per-frame renderer last frame
local editDrawn = {}        -- ids drawn by the edit view
local editBuilt = nil       -- { version, x, y, z } the edit view was built for
local dirty = true          -- something changed: render and update even when idle
local lastTickErr = -math.huge -- os.clock() of the last render error sent to chat
local lastChat = {}         -- [lowerName] = { msg, t }: for ignoring duplicate chat events
local lastCommandUser = nil -- chat name of whoever last typed a command
-- radar
local radarDb = radar.new()  -- { zones, trusted }, saved in radar.db
local radarCache = { players = {}, byName = {}, raw = nil, version = 0, time = nil } -- written by detectorLoop
local radarOn = true         -- panel (shown once a zone exists)
local espOn = false          -- never persisted
local radarUser = nil        -- lowerName of the radar "viewer" (last !radar / !esp user)
local alertState = radar.newAlertState()
local alertVersion = -1      -- radarCache.version the alerts were last computed for
local drawnRadarVersion = -1 -- radarCache.version the panel was last drawn for
local radarBusy = false      -- the panel lists players / ESP is on: redraw every tick (cues follow your yaw)
local demo = nil             -- !radar demo: fake players (radarlib.newDemo); never saved
local hud = hudcfg.new()     -- !hud settings, saved in hud.cfg
local visitLog = {}          -- visit log entries, oldest first (real ones saved in visits.db)
local visitState = visits.newState()
-- Base status hub (hubapp.lua): app = the running hub, or nil with off = the
-- reason; n = notify for NavHUD's own alerts (a do-nothing stub while off).
local alerts = { n = setmetatable({}, { __index = function() return function() end end }), failing = {},
  off = "not started" }

-- Calls a hub function, protected: a hub error never stops navigation and a
-- repeated one is printed once.
function alerts.call(fn, ...)
  if not alerts.app then return end
  local ok, err = pcall(alerts.app[fn], ...)
  if not ok then
    err = "Alerts error: " .. tostring(err)
    if err ~= alerts.lastErr then print(err) end
    alerts.lastErr = err
  end
end

-- "Save failed: <file>" once per streak of failed saves of that file.
function alerts.saved(name, ok, err)
  if ok then alerts.failing[name] = nil
  elseif not alerts.failing[name] then
    alerts.failing[name] = true
    alerts.n.warn("Save failed: " .. name, tostring(err or "disk full or read-only") .. "; the old file was kept.")
  end
end

-- Colours that !hud color can change (nil setting = the built-in default).
local function routeRGB() return hud.colors.route or C.ROUTE_RGB end
local function markerColor() return hud.colors.route and (0xFF000000 + hud.colors.route) or C.MARKER_COLOR end
local function panelColor(trusted)
  local c = hud.colors[trusted and "trusted" or "stranger"]
  if c then return 0xFF000000 + c end
  return trusted and C.RADAR_TRUSTED or C.RADAR_STRANGER
end
local function espColor(trusted)
  local c = hud.colors[trusted and "trusted" or "stranger"]
  if c then return 0xFF000000 + c end
  return trusted and C.ESP_TRUSTED or C.ESP_STRANGER
end

local function player(u)
  if not players[u] then players[u] = {} end
  return players[u]
end

local function anyRecording()
  for _, p in pairs(players) do if p.recording then return true end end
  return false
end

---------------------------------------------------------------------------
-- Save / load
---------------------------------------------------------------------------
-- (file handling itself is in navstore.lua)
local saveFailedAt = nil
local function saveGraph()
  savedVersion = graph.version
  local ok, err = store.writeSafe(DB, nav.serialize(graph))
  alerts.saved(C.DB_NAME, ok, err)
  if not ok then
    saveFailedAt = os.clock()
    print("WARNING: save failed (" .. tostring(err) .. "); nav.db unchanged, will retry")
    return
  end
  saveFailedAt = nil
end

local function saveRadar() alerts.saved(C.RADAR_DB_NAME, store.save(RADAR_DB, radar.serialize(radarDb))) end
local function saveHud() alerts.saved(C.HUD_CFG_NAME, store.save(HUD_CFG, hudcfg.serialize(hud))) end
local function saveVisits() alerts.saved(C.VISITS_DB_NAME, store.save(VISITS_DB, visits.serialize(visitLog))) end

-- Missing or broken hud.cfg: the default HUD (a broken file is left alone
-- until the next !hud change rewrites it). Returns cfg, message, "bad" if broken.
local function loadHud()
  local text = store.read(HUD_CFG)
  if text == nil then return hudcfg.new(), "default HUD" end
  local cfg, warn = hudcfg.deserialize(text)
  return cfg, warn or "loaded hud.cfg", warn and "bad"
end

---------------------------------------------------------------------------
-- Chat
---------------------------------------------------------------------------
local function shortErr(err)
  return (tostring(err):gsub("^[^:]*:%d+: ", "")):sub(1, 80)
end

-- Replies go to two places:
--  1. a HUD toast (primary): shown at once, newest TOAST_LINES lines, each for
--     TOAST_SECS. Everyone sees it (shared frame), so it is prefixed with the
--     player's name when more than one person wears goggles.
--  2. chat (secondary, best effort): the Chat Box only takes about one message
--     every 2-3 s, so the queue is tiny, a newer reply to a player replaces any
--     queued older one, and anything not sent within CHAT_EXPIRE_SECS is dropped.
--     A stale reply is worse than none.
local function clip(s, n)
  if #s <= n then return s end
  return s:sub(1, n - 3) .. "..."
end

local function wearerCount()
  local ok, list = pcall(ar.getWearers)
  return (ok and type(list) == "table") and #list or 0
end

-- A HUD line only (no chat).
local function addToast(user, text)
  if wearerCount() > 1 then text = user .. ": " .. text end
  toasts[#toasts + 1] = { text = clip(text, C.TOAST_CHARS), expires = os.clock() + C.TOAST_SECS }
  while #toasts > C.TOAST_LINES do table.remove(toasts, 1) end
  dirty = true
end

-- toastMsg: optional shorter text for the HUD (defaults to msg)
-- keep: an alert (intruder): a later command reply doesn't replace it in the
-- chat queue (it still expires after CHAT_EXPIRE_SECS).
local function reply(user, msg, toastMsg, keep)
  print("> " .. user .. ": " .. msg)
  addToast(user, toastMsg or msg)
  if not chatBox then return end
  for i = #outbox, 1, -1 do -- superseded: only the newest reply per player is worth sending
    if outbox[i].user == user and not outbox[i].keep then table.remove(outbox, i) end
  end
  outbox[#outbox + 1] = { user = user, msg = msg, since = os.clock(), keep = keep }
  while #outbox > C.CHAT_MAX_QUEUE do
    -- over the limit: drop the oldest ordinary reply first, alerts last
    local drop = 1
    for i, m in ipairs(outbox) do if not m.keep then drop = i; break end end
    table.remove(outbox, drop)
  end
  local dbg = rawget(_G, "NAVHUD_DEBUG") -- test-harness hook only
  if dbg then dbg.maxQueue = math.max(dbg.maxQueue or 0, #outbox) end
  os.queueEvent("navhud_chat") -- wake chatLoop
end

-- Help goes only to the player who asked: one chat message per command, never
-- on the shared HUD. The lines wait their turn behind ordinary replies and don't
-- expire. Asking again restarts that player's list.
local function dropHelp(user)
  for i = #helpQueue, 1, -1 do
    if helpQueue[i].user == user then table.remove(helpQueue, i) end
  end
end

local function sendHelp(user, lines)
  print("> " .. user .. ": help (" .. #lines .. " messages)")
  if not chatBox then return end
  dropHelp(user)
  for _, line in ipairs(lines) do helpQueue[#helpQueue + 1] = { user = user, msg = line } end
  os.queueEvent("navhud_chat") -- wake chatLoop
end

-- Try to send the oldest queued reply, else the next help line (at most one
-- attempt per CHAT_TRY_SECS).
-- Refused (cooldown) -> stays queued until it expires; expired -> dropped.
-- Runs in chatLoop: the send blocks this coroutine only, and while it blocks
-- the main loop may change `outbox`, so the sent message is removed by identity.
-- Returns true if it called the chat box.
local lastChatTry = -math.huge
local function flushOutbox()
  local now = os.clock()
  while outbox[1] and now - outbox[1].since > C.CHAT_EXPIRE_SECS do
    print("(chat reply dropped, too old: " .. outbox[1].msg .. ")")
    table.remove(outbox, 1)
  end
  local queue = outbox[1] and outbox or helpQueue
  local m = queue[1]
  if not m or now - lastChatTry < C.CHAT_TRY_SECS then return false end
  lastChatTry = now
  local ok, res, why = pcall(chatBox.sendMessageToPlayer, m.msg, m.user, C.CHAT_PREFIX)
  if ok and not res and why then -- refused: try again later
    -- replies expire above; help gives up only if one line is refused for a long time
    m.firstRefused = m.firstRefused or now
    if queue == helpQueue and now - m.firstRefused > C.HELP_GIVE_UP_SECS then
      print("(help for " .. m.user .. " dropped: " .. tostring(why) .. ")")
      dropHelp(m.user)
    end
    return true
  end
  if not ok then print("Chat send failed: " .. tostring(res)) end
  for i = #queue, 1, -1 do if queue[i] == m then table.remove(queue, i) end end
  local dbg = rawget(_G, "NAVHUD_DEBUG") -- test-harness hook only
  if dbg and queue == outbox then
    dbg.sentAges = dbg.sentAges or {}; dbg.sentAges[#dbg.sentAges + 1] = now - m.since
  end
  return true
end

-- Remove expired toasts. Returns true if any were removed (the HUD must change).
local function expireToasts()
  local now, removed = os.clock(), false
  for i = #toasts, 1, -1 do
    if toasts[i].expires <= now then table.remove(toasts, i); removed = true end
  end
  return removed
end

---------------------------------------------------------------------------
-- Wearers
---------------------------------------------------------------------------
local function getWearers()
  local map = {}
  local ok, list = pcall(ar.getWearers)
  if ok and type(list) == "table" then
    for _, w in ipairs(list) do
      if type(w) == "table" and type(w.name) == "string" then map[w.name:lower()] = w end
    end
  end
  return map
end

-- Position of a speaker, or nil after telling them to wear goggles.
local function wearerOf(user)
  local w = getWearers()[user:lower()]
  if not w then reply(user, "Wear linked goggles first.") end
  return w
end

-- What the radar sees: detector players plus demo players (a real player
-- with a demo name wins).
local function radarPlayers()
  if not demo then return radarCache.players end
  return radar.mergeDemo(radarCache.players, radar.demoPlayers(demo, os.clock()))
end

-- A player the radar sees (detector or demo), by lower-case name.
local function seenPlayer(key)
  for _, p in ipairs(radarPlayers()) do
    if p.name:lower() == key then return p end
  end
  return nil
end

-- Dimension of a player as the detector reports it (nil = unknown).
local function dimOf(user)
  local p = radarCache.byName[user:lower()]
  return p and p.dim
end

local function dimName(d) return (tostring(d):gsub("^the_", "")) end

-- Best known position of a player: goggles (precise) first, else the detector.
-- Returns x, y, z, dim (dim from the detector, may be nil).
local function positionOf(user)
  local key = user:lower()
  local w = getWearers()[key]
  local p = radarCache.byName[key]
  if w then return w.x, w.y, w.z, p and p.dim end
  if p then return p.x, p.y, p.z, p.dim end
  return nil
end

---------------------------------------------------------------------------
-- Sites (radar base zones; see sitelib.lua)
---------------------------------------------------------------------------
-- Site key of where a player is: the zone they stand in, else the site of
-- their nearest node ("" = unassigned). nil if their position is unknown.
local function hereKey(user, w)
  local x, y, z, dim
  if w then x, y, z, dim = w.x, w.y, w.z, dimOf(user) else x, y, z, dim = positionOf(user) end
  if not x then return nil end
  local zn = sites.zoneAt(radarDb.zones, x, z, dim)
  if zn then return sites.key(zn) end
  local id = nav.nearest(graph, x, y, z, nil, nil, dim)
  return id and sites.key(sites.zoneOfNode(graph, radarDb.zones, id)) or ""
end

-- The destination a player means (current site first). Replies and returns
-- nil if there is none or it is ambiguous. cmd: e.g. "!nav" (for the hint).
-- Returns entry { id, name, site }, all entries.
local function findDestFor(user, query, w, cmd)
  local all = sites.entries(graph, radarDb.zones)
  local e, why, choices = sites.resolve(graph, radarDb.zones, query, hereKey(user, w), all)
  if e then return e, all end
  if why == "ambiguous" then
    local t = {}
    for i, c in ipairs(choices) do if i <= 6 then t[#t + 1] = sites.label(c, all) end end
    if #choices > 6 then t[#t + 1] = "+" .. (#choices - 6) .. " more" end
    reply(user, "'" .. query .. "' matches several destinations: " .. table.concat(t, ", ") ..
      ". Say which, e.g. " .. cmd .. " " .. t[1])
  elseif why == "nosite" then
    reply(user, "No site called '" .. (query:match("^([^:]+):") or query) .. "'. Sites are base zones: !base list")
  elseif why == "nonode" then
    reply(user, "No such node.")
  else
    reply(user, "Unknown destination '" .. query .. "'. Try !nav list.")
  end
  return nil
end

-- Zone name of a node's site, or nil.
local function siteName(id)
  local zn = sites.zoneOfNode(graph, radarDb.zones, id)
  return zn and zn.name
end

---------------------------------------------------------------------------
-- Graph helpers that need player state
---------------------------------------------------------------------------
local function validLast(u)
  local id = player(u).last
  if id and graph.nodes[id] then return id end
  player(u).last = nil
  return nil
end

-- Last node only if it is within JOIN_RANGE of the (raw) position.
local function nearbyLast(u, w)
  local id = validLast(u)
  if not id then return nil end
  local n = graph.nodes[id]
  local sx, sy, sz = nav.snap(w.x, w.y, w.z)
  if nav.sameDim(n.dim, dimOf(u)) and nav.dist(sx, sy, sz, n.x, n.y, n.z) <= C.JOIN_RANGE then return id end
  return nil
end

local function forgetNode(id)
  for _, p in pairs(players) do if p.last == id then p.last = nil end end
end

local function describePlace(id, merged, prev)
  local s = (merged and "Using node " or "Node ") .. id .. (merged and "" or " placed")
  if prev and prev ~= id then s = s .. ", linked to " .. prev end
  return s .. "."
end

-- Route from a wearer to node `goal`. prevStart is the start node used last
-- tick (for hysteresis), or nil. dim: the wearer's dimension (or nil).
-- Returns info table  or  nil, reason ("gone" / "empty" / "noroute").
local function computeRoute(w, goal, prevStart, dim)
  if not graph.nodes[goal] then return nil, "gone" end
  local plan, why = nav.planRoute(graph, w.x, w.y, w.z, goal, {
    window = C.START_WINDOW, maxCand = C.START_MAX_CAND, edgeWidth = C.START_EDGE_WIDTH,
    hysteresis = C.START_HYSTERESIS, prevStart = prevStart, dim = dim })
  if not plan then return nil, why end
  local pts = nav.routePolyline(graph, plan.path, w.x, w.y, w.z, C.SKIP_WIDTH)
  return { goal = goal, start = plan.start, startDist = plan.nearestDist, path = plan.path, pts = pts,
    remaining = nav.polylineLength(pts) }
end


---------------------------------------------------------------------------
-- Undo / redo: snapshots of the whole graph (serialized), shared by everyone.
-- handleChat pushes one before every command that changes the graph; a whole
-- recording is one step (pushed at !nav record; the nodes dropped while
-- walking and at !nav stop belong to it).
---------------------------------------------------------------------------
local undoStack, redoStack = {}, {}

local function pushUndo(data, who, what)
  undoStack[#undoStack + 1] = { data = data, who = who, what = what }
  while #undoStack > C.UNDO_MAX do table.remove(undoStack, 1) end
  redoStack = {}
end

-- Replace the graph with a snapshot and drop every reference to nodes that no
-- longer exist. The version always goes up so the edit view rebuilds and it saves.
local function restoreGraph(data)
  local g = nav.deserialize(data)
  if not g then return false end
  g.version = graph.version + 1
  graph = g
  for _, p in pairs(players) do
    if p.last and not graph.nodes[p.last] then p.last = nil end
  end
  if navState then navState.start = nil end -- destination is re-checked by name every tick
  editBuilt = nil
  return true
end

local function cmdUndo(user, redo)
  local u = user:lower()
  local note = ""
  if not redo and player(u).recording then
    player(u).recording = false
    note = " Recording ended."
  end
  local from, to = undoStack, redoStack
  if redo then from, to = redoStack, undoStack end
  local step = table.remove(from)
  if not step then reply(user, redo and "Nothing to redo." or "Nothing to undo."); return end
  to[#to + 1] = { data = nav.serialize(graph), who = step.who, what = step.what }
  if not restoreGraph(step.data) then reply(user, "Undo data is damaged; nothing changed."); return end
  local n = nav.count(graph)
  reply(user, ("%s %s's %s. Graph has %d nodes.%s"):format(redo and "Redid" or "Undid",
    step.who, step.what, n, note), (redo and "Redid " or "Undid ") .. step.what .. note)
end

-- !nav check: health report (toast + one chat line + full detail on the terminal).
local function cmdCheck(user)
  local w = getWearers()[user:lower()]
  local siteOf = sites.assign(graph, radarDb.zones)
  local label = nil
  if #radarDb.zones > 0 then
    label = function(id, name) return siteOf[id] and (siteOf[id] .. ":" .. name) or name end
  end
  local r = nav.checkReport(graph, w and w.x, w and w.y, w and w.z, C.CHECK_LINK_RANGE, C.CHECK_MAX_SUGGEST,
    { dim = dimOf(user), label = label, siteOf = siteOf })
  local toast, chat, term = nav.checkText(graph, r)
  print("---- !nav check (" .. user .. ") ----")
  for _, line in ipairs(term) do print(line) end
  reply(user, chat, toast[1])
  for i = 2, #toast do addToast(user, toast[i]) end
end

---------------------------------------------------------------------------
-- Trust: graph editing and settings are for trusted players only (radar.db's
-- list). While nobody is trusted, the first goggles wearer who uses a
-- trusted-only command becomes trusted.
---------------------------------------------------------------------------
-- Returns true if `user` may go ahead (and trusts them if the list is empty
-- and they wear linked goggles); otherwise replies with the reason.
-- what: optional phrase for the refusal ("edit the graph").
local function admin(user, what)
  local ok, why = radar.canAdmin(radarDb, user, getWearers()[user:lower()] ~= nil)
  if ok == "bootstrap" then
    radar.trust(radarDb, user)
    saveRadar()
    reply(user, "You are now the first trusted player.")
    return true
  end
  if not ok then
    if what and why == "Only trusted players can do that." then why = "Only trusted players can " .. what .. "." end
    reply(user, why)
  end
  return ok == true
end

-- Commands that need trust (radar commands check inside their handlers).
-- Returns a phrase for the refusal, or nil if anyone may use it.
local TRUSTED_CMDS = { ["!wp"] = "edit the graph", ["!dest"] = "edit the graph", ["!link"] = "edit the graph",
  ["!unlink"] = "edit the graph", ["!undo"] = "undo graph changes", ["!redo"] = "redo graph changes",
  ["!hud"] = "change the HUD", ["!log"] = "see the visit log", ["!alerts"] = "see alerts", ["!alert"] = "see alerts",
  ["!ack"] = "acknowledge alerts" }
local function trustNeeded(cmd, rest)
  if TRUSTED_CMDS[cmd] then return TRUSTED_CMDS[cmd] end
  if cmd == "!nav" or cmd == "!navigate" then
    local sub = (rest:match("^(%S+)") or ""):lower()
    local args = rest:match("^%S+%s+(.+)$")
    if (sub == "record" or sub == "stop") and not args then return "record trails" end
    if sub == "edit" and (args == nil or args:lower() == "on" or args:lower() == "off") then return "use the edit view" end
    if sub == "player" then return "navigate to players" end
  end
  return nil
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------
-- One chat message per command (see sendHelp).
local HELP = {
  nav = {
    "!nav <place> - go to a place (<site>:<place> for another site)",
    "!nav off - stop navigating",
    "!nav list - show all places",
    "!nav status - graph and navigation status",
    "!nav check - look for problems in the graph",
    "!nav player <name> - follow a player (trusted)",
    "!nav edit on|off - show the graph (trusted)",
    "!nav record - record a trail as you walk (trusted)",
    "!nav stop - stop recording (trusted)",
    "!wp - drop a node where you stand (trusted)",
    "!wp remove - remove the nearest node (trusted)",
    "!dest <name> - name this spot (trusted)",
    "!dest remove <name> - remove a place name (trusted)",
    "!link [#a #b] - link two nodes (trusted)",
    "!unlink [#a #b] - unlink two nodes (trusted)",
    "!undo - undo the last graph change (trusted)",
    "!redo - redo it (trusted)",
    "!log - latest visitors (trusted)",
    "!log strangers - latest strangers (trusted)",
    "!log clear - empty the visit log (trusted)",
    "!radar help - radar commands",
    "!hud help - screen settings commands (trusted)",
    "!alerts help - alert commands (trusted)",
  },
  radar = {
    "!radar - radar status",
    "!radar on - show the player panel",
    "!radar off - hide the player panel",
    "!radar demo - fake players for testing (trusted)",
    "!radar demo off - remove the fake players (trusted)",
    "!radar debug - print raw detector data on the computer",
    "!base set <radius> [name] - make a base zone here (trusted)",
    "!base remove [name] - delete a base zone (trusted)",
    "!base list - show base zones",
    "!trust <name> - trust a player (trusted)",
    "!trust list - show trusted players",
    "!untrust <name> - stop trusting a player (trusted)",
    "!esp on|off - lines to players near a base (trusted)",
  },
  hud = {
    "!hud - show the screen settings",
    "!hud <status|card|alerts|radar|messages> on|off - show or hide a panel",
    "!hud move <panel> <topleft|topright|bottomleft|bottomright|bottom>",
    "!hud color <route|trusted|stranger> <name|RRGGBB|default>",
    "!hud reset - back to the default screen",
  },
}

local function cmdHelp(user)
  sendHelp(user, HELP.nav)
end

local function cmdStatus(user)
  local n, e, d = nav.count(graph)
  local rec = {}
  for u, p in pairs(players) do if p.recording then rec[#rec + 1] = u end end
  local s = ("%d nodes, %d links, %d dests."):format(n, e, d)
  if navState then s = s .. " Nav: " .. navState.name .. " -> " .. navState.display .. "." end
  if #rec > 0 then s = s .. " Rec: " .. table.concat(rec, ", ") .. "." end
  s = s .. " Edit: " .. (editMode and "on" or "off") .. "."
  local last = validLast(user:lower())
  if last then s = s .. " Your last node: " .. last .. "." end
  reply(user, s)
end

local function cmdList(user)
  local all = sites.entries(graph, radarDb.zones)
  if #all == 0 then reply(user, "No destinations yet. Add one with !dest <name>."); return end
  local s = "Destinations: " .. sites.listText(all, #radarDb.zones > 0)
  if #s > 240 then s = s:sub(1, 237) .. "..." end
  reply(user, s)
end

local function cmdRecord(user)
  local u = user:lower()
  if player(u).recording then reply(user, "Already recording. !nav stop to end."); return end
  local w = wearerOf(user)
  if not w then return end
  local prev = nearbyLast(u, w)
  local id = nav.placeNode(graph, w.x, w.y, w.z, prev, C.MERGE_RADIUS, dimOf(u))
  player(u).last = id
  player(u).recording = true
  player(u).name = user
  reply(user, "Recording from node " .. id .. ". A node every " .. C.RECORD_STEP .. " blocks; !nav stop to end.")
end

local function cmdStop(user)
  local u = user:lower()
  if not player(u).recording then reply(user, "Not recording. (!nav off stops navigation.)"); return end
  player(u).recording = false
  local w = getWearers()[u]
  if w then
    player(u).last = nav.placeNode(graph, w.x, w.y, w.z, validLast(u), C.MERGE_RADIUS, dimOf(u))
  end
  local n = nav.count(graph)
  reply(user, "Recording stopped. Graph has " .. n .. " nodes.")
end

-- "!nav edit" toggles; "!nav edit on" / "!nav edit off" set it explicitly.
local function cmdEdit(user, arg)
  if arg == "on" then editMode = true
  elseif arg == "off" then editMode = false
  else editMode = not editMode end
  if editMode then editUser, editUserName = user:lower(), user end
  reply(user, "Edit view " .. (editMode and "on." or "off."))
end

local function cmdGo(user, dest)
  local w = wearerOf(user)
  if not w then return end
  local e = findDestFor(user, dest, w, "!nav")
  if not e then return end
  local dim = dimOf(user)
  local g = graph.nodes[e.id]
  local otherDim = g.dim and dim and g.dim ~= dim
  local route = (not otherDim) and computeRoute(w, e.id, nil, dim)
  local info = e.name
  if not otherDim and nav.dist(w.x, w.y, w.z, g.x, g.y, g.z) <= C.ARRIVE_DIST then
    reply(user, "You are already at " .. info .. ".")
    return
  end
  -- this player becomes "the navigator" (everyone's goggles show this route)
  navState = { user = user:lower(), name = user, goal = e.id, destName = e.name, display = info,
    mode = route and "route" or "compass" }
  local where = e.site and (" (" .. e.site .. ")") or ""
  if route then
    reply(user, ("Navigating to %s%s (%d m). !nav off to stop."):format(info, where, math.floor(route.remaining + 0.5)))
  elseif otherDim then
    reply(user, ("Navigating to %s%s: different dimension (%s). !nav off to stop."):format(info, where, dimName(g.dim)))
  else
    reply(user, ("Navigating to %s%s: no graph route from here, showing the direction (%d m). !nav off to stop."):format(
      info, where, math.floor(nav.dist(w.x, w.y, w.z, g.x, g.y, g.z) + 0.5)))
  end
end

-- !nav player <name>: follow a player the radar sees (detector or demo).
local function cmdFollow(user, query)
  if not query then reply(user, "Usage: !nav player <name>"); return end
  if not detector and not demo then reply(user, "No player detector found."); return end
  local names = {}
  for _, p in ipairs(radarPlayers()) do names[#names + 1] = p.name end
  local name, why, hits = nav.matchName(names, query)
  if not name then
    if why == "ambiguous" then
      reply(user, "'" .. query .. "' matches several players: " .. table.concat(hits, ", "))
    else
      reply(user, "No online player called '" .. query .. "'.")
    end
    return
  end
  if name:lower() == user:lower() then reply(user, "That's you."); return end
  local w = wearerOf(user)
  if not w then return end
  local t = seenPlayer(name:lower())
  local myDim = dimOf(user)
  if t.dim and myDim and t.dim ~= myDim then
    reply(user, name .. " is in another dimension (" .. dimName(t.dim) .. ").")
    return
  end
  if nav.dist(w.x, w.y, w.z, t.x, t.y, t.z) <= C.ARRIVE_DIST then reply(user, "You are already at " .. name .. "."); return end
  navState = { kind = "player", user = user:lower(), name = user, target = name:lower(), display = name }
  reply(user, ("Navigating to %s (%d m away). !nav off to stop."):format(name,
    math.floor(nav.dist(w.x, w.y, w.z, t.x, t.y, t.z) + 0.5)))
end

local function cmdNav(user, rest)
  local sub = (rest:match("^(%S+)") or ""):lower()
  local args = rest:match("^%S+%s+(.+)$")
  if sub == "" or sub == "help" then return cmdHelp(user) end
  if sub == "edit" and (args == nil or args:lower() == "on" or args:lower() == "off") then
    return cmdEdit(user, args and args:lower())
  end
  if sub == "player" then return cmdFollow(user, args) end
  if args == nil then -- single-word subcommands
    if sub == "off" then
      if navState then navState = nil; reply(user, "Navigation off.")
      else reply(user, "Not navigating.") end
      return
    end
    if sub == "list" then return cmdList(user) end
    if sub == "status" then return cmdStatus(user) end
    if sub == "check" then return cmdCheck(user) end
    if sub == "record" then return cmdRecord(user) end
    if sub == "stop" then return cmdStop(user) end
  end
  return cmdGo(user, rest)
end

local function cmdWp(user, rest)
  local u = user:lower()
  local arg = rest:lower()
  if arg == "remove" then
    local w = wearerOf(user)
    if not w then return end
    local id = nav.nearest(graph, w.x, w.y, w.z, C.ACTION_RADIUS, nil, dimOf(u))
    if not id then reply(user, "No node within " .. C.ACTION_RADIUS .. " blocks."); return end
    local nb = nav.neighbours(graph, id)
    local names = graph.nodes[id].names
    local lost = #names > 0 and (" (dest " .. table.concat(names, ", ") .. " removed)") or ""
    local _, joined = nav.removeNode(graph, id)
    forgetNode(id)
    if joined then
      reply(user, ("Removed node %d, joined %d-%d.%s"):format(id, nb[1], nb[2], lost))
    else
      reply(user, "Removed node " .. id .. "." .. lost)
    end
  elseif arg == "" then
    local w = wearerOf(user)
    if not w then return end
    local prev = validLast(u)
    local id, merged = nav.placeNode(graph, w.x, w.y, w.z, prev, C.MERGE_RADIUS, dimOf(u))
    player(u).last = id
    reply(user, describePlace(id, merged, prev))
  elseif arg == "undo" then
    cmdUndo(user, false)
  else
    reply(user, "Usage: !wp  or  !wp remove  or  !wp undo")
  end
end

local function cmdDest(user, rest)
  local u = user:lower()
  local removeName = rest:match("^[Rr][Ee][Mm][Oo][Vv][Ee]%s+(.+)$")
  if removeName then
    local e = findDestFor(user, removeName, getWearers()[u], "!dest remove")
    if not e then return end
    if not nav.removeNameAt(graph, e.id, e.name) then reply(user, "No destination called '" .. nav.cleanName(removeName) .. "'."); return end
    reply(user, "Removed destination '" .. nav.cleanName(removeName) .. "'" .. (e.site and (" (" .. e.site .. ")") or "") ..
      " from node " .. e.id .. ".")
    return
  end
  if rest == "" or rest:lower() == "remove" then
    reply(user, "Usage: !dest <name>  or  !dest remove <name>")
    return
  end
  -- check the name before touching the graph (unique within the site)
  local ok, why = nav.validName(rest)
  if not ok then reply(user, why); return end
  local w = wearerOf(user)
  if not w then return end
  local dim = dimOf(u)
  local sx, sy, sz = nav.snap(w.x, w.y, w.z)
  local existing = nav.nearest(graph, sx, sy, sz, C.MERGE_RADIUS, nil, dim)
  local zn
  if existing then zn = sites.zoneOfNode(graph, radarDb.zones, existing) else zn = sites.zoneAt(radarDb.zones, sx, sz, dim) end
  local free, other = sites.nameFree(graph, radarDb.zones, rest, sites.key(zn))
  if not free then
    reply(user, "'" .. nav.cleanName(rest) .. "' is already used at node " .. other .. (zn and (" in " .. zn.name) or "") .. ".")
    return
  end
  local prev = nearbyLast(u, w)
  local id, merged = nav.addNode(graph, w.x, w.y, w.z, C.MERGE_RADIUS, dim)
  if not merged and prev then nav.link(graph, prev, id) end
  local added, why2 = nav.addName(graph, id, rest, function(a, b)
    return sites.key(sites.zoneOfNode(graph, radarDb.zones, a)) == sites.key(sites.zoneOfNode(graph, radarDb.zones, b))
  end)
  if not added then reply(user, why2); return end
  player(u).last = id
  reply(user, "Destination '" .. nav.cleanName(rest) .. "' set at node " .. id ..
    (merged and "." or (prev and (" (new, linked to " .. prev .. ").") or " (new, not linked).")))
end

local function cmdLink(user, unlink, rest)
  local u = user:lower()
  -- "!link #4 #9" / "!unlink 4 9": by node ids (as suggested by !nav check), no position needed
  local ia, ib = (rest or ""):match("^#?(%d+)%s+#?(%d+)$")
  if ia then
    local a, b = tonumber(ia), tonumber(ib)
    if not graph.nodes[a] or not graph.nodes[b] or a == b then reply(user, "No such pair of nodes."); return end
    if unlink then
      if nav.unlink(graph, a, b) then reply(user, ("Unlinked %d-%d."):format(a, b))
      else reply(user, ("%d and %d are not linked."):format(a, b)) end
    else
      if nav.link(graph, a, b) then reply(user, ("Linked %d-%d."):format(a, b))
      else reply(user, ("%d and %d are already linked."):format(a, b)) end
      player(u).last = b
    end
    return
  end
  if rest and rest ~= "" then reply(user, "Usage: !" .. (unlink and "unlink" or "link") .. "  or  #a #b"); return end
  local last = validLast(u)
  if not last then reply(user, "No last node. Drop one with !wp first."); return end
  local w = wearerOf(user)
  if not w then return end
  if unlink then
    -- nearest neighbour of the last node within reach
    local best, bestD = nil, math.huge
    for _, id in ipairs(nav.neighbours(graph, last)) do
      local n = graph.nodes[id]
      local d = nav.dist(w.x, w.y, w.z, n.x, n.y, n.z)
      if d <= C.ACTION_RADIUS and d < bestD then best, bestD = id, d end
    end
    if not best then reply(user, "No node linked to " .. last .. " within " .. C.ACTION_RADIUS .. " blocks."); return end
    nav.unlink(graph, last, best)
    reply(user, ("Unlinked %d-%d."):format(last, best))
  else
    local other = nav.nearest(graph, w.x, w.y, w.z, C.ACTION_RADIUS, last, dimOf(u))
    if not other then reply(user, "No other node within " .. C.ACTION_RADIUS .. " blocks."); return end
    if nav.link(graph, last, other) then reply(user, ("Linked %d-%d."):format(last, other))
    else reply(user, ("%d and %d are already linked."):format(last, other)) end
    player(u).last = other
  end
end

---------------------------------------------------------------------------
-- Radar commands
---------------------------------------------------------------------------
-- After zones change: names that now exist twice within one site (never
-- changed or lost; commands will ask which one is meant).
local function dupNote()
  local d = sites.duplicates(sites.entries(graph, radarDb.zones))
  if #d == 0 then return "" end
  return " Names now shared within a site: " .. table.concat(d, ", ") .. " (NavHUD will ask which one)."
end

local function cmdBase(user, rest)
  local sub = (rest:match("^(%S+)") or ""):lower()
  local args = rest:match("^%S+%s+(.+)$")
  if sub == "" or sub == "list" then
    if #radarDb.zones == 0 then reply(user, "No base zones. !base set <radius> [name]"); return end
    local t = {}
    for _, z in ipairs(radarDb.zones) do
      t[#t + 1] = ("%s r%d @%d,%d %s"):format(z.name, z.r, math.floor(z.x), math.floor(z.z), z.dim or "any dim")
    end
    reply(user, "Zones: " .. table.concat(t, "; "))
  elseif sub == "set" then
    local r, name = (args or ""):match("^(%S+)%s*(.-)$")
    if not r then reply(user, "Usage: !base set <radius> [name]"); return end
    if not admin(user) then return end
    local x, y, z, dim = positionOf(user)
    if not x then reply(user, "Can't see where you are (wear goggles or attach a player detector)."); return end
    local ok, res = radar.setZone(radarDb, name ~= "" and name or "base", x, y, z, r, dim, C.ZONE_MIN, C.ZONE_MAX)
    if not ok then reply(user, res); return end
    saveRadar()
    alertVersion = -1 -- zones changed: re-check alerts on the current snapshot
    reply(user, ("Zone '%s' set: radius %d around you%s.%s"):format(res.name, res.r,
      dim and (" in " .. dim) or " (dimension unknown: matches any)", dupNote()))
  elseif sub == "remove" then
    if not admin(user) then return end
    local name = args or "base"
    if radar.removeZone(radarDb, name) then
      saveRadar()
      alertVersion = -1
      reply(user, "Zone '" .. name .. "' removed." .. dupNote())
    else reply(user, "No zone called '" .. name .. "'.") end
  else
    reply(user, "Usage: !base set <radius> [name] | remove [name] | list")
  end
end

local function cmdTrust(user, rest, remove)
  local arg = rest:match("^(%S+)$")
  if not remove and (rest == "" or rest:lower() == "list") then
    local l = radar.trustedList(radarDb)
    reply(user, #l > 0 and ("Trusted: " .. table.concat(l, ", ")) or "Nobody is trusted yet.")
    return
  end
  if not arg then reply(user, "Usage: !" .. (remove and "untrust" or "trust") .. " <name>"); return end
  if not admin(user) then return end
  local ok, why
  if remove then ok, why = radar.untrust(radarDb, arg) else ok, why = radar.trust(radarDb, arg) end
  if not ok then reply(user, why); return end
  saveRadar()
  reply(user, arg .. (remove and " is no longer trusted." or " is now trusted."))
end

-- !radar demo / !radar demo off: fake players around the speaker's zone
-- (works without a detector; never saved; off after a restart).
local function cmdDemo(user, off)
  if not admin(user) then return end
  if off then
    if not demo then reply(user, "Demo is not running."); return end
    demo = nil
    radar.clearDemoAlerts(alertState)
    visits.forget(visitState, radar.DEMO_NAMES)
    dirty = true -- next frame drops their panel lines and ESP elements
    reply(user, "Demo off.")
    return
  end
  local w = getWearers()[user:lower()]
  local p = radarCache.byName[user:lower()]
  local me = w and { name = user, x = w.x, y = w.y, z = w.z, dim = p and p.dim }
  local zone = me and radar.zoneOf(radarDb.zones, me)
  if not zone then reply(user, "Stand inside a base zone first (!base set <radius>)."); return end
  demo = radar.newDemo(radarDb.zones, zone, me.x, me.y, me.z, me.dim or zone.dim, os.clock())
  radar.clearDemoAlerts(alertState)
  visits.forget(visitState, radar.DEMO_NAMES)
  radarOn = true
  dirty = true
  reply(user, "Demo on: DemoStranger walks in from the nearest edge (alert in ~6 s, then every 75 s), " ..
    "DemoFriend stands nearby, DemoHidden is outside. !radar demo off to stop.", "Demo on: watch the radar panel")
end

local function cmdRadar(user, rest)
  local sub = rest:lower()
  if sub == "help" then sendHelp(user, HELP.radar); return end
  radarUser = user:lower()
  if sub == "demo" or sub == "demo on" then return cmdDemo(user, false) end
  if sub == "demo off" then return cmdDemo(user, true) end
  if not detector and not (demo and (sub == "on" or sub == "off" or sub == "")) then
    reply(user, "No player detector found."); return
  end
  if sub == "on" or sub == "off" then
    radarOn = (sub == "on")
    reply(user, "Radar panel " .. sub .. (radarOn and #radarDb.zones == 0 and " (no zones yet: !base set)" or "") .. ".")
  elseif sub == "debug" then
    local raw = radarCache.raw
    print("---- !radar debug: raw player detector data ----")
    print("detector: " .. tostring(detectorName))
    if not raw then print("(no poll finished yet)") else
      print("getOnlinePlayers() = " .. textutils.serialize(raw.online))
      for name, t in pairs(raw.pos) do
        print(("getPlayerPos(%q) = "):format(name) .. (type(t) == "table" and textutils.serialize(t) or tostring(t)))
      end
    end
    reply(user, "Raw detector data printed on the computer.")
  elseif sub == "" then
    reply(user, ("Radar %s, ESP %s, %d zone(s), %d player(s) seen, detector %s."):format(
      radarOn and "on" or "off", espOn and "on" or "off", #radarDb.zones, #radarCache.players, tostring(detectorName)))
  else
    reply(user, "Usage: !radar on|off|debug|help")
  end
end

local function cmdEsp(user, rest)
  local sub = rest:lower()
  radarUser = user:lower()
  if not detector and not demo then reply(user, "No player detector found."); return end
  if sub ~= "" and sub ~= "on" and sub ~= "off" then reply(user, "Usage: !esp [on|off]"); return end
  if not admin(user) then return end
  if sub == "on" then espOn = true elseif sub == "off" then espOn = false else espOn = not espOn end
  reply(user, "ESP " .. (espOn and "on (only near a base zone)." or "off."))
end

-- !log [strangers|clear]: the visit log (trusted only). Newest LOG_SHOW on
-- screen (one chat line), LOG_PRINT on the computer.
local function cmdLog(user, rest)
  local sub = rest:lower()
  if sub == "clear" then
    local n = #visitLog
    visitLog = {}
    saveVisits()
    reply(user, ("Visit log cleared (%d entries)."):format(n))
    return
  end
  if sub ~= "" and sub ~= "strangers" then reply(user, "Usage: !log [strangers|clear]"); return end
  local strangers = sub == "strangers"
  local list = visits.latest(visitLog, C.LOG_PRINT, strangers)
  if #list == 0 then
    reply(user, strangers and "No strangers logged." or
      (#radarDb.zones == 0 and "No visits logged (no base zones: !base set)." or "No visits logged yet."))
    return
  end
  print(("---- !log%s (%s): newest first ----"):format(strangers and " strangers" or "", user))
  for _, e in ipairs(list) do print(visits.format(e)) end
  local lines = {}
  for i = 1, math.min(C.LOG_SHOW, #list) do lines[i] = visits.format(list[i]) end
  local more = #list > C.LOG_SHOW and (" (more on the computer)") or ""
  reply(user, table.concat(lines, "; ") .. more, lines[1])
  for i = 2, #lines do addToast(user, lines[i]) end
end

-- !hud: HUD settings (trusted only), saved in hud.cfg.
local function cmdHud(user, rest)
  if rest:lower() == "help" then sendHelp(user, HELP.hud); return end
  local changed, msg = hudcfg.command(hud, rest)
  if changed then saveHud(); dirty = true end
  print(msg)
  if msg == hudcfg.USAGE then reply(user, "That didn't work. Type !hud help."); return end
  local sub = (rest:match("^(%S+)") or ""):lower()
  if sub == "" or sub == "list" then
    local lines = hudcfg.listLines(hud)
    reply(user, msg, lines[1])
    for i = 2, #lines do addToast(user, lines[i]) end
  else
    reply(user, msg)
  end
end

local COMMANDS = {
  ["!base"] = cmdBase,
  ["!trust"] = function(user, rest) cmdTrust(user, rest, false) end,
  ["!untrust"] = function(user, rest) cmdTrust(user, rest, true) end,
  ["!radar"] = cmdRadar,
  ["!hud"] = cmdHud,
  ["!log"] = cmdLog,
  ["!esp"] = cmdEsp,
  ["!nav"] = cmdNav,
  ["!navigate"] = cmdNav,
  ["!wp"] = cmdWp,
  ["!dest"] = cmdDest,
  ["!link"] = function(user, rest) cmdLink(user, false, rest) end,
  ["!unlink"] = function(user, rest) cmdLink(user, true, rest) end,
  ["!undo"] = function(user) cmdUndo(user, false) end,
  ["!redo"] = function(user) cmdUndo(user, true) end,
  ["!alerts"] = function(user, rest) alerts.cmd(user, "!alerts", rest) end,
  ["!alert"] = function(user, rest) alerts.cmd(user, "!alerts", rest) end, -- alias (not in help)
  ["!ack"] = function(user, rest) alerts.cmd(user, "!ack", rest) end,
}

-- !alerts / !ack (trusted): the hub answers through reply (HUD + chat) or as
-- private chat lines (the help queue) with an optional HUD line.
function alerts.cmd(user, cmd, rest)
  local function say(text) reply(user, text) end
  if not alerts.app then return say("Alerts off: " .. alerts.off) end
  alerts.app.command(cmd, rest, say, function(lines, toast)
    sendHelp(user, lines)
    if toast then addToast(user, toast) end
  end)
end

local function handleChat(user, message)
  if type(user) ~= "string" or type(message) ~= "string" or message:sub(1, 1) ~= "!" then return end
  local cmd = (message:match("^(%S+)") or ""):lower()
  local handler = COMMANDS[cmd]
  if not handler then return end
  local rest = message:match("^%S+%s*(.-)%s*$") or ""
  -- The same message from the same player twice within half a second is one chat
  -- delivered twice (e.g. a chat box seen through two attachments). Handling it
  -- twice would undo toggles like "!nav edit".
  local now = os.clock()
  local prev = lastChat[user:lower()]
  if prev and prev.msg == message and now - prev.t < C.CHAT_DEDUPE_SECS then
    print("(ignored duplicate chat event: " .. user .. ": " .. message .. ")")
    return
  end
  lastChat[user:lower()] = { msg = message, t = now }
  lastCommandUser = user
  print(user .. ": " .. message)
  -- Undo bookkeeping: snapshot first; keep it if the command changed the graph.
  -- Not for undo/redo themselves, and not for "!nav stop" (part of the recording step).
  local lrest = rest:lower()
  local isUndo = cmd == "!undo" or cmd == "!redo" or (cmd == "!wp" and lrest == "undo")
  local isStop = (cmd == "!nav" or cmd == "!navigate") and lrest == "stop"
  local what = trustNeeded(cmd, rest)
  if what and not admin(user, what) then dirty = true; return end
  local snap = (not isUndo and not isStop) and nav.serialize(graph) or nil
  local versionBefore = graph.version
  local ok, err = pcall(handler, user, rest)
  if not ok then
    print("Error in " .. cmd .. ": " .. tostring(err))
    reply(user, "NavHUD error: " .. shortErr(err))
  end
  if snap and graph.version ~= versionBefore then pushUndo(snap, user, clip(message, 40)) end
  dirty = true
end

---------------------------------------------------------------------------
-- Rendering
---------------------------------------------------------------------------
local frame -- ids drawn in the frame being built

-- Deleting an id that is already gone must never abort a frame.
local function safeDelete(id) pcall(ar.delete, id) end

-- Also recorded in `drawn` right away, so that if a tick errors halfway the
-- partly drawn elements are still known and get swept by the next tick.
local function mark(id) frame[id] = true; drawn[id] = true end

local function line3(id, color, ax, ay, az, bx, by, bz)
  ar.drawLine3D(id, color, ax, ay, az, bx, by, bz)
  mark(id)
end

-- 2D HUD elements (status, card, radar, messages) are "panels": built during
-- the frame as boxes (w x h, padding included) of draw ops relative to the
-- box's top-left, then placed at the end of the frame by hudcfg.layout
-- (corner from !hud move; panels in one corner stack without overlapping).
-- With the default settings the result is pixel-identical to the fixed
-- layout NavHUD had before (checked by tests/sim/scen17.lua).
local panels = {} -- [element] = { w, h, ops }

local function newPanel(name, w, h)
  local p = { w = w, h = h, ops = {} }
  panels[name] = p
  return p
end
local function pText(p, id, color, x, y, text, centered, layer)
  p.ops[#p.ops + 1] = { "t", id, color, x, y, text, centered or false, layer }
end
local function pRect(p, id, color, x1, y1, x2, y2, layer)
  p.ops[#p.ops + 1] = { "r", id, color, x1, y1, x2, y2, layer }
end

local function emitPanels()
  local boxes = {}
  for name, p in pairs(panels) do if hud.elements[name].on then boxes[name] = p end end
  local pos = hudcfg.layout(hud, boxes, C.TOAST_BOTTOM - 2)
  for name, p in pairs(boxes) do
    local o = pos[name]
    for _, op in ipairs(p.ops) do
      local id = op[2]
      if op[1] == "r" then ar.drawRect2D(id, op[3], o.x + op[4], o.y + op[5], o.x + op[6], o.y + op[7])
      else ar.drawText2D(id, op[3], o.x + op[4], o.y + op[5], op[6], op[7]) end
      ar.setAnchor(id, o.ax, o.ay)
      if op[8] then ar.setLayer(id, op[8]) end
      mark(id)
    end
  end
end

-- Status line: "NavHUD", then REC / EDIT. Box: 4 px padding left/top, 14 high.
local function drawStatus()
  local p = newPanel("status", 0, 14)
  pText(p, "hud.status", C.STATUS_COLOR, 4, 4, "NavHUD")
  local x, right = 44, 40
  if anyRecording() then
    pText(p, "hud.rec", C.REC_COLOR, x, 4, "REC")
    right = x + 18
    x = x + 24
  end
  if editMode then pText(p, "hud.edit", C.EDIT_COLOR, x, 4, "EDIT"); right = x + 24 end
  p.w = right + 2
end

-- Navigation card (top-right by default). Box: 4 px padding around the
-- background, 2 below it. name: the panel ("card", or "alerts" for the
-- alerts panel, which looks the same).
local function drawCard(lines, name)
  name = name or "card"
  local width = 100
  for _, l in ipairs(lines) do width = math.max(width, #l[1] * 6 + 12) end
  local p = newPanel(name, width + 8, 12 + #lines * 11)
  pRect(p, "hud." .. name .. ".bg", C.CARD_BG, 4, 4, 4 + width, 10 + #lines * 11, 0)
  for i, l in ipairs(lines) do
    pText(p, "hud." .. name .. ".l" .. i, l[2], 10, 8 + (i - 1) * 11, l[1], false, 1)
  end
end

-- Alerts panel (below the card by default): the unacknowledged warn and
-- crit alerts, crit first, then newest. Nothing while there are none.
function alerts.draw()
  if not alerts.app then return end
  local ok, v = pcall(alerts.app.view)
  if not ok or type(v) ~= "table" or #v.lines == 0 then return end
  local lines = { { "ALERTS (" .. (#v.lines + v.more) .. ")", C.ALERT_TITLE } }
  for _, l in ipairs(v.lines) do lines[#lines + 1] = { l.text, l.sev == "crit" and C.ALERT_CRIT or C.ALERT_WARN } end
  if v.more > 0 then lines[#lines + 1] = { "+" .. v.more .. " more (!alerts)", C.CARD_TEXT } end
  drawCard(lines, "alerts")
end

-- HUD messages (bottom-centre by default), oldest on top. Box: 2 px padding.
local function drawToasts()
  local n = #toasts
  if n == 0 then return end
  local width = 60
  for _, t in ipairs(toasts) do width = math.max(width, #t.text * 6 + 12) end
  local half = math.floor(width / 2)
  local p = newPanel("messages", 2 * half + 4, n * 11 + 8)
  pRect(p, "hud.msg.bg", C.TOAST_BG, 2, 2, 2 + 2 * half, 6 + n * 11, 0)
  for i, t in ipairs(toasts) do
    pText(p, "hud.msg." .. i, C.TOAST_COLOR, 2 + half, 5 + (i - 1) * 11, t.text, true, 1)
  end
end

local CUE_WORDS = { ["^"] = "ahead", ["<"] = "left", [">"] = "right",
  ["<<"] = "hard left", [">>"] = "hard right", ["v"] = "behind" }

-- Route lines, faded with distance. Pieces from legFrom on (the straight
-- final leg to a player) get FOLLOW_LEG_RGB.
local function drawRouteLines(pts, legFrom)
  local segs = nav.trimRoute(pts, C.ROUTE_SHOW, C.ROUTE_STEP, C.ALPHA_NEAR, C.ALPHA_FAR)
  local lift = C.ROUTE_LIFT
  for i, s in ipairs(segs) do
    local rgb = (legFrom and s[8] >= legFrom - 1e-6) and C.FOLLOW_LEG_RGB or routeRGB()
    line3("nav.seg." .. i, s[7] * 0x1000000 + rgb, s[1], s[2] + lift, s[3], s[4], s[5] + lift, s[6])
  end
end

local function cueLine(w, tx, tz)
  local cue = nav.dirCue(w.yaw or 0, w.x, w.z, tx, tz)
  return { cue .. "  " .. CUE_WORDS[cue], C.CARD_CUE }
end

-- Card when there is no graph route: straight-line distance and direction.
local function compassLines(w, title, tx, ty, tz, extra)
  local lines = { { "-> " .. title, C.CARD_TITLE } }
  for _, l in ipairs(extra or {}) do lines[#lines + 1] = l end
  lines[#lines + 1] = { math.floor(nav.dist(w.x, w.y, w.z, tx, ty, tz) + 0.5) .. " m straight", C.CARD_TEXT }
  lines[#lines + 1] = cueLine(w, tx, tz)
  lines[#lines + 1] = { "No graph route", C.CARD_WARN }
  return lines
end

-- Name tag above a followed player.
local function drawTag(w, t, metres)
  if nav.dist(w.x, w.y, w.z, t.x, t.y, t.z) > C.DRAW_RANGE then return end
  ar.drawText3D("nav.dest.label", C.MARKER_TEXT_COLOR, t.x, t.y + C.FOLLOW_LABEL_UP, t.z, 0, 0, 1,
    navState.display .. " - " .. metres .. "m", true)
  ar.setBillboard("nav.dest.label", true)
  mark("nav.dest.label")
end

-- The followed player is offline or in another dimension: wait, then give up.
local function followLost(why)
  local now = os.clock()
  if not navState.lostSince then
    navState.lostSince = now
    reply(navState.name, ("%s %s. Waiting %d s."):format(navState.display, why, C.FOLLOW_WAIT))
  elseif now - navState.lostSince > C.FOLLOW_WAIT then
    reply(navState.name, ("Stopped navigating to %s (%s)."):format(navState.display, why))
    navState = nil
    return
  end
  drawCard({ { "-> " .. navState.display, C.CARD_TITLE }, { why, C.CARD_WARN },
    { ("waiting %d s"):format(math.max(0, math.ceil(C.FOLLOW_WAIT - (now - navState.lostSince)))), C.CARD_TEXT } })
end

-- !nav player: route over the graph to the node nearest the target, then a
-- straight leg; compass if no reachable node is near them.
local function drawFollow(w)
  local t = seenPlayer(navState.target)
  if not t then return followLost("went offline") end
  local myDim = dimOf(navState.user)
  if t.dim and myDim and t.dim ~= myDim then return followLost("is in " .. dimName(t.dim)) end
  if navState.lostSince then
    navState.lostSince = nil
    reply(navState.name, navState.display .. " is back.")
  end
  local straight = nav.dist(w.x, w.y, w.z, t.x, t.y, t.z)
  if straight <= C.ARRIVE_DIST then
    reply(navState.name, "Arrived at " .. navState.display .. ".")
    navState = nil
    return
  end
  local plan = nav.planToPoint(graph, w.x, w.y, w.z, t.x, t.y, t.z, {
    window = C.START_WINDOW, maxCand = C.START_MAX_CAND, edgeWidth = C.START_EDGE_WIDTH,
    hysteresis = C.START_HYSTERESIS, prevStart = navState.start, skipWidth = C.SKIP_WIDTH,
    targetRange = C.FOLLOW_NODE_RANGE, dim = myDim, targetDim = t.dim })
  if not plan then
    navState.start = nil
    drawTag(w, t, math.floor(straight + 0.5))
    drawCard(compassLines(w, navState.display, t.x, t.y, t.z))
    return
  end
  navState.start = plan.start
  drawRouteLines(plan.pts, plan.legFrom)
  local metres = math.floor(plan.remaining + 0.5)
  drawTag(w, t, metres)
  local tx, _, tz = nav.pointAlong(plan.pts, C.LOOKAHEAD)
  local lines = { { "-> " .. navState.display, C.CARD_TITLE }, { metres .. " m", C.CARD_TEXT }, cueLine(w, tx, tz) }
  if plan.nearestDist > C.FAR_WARN and plan.legFrom > 0 then
    lines[#lines + 1] = { ("Far from the graph (%d blocks)"):format(math.floor(plan.nearestDist + 0.5)), C.CARD_WARN }
  end
  drawCard(lines)
end

local function drawNav(wearers)
  local w = wearers[navState.user]
  if not w then return end -- navigator offline: keep the state, draw nothing
  if navState.kind == "player" then return drawFollow(w) end
  local g = graph.nodes[navState.goal]
  if not g or not nav.hasName(graph, navState.goal, navState.destName) then -- removed (or undone)
    reply(navState.name, "Destination " .. navState.display .. " no longer exists.")
    navState = nil
    return
  end
  local dim = dimOf(navState.user)
  local otherDim = g.dim and dim and g.dim ~= dim
  if not otherDim and nav.dist(w.x, w.y, w.z, g.x, g.y, g.z) <= C.ARRIVE_DIST then
    reply(navState.name, "Arrived at " .. navState.display .. ".")
    navState = nil
    return
  end
  local route = (not otherDim) and computeRoute(w, navState.goal, navState.start, dim)
  local mode = route and "route" or "compass"
  if navState.mode ~= mode then -- the HUD says when this changes (chat would be too slow / spammy)
    addToast(navState.name, route and ("Route to " .. navState.display .. " found.") or
      ("No graph route to " .. navState.display .. " from here: showing the direction."))
    navState.mode = mode
  end
  if not route then -- compass: no lines, straight-line distance and direction
    navState.start = nil
    local site = siteName(navState.goal)
    local extra = site and { { "Site: " .. site, C.CARD_TEXT } } or {}
    if otherDim then
      extra[#extra + 1] = { "Different dimension: " .. dimName(g.dim), C.CARD_WARN }
      local lines = { { "-> " .. navState.display, C.CARD_TITLE } }
      for _, l in ipairs(extra) do lines[#lines + 1] = l end
      drawCard(lines)
      return
    end
    local metres = math.floor(nav.dist(w.x, w.y, w.z, g.x, g.y, g.z) + 0.5)
    if metres <= C.DRAW_RANGE then
      ar.drawText3D("nav.dest.label", C.MARKER_TEXT_COLOR, g.x, g.y + C.MARKER_TEXT_UP, g.z, 0, 0, 1,
        navState.display .. " - " .. metres .. "m", true)
      ar.setBillboard("nav.dest.label", true)
      mark("nav.dest.label")
      line3("nav.dest.pole", markerColor(), g.x, g.y + C.ROUTE_LIFT, g.z, g.x, g.y + C.MARKER_POLE, g.z)
    end
    drawCard(compassLines(w, navState.display, g.x, g.y, g.z, extra))
    return
  end
  navState.start = route.start -- remembered for hysteresis next tick

  drawRouteLines(route.pts) -- world-anchored, faded
  local lift = C.ROUTE_LIFT

  local metres = math.floor(route.remaining + 0.5)
  -- destination marker, only when the renderer can show it
  if nav.dist(w.x, w.y, w.z, g.x, g.y, g.z) <= C.DRAW_RANGE then
    ar.drawText3D("nav.dest.label", C.MARKER_TEXT_COLOR, g.x, g.y + C.MARKER_TEXT_UP, g.z, 0, 0, 1,
      navState.display .. " - " .. metres .. "m", true)
    ar.setBillboard("nav.dest.label", true)
    mark("nav.dest.label")
    line3("nav.dest.pole", markerColor(), g.x, g.y + lift, g.z, g.x, g.y + C.MARKER_POLE, g.z)
  end

  -- HUD card
  local tx, _, tz = nav.pointAlong(route.pts, C.LOOKAHEAD)
  local cue = nav.dirCue(w.yaw or 0, w.x, w.z, tx, tz)
  local lines = {
    { "-> " .. navState.display, C.CARD_TITLE },
    { metres .. " m", C.CARD_TEXT },
    { cue .. "  " .. CUE_WORDS[cue], C.CARD_CUE },
  }
  if route.startDist > C.FAR_WARN then
    lines[#lines + 1] = { ("Far from the graph (%d blocks)"):format(math.floor(route.startDist + 0.5)), C.CARD_WARN }
  end
  drawCard(lines)
end

local function clearEdit()
  for id in pairs(editDrawn) do safeDelete(id) end
  editDrawn = {}
  editBuilt = nil
end

-- True if every element the edit view drew is still in the controller's buffer.
-- (One cheap call; protects against the buffer being emptied behind our back,
-- since the edit view, unlike the route, is not redrawn every tick.)
local function editStillThere()
  local ok, all = pcall(ar.getAllElements)
  if not ok or type(all) ~= "table" then return true end -- can't tell: assume fine
  for id in pairs(editDrawn) do
    if all[id] == nil then return false end
  end
  return true
end

-- Edit view: boxes, ids and edges near the viewer (the navigator if they are
-- wearing goggles, else whoever turned edit on). Rebuilt only when the graph
-- changes, the viewer has moved, or elements went missing.
local function drawEdit(wearers)
  local w = (navState and wearers[navState.user]) or (editUser and wearers[editUser])
  if not w then clearEdit(); return end
  if editBuilt and editBuilt.version == graph.version and
    nav.dist(w.x, w.y, w.z, editBuilt.x, editBuilt.y, editBuilt.z) < C.EDIT_REBUILD_MOVE then
    if editStillThere() then return end
    print("edit: elements missing from the AR buffer, rebuilding")
  end
  clearEdit()

  local near = {}
  for id, n in pairs(graph.nodes) do
    local d = nav.dist(w.x, w.y, w.z, n.x, n.y, n.z)
    if d <= C.EDIT_RANGE then near[#near + 1] = { id = id, d = d } end
  end
  table.sort(near, function(a, b) return a.d < b.d end)

  local count, edgesDone = 0, {}
  local h = C.EDIT_BOX / 2
  local boxEdges = { {0,1},{2,3},{4,5},{6,7}, {0,2},{1,3},{4,6},{5,7}, {0,4},{1,5},{2,6},{3,7} }
  local lift = C.ROUTE_LIFT
  for _, item in ipairs(near) do
    local id, n = item.id, graph.nodes[item.id]
    local nb = nav.neighbours(graph, id)
    if count + 13 + #nb > C.EDIT_MAX then break end
    local color = (#n.names > 0) and C.EDIT_DEST_COLOR or C.EDIT_NODE_COLOR
    -- wireframe box, bottom at the same lift as the lines (above snow/carpet)
    local c = {}
    for i = 0, 7 do
      c[i] = { n.x - h + (i % 2) * C.EDIT_BOX,
               n.y + lift + (math.floor(i / 2) % 2) * C.EDIT_BOX,
               n.z - h + math.floor(i / 4) * C.EDIT_BOX }
    end
    for i, e in ipairs(boxEdges) do
      local a, b = c[e[1]], c[e[2]]
      local eid = "nav.edit.box." .. id .. "." .. i
      ar.drawLine3D(eid, color, a[1], a[2], a[3], b[1], b[2], b[3])
      editDrawn[eid] = true
    end
    local label = "#" .. id
    if #n.names > 0 then label = label .. " " .. table.concat(n.names, ", ") end
    local tid = "nav.edit.txt." .. id
    ar.drawText3D(tid, C.EDIT_TEXT_COLOR, n.x, n.y + lift + C.EDIT_BOX + 0.5, n.z, 0, 0, 1, label, true)
    ar.setBillboard(tid, true)
    editDrawn[tid] = true
    count = count + 13
    for _, other in ipairs(nb) do
      local a, b = math.min(id, other), math.max(id, other)
      local ekey = a .. "." .. b
      if not edgesDone[ekey] then
        edgesDone[ekey] = true
        local na, nb2 = graph.nodes[a], graph.nodes[b]
        local eid = "nav.edit.edge." .. ekey
        ar.drawLine3D(eid, C.EDIT_EDGE_COLOR, na.x, na.y + lift, na.z, nb2.x, nb2.y + lift, nb2.z)
        editDrawn[eid] = true
        count = count + 1
      end
    end
  end
  editBuilt = { version = graph.version, x = w.x, y = w.y, z = w.z } -- only after a complete build
  local drawnCount = 0
  for _ in pairs(editDrawn) do drawnCount = drawnCount + 1 end
  print(("edit: %d nodes in range, %d elements drawn, viewer at %.1f,%.1f,%.1f"):format(
    #near, drawnCount, w.x, w.y, w.z))
end

-- Drop recording nodes for every recording player who is wearing goggles.
local function recordTick(wearers)
  for u, p in pairs(players) do
    local w = wearers[u]
    if p.recording and not radar.isTrusted(radarDb, u) then
      p.recording = false -- untrusted while recording: the trail so far stays
      reply(p.name or u, "Recording stopped: you are no longer trusted.")
    elseif p.recording and w then
      local last = validLast(u)
      local sx, sy, sz = nav.snap(w.x, w.y, w.z)
      local n = last and graph.nodes[last]
      if not n or nav.dist(sx, sy, sz, n.x, n.y, n.z) >= C.RECORD_STEP then
        p.last = nav.placeNode(graph, w.x, w.y, w.z, last, C.MERGE_RADIUS, dimOf(u))
      end
    end
  end
end

---------------------------------------------------------------------------
-- Radar: viewer, alerts, panel, ESP
---------------------------------------------------------------------------
-- The frame is shared, so the radar is drawn for one "viewer": whoever last
-- used !radar / !esp if they wear goggles, else the first wearer (by name).
local function radarViewer(wearers)
  local w = radarUser and wearers[radarUser]
  if not w then
    local keys = {}
    for k in pairs(wearers) do keys[#keys + 1] = k end
    table.sort(keys)
    w = keys[1] and wearers[keys[1]]
  end
  if not w then return nil end
  local p = radarCache.byName[w.name:lower()]
  return { name = w.name, x = w.x, y = w.y, z = w.z, yaw = w.yaw or 0, dim = p and p.dim }
end


-- New detector snapshot (or a demo running) -> intruder alerts (to the viewer:
-- HUD + best-effort chat).
local function radarAlerts(wearers)
  if not demo and (radarCache.version == alertVersion or not radarCache.time) then return end
  alertVersion = radarCache.version
  if #radarDb.zones == 0 then return end
  local seen = radarPlayers()
  local events = radar.alertUpdate(alertState, radarDb, seen, os.clock(), C.ZONE_HYST, C.ALERT_COOLDOWN)
  local v = radarViewer(wearers)
  -- visit log (everyone but the viewer)
  local save = false
  for _, ev in ipairs(visits.update(visitState, radarDb.zones, seen, C.ZONE_HYST, v and v.name:lower())) do
    local trusted = ev.p and radar.trustedP(radarDb, ev.p) or radar.isTrusted(radarDb, ev.name)
    local e = visits.add(visitLog, ev, math.floor(os.epoch("utc") / 1000), trusted)
    print("VISIT: " .. visits.format(e))
    if not e.demo then save = true end
  end
  if save then saveVisits() end
  for _, e in ipairs(events) do
    local text
    if e.kind == "enter" then text = ("Intruder: %s entered %s"):format(e.name, e.zone)
    else text = "Already inside: " .. table.concat(e.names, ", ") end
    print("RADAR: " .. text)
    if v then reply(v.name, text, nil, true) else addToast("NavHUD", text) end
    alerts.intruder(e)
  end
end

-- Intruders also go to the hub's History (info: never in the panel). Demo
-- players are left out.
function alerts.intruder(e)
  local demoName = {}
  for _, n in ipairs(radar.DEMO_NAMES) do demoName[n:lower()] = true end
  if e.kind == "enter" then
    if not demoName[e.name:lower()] then alerts.n.info("Intruder: " .. e.name, "entered " .. e.zone) end
    return
  end
  local real = {}
  for _, n in ipairs(e.names) do if not demoName[n:lower()] then real[#real + 1] = n end end
  if #real > 0 then alerts.n.info("Players already inside", table.concat(real, ", ")) end
end

local function drawRadar(wearers)
  radarBusy = false
  if not (radarOn and (detector or demo) and #radarDb.zones > 0) then return end
  local v = radarViewer(wearers)
  if not v then return end
  local seen = radarPlayers()
  local pn = radar.panel(radarDb, v, seen, C.RADAR_LINES)
  local lines = { { (demo and "[DEMO] " or "") .. pn.header, C.RADAR_HEADER } }
  for _, l in ipairs(pn.lines) do
    lines[#lines + 1] = { l.text, panelColor(not l.untrusted) }
  end
  radarBusy = pn.count > 0 or demo ~= nil -- a demo player walks: keep redrawing

  if espOn then
    radarBusy = true
    local targets, why = radar.espTargets(radarDb, v, seen, C.ESP_NEAR_EDGE, C.ESP_RANGE, C.ESP_MAX)
    if not targets then
      lines[#lines + 1] = { "ESP: " .. (why or "off"), C.RADAR_NOTE }
    else
      for i, t in ipairs(targets) do
        local p = t.p
        local color = espColor(t.trusted)
        local dx, dy, dz = p.x - v.x, p.y - v.y, p.z - v.z
        local len = math.max(0.001, math.sqrt(dx * dx + dy * dy + dz * dz))
        local s = math.min(C.ESP_START, len) / len
        line3("nav.esp.line." .. i, color,
          v.x + dx * s, v.y + C.ESP_BODY + dy * s, v.z + dz * s,
          p.x, p.y + C.ESP_BODY, p.z)
        local tid = "nav.esp.txt." .. i
        ar.drawText3D(tid, color, p.x, p.y + C.ESP_LABEL_UP, p.z, 0, 0, 1,
          ("%s %dm"):format(p.name, math.floor(t.d + 0.5)), true)
        ar.setBillboard(tid, true)
        mark(tid)
      end
    end
  end

  -- panel (top-left under the status line by default). Box: background 2 px
  -- in from the left, text 4 px in; 2 px below.
  local width = 80
  for _, l in ipairs(lines) do width = math.max(width, #l[1] * 6 + 8) end
  local p = newPanel("radar", width + 6, #lines * 10 + 5)
  pRect(p, "hud.radar.bg", C.RADAR_BG, 2, 0, 4 + width, 3 + #lines * 10, 0)
  for i, l in ipairs(lines) do
    pText(p, "hud.radar.l" .. i, l[2], 4, 2 + (i - 1) * 10, l[1], false, 1)
  end
end

local function tick()
  if expireToasts() then dirty = true end
  if radarCache.version ~= drawnRadarVersion then
    drawnRadarVersion = radarCache.version
    dirty = true
  end
  local aok, aerr = pcall(radarAlerts, getWearers())
  if not aok then print("Radar alert error: " .. tostring(aerr)) end
  local recording = anyRecording()
  if not (navState or recording or editMode or radarBusy or dirty) then return end -- idle: do nothing
  local wearers = getWearers()
  if recording then recordTick(wearers) end
  frame = {}
  panels = {}
  drawStatus()
  if navState then drawNav(wearers) end
  alerts.draw()
  if editMode then drawEdit(wearers) elseif editBuilt or next(editDrawn) then clearEdit() end
  drawRadar(wearers)
  drawToasts() -- last: replies made while drawing this frame (e.g. "Arrived") show at once
  emitPanels()
  -- remove anything drawn last frame that wasn't drawn this frame
  for id in pairs(drawn) do
    if not frame[id] then safeDelete(id) end
  end
  drawn = frame
  ar.update()
  dirty = false
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------
local function cleanup()
  pcall(ar.clear)
  pcall(ar.update)
end

-- Sleep that ignores "terminate" (the main loop handles Ctrl+T); a plain
-- sleep() would throw "Terminated" and take the whole program down with an error.
local function rawSleep(t)
  local id = os.startTimer(t)
  repeat local _, p = os.pullEventRaw("timer") until p == id
end

-- Coroutine: sends queued chat replies (blocking main-thread calls live here).
local function chatLoop()
  while true do
    if chatBox and (outbox[1] or helpQueue[1]) then
      local ok, err = pcall(flushOutbox)
      if not ok then print("Chat loop error: " .. tostring(err)) end
      rawSleep(C.CHAT_TRY_SECS)
    else
      os.pullEventRaw("navhud_chat") -- reply() queues this
    end
  end
end

-- One detector poll: all online players. Builds a new cache and swaps it in.
local function pollDetector()
  local online = detector.getOnlinePlayers()
  local raw = { online = online, pos = {} }
  local list, byName, sig = {}, {}, {}
  for _, entry in ipairs(type(online) == "table" and online or {}) do
    local name = type(entry) == "table" and (entry.name or entry.username) or entry
    if type(name) == "string" then
      local ok, t = pcall(detector.getPlayerPos, name)
      raw.pos[name] = ok and t or ("error: " .. tostring(t))
      local p = ok and radar.normalize(name, t) or nil
      if p then
        list[#list + 1] = p
        byName[name:lower()] = p
        sig[#sig + 1] = ("%s:%d:%d:%d:%s"):format(name, math.floor(p.x), math.floor(p.y), math.floor(p.z), tostring(p.dim))
      end
    end
  end
  table.sort(sig)
  sig = table.concat(sig, "|")
  local changed = sig ~= radarCache.sig or not radarCache.time
  radarCache = { players = list, byName = byName, raw = raw, sig = sig, time = os.clock(),
    version = changed and radarCache.version + 1 or radarCache.version }
end

-- Coroutine: polls the player detector about once per RADAR_POLL seconds.
local function detectorLoop()
  while true do
    if not detector then
      detector, detectorName = findDetector()
      if detector then print("Player detector found: " .. detectorName); dirty = true end
    end
    if detector then
      local ok, err = pcall(pollDetector)
      if not ok then
        print("Radar: detector poll failed (" .. tostring(err) .. "); looking for it again")
        detector = nil
      end
    end
    rawSleep(C.RADAR_POLL)
  end
end

-- Coroutine: commands and rendering. Never calls a main-thread peripheral
-- method, but stays robust anyway: any "timer" event can trigger a tick (at
-- most once per TICK), a fresh timer is armed whenever ours is used, and a
-- watchdog ticks if any event arrives after more than 4*TICK without one.
local function mainLoop()
  local lastTickAt = os.clock() - C.TICK -- first tick is due immediately
  local timerId
  local function arm() -- next timer fires when the next tick is due
    timerId = os.startTimer(math.max(0, C.TICK - (os.clock() - lastTickAt)))
  end
  local function runTick()
    lastTickAt = os.clock()
    local ok, err = pcall(tick)
    if not ok then
      print("Render error: " .. tostring(err))
      dirty = true
      -- tell the navigator, else whoever turned edit on, else the last person to
      -- type a command; at most every 10 s so a persistent error doesn't spam chat
      local to = (navState and navState.name) or (editMode and editUserName) or lastCommandUser
      if to and lastTickAt - lastTickErr > 10 then
        lastTickErr = lastTickAt
        reply(to, "NavHUD error: " .. shortErr(err))
      end
    end
  end

  arm()
  while true do
    local ev = { os.pullEventRaw() }
    if ev[1] == "terminate" then return end
    if ev[1] == "chat" then
      handleChat(ev[2], ev[3])
    elseif ev[1] == "peripheral" and not chatBox then
      chatBox, chatBoxName = findChatBox()
      if chatBox then print("Chat box attached: " .. chatBoxName) end
    end
    alerts.poll(ev)
    if graph.version ~= savedVersion or (saveFailedAt and os.clock() - saveFailedAt > C.SAVE_RETRY_SECS) then
      local ok, err = pcall(saveGraph)
      if not ok then print("Save failed: " .. tostring(err)) end
    end

    local now = os.clock()
    local ticked = false
    if ev[1] == "timer" and now - lastTickAt >= C.TICK - 0.01 then
      runTick()
      ticked = true
    elseif now - lastTickAt > 4 * C.TICK then
      print(("(no tick for %.1f s, recovered)"):format(now - lastTickAt))
      runTick()
      ticked = true
    end
    if ticked or (ev[1] == "timer" and ev[2] == timerId) then arm() end
  end
end

-- Hub events and the 1 s hub tick, from the main loop (every event). The
-- AR frame is redrawn only when the goggle lines change.
function alerts.poll(ev)
  if not alerts.app then return end
  local n = ev[1]
  if n == "modem_message" or n == "monitor_touch" or n == "monitor_resize" or n == "peripheral"
    or n == "peripheral_detach" then
    alerts.call("handle", ev)
  end
  local t = os.epoch("utc")
  if not alerts.tickAt or t - alerts.tickAt >= 1000 or t < alerts.tickAt then
    alerts.tickAt = t
    alerts.call("tick")
  end
  local ok, changed = pcall(alerts.app.takeChanged)
  if ok and changed then dirty = true end
end

-- First thing in main (before the loads below, which post alerts): the hub
-- loads hub_state, then takes NavHUD's own alerts. Any failure: alerts off.
function alerts.start()
  local ok, mod = pcall(require, "hubapp")
  local started, err = false, mod
  if ok then started, err = pcall(mod.start, { dir = progDir, log = print }) end
  if started then
    alerts.app, alerts.off, alerts.n = mod, nil, require("notify")
  else
    alerts.off = (shortErr(err):match("^[^\n]*"):gsub(":%s*$", "")) -- first line ("module 'x' not found")
    print("Alerts off: " .. alerts.off)
  end
end

local function main()
  alerts.start()
  local loadMsg, status
  graph, loadMsg, status = store.loadWithBackups(DB, nav.deserialize, nav.new, C.BACKUPS)
  if status == "missing" then loadMsg = loadMsg .. ", starting empty" end
  savedVersion = graph.version
  if status == "loaded" then store.rotateBackups(DB, C.BACKUPS) end
  if status == "bad" or status == "restored" then alerts.n.warn("Unreadable file: " .. C.DB_NAME, loadMsg) end
  local radarMsg
  radarDb, radarMsg, status = store.load(RADAR_DB, radar.deserialize, radar.new)
  if status == "bad" then alerts.n.warn("Unreadable file: " .. C.RADAR_DB_NAME, radarMsg) end
  local hudMsg, visitMsg
  hud, hudMsg, status = loadHud()
  if status == "bad" then alerts.n.warn("Unreadable file: " .. C.HUD_CFG_NAME, hudMsg) end
  visitLog, visitMsg, status = store.load(VISITS_DB, visits.deserialize, function() return {} end)
  if status == "bad" then alerts.n.warn("Unreadable file: " .. C.VISITS_DB_NAME, visitMsg) end
  pcall(ar.setLabel, "NavHUD")
  ar.clear()
  ar.update()

  local n, e, d = nav.count(graph)
  print("NavHUD started. " .. loadMsg)
  print(("Graph: %d nodes, %d links, %d destinations"):format(n, e, d))
  print("Chat box: " .. (chatBox and ("yes (" .. chatBoxName .. ")") or "NO - commands won't work"))
  print(("Radar: %s, %d zone(s), %d trusted; player detector: %s"):format(radarMsg, #radarDb.zones,
    radar.trustedCount(radarDb), detector and ("yes (" .. detectorName .. ")") or "no"))
  local wc = 0
  for _ in pairs(getWearers()) do wc = wc + 1 end
  print("HUD: " .. hudMsg .. "; visit log: " .. visitMsg)
  print("Wearers now: " .. wc .. ". Ctrl+T to stop.")
  parallel.waitForAny(mainLoop, chatLoop, detectorLoop) -- ends when mainLoop sees Ctrl+T
end

local ok, err = pcall(main)
cleanup()
if ok then
  alerts.call("stop") -- saves hub_state
  print("NavHUD stopped.") -- normal exit (Ctrl+T): startup.lua does not restart
else
  alerts.n.crit("NavHUD crashed", shortErr(err))
  alerts.call("stop")
  -- exit with an error so startup.lua knows to restart us
  error("NavHUD crashed: " .. tostring(err), 0)
end
