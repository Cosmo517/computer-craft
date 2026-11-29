-- tfsim.lua: a simulated CC:Tweaked turtle, its world, GPS and status hub
-- radio, for testing tree_farm/tree_farm.lua. Test code only (never shipped).
-- Runs under Lua 5.1 / LuaJIT (lupa). The disk (fs, textutils, load) is
-- updater/tests/sim/ccsim.lua; everything else is here.
--
-- Checked against CC:Tweaked v1.21.1-1.115.1 source (rom bios.lua,
-- parallel.lua, gps.lua; TurtleAPI, TurtleBrain, TurtleMoveCommand,
-- TurtleInspectCommand, TurtleTool, TurtleSuckCommand, TurtleDropCommand,
-- TurtleRefuelCommand, TurtleTransferToCommand, InventoryUtil,
-- ForgeContainerTransfer, MethodResult):
--   * os.pullEventRaw = coroutine.yield(filter); os.pullEvent raises
--     "Terminated" on a terminate event; sleep = startTimer + pullEvent("timer")
--     until its id. A filtered yield is resumed only with that event or
--     terminate (parallel, and the top level), so other events are lost for
--     that coroutine.
--   * Every turtle command (moves, turns, dig, place, drop, suck, select,
--     refuel, transferTo, inspect) yields like MethodResult.pullEvent(
--     "turtle_response"): terminate raises "Terminated"; other events are
--     dropped. The action happens before the response arrives, so a reboot
--     can fall between them (crashAt when = "after").
--     getItemCount/getItemDetail/getSelectedSlot/getFuelLevel/getFuelLimit
--     do not yield. 1.115.1 has no getEquippedLeft/Right (opt.equippedApi).
--   * parallel.waitForAny: the rom loop, including wrapping string errors in
--     an "exception" table whose tostring is the message.
--   * gps.locate(t): startTimer(t), then os.pullEvent() with no filter until a
--     reply or that timer (every other event is dropped). Simplified: one reply
--     carries the position (the real one trilaterates 3+ hosts).
--   * Moves: obstructed unless air or replaceable (water, snow layer, short
--     grass: the move destroys it); an entity obstructs; "Out of fuel" is
--     checked after obstruction. inspect fails only on air (water is
--     reported). dig: "Nothing to dig here" on air or liquid; drops are
--     stored from the selected slot, wrapping to 1-3, merging in slot order;
--     overflow falls into the world.
--   * suck: from the first occupied chest slot, that item only, up to 64,
--     into the turtle from the selected slot (wrapping). drop: selected slot
--     into the chest in slot order (partial when nearly full); with no
--     inventory in front the item is dropped into the world.
--   * refuel(n): oak log = 15 fuel (300 burn ticks / 20), capped at the limit;
--     spruce log the same ([U] in game).
-- Species: opt.species ("oak" default, or "spruce") is the farm's own
-- species: digging any other block (the other species included) is a
-- violation; tree() builds that species (a spruce: straight trunk, leaves from
-- 2 above the base, radius 1 and 2 alternating, a leaf on top).
-- Not simulated: animations beyond a fixed delay, entities other than
-- "obstacles" (player-like: block moves, invisible to inspect), item
-- entities (no pickup), tree growth (tests place trees).

local T = {}
T.__index = T

local ROOTDIR = assert(ROOT, "set ROOT")
local CC = dofile(ROOTDIR .. "/updater/tests/sim/ccsim.lua")
T.CC = CC

local unpack = unpack or table.unpack
local function pack(...) return { n = select("#", ...), ... } end

local FACINGS = { "north", "east", "south", "west" }
local FVEC = { north = { 0, -1 }, east = { 1, 0 }, south = { 0, 1 }, west = { -1, 0 } }
T.FACINGS, T.FVEC = FACINGS, FVEC

T.LOG, T.LEAVES, T.SAPLING = "minecraft:oak_log", "minecraft:oak_leaves", "minecraft:oak_sapling"
T.SPECIES = {
    oak = { log = T.LOG, leaves = T.LEAVES, sapling = T.SAPLING },
    spruce = { log = "minecraft:spruce_log", leaves = "minecraft:spruce_leaves", sapling = "minecraft:spruce_sapling" },
}
local LEAFNAMES = { [T.LEAVES] = true, ["minecraft:spruce_leaves"] = true }
local REPLACEABLE = { ["minecraft:water"] = true, ["minecraft:snow"] = true, ["minecraft:short_grass"] = true }
local LIQUID = { ["minecraft:water"] = true }
local SOIL = { ["minecraft:dirt"] = true, ["minecraft:grass_block"] = true }
local FUEL = { ["minecraft:oak_log"] = 15, ["minecraft:spruce_log"] = 15 }
local PLACEABLE = { ["minecraft:oak_sapling"] = true, ["minecraft:spruce_sapling"] = true, ["minecraft:dirt"] = true,
    ["minecraft:cobblestone"] = true }
local KEY_Q = 81 -- keys.q in CC:Tweaked 1.13+ (GLFW codes)
T.KEY_Q = KEY_Q

local W, H = 39, 13

local function key(x, y, z) return x .. "," .. y .. "," .. z end
T.key = key

local function deep(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[deep(k)] = deep(x) end
    return t
end
T.deep = deep

function T.new(opt)
    opt = opt or {}
    local s = setmetatable({}, T)
    s.blocks, s.chests, s.obstacles = {}, {}, {}
    s.turtle = { x = 0, y = 64, z = 0, f = 0, inv = {}, sel = 1, fuel = 0, limit = 20000, modem = true }
    s.disk = CC.new({})
    s.gps = { up = true, noise = 0, hook = nil }
    s.sent = {}
    s.time, s.seq, s.queue, s.cbs, s.timerId = 0, 0, {}, {}, 0
    s.cmds, s.cmdLog, s.counts = 0, {}, {}
    s.violations, s.worldDrops, s.overflowDrops = {}, {}, {}
    s.posLog, s.trips, s.exceptionMoves = {}, {}, 0
    s.stateLog = {}
    s.inputs, s.printed = {}, {}
    s.boots = 0
    s.overflow = {}
    s.seen = {}
    s.epochBase = 1767225600000
    s.equippedApi = opt.equippedApi
    s.leftUpgrade = "minecraft:diamond_pickaxe"
    s.gpsCalls = 0
    s.keepCmdLog = opt.keepCmdLog ~= false
    s.species = opt.species or "oak"
    s.sp = assert(T.SPECIES[s.species], "unknown species")
    s.computerId = opt.computerId or 7
    s:resetScreen()
    return s
end

function T:violation(msg)
    self.violations[#self.violations + 1] = string.format("t=%.1f %s", self.time, msg)
end

------------------------------------------------------------------------------
-- world
------------------------------------------------------------------------------
function T:get(x, y, z) return self.blocks[key(x, y, z)] end
function T:set(x, y, z, name)
    local k = key(x, y, z)
    self.blocks[k] = name
    if name ~= "minecraft:chest" then self.chests[k] = nil end
    if name == "minecraft:chest" and not self.chests[k] then self.chests[k] = { size = 27, slots = {} } end
end
function T:chestAt(x, y, z) return self.chests[key(x, y, z)] end

-- farm description, used by tests and the legal-position assertion
function T:setFarm(home, facing, N, L)
    local fi
    for i, f in ipairs(FACINGS) do if f == facing then fi = i - 1 end end
    self.farm = { hx = home[1], hy = home[2], hz = home[3], f0 = fi, facing = facing, N = N, L = L, W = 3 * N, D = L + 1 }
end

function T:toWorld(u, v, h)
    local F = self.farm
    local fwd = FVEC[FACINGS[F.f0 + 1]]
    local right = FVEC[FACINGS[(F.f0 + 1) % 4 + 1]]
    return F.hx + u * right[1] + v * fwd[1], F.hy + (h or 0), F.hz + u * right[2] + v * fwd[2]
end

function T:toFarm(x, y, z)
    local F = self.farm
    local fwd = FVEC[FACINGS[F.f0 + 1]]
    local right = FVEC[FACINGS[(F.f0 + 1) % 4 + 1]]
    local dx, dz = x - F.hx, z - F.hz
    return dx * right[1] + dz * right[2], dx * fwd[1] + dz * fwd[2], y - F.hy
end

function T:inBounds(u, v) local F = self.farm; return u >= 0 and u <= F.W and v >= 0 and v <= F.D end
function T:isPath(u, v) return self:inBounds(u, v) and (u % 3 == 0 or v == 0 or v == self.farm.D) end
function T:isTree(u, v) return self:inBounds(u, v) and not self:isPath(u, v) end
function T:classify(u, v, h)
    local F = self.farm
    if h == 0 and self:inBounds(u, v) then return "legal" end
    if h >= 1 and h <= 16 and self:isTree(u, v) then return "legal" end
    if h == 0 and (((u == -1 or u == F.W + 1) and v >= 0 and v <= F.D) or ((v == -1 or v == F.D + 1) and u >= 0 and u <= F.W)) then
        return "oneOut"
    end
    return "other"
end

function T:setF(u, v, h, name) local x, y, z = self:toWorld(u, v, h); self:set(x, y, z, name) end
function T:getF(u, v, h) local x, y, z = self:toWorld(u, v, h); return self:get(x, y, z) end

-- Builds the farm: floor (dirt under tree squares, stone elsewhere), the
-- two chests, a cobblestone ceiling at h = ceiling over tree squares, and the
-- turtle at home facing into the farm.
function T:buildFarm(o)
    local home = o.home or { 100, 64, -200 }
    self:setFarm(home, o.facing or "north", o.N, o.L)
    local F = self.farm
    for u = -3, F.W + 3 do
        for v = -3, F.D + 3 do
            self:setF(u, v, -1, self:isTree(u, v) and "minecraft:dirt" or "minecraft:stone")
            if o.ceiling ~= false and self:isTree(u, v) then self:setF(u, v, o.ceiling or 10, "minecraft:cobblestone") end
        end
    end
    self:setF(0, -1, 0, "minecraft:chest")
    self:setF(-1, 0, 0, "minecraft:chest")
    self:placeTurtle(0, 0, 0, 0)
end

-- Turtle at farm cell facing farm heading hdg (0 F, 1 R, 2 B, 3 L).
function T:placeTurtle(u, v, h, hdg)
    local x, y, z = self:toWorld(u, v, h)
    self.turtle.x, self.turtle.y, self.turtle.z = x, y, z
    self.turtle.f = (self.farm.f0 + hdg) % 4
    self.posLog = {}
    self.lastClass = self:classify(u, v, h)
    self.pendingOther = nil
    self.wasHome = (u == 0 and v == 0 and h == 0)
    self.trip = nil
end

-- Some text written to the screen (one row) contains the plain pattern.
function T:saw(pat)
    for k in pairs(self.seen) do if k:find(pat, 1, true) then return k end end
    return nil
end

function T:turtleFarm()
    local t = self.turtle
    local u, v, h = self:toFarm(t.x, t.y, t.z)
    return u, v, h, (t.f - self.farm.f0) % 4
end

-- A tree: logs h = 0..height-1, leaves around the top two levels and above
-- (oak), or as a small spruce (see the top). opt.species: another species than
-- the farm's own.
function T:tree(u, v, height, opt)
    opt = opt or {}
    local sp = T.SPECIES[opt.species or self.species]
    for h = 0, height - 1 do self:setF(u, v, h, sp.log) end
    if opt.leaves == false then return end
    if sp ~= T.SPECIES.oak then
        for h = math.min(opt.low or 2, height), height do
            local r = (h == height) and 0 or ((height - h) % 2 == 1 and 1 or 2)
            for du = -r, r do
                for dv = -r, r do
                    if not (du == 0 and dv == 0 and h < height) and not (r == 2 and math.abs(du) == 2 and math.abs(dv) == 2)
                        and not self:getF(u + du, v + dv, h) then
                        self:setF(u + du, v + dv, h, sp.leaves)
                    end
                end
            end
        end
        return
    end
    for h = math.max(0, height - 2), height do
        for du = -1, 1 do
            for dv = -1, 1 do
                if not (du == 0 and dv == 0 and h < height) then
                    if not self:getF(u + du, v + dv, h) and self:inBounds(u + du, v + dv)
                        and not (h == 0 and self:isPath(u + du, v + dv) and opt.pathLeaves == false) then
                        self:setF(u + du, v + dv, h, sp.leaves)
                    end
                end
            end
        end
    end
end

function T:logsInTreeSquares(name)
    name = name or self.sp.log
    local n, where = 0, nil
    local F = self.farm
    for u = 0, F.W do
        for v = 0, F.D do
            if self:isTree(u, v) then
                for h = 0, 30 do
                    if self:getF(u, v, h) == name then n = n + 1; where = where or ("(" .. u .. "," .. v .. "," .. h .. ")") end
                end
            end
        end
    end
    return n, where
end

-- inventories -----------------------------------------------------------------
function T:give(slot, name, n) self.turtle.inv[slot] = name and { name = name, count = n } or nil end
function T:slot(slot) return self.turtle.inv[slot] end
function T:countT(name, from, to)
    local n = 0
    for s = from or 1, to or 16 do
        local it = self.turtle.inv[s]
        if it and (name == nil or it.name == name) then n = n + it.count end
    end
    return n
end
function T:chestF(u, v) local x, y, z = self:toWorld(u, v, 0); return self:chestAt(x, y, z) end
function T:chestPut(c, slot, name, n) c.slots[slot] = name and { name = name, count = n } or nil end
function T:chestCount(c, name)
    local n = 0
    for i = 1, c.size do local it = c.slots[i]; if it and (name == nil or it.name == name) then n = n + it.count end end
    return n
end

-- Stores a stack into the turtle from slot `offset`, wrapping (InventoryUtil
-- storeItemsFromOffset). Returns the remainder count.
local function storeItems(inv, name, n, offset)
    for i = 0, 15 do
        local s = (offset - 1 + i) % 16 + 1
        local it = inv[s]
        if not it then
            local put = math.min(n, 64)
            inv[s] = { name = name, count = put }
            n = n - put
        elseif it.name == name and it.count < 64 then
            local put = math.min(n, 64 - it.count)
            it.count = it.count + put
            n = n - put
        end
        if n == 0 then return 0 end
    end
    return n
end

------------------------------------------------------------------------------
-- position bookkeeping and assertions
------------------------------------------------------------------------------
function T:afterMove(dirName, fromKey)
    local t = self.turtle
    local u, v, h = self:toFarm(t.x, t.y, t.z)
    local cls = self:classify(u, v, h)
    local here = key(t.x, t.y, t.z)
    self.posLog[#self.posLog + 1] = { u, v, h, cls, self.time }
    if self.pendingOther then
        if here == self.pendingOther then
            self.pendingOther = nil -- reversed at once: the accepted 8.5 A exception
        else
            self:violation("did not reverse the move to two out / diagonal; now at " .. u .. "," .. v .. "," .. h)
            self.pendingOther = nil
        end
    elseif cls == "other" then
        if self.lastClass == "oneOut" and dirName ~= "up" and dirName ~= "down" then
            self.pendingOther = fromKey
            self.exceptionMoves = self.exceptionMoves + 1
        else
            self:violation("illegal position " .. u .. "," .. v .. "," .. h .. " (" .. dirName .. ")")
        end
    end
    self.lastClass = cls
    -- trips from home
    local atHome = (u == 0 and v == 0 and h == 0)
    if self.trip then
        self.trip.moves = self.trip.moves + 1
        if atHome then self.trips[#self.trips + 1] = self.trip.moves; self.trip = nil end
    elseif not atHome and self.wasHome then
        self.trip = { moves = 1 }
    end
    self.wasHome = atHome
end

------------------------------------------------------------------------------
-- events and time
------------------------------------------------------------------------------
function T:push(delay, ev)
    self.seq = self.seq + 1
    self.queue[#self.queue + 1] = { t = self.time + delay, seq = self.seq, ev = ev }
end

-- Test callbacks at absolute times; they survive reboots.
function T:at(t, fn)
    self.seq = self.seq + 1
    self.cbs[#self.cbs + 1] = { t = t, seq = self.seq, fn = fn }
end
function T:after(dt, fn) self:at(self.time + dt, fn) end
function T:queueEvent(...) self:push(0, pack(...)) end
function T:pressQ() self:queueEvent("key", KEY_Q, false) end

local function earliest(list)
    local best, bi
    for i, q in ipairs(list) do
        if not best or q.t < best.t or (q.t == best.t and q.seq < best.seq) then best, bi = q, i end
    end
    return best, bi
end

-- Next event for the program; runs due callbacks. nil = timeout or idle.
function T:nextEvent(deadline)
    while true do
        local q, qi = earliest(self.queue)
        local c, ci = earliest(self.cbs)
        if c and (not q or c.t <= q.t) then
            if c.t > deadline then self.time = deadline; return nil, "timeout" end
            table.remove(self.cbs, ci)
            if c.t > self.time then self.time = c.t end
            c.fn(self)
            if self.crashed then return nil, "crash" end
        elseif q then
            if q.t > deadline then self.time = deadline; return nil, "timeout" end
            table.remove(self.queue, qi)
            if q.t > self.time then self.time = q.t end
            return q.ev
        else
            return nil, "idle"
        end
    end
end

-- Power cut from inside the program: never returns to it.
function T:crash()
    self.crashed = true
    while true do coroutine.yield("__crashed__") end
end

------------------------------------------------------------------------------
-- screen
------------------------------------------------------------------------------
function T:resetScreen()
    self.rows = {}
    for y = 1, H do self.rows[y] = string.rep(" ", W) end
    self.cx, self.cy = 1, 1
end
function T:screen() return self.rows end
function T:screenText() return table.concat(self.rows, "\n") end
function T:termWrite(s, flag)
    s = tostring(s)
    if flag and s:find("%S") then
        self.seen[s] = true
        if s:sub(1, 5) == "Next:" then self.nextSeen = s end
    end
    for i = 1, #s do
        local x = self.cx
        if x > W or x < 1 then
            if flag then self.overflow[#self.overflow + 1] = s end
            break
        end
        if self.cy >= 1 and self.cy <= H then
            local r = self.rows[self.cy]
            self.rows[self.cy] = r:sub(1, x - 1) .. s:sub(i, i) .. r:sub(x + 1)
        end
        self.cx = x + 1
    end
    if #s == 0 then return end
    if self.cx - 1 > W then self.cx = W + 1 end
end
function T:scroll()
    table.remove(self.rows, 1)
    self.rows[H] = string.rep(" ", W)
end
function T:printText(s)
    s = tostring(s)
    self.printed[#self.printed + 1] = s
    for piece, nl in s:gmatch("([^\n]*)(\n?)") do
        if piece == "" and nl == "" then break end
        while #piece > 0 do
            local room = W - self.cx + 1
            if room <= 0 then
                self.cx = 1; self.cy = self.cy + 1
                if self.cy > H then self:scroll(); self.cy = H end
                room = W
            end
            self:termWrite(piece:sub(1, room))
            piece = piece:sub(room + 1)
        end
        if nl == "\n" then
            self.cx = 1; self.cy = self.cy + 1
            if self.cy > H then self:scroll(); self.cy = H end
        end
    end
end
function T:output() return table.concat(self.printed, "") end

------------------------------------------------------------------------------
-- the CC environment
------------------------------------------------------------------------------
-- pcall that lets the protected function yield (Cobalt allows that; plain
-- Lua 5.1 does not, so the sim provides it for both engines).
local function ypcall(f, ...)
    local co = coroutine.create(f)
    local res = pack(coroutine.resume(co, ...))
    while true do
        if not res[1] then return false, res[2] end
        if coroutine.status(co) == "dead" then return true, unpack(res, 2, res.n) end
        res = pack(coroutine.resume(co, coroutine.yield(unpack(res, 2, res.n))))
    end
end
T.ypcall = ypcall

local FRONT = 0
local function sideDir(t, side)
    if side == "front" then return t.f, 0 end
    if side == "back" then return (t.f + 2) % 4, 0 end
    if side == "left" then return (t.f + 3) % 4, 0 end
    if side == "right" then return (t.f + 1) % 4, 0 end
    if side == "top" then return nil, 1 end
    if side == "bottom" then return nil, -1 end
end

function T:adjacent(side)
    local t = self.turtle
    local d, dy = sideDir(t, side)
    if not d and not dy then return nil end
    if d then local v = FVEC[FACINGS[d + 1]]; return t.x + v[1], t.y, t.z + v[2] end
    return t.x, t.y + dy, t.z
end

function T:makeEnv(args)
    local s = self
    local env = {}
    local t = s.turtle
    local disk = s.disk
    local base = disk:makeEnv()

    -- fs (ccsim) with power cuts turned into a hang, and the state log ----------
    local fs = {}
    local function guard(f)
        return function(...)
            if s.crashed then s:crash() end
            local r = pack(pcall(f, ...))
            if not r[1] then
                if r[2] == CC.CRASH then s:crash() end
                error(r[2], 2)
            end
            return unpack(r, 2, r.n)
        end
    end
    for k, f in pairs(base.fs) do fs[k] = guard(f) end
    local rawOpen = fs.open
    function fs.open(...)
        local h, err = rawOpen(...)
        if type(h) ~= "table" then return h, err end
        local w = {}
        for k, f in pairs(h) do w[k] = guard(f) end
        return w
    end
    function fs.getDir(p) p = tostring(p):gsub("\\", "/"); return p:match("^(.*)/[^/]*$") or "" end
    local rawMove = fs.move
    function fs.move(a, b)
        rawMove(a, b)
        if b == "tree_farm_state" then
            local st = disk:get(b)
            local ok, tbl = pcall(function() local f = loadstring("return " .. st); setfenv(f, {}); return f() end)
            if ok and type(tbl) == "table" then
                local last = s.stateLog[#s.stateLog]
                if not last or last.phase ~= tbl.phase or last.returning ~= tbl.returning then
                    s.stateLog[#s.stateLog + 1] = { phase = tbl.phase, returning = tbl.returning, t = s.time,
                        waitLeft = tbl.waitLeft }
                end
                if s.crashOnState and s.crashOnState(tbl, s) then s.crashOnState = nil; s:crash() end
            end
        end
    end
    env.fs = fs
    env.textutils = base.textutils
    env.load = base.load

    -- os --------------------------------------------------------------------------
    local os_ = {}
    function os_.startTimer(d)
        s.timerId = s.timerId + 1
        s:push(math.max(tonumber(d) or 0, 0.05), { "timer", s.timerId, n = 2 })
        return s.timerId
    end
    function os_.cancelTimer(id)
        for i = #s.queue, 1, -1 do
            local e = s.queue[i].ev
            if e[1] == "timer" and e[2] == id then table.remove(s.queue, i) end
        end
    end
    function os_.pullEventRaw(filter) return coroutine.yield(filter) end
    function os_.pullEvent(filter)
        local ev = pack(coroutine.yield(filter))
        if ev[1] == "terminate" then error("Terminated", 0) end
        return unpack(ev, 1, ev.n)
    end
    function os_.queueEvent(...) s:push(0, pack(...)) end
    function os_.epoch() return s.epochBase + math.floor(s.time * 1000) end
    function os_.clock() return s.time end
    function os_.time() return (s.time / 50) % 24 end
    function os_.getComputerID() return s.computerId end
    function os_.getComputerLabel() return "treefarm" end
    env.os = os_
    function env.sleep(d)
        local id = os_.startTimer(d or 0)
        repeat local _, p = os_.pullEvent("timer") until p == id
    end

    -- terminal -------------------------------------------------------------------
    local term = {}
    function term.getSize() return W, H end
    function term.setCursorPos(x, y) s.cx, s.cy = math.floor(x), math.floor(y) end
    function term.getCursorPos() return s.cx, s.cy end
    function term.write(text) s:termWrite(text, true) end
    function term.clear() for y = 1, H do s.rows[y] = string.rep(" ", W) end end
    function term.clearLine() if s.cy >= 1 and s.cy <= H then s.rows[s.cy] = string.rep(" ", W) end end
    function term.scroll(n) for _ = 1, n do s:scroll() end end
    function term.isColor() return false end
    term.isColour = term.isColor
    for _, k in ipairs({ "setTextColor", "setTextColour", "setBackgroundColor", "setBackgroundColour", "setCursorBlink" }) do
        term[k] = function() end
    end
    env.term = term
    function env.write(text) s:printText(text) end
    function env.print(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        s:printText(table.concat(parts, "\t") .. "\n")
    end
    function env.read()
        while #s.inputs == 0 do
            s.waitingForInput = true
            local ev = pack(coroutine.yield(nil))
            if ev[1] == "terminate" then error("Terminated", 0) end
        end
        s.waitingForInput = false
        if s.onRead then s.onRead(s) end -- test hook: just before an answer is read
        local l = table.remove(s.inputs, 1)
        s:printText(l .. "\n")
        return l
    end

    -- peripherals and modem -------------------------------------------------------
    local SIDES = { "top", "bottom", "left", "right", "front", "back" }
    local function typesOf(side)
        if side == "right" then return t.modem and { "modem" } or {} end
        local x, y, z = s:adjacent(side)
        if not x then return {} end
        local b = s:get(x, y, z)
        if b == "minecraft:chest" then return { "minecraft:chest", "inventory" } end
        if b and b:find("turtle") then return { "turtle" } end
        return {}
    end
    local peripheral = {}
    function peripheral.getType(side) return unpack(typesOf(side)) end
    function peripheral.hasType(side, ty)
        local list = typesOf(side)
        if #list == 0 then return nil end
        for _, x in ipairs(list) do if x == ty then return true end end
        return false
    end
    function peripheral.isPresent(side) return #typesOf(side) > 0 end
    function peripheral.getNames()
        local r = {}
        for _, side in ipairs(SIDES) do if #typesOf(side) > 0 then r[#r + 1] = side end end
        return r
    end
    local function modemCall(method, ...)
        if method == "isWireless" then return true end
        if method == "isOpen" then return true end
        if method == "open" or method == "close" then return end
        if method == "transmit" then
            local ch, reply, msg = ...
            if s.crashed then return end
            if s.transmitFails then error("Modem is not usable", 3) end
            s.sent[#s.sent + 1] = { ch = ch, reply = reply, msg = deep(msg), t = s.time }
            return
        end
        error("No such method " .. tostring(method), 3)
    end
    function peripheral.call(side, method, ...)
        if side == "right" and t.modem then return modemCall(method, ...) end
        error("No peripheral attached", 2)
    end
    function peripheral.wrap(side)
        if side == "right" and t.modem then
            return setmetatable({}, { __index = function(_, m) return function(...) return modemCall(m, ...) end end })
        end
    end
    env.peripheral = peripheral
    env.redstone = { getSides = function() return { unpack(SIDES) } end }
    env.rs = env.redstone

    -- gps ---------------------------------------------------------------------------
    local gps = {}
    local token = 0
    function gps.locate(timeout)
        s.gpsCalls = s.gpsCalls + 1
        if not t.modem then return nil end
        local timer = os_.startTimer(timeout or 2)
        token = token + 1
        local my = token
        local up = s.gps.up
        if type(up) == "function" then up = up(s) end
        if up then
            local x, y, z = t.x, t.y, t.z
            if s.gps.hook then x, y, z = s.gps.hook(s, x, y, z) end
            if x then
                local nz = s.gps.noise or 0
                s:push(0.1, { "modem_message", "right", 65534, 65534, { x + nz, y - nz, z + nz, tok = my }, 12, n = 6 })
            end
        end
        while true do
            local e, p1, p2, _, msg = os_.pullEvent()
            if e == "modem_message" and p2 == 65534 and type(msg) == "table" and msg.tok == my then
                os_.cancelTimer(timer)
                return msg[1], msg[2], msg[3]
            elseif e == "timer" and p1 == timer then
                return nil
            end
        end
    end
    env.gps = gps

    -- turtle ------------------------------------------------------------------------
    local turtle = {}
    local function command(name, delay, effect, ...)
        if s.crashed then s:crash() end
        s.cmds = s.cmds + 1
        local n = s.cmds
        s.counts[name] = (s.counts[name] or 0) + 1
        local u, v, h, hdg = s:turtleFarm()
        local entry = { n = n, name = name, t = s.time, u = u, v = v, h = h, hd = hdg, sel = t.sel,
            item = t.inv[t.sel] and t.inv[t.sel].name, fuel = t.fuel }
        if s.keepCmdLog then s.cmdLog[#s.cmdLog + 1] = entry end
        if s.crashAt and s.crashAt.n == n and s.crashAt.when == "before" then s:crash() end
        if s.beforeCommand then s.beforeCommand(s, entry) end
        local r = pack(effect(...))
        entry.ok = r[1]
        entry.err = r[2]
        if s.onCommand then s.onCommand(s, entry) end
        if s.crashAt and s.crashAt.n == n and s.crashAt.when == "after" then s:crash() end
        if s.crashed then s:crash() end
        local ev = { "turtle_response", n, n = r.n + 2 }
        for i = 1, r.n do ev[i + 2] = r[i] end
        s:push(delay, ev)
        while true do
            local ev = pack(coroutine.yield("turtle_response"))
            if ev[1] == "terminate" then error("Terminated", 0) end
            if ev[1] == "turtle_response" and ev[2] == n then return unpack(ev, 3, ev.n) end
        end
    end
    local function dirVec(which)
        if which == "up" then return 0, 1, 0 end
        if which == "down" then return 0, -1, 0 end
        local f = t.f
        if which == "back" then f = (f + 2) % 4 end
        local v = FVEC[FACINGS[f + 1]]
        return v[1], 0, v[2]
    end
    local function target(which)
        local dx, dy, dz = dirVec(which)
        return t.x + dx, t.y + dy, t.z + dz
    end
    local function unlimited() return t.fuel == "unlimited" end
    local function doMove(which)
        local x, y, z = target(which)
        local b = s:get(x, y, z)
        if b and not REPLACEABLE[b] then return false, "Movement obstructed" end
        if s.obstacles[key(x, y, z)] then return false, "Movement obstructed" end
        if not unlimited() and t.fuel < 1 then return false, "Out of fuel" end
        if b then
            s:violation("move destroyed " .. b .. " at " .. key(x, y, z))
            s:set(x, y, z, nil)
        end
        local from = key(t.x, t.y, t.z)
        t.x, t.y, t.z = x, y, z
        if not unlimited() then t.fuel = t.fuel - 1 end
        s:afterMove(which, from)
        return true
    end
    for _, m in ipairs({ "forward", "back", "up", "down" }) do
        turtle[m] = function() return command(m, 0.4, doMove, m) end
    end
    turtle.turnLeft = function() return command("turnLeft", 0.4, function() t.f = (t.f + 3) % 4; return true end) end
    turtle.turnRight = function() return command("turnRight", 0.4, function() t.f = (t.f + 1) % 4; return true end) end

    local function inspectAt(which)
        local x, y, z = target(which)
        local b = s:get(x, y, z)
        if not b then return false, "No block to inspect" end
        return true, { name = b, state = {}, tags = {} }
    end
    turtle.inspect = function() return command("inspect", 0.05, inspectAt, "forward") end
    turtle.inspectUp = function() return command("inspectUp", 0.05, inspectAt, "up") end
    turtle.inspectDown = function() return command("inspectDown", 0.05, inspectAt, "down") end

    local function drops(b)
        if LEAFNAMES[b] then
            if s.leafDrops then return s.leafDrops(s, b) end
            return nil
        end
        return b, 1
    end
    local function digAt(which)
        local x, y, z = target(which)
        local b = s:get(x, y, z)
        if not b or LIQUID[b] then return false, "Nothing to dig here" end
        if b == "minecraft:bedrock" then return false, "Cannot break unbreakable block" end
        if s.digRefuse and s.digRefuse(s, b, x, y, z) then return false, "Cannot break protected block" end
        if b ~= s.sp.log and b ~= s.sp.leaves then s:violation("dug " .. b .. " at " .. key(x, y, z)) end
        s:set(x, y, z, nil)
        local name, n = drops(b)
        if name then
            local rest = storeItems(t.inv, name, n, t.sel)
            if rest > 0 then s.overflowDrops[#s.overflowDrops + 1] = { name = name, count = rest } end
        end
        s.dug = (s.dug or 0) + 1
        return true
    end
    turtle.dig = function() return command("dig", 0.4, digAt, "forward") end
    turtle.digUp = function() return command("digUp", 0.4, digAt, "up") end
    turtle.digDown = function() return command("digDown", 0.4, digAt, "down") end

    turtle.place = function()
        return command("place", 0.4, function()
            local it = t.inv[t.sel]
            if not it then return false, "No items to place" end
            if not PLACEABLE[it.name] then return false, "Cannot place item here" end
            local x, y, z = target("forward")
            local b = s:get(x, y, z)
            if b and not REPLACEABLE[b] then return false, "Cannot place block here" end
            if it.name:find("_sapling$") and not SOIL[s:get(x, y - 1, z) or ""] then return false, "Cannot place block here" end
            if b then s:violation("place replaced " .. b) end
            s:set(x, y, z, it.name)
            it.count = it.count - 1
            if it.count == 0 then t.inv[t.sel] = nil end
            return true
        end)
    end

    turtle.select = function(slot)
        if type(slot) ~= "number" or slot < 1 or slot > 16 then error("Slot out of range", 2) end
        return command("select", 0.05, function() t.sel = slot; return true end)
    end
    turtle.getSelectedSlot = function() return t.sel end
    turtle.getItemCount = function(slot) local it = t.inv[slot or t.sel]; return it and it.count or 0 end
    turtle.getItemSpace = function(slot) local it = t.inv[slot or t.sel]; return it and (64 - it.count) or 64 end
    turtle.getItemDetail = function(slot)
        local it = t.inv[slot or t.sel]
        return it and { name = it.name, count = it.count } or nil
    end
    turtle.getFuelLevel = function() return t.fuel end
    turtle.getFuelLimit = function() return unlimited() and "unlimited" or t.limit end
    if s.equippedApi then
        turtle.getEquippedLeft = function() return s.leftUpgrade and { name = s.leftUpgrade, count = 1 } or nil end
        turtle.getEquippedRight = function() return t.modem and { name = "computercraft:wireless_modem_advanced", count = 1 } or nil end
    end

    turtle.transferTo = function(slot, n)
        return command("transferTo", 0.05, function()
            local src = t.inv[t.sel]
            if not src then return true end
            n = math.min(n or 64, src.count)
            local dst = t.inv[slot]
            local room
            if not dst then room = 64 elseif dst.name == src.name then room = 64 - dst.count else room = 0 end
            local moved = math.min(n, room)
            if moved == 0 then return false, "No space for items" end
            if dst then dst.count = dst.count + moved else t.inv[slot] = { name = src.name, count = moved } end
            src.count = src.count - moved
            if src.count == 0 then t.inv[t.sel] = nil end
            return true
        end)
    end

    turtle.refuel = function(n)
        return command("refuel", 0.05, function()
            if unlimited() then s:violation("refuel called with unlimited fuel") end
            local it = t.inv[t.sel]
            if not it then return false, "No items to combust" end
            local per = FUEL[it.name]
            if not per then return false, "Items not combustible" end
            n = math.min(n or it.count, it.count)
            if not unlimited() then
                local cap = math.ceil((t.limit - t.fuel) / per)
                n = math.min(n, cap)
                t.fuel = math.min(t.limit, t.fuel + n * per)
            end
            it.count = it.count - n
            if it.count == 0 then t.inv[t.sel] = nil end
            s.refuels = (s.refuels or 0) + n
            return true
        end)
    end

    local function frontChest()
        local x, y, z = s:adjacent("front")
        return s:chestAt(x, y, z)
    end
    turtle.drop = function(n)
        return command("drop", 0.05, function()
            local it = t.inv[t.sel]
            if not it then return false, "No items to drop" end
            n = math.min(n or 64, it.count)
            local c = frontChest()
            if not c then
                s.worldDrops[#s.worldDrops + 1] = { name = it.name, count = n }
                s:violation("dropped " .. it.name .. " into the world")
                it.count = it.count - n
                if it.count == 0 then t.inv[t.sel] = nil end
                return true
            end
            local moved = 0
            for i = 1, c.size do
                if moved >= n then break end
                local cs = c.slots[i]
                if not cs then
                    local put = n - moved
                    c.slots[i] = { name = it.name, count = put }
                    moved = moved + put
                elseif cs.name == it.name and cs.count < 64 then
                    local put = math.min(n - moved, 64 - cs.count)
                    cs.count = cs.count + put
                    moved = moved + put
                end
            end
            if moved == 0 then return false, "No space for items" end
            it.count = it.count - moved
            if it.count == 0 then t.inv[t.sel] = nil end
            return true
        end)
    end
    turtle.suck = function(n)
        return command("suck", 0.05, function()
            n = math.min(n or 64, 64)
            local c = frontChest()
            if not c then return false, "No items to take" end
            local name
            for i = 1, c.size do if c.slots[i] then name = c.slots[i].name; break end end
            if not name then return false, "No items to take" end
            local avail = 0
            for i = 1, c.size do local cs = c.slots[i]; if cs and cs.name == name then avail = avail + cs.count end end
            local want = math.min(n, avail)
            local rest = storeItems(t.inv, name, want, t.sel)
            local got = want - rest
            if got == 0 then return false, "No space for items" end
            local left = got
            for i = 1, c.size do
                local cs = c.slots[i]
                if left > 0 and cs and cs.name == name then
                    local take = math.min(left, cs.count)
                    cs.count = cs.count - take
                    left = left - take
                    if cs.count == 0 then c.slots[i] = nil end
                end
            end
            return true
        end)
    end
    env.turtle = turtle

    -- parallel (the rom loop) ---------------------------------------------------------
    local parallel = {}
    local function run(fns, limit)
        local threads = {}
        for i, fn in ipairs(fns) do threads[i] = { co = coroutine.create(fn), filter = nil } end
        local count, living = #threads, #threads
        local event = { n = 0 }
        while true do
            for i = 1, count do
                local th = threads[i]
                if th and (th.filter == nil or th.filter == event[1] or event[1] == "terminate") then
                    local ok, param = coroutine.resume(th.co, unpack(event, 1, event.n))
                    if ok then
                        th.filter = param
                    elseif type(param) == "string" then
                        error(setmetatable({ message = param, thread = th.co },
                            { __name = "exception", __tostring = function(self) return self.message end }))
                    else
                        error(param, 0)
                    end
                    if coroutine.status(th.co) == "dead" then
                        threads[i] = false
                        living = living - 1
                        if living <= limit then return i end
                    end
                end
            end
            event = pack(os_.pullEventRaw())
        end
    end
    function parallel.waitForAny(...) local f = { ... }; return run(f, #f - 1) end
    function parallel.waitForAll(...) return run({ ... }, 0) end
    env.parallel = parallel

    env.keys = { q = KEY_Q, enter = 257 }
    env.colors = setmetatable({}, { __index = function() return 1 end })
    env.colours = env.colors
    env.shell = { getRunningProgram = function() return "tree_farm.lua" end }

    -- Lua -------------------------------------------------------------------------------
    for _, k in ipairs({ "assert", "error", "ipairs", "next", "pairs", "rawequal", "rawget", "rawset", "select",
        "setmetatable", "getmetatable", "tonumber", "tostring", "type", "unpack" }) do
        env[k] = _G[k]
    end
    env.pcall = ypcall
    env.string, env.table, env.math = string, table, math
    env._G = env
    local modules = {}
    function env.require(name)
        if modules[name] then return modules[name] end
        local src = disk:get(name .. ".lua")
        if not src then error("module '" .. name .. "' not found", 2) end
        local f = assert(loadstring(src, "@" .. name .. ".lua"))
        setfenv(f, env)
        local m = f()
        modules[name] = m
        return m
    end
    if s.noTurtle then env.turtle = nil end
    setmetatable(env, {
        __index = function(_, k)
            if k == "turtle" and s.noTurtle then return nil end -- nil on a computer
            error("SIM: unknown global '" .. tostring(k) .. "'", 2)
        end,
        __newindex = function(_, k) error("SIM: global assignment '" .. tostring(k) .. "'", 2) end,
    })
    return env
end

------------------------------------------------------------------------------
-- running the program
------------------------------------------------------------------------------
-- o: args, untilFn(s), maxTime (seconds of simulated time from now),
-- crashAt = { n = command number, when = "before"|"after" }, fsCrashAfter.
-- Returns "ok", "error" (+ message), "crash", "until", "timeout", "idle".
function T:boot(o)
    o = o or {}
    self.boots = self.boots + 1
    self.queue = {}
    self.crashed = false
    self.crashAt = o.crashAt
    self.disk.dead = false
    self.disk.mutations = 0
    self.disk.crashAfter = o.fsCrashAfter
    self.waitingForInput = false
    self.result, self.err = nil, nil
    self.nextSeen = nil
    local env = self:makeEnv()
    local src = assert(self.disk:get("tree_farm.lua"), "tree_farm.lua not installed")
    local fn = assert(loadstring(src, "@tree_farm.lua"))
    setfenv(fn, env)
    local co = coroutine.create(fn)
    local deadline = self.time + (o.maxTime or 36000)
    local resumeArgs = pack(unpack(o.args or {}))
    local filter
    local result, err
    while true do
        local r = pack(coroutine.resume(co, unpack(resumeArgs, 1, resumeArgs.n)))
        if self.crashed then result = "crash"; break end
        if not r[1] then
            result, err = "error", tostring(r[2])
            break
        end
        if coroutine.status(co) == "dead" then result = "ok"; break end
        filter = r[2]
        local ev, why
        while true do
            if o.untilFn and o.untilFn(self) then why = "until"; break end
            ev, why = self:nextEvent(deadline)
            if not ev then break end
            if filter == nil or ev[1] == filter or ev[1] == "terminate" then break end
        end
        if not ev then result = why; break end
        resumeArgs = ev
    end
    self.disk.dead = true
    self.disk.crashAfter = nil
    self.crashAt = nil
    self.result, self.err = result, err
    return result, err
end

-- Installs the program files on the disk. o.notify (default true), o.cfg
-- (text of tree_farm.cfg, false = none), o.basehub (text or nil).
function T:install(o)
    o = o or {}
    local function read(p)
        local f = assert(io.open(ROOTDIR .. "/" .. p, "rb"))
        local x = f:read("*a"); f:close()
        return x
    end
    self.disk:put("tree_farm.lua", read("tree_farm/tree_farm.lua"))
    if o.notify ~= false then self.disk:put("notify.lua", read("libs/notify.lua")) end
    if o.cfg ~= false then self.disk:put("tree_farm.cfg", o.cfg or read("tree_farm/tree_farm.cfg")) end
    if o.basehub then self.disk:put("basehub.cfg", o.basehub) end
end

-- Writes setup and state as a finished setup would (state fields optional).
-- A spruce farm saves species = "spruce" (oak: no field).
function T:presetup(st)
    local F = self.farm
    local ser = self.disk:makeEnv().textutils.serialise
    local setup = { version = 1, home = { F.hx, F.hy, F.hz }, facing = F.facing, strips = F.N, length = F.L }
    if self.species ~= "oak" then setup.species = self.species end
    self.disk:put("tree_farm_setup", ser(setup))
    if st ~= false then
        st = st or {}
        local full = { phase = st.phase or "harvest", heading = st.heading or F.facing, trees = 0, treesLast = 0,
            planted = 0, plantedLast = 0, skipped = 0 }
        for k, v in pairs(st) do full[k] = v end
        self.disk:put("tree_farm_state", ser(full))
    end
end

function T:readTable(name)
    local txt = self.disk:get(name)
    if not txt then return nil end
    local f = loadstring("return " .. txt)
    if not f then return nil end
    setfenv(f, {})
    local ok, v = pcall(f)
    return ok and v or nil
end
function T:state() return self:readTable("tree_farm_state") end

-- Facing name of the turtle in the world.
function T:facingName() return FACINGS[self.turtle.f + 1] end

-- Commands of a kind since index i.
function T:countCmds(pred, from)
    local n = 0
    for i = from or 1, #self.cmdLog do if pred(self.cmdLog[i]) then n = n + 1 end end
    return n
end

-- notify snapshots sent on the hub channel.
function T:hubMessages(from)
    local r = {}
    for i = from or 1, #self.sent do
        if self.sent[i].ch == 4210 then r[#r + 1] = self.sent[i] end
    end
    return r
end

return T
