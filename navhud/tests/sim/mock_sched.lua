-- Faithful CC event model, loaded after mockcc.lua (overrides its chat box,
-- peripherals and scheduler). Run with LUA_ENGINE=luajit (yield across pcall,
-- like Cobalt).
--  * The program runs as a coroutine; os.pullEventRaw = coroutine.yield(filter).
--  * One event queue. An event whose name doesn't match the top coroutine's
--    filter is DROPPED (except "terminate"), as in CC.
--  * parallel = CC's algorithm (each sub-coroutine gets events matching its filter).
--  * Main-thread peripheral methods yield "task_complete" until their task is
--    done; events reaching that coroutine meanwhile are lost to it.
local E = MOCK.elements
local function str(v, what) if type(v) ~= "string" then error("bad argument " .. what .. " (string expected)", 3) end end
local ar = peripheral.find("ar_controller")

local simClock = 0
local timerId, taskId = 0, 0
local queue, seq = {}, 0
function os.clock() return simClock end
function os.epoch() return math.floor(simClock * 1000) end
function os.queueEventAt(at, ...)
  seq = seq + 1
  queue[#queue + 1] = { at = at, seq = seq, ev = { n = select("#", ...), ... } }
end
function os.queueEvent(...) os.queueEventAt(simClock, ...) end
function os.startTimer(d)
  timerId = timerId + 1
  os.queueEventAt(simClock + math.max(0, d or 0), "timer", timerId)
  return timerId
end
function os.cancelTimer(id)
  for i = #queue, 1, -1 do if queue[i].ev[1] == "timer" and queue[i].ev[2] == id then table.remove(queue, i) end end
end
function os.pullEventRaw(f) return coroutine.yield(f) end
local function pack(...) return { n = select("#", ...), ... } end
function os.pullEvent(f)
  local e = pack(os.pullEventRaw(f))
  if e[1] == "terminate" then error("Terminated", 0) end
  return unpack(e, 1, e.n)
end
function sleep(t)
  local id = os.startTimer(t or 0)
  repeat local _, p = os.pullEvent("timer") until p == id
end
os.sleep = sleep
function MOCK.dropAllTimers()
  for i = #queue, 1, -1 do if queue[i].ev[1] == "timer" then table.remove(queue, i) end end
end
function MOCK.pendingTimers()
  local n = 0
  for _, q in ipairs(queue) do if q.ev[1] == "timer" then n = n + 1 end end
  return n
end

function MOCK.mainThreadCall(delay)
  taskId = taskId + 1
  local id = taskId
  MOCK.blockedCalls = (MOCK.blockedCalls or 0) + 1
  os.queueEventAt(simClock + delay, "task_complete", id, true)
  repeat
    local e, tid = coroutine.yield("task_complete")
  until e == "task_complete" and tid == id
end

-- CC's parallel API (same algorithm as rom/apis/parallel.lua)
parallel = {}
local function runUntilLimit(routines, limit)
  local count, living, filters = #routines, #routines, {}
  local eventData = { n = 0 }
  while true do
    for n = 1, count do
      local r = routines[n]
      if r and (filters[r] == nil or filters[r] == eventData[1] or eventData[1] == "terminate") then
        local ok, param = coroutine.resume(r, unpack(eventData, 1, eventData.n))
        if not ok then error(param, 0) else filters[r] = param end
        if coroutine.status(r) == "dead" then
          routines[n] = nil
          living = living - 1
          if living <= limit then return n end
        end
      end
    end
    eventData = pack(os.pullEventRaw())
  end
end
function parallel.waitForAny(...)
  local cos = {}
  for i, f in ipairs({ ... }) do cos[i] = coroutine.create(f) end
  return runUntilLimit(cos, #cos - 1)
end
function parallel.waitForAll(...)
  local cos = {}
  for i, f in ipairs({ ... }) do cos[i] = coroutine.create(f) end
  return runUntilLimit(cos, 0)
end

-- chat box (rate limited; optionally main-thread)
local chat = {}
function chat.sendMessageToPlayer(msg, user, prefix)
  str(msg, "msg"); str(user, "user")
  MOCK.chatCalls = MOCK.chatCalls + 1
  if MOCK.mainThread then MOCK.mainThreadCall(MOCK.blockSecs or 0.05) end
  local interval = MOCK.chatInterval or 0.25
  if MOCK.lastSent and simClock - MOCK.lastSent < interval - 1e-9 then
    return nil, MOCK.refuseText or "There is a cooldown"
  end
  MOCK.lastSent = simClock
  MOCK.chat[#MOCK.chat + 1] = { user = user, msg = msg, t = simClock }
  return true
end

-- player detector: MOCK.players[name] = { x, y, z, dimension, yaw }
MOCK.players = {}
local det = {}
local function detBlock()
  MOCK.detCalls = (MOCK.detCalls or 0) + 1
  if MOCK.mainThread or MOCK.detDelay then MOCK.mainThreadCall(MOCK.detDelay or 0.05) end
end
function det.getOnlinePlayers()
  detBlock()
  local list = {}
  for name in pairs(MOCK.players) do list[#list + 1] = name end
  table.sort(list)
  return list
end
function det.getPlayerPos(name)
  str(name, "name")
  detBlock()
  local p = MOCK.players[name]
  if not p then return nil end
  local function r(v) return MOCK.intPos and math.floor(v) or v end
  return { x = r(p.x), y = r(p.y), z = r(p.z), dimension = p.dimension or "minecraft:overworld",
    yaw = p.yaw or 0, pitch = 0, eyeHeight = 1.62 }
end

-- side modem (base status hub): MOCK.modemSide = "back" attaches one;
-- MOCK.modemWired = true makes it a wired one. Transmits go to MOCK.sent.
MOCK.open, MOCK.sent = {}, {}
local modem = {}
function modem.open(ch) MOCK.open[ch] = true end
function modem.close(ch) MOCK.open[ch] = nil end
function modem.isOpen(ch) return MOCK.open[ch] == true end
function modem.isWireless() return not MOCK.modemWired end
function modem.transmit(ch, reply, msg) MOCK.sent[#MOCK.sent + 1] = { ch = ch, reply = reply, msg = msg } end

peripheral = {}
function peripheral.find(t)
  if t == "ar_controller" then return ar end
  if t == "chat_box" and not MOCK.hideChatType and not MOCK.noChat then return chat end
  if t == "player_detector" and MOCK.detector and not MOCK.hideDetType then return det end
  return nil
end
function peripheral.getName(p)
  if p == ar then return "right" elseif p == det then return "top" end
  return "left"
end
function peripheral.getNames()
  local n = { "right", "left" }
  if MOCK.detector then n[#n + 1] = "top" end
  return n
end
function peripheral.getType(n)
  if n == "right" then return "ar_controller" end
  if MOCK.modemSide and n == MOCK.modemSide then return "modem" end
  if n ~= "left" and n ~= "top" then return nil end
  if n == "top" then return MOCK.detector and (MOCK.detTypeName or "player_detector") or nil end
  return MOCK.noChat and "modem" or "chatBox"
end
function peripheral.isPresent(n) return peripheral.getType(n) ~= nil end
function peripheral.call(n, method, ...)
  if n == MOCK.modemSide or (n == "left" and MOCK.noChat) then return modem[method](...) end
  local p = peripheral.wrap(n)
  if not p or not p[method] then error("No such method " .. tostring(method), 2) end
  return p[method](...)
end
function peripheral.wrap(n)
  if n == "right" then return ar elseif n == "top" then return MOCK.detector and det or nil end
  return chat
end
function MOCK.attachModem(side) MOCK.modemSide = side or "back"; os.queueEvent("peripheral", MOCK.modemSide) end
function MOCK.detachModem() local s = MOCK.modemSide; MOCK.modemSide = nil; os.queueEvent("peripheral_detach", s) end
-- a hub message arriving on the side modem (only if it is open on that channel)
function hubMsg(msg, ch)
  ch = ch or 4210
  if MOCK.modemSide and MOCK.open[ch] then coroutine.yield({ "modem_message", MOCK.modemSide, ch, ch, msg, 10 }) end
end
function MOCK.attachDetector() MOCK.detector = true; os.queueEvent("peripheral", "top") end

-- scenario driver
local waitUntil = nil
local scen = coroutine.create(function() SCENARIO(); return "terminate" end)
local function popDue(limit)
  local bi = nil
  for i, q in ipairs(queue) do
    if q.at <= limit + 1e-9 and (not bi or q.at < queue[bi].at or (q.at == queue[bi].at and q.seq < queue[bi].seq)) then
      bi = i
    end
  end
  if not bi then return nil end
  local q = table.remove(queue, bi)
  if q.at > simClock then simClock = q.at end
  return q.ev
end
local function nextEvent()
  while true do
    local ev = popDue(simClock)
    if ev then return ev end
    if waitUntil then
      ev = popDue(waitUntil)
      if ev then return ev end
      if waitUntil > simClock then simClock = waitUntil end
      waitUntil = nil
    else
      local ok, act = coroutine.resume(scen)
      if not ok then print("SCENARIO ERROR: " .. tostring(act)); return { "terminate", n = 1 } end
      if act == nil or act == "terminate" then return { "terminate", n = 1 } end
      if act[1] == "wait" then waitUntil = simClock + act[2]
      else os.queueEvent(unpack(act)) end
    end
  end
end

MOCK.dropped = {}
function MOCK_RUN(fn)
  local prog = coroutine.create(fn)
  local ok, filter = coroutine.resume(prog)
  if not ok then error(filter, 0) end
  local terms = 0
  while coroutine.status(prog) ~= "dead" do
    local ev = nextEvent()
    if ev[1] == "terminate" then
      terms = terms + 1
      if terms > 20 then print("MOCK: program ignores terminate"); return end
    end
    if filter == nil or filter == ev[1] or ev[1] == "terminate" then
      ok, filter = coroutine.resume(prog, unpack(ev, 1, ev.n))
      if not ok then error(filter, 0) end
    else
      MOCK.dropped[ev[1]] = (MOCK.dropped[ev[1]] or 0) + 1
    end
  end
end

-- helpers
function place(name, x, y, z, dim, yaw)
  MOCK.players[name] = { x = x, y = y, z = z, dimension = dim or "minecraft:overworld", yaw = yaw or 0 }
end
function unplace(name) MOCK.players[name] = nil end
local oldWear, oldUnwear = wear, unwear
function wear(name, x, y, z, yaw)
  local old = MOCK.players[name]
  place(name, x, y, z, old and old.dimension, yaw)
  oldWear(name, x, y, z, yaw)
end
