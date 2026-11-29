-- Mock CC environment for running navhud.lua headless. Loaded after run_lua.py's base shim.
-- The global SCENARIO (a function) is run as a coroutine that feeds events.
local ROOT = package.path:match("^(.-)/%?%.lua")

local function real(p) return ROOT .. "/" .. p:gsub("^/+", "") end
fs = {}
function fs.combine(a, b)
  local s = (a or "") .. "/" .. (b or "")
  s = s:gsub("/+", "/"):gsub("^/", ""):gsub("/$", "")
  return s
end
function fs.getDir(p) return (p:match("^(.*)/[^/]*$") or "") end
function fs.getName(p) return (p:match("([^/]*)$")) end
function fs.isDir(p) return p == "" end
function fs.exists(p) local f = io.open(real(p), "rb"); if f then f:close() return true end return false end
function fs.delete(p) os.remove(real(p)) end
function fs.move(a, b)
  if fs.exists(b) then error("/" .. b .. ": File exists") end
  assert(os.rename(real(a), real(b)))
end
function fs.copy(a, b)
  if fs.exists(b) then error("/" .. b .. ": File exists") end
  local i = assert(io.open(real(a), "rb")); local d = i:read("*a"); i:close()
  local o = assert(io.open(real(b), "wb")); o:write(d); o:close()
end
function fs.open(p, mode)
  local f = io.open(real(p), mode == "w" and "wb" or "rb")
  if not f then return nil end
  return {
    write = function(s) if mode == "w" and MOCK.diskFull then error("Out of space") end f:write(s) end,
    writeLine = function(s) f:write(s .. "\n") end,
    readAll = function() return f:read("*a") end,
    close = function() f:close() end,
  }
end
shell = { getRunningProgram = function() return "navhud.lua" end }
textutils.serialise, textutils.unserialise = textutils.serialize, textutils.unserialize
colors = { white = 1, orange = 2, magenta = 4, lightBlue = 8, yellow = 16, lime = 32, pink = 64, gray = 128,
  lightGray = 256, cyan = 512, purple = 1024, blue = 2048, brown = 4096, green = 8192, red = 16384, black = 32768 }
colours = colors
redstone = { getSides = function() return { "bottom", "top", "back", "front", "right", "left" } end }
function os.getComputerID() return 7 end
printError = print

---------------------------------------------------------------------------
-- strict mock AR controller
---------------------------------------------------------------------------
MOCK = { elements = {}, updates = 0, wearers = {}, chat = {}, chatCalls = 0, errors = {} }
local E = MOCK.elements
local function num(v, what) if type(v) ~= "number" then error("bad argument " .. what .. " (number expected, got " .. type(v) .. ")", 3) end end
local function str(v, what) if type(v) ~= "string" then error("bad argument " .. what .. " (string expected)", 3) end end
local function color(c)
  num(c, "color")
  if c < 0 or c > 0xFFFFFFFF or c ~= math.floor(c) then error("bad color " .. tostring(c), 3) end
  if c < 0x01000000 then error("color without alpha: " .. string.format("%X", c), 3) end
end
local function int(v, what)
  num(v, what)
  if v ~= math.floor(v) then error("bad argument " .. what .. " (number has no integer representation: " .. v .. ")", 3) end
end
local function put(id, t, fields)
  str(id, "id"); fields.type = t; fields.layer = 0; E[id] = fields
  local n = 0
  for _ in pairs(E) do n = n + 1 end
  if n > 1000 and not MOCK.bigNoted then MOCK.bigNoted = true; print("MOCK NOTE: buffer > 1000 elements") end
end
local ar = {}
function ar.drawLine3D(id, c, ax, ay, az, bx, by, bz)
  if MOCK.failDraw then error("boom") end
  color(c); for _, v in ipairs({ ax, ay, az, bx, by, bz }) do num(v, "coord") end
  put(id, "line3d", { color = c, a = { ax, ay, az }, b = { bx, by, bz } })
end
function ar.drawText3D(id, c, x, y, z, xr, yr, size, text, centered)
  color(c); num(x, "x"); num(y, "y"); num(z, "z"); num(xr, "xRot"); num(yr, "yRot"); num(size, "size"); str(text, "text")
  if type(centered) ~= "boolean" then error("centered must be boolean", 2) end
  put(id, "text3d", { color = c, pos = { x, y, z }, text = text })
end
function ar.drawText2D(id, c, x, y, text, centered)
  color(c); int(x, "x"); int(y, "y"); str(text, "text")
  if type(centered) ~= "boolean" then error("centered must be boolean", 2) end
  put(id, "text2d", { color = c, pos = { x, y }, text = text })
end
function ar.drawRect2D(id, c, x1, y1, x2, y2)
  color(c); int(x1, "x1"); int(y1, "y1"); int(x2, "x2"); int(y2, "y2")
  put(id, "rect2d", { color = c, pos = { x1, y1, x2, y2 } })
end
local function need(id) if not E[id] then error("No element with id '" .. tostring(id) .. "'", 3) end return E[id] end
function ar.setAnchor(id, x, y)
  local e = need(id); num(x, "x"); num(y, "y")
  if not e.type:find("2d") then error("Element '" .. id .. "' is not 2D", 2) end
  e.anchor = { x, y }
end
function ar.setBillboard(id, b)
  local e = need(id)
  if e.type ~= "text3d" and e.type ~= "item3d" then error(id .. " can't be a billboard", 2) end
  e.billboard = b
end
function ar.setLayer(id, l) need(id).layer = l end
function ar.setText(id, t) need(id).text = t end
function ar.delete(id)
  if MOCK.strictDelete and not E[id] then error("No element with id '" .. tostring(id) .. "'", 2) end
  E[id] = nil
end
function ar.clear() if MOCK.crashOnClear then MOCK.crashOnClear = false; error("simulated crash") end for k in pairs(E) do E[k] = nil end MOCK.cleared = (MOCK.cleared or 0) + 1 end
function ar.update()
  MOCK.updates = MOCK.updates + 1
  local now = os.clock()
  if MOCK.lastUpdateAt and MOCK.trackGaps then
    MOCK.maxUpdateGap = math.max(MOCK.maxUpdateGap or 0, now - MOCK.lastUpdateAt)
  end
  MOCK.lastUpdateAt = now
end
function ar.setLabel(l) MOCK.label = l end
function ar.getAllElements() local t = {} for k, v in pairs(E) do t[k] = v.type end return t end
function ar.getWearers()
  local list = {}
  for _, w in pairs(MOCK.wearers) do list[#list + 1] = w end
  return list
end

local chat = {}
function chat.sendMessageToPlayer(msg, user, prefix)
  str(msg, "msg"); str(user, "user")
  MOCK.chatCalls = MOCK.chatCalls + 1
  if MOCK.mainThread then MOCK.blockOneGameTick() end -- like a mainThread=true peripheral method
  if MOCK.chatInterval then -- real-ish: one message per chatInterval seconds
    if MOCK.lastSent and os.clock() - MOCK.lastSent < MOCK.chatInterval then
      return nil, MOCK.refuseText or "There is a cooldown"
    end
    MOCK.lastSent = os.clock()
  else
    if MOCK.chatCooldown then return nil, MOCK.refuseText or "There is a cooldown" end
    MOCK.chatCooldown = true -- one message per tick
  end
  MOCK.chat[#MOCK.chat + 1] = { user = user, msg = msg, t = os.clock() }
  return true
end

peripheral = {}
function peripheral.find(t)
  if t == "ar_controller" then return ar end
  if t == "chat_box" and not MOCK.hideChatType and not MOCK.noChat then return chat end
  return nil
end
function peripheral.getName(p) return p == ar and "right" or "left" end
function peripheral.getNames() return { "right", "left" } end
function peripheral.getType(n) return n == "right" and "ar_controller" or (MOCK.noChat and "modem" or "chatBox") end
function peripheral.wrap(n) return n == "right" and ar or chat end

---------------------------------------------------------------------------
-- events
---------------------------------------------------------------------------
-- Fake scheduler. Timers fire at real (fake-clock) times; the scenario
-- advances time with wait()/tick() and injects chat events with say().
local timerId = 0
local simClock = 0
local timers = {}                -- [id] = fire time
function os.clock() return simClock end
function os.epoch() return math.floor(simClock * 1000) end
function os.startTimer(d) timerId = timerId + 1; timers[timerId] = simClock + (d or 0); return timerId end
function MOCK.dropAllTimers() for id in pairs(timers) do timers[id] = nil end end
function MOCK.pendingTimers() local n = 0 for _ in pairs(timers) do n = n + 1 end return n end
-- A main-thread peripheral call waits for the next server tick (0.05 s).
-- Any timer that fires while the computer is waiting is LOST (as in real CC).
function MOCK.blockOneGameTick()
  local t0 = simClock
  simClock = simClock + (MOCK.blockSecs or 0.05)
  for id, at in pairs(timers) do
    if at > t0 - 1e-9 and at <= simClock + 1e-9 then
      timers[id] = nil
      MOCK.droppedTimers = (MOCK.droppedTimers or 0) + 1
    end
  end
end
local waitUntil = nil
local scen = coroutine.create(function() SCENARIO(); return "terminate" end)
function os.pullEventRaw()
  while true do
    if waitUntil then
      local bestId, bestAt = nil, math.huge
      for id, at in pairs(timers) do
        if at < bestAt or (at == bestAt and id < bestId) then bestId, bestAt = id, at end
      end
      if bestId and bestAt <= waitUntil + 1e-9 then
        timers[bestId] = nil
        if bestAt > simClock then simClock = bestAt end
        MOCK.chatCooldown = false
        return "timer", bestId
      end
      if waitUntil > simClock then simClock = waitUntil end
      waitUntil = nil
    end
    local ok, ev = coroutine.resume(scen)
    if not ok then print("SCENARIO ERROR: " .. tostring(ev)); return "terminate" end
    if ev == nil or ev == "terminate" then return "terminate" end
    if ev[1] == "wait" then waitUntil = simClock + ev[2]
    else return unpack(ev) end
  end
end

-- scenario helpers
function wait(s) coroutine.yield({ "wait", s }) end
function tick(n) for _ = 1, (n or 1) do wait(0.25) end end
function say(user, msg) coroutine.yield({ "chat", user, msg, "uuid", false }) end
function wear(name, x, y, z, yaw)
  MOCK.wearers[name] = { name = name, x = x, y = y, z = z, eyeY = y + 1.62, yaw = yaw or 0, pitch = 0,
    lookX = -math.sin(math.rad(yaw or 0)), lookY = 0, lookZ = math.cos(math.rad(yaw or 0)) }
end
function unwear(name) MOCK.wearers[name] = nil end
PASS, FAIL = 0, 0
function check(name, cond, detail)
  if cond then PASS = PASS + 1; print("  PASS " .. name)
  else FAIL = FAIL + 1; print("  FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end
function count(prefix)
  local n = 0
  for id in pairs(E) do if id:sub(1, #prefix) == prefix then n = n + 1 end end
  return n
end
function lastChat(user)
  for i = #MOCK.chat, 1, -1 do if MOCK.chat[i].user == user then return MOCK.chat[i].msg end end
  return ""
end
function chatHas(user, pat, since)
  for i = (since or 0) + 1, #MOCK.chat do
    local m = MOCK.chat[i]
    if m.user == user and m.msg:find(pat) then return true end
  end
  return false
end
function el(id) return E[id] end
-- text of the newest HUD toast (bottom line), or nil
function newestToast()
  local n = 0
  while E["hud.msg." .. (n + 1)] do n = n + 1 end
  return n > 0 and E["hud.msg." .. n].text or nil
end
