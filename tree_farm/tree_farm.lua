-- version: 1
-- tree_farm.lua: oak tree farm turtle. Harvests and replants a farm of
-- 2-wide strips between path columns, from a home block with a log chest
-- behind it and a chest on its left. Spec: docs/features/tree-farm-oak.md.
--
--   tree_farm          run (the first run asks the setup questions)
--   tree_farm setup    forget the farm and turtle home, and ask again
--
-- Files: tree_farm.cfg (delays, read at every start), tree_farm_setup
-- (written by setup), tree_farm_state (+ .tmp, runtime state), basehub.cfg
-- (optional, status hub alerts; see status_hub/README.md).
--
-- Q goes home and stops; Ctrl+T stops at once. Both are safe: the next start
-- finds its position by GPS and carries on.

local args = { ... }

if not turtle then
    print("tree_farm needs a turtle")
    return
end

local okNotify, notify = pcall(require, "notify")
if not okNotify then
    notify = setmetatable({ loop = function() while true do sleep(3600) end end },
        { __index = function() return function() end end })
end
notify.setup("tree_farm")

local VERSION = 1

-- Species table. v1 has only oak; every item and dig check reads SP.
local SPECIES = {
    oak = { sapling = "minecraft:oak_sapling", log = "minecraft:oak_log", leaves = "minecraft:oak_leaves" },
}
local SP = SPECIES.oak

-- Constants (not configurable) ------------------------------------------------
local MAX_CLIMB          = 16   -- highest the turtle climbs
local GPS_RETRY          = 30   -- s, retry without a usable GPS fix
local HOME_RETRY         = 30   -- s, retry for fuel, full or missing chest
local BLOCKED_RETRY      = 5    -- s, retry when blocked
local EDGE_SEARCH_RETRY  = 300  -- s, repeat the search for a way back in
local MIN_FREE_SLOTS     = 2    -- free slots in 4..16 needed before a fell
local MOVES_PER_TREE     = 14   -- fuel target estimate
local MAX_DIGS           = 16   -- digs on one step without moving = blocked
local CFG_DEFAULTS       = { plantDelay = 120, harvestDelay = 300 }
local CFG_MAX            = 3600
local PICKAXE            = "minecraft:diamond_pickaxe"
--------------------------------------------------------------------------------

local DIR = ""
if shell and shell.getRunningProgram then DIR = fs.getDir(shell.getRunningProgram()) end
local function path(name) return fs.combine(DIR, name) end
local CFG_FILE   = path("tree_farm.cfg")
local SETUP_FILE = path("tree_farm_setup")
local STATE_FILE = path("tree_farm_state")
local STATE_TMP  = path("tree_farm_state.tmp")

-- Errors used for control flow inside the worker (never leave it).
local function marker(name) return setmetatable({}, { __tostring = function() return "tree_farm: " .. name end }) end
local STOP    = marker("stop")      -- Q: stop where it is (or at home)
local RECOVER = marker("recover")   -- GPS mismatch or inconsistent readings: top of recovery
local PROGERR = marker("program error")
local REFILL  = marker("refill")    -- inside a route: go home and restart the run
local STOPRUN = marker("stop run")  -- inside a route: Q seen, go home and stop
local SHORT   = marker("short")     -- planting: saplings ran out after the one restock: finish

-- Directions ---------------------------------------------------------------------
-- World facings clockwise; FVEC = { dx, dz }.
local FACINGS = { "north", "east", "south", "west" }
local FVEC = { north = { 0, -1 }, east = { 1, 0 }, south = { 0, 1 }, west = { -1, 0 } }
-- Farm headings: 0 = F (+v), 1 = R (+u), 2 = B (-v), 3 = L (-u). HDV = { du, dv }.
local HDV = { [0] = { 0, 1 }, [1] = { 1, 0 }, [2] = { 0, -1 }, [3] = { -1, 0 } }

local function facingIndex(name)
    for i, f in ipairs(FACINGS) do if f == name then return i - 1 end end
end

-- Runtime -----------------------------------------------------------------------
local cfg, setup, state
local N, L, W, D            -- strips, strip length, highest u (3N), highest v (L+1)
local f0 = 0                -- setup facing index (world facing of F)
local hx, hy, hz = 0, 0, 0  -- home
local pos = { u = 0, v = 0, h = 0 }
local hd = 0                -- farm heading (a hint until hdKnown)
local hdKnown = false
local posKnown = false      -- a GPS fix has given the position this start
local leftFull = false      -- holding leftovers the full left chest could not take
local allowOutside = false  -- set while 8.3 / 8.5 run
local stopFlag, stopping = false, false
local statusText, nextText = "", ""
local raisedConds = {}
local noPlant = {}          -- squares that could not be planted this run
local progErrText
local returnMax, lowMark, departMin, fuelTarget, routeMoves = 0, 0, 0, 0, 0

-- Screen -------------------------------------------------------------------------
local TW = 39

local function wrapText(text, width, maxLines)
    local lines = {}
    for para in (tostring(text) .. "\n"):gmatch("([^\n]*)\n") do
        local line = ""
        for word in para:gmatch("%S+") do
            while #word > width do
                if line ~= "" then lines[#lines + 1] = line; line = "" end
                lines[#lines + 1] = word:sub(1, width)
                word = word:sub(width + 1)
            end
            if line == "" then line = word
            elseif #line + 1 + #word <= width then line = line .. " " .. word
            else lines[#lines + 1] = line; line = word end
        end
        if line ~= "" then lines[#lines + 1] = line end
    end
    while #lines > maxLines do table.remove(lines) end
    return lines
end

local function countItem(name, from, to)
    local n = 0
    for s = from or 1, to or 16 do
        local d = turtle.getItemDetail(s)
        if d and d.name == name then n = n + d.count end
    end
    return n
end

local function drawLine(y, text)
    term.setCursorPos(1, y)
    term.clearLine()
    text = tostring(text or "")
    if #text > TW then text = text:sub(1, TW) end
    term.write(text)
end

local function draw()
    if not state then return end
    local phase = string.upper(state.phase or "")
    local title = "Tree farm v" .. VERSION
    drawLine(1, title .. string.rep(" ", math.max(1, TW - #title - #phase)) .. phase)
    local p = ("Pos u=%d v=%d h=%d"):format(pos.u, pos.v, pos.h)
    if not posKnown then p = "Pos unknown (waiting for GPS)"
    elseif W and pos.h == 0 and pos.u % 3 == 0 and pos.u >= 0 and pos.u <= W then
        p = p .. "   Column " .. (pos.u / 3 + 1) .. "/" .. (N + 1)
    end
    drawLine(2, p)
    drawLine(3, ("Fuel %s   Slot1 %d   Logs %d"):format(tostring(turtle.getFuelLevel()),
        turtle.getItemCount(1), countItem(SP.log, 2, 16)))
    drawLine(4, "Saplings " .. countItem(SP.sapling))
    drawLine(5, ("Trees: %d (last run %d)"):format(state.trees or 0, state.treesLast or 0))
    drawLine(6, ("Planted last run: %d   Skipped: %d"):format(state.plantedLast or 0, state.skipped or 0))
    drawLine(7, leftFull and "Left chest full: make room in it" or "")
    drawLine(8, nextText)
    local lines = wrapText(statusText, TW, 3)
    for i = 1, 3 do drawLine(8 + i, lines[i] or "") end
    drawLine(12, "")
    drawLine(13, "Q: go home and stop   Ctrl+T: stop now")
end

-- The status lines hold a note (kept until replaced) or a problem being waited
-- for (problem = its condition key): resolved(key) removes a problem once the step, fix or
-- drop it was about succeeds.
local lastPrinted
local statusProblem = nil -- the condition key of the problem shown, if any
local function setStatus(text, problem, left)
    statusText = text or ""
    statusProblem = problem
    if state then
        draw()
    elseif statusText ~= "" then
        -- during setup (no farm screen yet): print each new message once,
        -- then count down on the line below it
        local shape = statusText:gsub("%d+", "#")
        if shape ~= lastPrinted then
            lastPrinted = shape
            print((statusText:gsub(" ?[Rr]etrying in %d+s%.?", "")))
        end
        if left then
            local _, y = term.getCursorPos()
            term.setCursorPos(1, y)
            term.clearLine()
            term.write("Retrying in " .. left .. "s (Ctrl+T stops)")
        end
    end
end

local function resolved(key)
    if statusProblem and statusProblem == key then
        statusProblem = nil
        statusText = ""
        draw()
    end
end

-- Alerts -------------------------------------------------------------------------
local function raise(key, sev, title, detail)
    raisedConds[key] = true
    notify.raise(key, sev, title, detail)
end

local function clearCond(key)
    resolved(key)
    if raisedConds[key] then
        raisedConds[key] = nil
        notify.clear(key)
    end
end

-- Files --------------------------------------------------------------------------
local function readTable(p)
    if not fs.exists(p) or fs.isDir(p) then return nil end
    local h = fs.open(p, "r")
    if not h then return nil end
    local text = h.readAll()
    h.close()
    local t = textutils.unserialise(text or "")
    if type(t) == "table" then return t end
    return nil
end

local function writeFile(p, text)
    local h, err = fs.open(p, "w")
    if not h then error("cannot write " .. p .. ": " .. tostring(err), 0) end
    h.write(text)
    h.close()
end

local function isInt(x, lo, hi) return type(x) == "number" and x == math.floor(x) and x >= lo and x <= hi end

local function validSetup(s)
    return type(s) == "table" and s.version == 1 and type(s.home) == "table"
        and isInt(s.home[1], -3e7, 3e7) and isInt(s.home[2], -4096, 4096) and isInt(s.home[3], -3e7, 3e7)
        and facingIndex(s.facing) ~= nil and isInt(s.strips, 1, 16) and isInt(s.length, 1, 64)
end

local PHASES = { harvest = true, wait_plant = true, plant = true, wait_harvest = true }

local function validState(s)
    if type(s) ~= "table" or not PHASES[s.phase] then return false end
    if s.returning ~= nil and s.returning ~= "done" and s.returning ~= "refill" then return false end
    if s.waitLeft ~= nil and type(s.waitLeft) ~= "number" then return false end
    if s.tree ~= nil and (type(s.tree) ~= "table" or type(s.tree[1]) ~= "number" or type(s.tree[2]) ~= "number") then
        return false
    end
    if s.probeLogs ~= nil then
        if type(s.probeLogs) ~= "table" then return false end
        for _, c in ipairs(s.probeLogs) do
            if type(c) ~= "table" or type(c[1]) ~= "number" or type(c[2]) ~= "number" then return false end
        end
    end
    if s.heading ~= nil and not facingIndex(s.heading) then return false end
    if s.skippedCells ~= nil then
        if type(s.skippedCells) ~= "table" then return false end
        for _, c in ipairs(s.skippedCells) do if type(c) ~= "string" then return false end end
    end
    if s.restocked ~= nil and type(s.restocked) ~= "boolean" then return false end
    for _, k in ipairs({ "trees", "treesLast", "planted", "plantedLast", "skipped" }) do
        if s[k] ~= nil and type(s[k]) ~= "number" then return false end
    end
    return true
end

local function freshState()
    return { phase = "harvest", heading = setup and setup.facing or nil, trees = 0, treesLast = 0,
             planted = 0, plantedLast = 0, skipped = 0 }
end

local function saveState()
    if not state or not setup then return end
    state.heading = FACINGS[(f0 + hd) % 4 + 1]
    writeFile(STATE_TMP, textutils.serialise(state))
    if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
    fs.move(STATE_TMP, STATE_FILE)
end

local function loadState()
    local s = readTable(STATE_FILE)
    if not validState(s) then s = readTable(STATE_TMP) end
    if not validState(s) then return nil end
    for _, k in ipairs({ "trees", "treesLast", "planted", "plantedLast", "skipped" }) do s[k] = s[k] or 0 end
    return s
end

-- Config: nil + message when it is bad.
local function loadConfig()
    local out = { plantDelay = CFG_DEFAULTS.plantDelay, harvestDelay = CFG_DEFAULTS.harvestDelay }
    if not fs.exists(CFG_FILE) or fs.isDir(CFG_FILE) then return out end
    local h = fs.open(CFG_FILE, "r")
    if not h then return nil, "tree_farm.cfg cannot be read" end
    local text = h.readAll() or ""
    h.close()
    local fn, err = load(text, "=tree_farm.cfg", "t", {})
    if not fn then return nil, "tree_farm.cfg: bad syntax: " .. tostring(err) end
    local ok, t = pcall(fn)
    if not ok then return nil, "tree_farm.cfg: " .. tostring(t) end
    if type(t) ~= "table" then return nil, "tree_farm.cfg must return a { ... } table" end
    for k, v in pairs(t) do
        if CFG_DEFAULTS[k] == nil then return nil, "tree_farm.cfg: unknown setting " .. tostring(k) end
        if type(v) ~= "number" then return nil, "tree_farm.cfg: " .. k .. " must be a number" end
        if not isInt(v, 0, CFG_MAX) then
            return nil, "tree_farm.cfg: " .. k .. " must be a whole number 0-" .. CFG_MAX .. " (seconds)"
        end
        out[k] = v
    end
    return out
end

-- Geometry -----------------------------------------------------------------------
local function initGeometry()
    N, L = setup.strips, setup.length
    W, D = 3 * N, L + 1
    f0 = facingIndex(setup.facing)
    hx, hy, hz = setup.home[1], setup.home[2], setup.home[3]
    returnMax = 3 * N + L + 1
    lowMark = returnMax + 2 * MAX_CLIMB + 20
    local out = (N + 1) * (L + 1) + 3 * N
    local back = 3 * N + ((N % 2 == 0) and (L + 1) or 0)
    routeMoves = out + back
    departMin = math.max(2 * lowMark, routeMoves + lowMark)
    fuelTarget = routeMoves + 2 * N * L * MOVES_PER_TREE + 200
end

local function inBounds(u, v) return u >= 0 and u <= W and v >= 0 and v <= D end
local function isPath(u, v) return inBounds(u, v) and (u % 3 == 0 or v == 0 or v == D) end
local function isTree(u, v) return inBounds(u, v) and not isPath(u, v) end
local function legal(u, v, h)
    if h == 0 then return inBounds(u, v) end
    return h >= 1 and h <= MAX_CLIMB and isTree(u, v)
end
local function oneOut(u, v, h)
    if h ~= 0 or inBounds(u, v) then return false end
    return ((u == -1 or u == W + 1) and v >= 0 and v <= D) or ((v == -1 or v == D + 1) and u >= 0 and u <= W)
end

local function vecs()
    local fwd = FVEC[FACINGS[f0 + 1]]
    local right = FVEC[FACINGS[(f0 + 1) % 4 + 1]]
    return fwd, right
end

local function toWorld(u, v, h)
    local fwd, right = vecs()
    return hx + u * right[1] + v * fwd[1], hy + h, hz + u * right[2] + v * fwd[2]
end

local function toFarm(p)
    local fwd, right = vecs()
    local dx, dz = p.x - hx, p.z - hz
    return { u = dx * right[1] + dz * right[2], v = dx * fwd[1] + dz * fwd[2], h = p.y - hy }
end

-- World delta (one horizontal block) -> farm heading.
local function deltaToHd(dx, dz)
    for i, f in ipairs(FACINGS) do
        local v = FVEC[f]
        if v[1] == dx and v[2] == dz then return (i - 1 - f0) % 4 end
    end
end

local function cellText(u, v, h)
    if h then return ("(%d,%d,%d)"):format(u, v, h) end
    return ("(%d,%d)"):format(u, v)
end

local function where()
    local x, y, z = toWorld(pos.u, pos.v, pos.h)
    return ("farm %s, world %d %d %d"):format(cellText(pos.u, pos.v, pos.h), x, y, z)
end

local function atHome() return hdKnown and pos.u == 0 and pos.v == 0 and pos.h == 0 end

local function programError(what)
    progErrText = "Program error: " .. what .. " (at " .. where() .. ")"
    notify.crit("tree_farm program error", progErrText)
    setStatus(progErrText)
    error(PROGERR, 0)
end

-- Waits ---------------------------------------------------------------------------
-- Every wait is a loop of sleep(1) that checks the stop flag. msg may hold %d
-- for the seconds left.
local function waitRetry(msg, secs, key)
    for left = secs, 1, -1 do
        if stopFlag then error(STOP, 0) end
        setStatus((msg:find("%d", 1, true) and msg:format(left)) or (msg .. " Retrying in " .. left .. "s"), key or "wait", left)
        sleep(1)
    end
    if stopFlag then error(STOP, 0) end
end

-- Inventory and fuel --------------------------------------------------------------
local function nameAt(s)
    local d = turtle.getItemDetail(s)
    return d and d.name
end
local function count(s) return turtle.getItemCount(s) end
local function sel(s) if turtle.getSelectedSlot() ~= s then turtle.select(s) end end
local function emptySlot(from, to)
    for s = from, to do if count(s) == 0 then return s end end
end

local function fuel() return turtle.getFuelLevel() end
local function unlimited() return turtle.getFuelLevel() == "unlimited" end

-- Burns oak logs one at a time from the slots in order until the tank holds target.
local function burnTo(target, slots)
    for _, s in ipairs(slots) do
        while fuel() < target and nameAt(s) == SP.log do
            sel(s)
            local before = fuel()
            if not turtle.refuel(1) or fuel() <= before then break end
        end
        if fuel() >= target then return true end
    end
    return fuel() >= target
end

local ALL_SLOTS = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 }
local COLLECTED = { 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 }
local COLLECTED_THEN_1 = { 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 1 }

local function logsHeld() return countItem(SP.log) end

-- Before every move: keep the tank at lowMark while logs last; with an empty
-- tank and no logs, wait for the user.
local function ensureMoveFuel(need)
    if unlimited() then return end
    need = need or 1
    local mark = math.max(lowMark, need)
    if fuel() < mark then burnTo(mark, ALL_SLOTS) end
    while fuel() < need do
        raise("fuel", "warn", "Out of fuel", "At " .. where() .. ". Put oak logs in slot 1.")
        waitRetry("Out of fuel: put oak logs in slot 1. Retrying in %ds", 5, "fuel")
        burnTo(math.max(mark, need), ALL_SLOTS)
    end
    clearCond("fuel")
end

-- GPS --------------------------------------------------------------------------------
local function nearInt(x) return type(x) == "number" and math.abs(x - math.floor(x + 0.5)) <= 0.1 end

local function locateOnce()
    for _ = 1, 2 do
        local x, y, z = gps.locate(2)
        if x and nearInt(x) and nearInt(y) and nearInt(z) then
            return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
        end
    end
end

local function hasWirelessModem()
    for _, side in ipairs(redstone.getSides()) do
        if peripheral.getType(side) == "modem" then
            local ok, w = pcall(peripheral.call, side, "isWireless")
            if ok and w then return true end
        end
    end
    return false
end

-- A valid fix; without one, does not move or turn and retries every GPS_RETRY s.
local function getFix()
    while true do
        local p = locateOnce()
        if p then
            clearCond("gps")
            return p
        end
        local here = (setup and posKnown) and where() or "my last place"
        if hasWirelessModem() then
            raise("gps", "warn", "No GPS fix", "Waiting in place at " .. here
                .. ". Check the GPS host computers are on and loaded.")
            waitRetry("No GPS fix, retrying in %ds. Check the GPS hosts.", GPS_RETRY, "gps")
        else
            raise("gps", "warn", "No GPS fix", "No ender modem on the turtle. Equip it: equip <slot> right.")
            waitRetry("No GPS fix: no ender modem on me. Equip it (equip <slot> right). Retrying in %ds", GPS_RETRY, "gps")
        end
    end
end

local function samePos(p, u, v, h)
    local x, y, z = toWorld(u, v, h)
    return p.x == x and p.y == y and p.z == z
end

local function mismatch(p)
    local x, y, z = toWorld(pos.u, pos.v, pos.h)
    setStatus(("GPS mismatch: expected (%d,%d,%d), got (%d,%d,%d)"):format(x, y, z, p.x, p.y, p.z))
    error(RECOVER, 0)
end

local function checkpoint()
    local p = getFix()
    if not samePos(p, pos.u, pos.v, pos.h) then mismatch(p) end
end

-- Turning, inspecting, digging -----------------------------------------------------
-- The heading (hint or measured) is rotated and saved on every turn.
local function turn(right)
    local ok
    if right then ok = turtle.turnRight() else ok = turtle.turnLeft() end
    if ok then
        hd = (hd + (right and 1 or 3)) % 4
        saveState()
        draw()
    end
    return ok
end

local function face(t)
    local tries = 0
    while hd ~= t do
        local d = (t - hd) % 4
        if not turn(d ~= 3) then
            tries = tries + 1
            if tries > 3 then programError("cannot turn") end
            sleep(1)
        end
    end
end

-- Name of the block in that direction ("f", "u", "d"), nil for air.
local function look(dir)
    local ok, data
    if dir == "u" then ok, data = turtle.inspectUp()
    elseif dir == "d" then ok, data = turtle.inspectDown()
    else ok, data = turtle.inspect() end
    if ok then return (type(data) == "table" and data.name) or "something" end
    return nil
end

local function diggable(name) return name == SP.log or name == SP.leaves end

-- The only dig: inspect first, dig only oak logs and leaves, slot 4 selected.
local function dig(dir)
    local name = look(dir)
    if not diggable(name) then return false, "not allowed" end
    sel(4)
    if dir == "u" then return turtle.digUp() elseif dir == "d" then return turtle.digDown() end
    return turtle.dig()
end

-- Moves ------------------------------------------------------------------------------
local function targetOf(dir)
    if dir == "u" then return pos.u, pos.v, pos.h + 1 end
    if dir == "d" then return pos.u, pos.v, pos.h - 1 end
    if dir == "b" then return pos.u - HDV[hd][1], pos.v - HDV[hd][2], pos.h end
    return pos.u + HDV[hd][1], pos.v + HDV[hd][2], pos.h
end

local function checkTarget(dir)
    if (dir == "f" or dir == "b") and not hdKnown then programError("move with unknown heading") end
    local u, v, h = targetOf(dir)
    if legal(u, v, h) or (allowOutside and oneOut(u, v, h)) then return u, v, h end
    programError("illegal move target " .. cellText(u, v, h))
end

local function rawMove(dir)
    if dir == "u" then return turtle.up() end
    if dir == "d" then return turtle.down() end
    if dir == "b" then return turtle.back() end
    return turtle.forward()
end

-- One guarded step with the blocked rule (section 7).
local function step(dir)
    local tu, tv, th = checkTarget(dir)
    local fails, digs = 0, 0
    while true do
        ensureMoveFuel()
        local name = look(dir)
        local problem
        if name == nil then
            local ok, err = rawMove(dir)
            if ok then
                pos.u, pos.v, pos.h = tu, tv, th
                clearCond("blocked")
                draw()
                return
            end
            if err ~= "Out of fuel" then problem = "something" end
        elseif diggable(name) then
            if digs >= MAX_DIGS then
                problem = name .. " (dug " .. MAX_DIGS .. " times)"
            else
                local ok, err = dig(dir)
                digs = digs + 1
                if not ok then problem = name .. " (" .. tostring(err) .. ")" end
            end
        else
            problem = name
        end
        if problem then
            fails = fails + 1
            local msg = ("Blocked at %s by %s. Remove it."):format(cellText(tu, tv, th), problem)
            if fails >= 2 then raise("blocked", "warn", "Turtle blocked", msg .. " (" .. where() .. ")") end
            waitRetry(msg .. " Retrying in %ds", BLOCKED_RETRY, "blocked")
            digs = 0
        end
    end
end

-- Routing over path cells: a shortest path (going home takes u + v moves).
-- Neighbours are tried down (-v) and left (-u) first, so of equal paths the
-- one that leaves a column downwards is used (3.3: down the column, then left).
local BFS_ORDER = { 2, 3, 0, 1 }
local function pathRoute(tu, tv)
    local key = function(u, v) return u * 1000 + v end
    local prev = { [key(pos.u, pos.v)] = false }
    local queue, qi = { { pos.u, pos.v } }, 1
    while queue[qi] do
        local c = queue[qi]; qi = qi + 1
        if c[1] == tu and c[2] == tv then break end
        for _, d in ipairs(BFS_ORDER) do
            local nu, nv = c[1] + HDV[d][1], c[2] + HDV[d][2]
            if isPath(nu, nv) and prev[key(nu, nv)] == nil then
                prev[key(nu, nv)] = c
                queue[#queue + 1] = { nu, nv }
            end
        end
    end
    local cells, c = {}, { tu, tv }
    if prev[key(tu, tv)] == nil then programError("no path to " .. cellText(tu, tv)) end
    while prev[key(c[1], c[2])] do
        table.insert(cells, 1, c)
        c = prev[key(c[1], c[2])]
    end
    return cells
end

local function goTo(tu, tv, beforeMove)
    if pos.h ~= 0 or not isPath(pos.u, pos.v) or not isPath(tu, tv) then
        programError("route from " .. cellText(pos.u, pos.v, pos.h) .. " to " .. cellText(tu, tv))
    end
    for _, c in ipairs(pathRoute(tu, tv)) do
        local d
        for i = 0, 3 do
            if pos.u + HDV[i][1] == c[1] and pos.v + HDV[i][2] == c[2] then d = i end
        end
        if beforeMove then beforeMove() end
        face(d)
        step("f")
    end
end

local function goHome() goTo(0, 0) end

-- Felling --------------------------------------------------------------------------
-- Climb the trunk (only oak logs), then back to h = 0. mode:
--   nil      felling: only through oak logs
--   "once"   recovery: the first time the block above is air or oak leaves,
--            move up one (digging the leaves) and look again (a reboot
--            between "dig up" and "move up"; leaves may have grown into the gap)
--   "tree"   the saved tree square of an interrupted fell: also climb through
--            air and oak leaves until a log is found (the turtle was broken and
--            replaced while high in the trunk, leaving a gap of any height that
--            leaves may have grown into), then as "once".
-- Recovery climbs stop at anything else (cobblestone ceiling, bee nest...) or
-- MAX_CLIMB; felling (nil) stops at leaves too.
local function climbColumn(mode)
    local airUsed = (mode == nil)
    local foundLog = (mode ~= "tree")
    while pos.h < MAX_CLIMB do
        local name = look("u")
        local gap = name == nil or (mode ~= nil and name == SP.leaves)
        if name == SP.log then
            foundLog = true
            step("u")
        elseif gap and not foundLog then
            step("u")
        elseif gap and not airUsed then
            airUsed = true
            step("u")
        else
            break
        end
    end
    if pos.h >= MAX_CLIMB and look("u") == SP.log then
        setStatus("Tree taller than " .. MAX_CLIMB .. " at " .. cellText(pos.u, pos.v))
    end
    while pos.h > 0 do step("d") end
end

-- From the path cell, facing tree square (tu, tv) with a log in it.
local function fell(tu, tv)
    state.tree = { tu, tv }
    saveState()
    step("f")
    climbColumn(nil)
    face((hd + 2) % 4)
    step("f")
    state.tree = nil
    state.trees = (state.trees or 0) + 1
    saveState()
end

local function columnOf(tu) return (tu % 3 == 1) and tu - 1 or tu + 1 end

-- Recovery step 7: finish a possible floating trunk in a tree square
-- (saved: it is the saved `tree` of an interrupted fell).
local function checkTree(tu, tv, saved)
    if not isTree(tu, tv) then return end
    local cu = columnOf(tu)
    goTo(cu, tv)
    face(cu < tu and 1 or 3)
    local name = look("f")
    if name == SP.log then
        fell(tu, tv)
    elseif name == nil or name == SP.leaves then
        step("f")
        climbColumn(saved and "tree" or "once")
        face((hd + 2) % 4)
        step("f")
    end
end

-- Home routine (section 10) -----------------------------------------------------------
local function chestOk() return peripheral.hasType("front", "inventory") == true end

local function chestWait(title)
    raise("chest", "warn", title, "At home (" .. where() .. "). " .. title .. ": fix the chest.")
    waitRetry(title .. ". Fix it; retrying in %ds", HOME_RETRY, "chest")
end

local function needChest(missing)
    while not chestOk() do chestWait(missing) end
end

-- Drops the whole slot into the chest in front (never into the open).
local function dropSlot(s, missing, full)
    while count(s) > 0 do
        needChest(missing)
        sel(s)
        local before = count(s)
        local ok = turtle.drop()
        if not ok or count(s) >= before then chestWait(full) else resolved("chest") end
    end
end

local LEFT_MISSING, LEFT_FULL = "No chest on my left", "Left chest full"
local LOG_MISSING, LOG_FULL = "No log chest behind me", "Log chest full"

local function saplingsFull()
    return nameAt(2) == SP.sapling and count(2) >= 64 and nameAt(3) == SP.sapling and count(3) >= 64
end

-- Moves the selected slot's saplings into slots 2, then 3.
local function stowSaplings(s)
    sel(s)
    if count(2) < 64 then turtle.transferTo(2) end
    if count(s) > 0 and count(3) < 64 then turtle.transferTo(3) end
end

local topUpNote -- why the last top-up got no saplings (for "No saplings")

-- Left chest full (user decision after the first playtest): the turtle does not
-- wait for room. It keeps what the chest cannot take ("leftovers", in slots
-- 4..16), keeps farming and keeps the chest alert raised; it tries again at
-- every home visit and every HOME_RETRY s while waiting at home. It waits only
-- when fewer than MIN_FREE_SLOTS of slots 4..16 are empty (almost full), which
-- is also when a harvest would return for room, so this cannot loop.

local function freeSlots()
    local n = 0
    for s = 4, 16 do if count(s) == 0 then n = n + 1 end end
    return n
end

-- Drops a slot into the left chest (facing it) as far as it takes; false if
-- the chest is full. A missing chest is still waited for.
local function dropLeft(s)
    while count(s) > 0 do
        needChest(LEFT_MISSING)
        sel(s)
        local before = count(s)
        local ok = turtle.drop()
        if not ok or count(s) >= before then return false end
        resolved("chest")
    end
    return true
end

local function keeper(s) return s == 1 or ((s == 2 or s == 3) and nameAt(s) == SP.sapling) end

-- Everything but fuel logs and slot 2/3 saplings into the left chest (facing it).
-- Returns true when all of it went in.
local function unloadLeft()
    for s = 2, 16 do
        if count(s) > 0 and not keeper(s) and not dropLeft(s) then return false end
    end
    return true
end

local function leftFullNote()
    local stacks = 0
    for s = 2, 16 do if count(s) > 0 and not keeper(s) then stacks = stacks + 1 end end
    raise("chest", "warn", LEFT_FULL, ("At home (%s). The left chest is full: I keep %d stacks and farm on. "
        .. "Make room in it; I wait only when my inventory is almost full."):format(where(), stacks))
end

local function topUp()
    topUpNote = nil
    while not saplingsFull() do
        local e = emptySlot(4, 16)
        if not e then return end
        needChest(LEFT_MISSING)
        sel(e)
        if not turtle.suck() then
            if countItem(SP.sapling) == 0 then topUpNote = "Put oak saplings in the left chest." end
            return
        end
        local got = nameAt(e)
        if got == SP.sapling then
            stowSaplings(e)
            if count(e) > 0 then
                dropLeft(e) -- what does not go back is kept
                return
            end
        else
            dropLeft(e)
            setStatus("Left chest gave " .. tostring(got) .. ", trying later")
            topUpNote = "Left chest gave " .. tostring(got) .. " first: remove it."
            return
        end
    end
end

local function homeRoutine()
    if not atHome() then programError("home routine away from home") end
    nextText = "At home"
    draw()
    -- 1. junk out of slot 1
    local n1 = nameAt(1)
    if n1 and n1 ~= SP.log then
        local e = emptySlot(4, 16)
        if e then
            sel(1)
            turtle.transferTo(e)
        end
        if count(1) > 0 then
            face(3)
            dropSlot(1, LEFT_MISSING, LEFT_FULL)
        end
    end
    -- 2. slot 1 to 64 logs, then burn collected logs toward fuelTarget
    for s = 2, 16 do
        if count(1) >= 64 then break end
        if nameAt(s) == SP.log then
            sel(s)
            turtle.transferTo(1, 64 - count(1))
        end
    end
    if not unlimited() then
        local limit = turtle.getFuelLimit()
        local target = fuelTarget
        if type(limit) == "number" and target > limit then target = limit end
        if target < departMin then target = departMin end
        burnTo(target, COLLECTED)
    end
    -- 3. logs into the log chest
    face(2)
    needChest(LOG_MISSING)
    for s = 2, 16 do
        if nameAt(s) == SP.log then dropSlot(s, LOG_MISSING, LOG_FULL) end
    end
    -- 4. left chest: slots 2 and 3 hold only saplings, then top up
    face(3)
    needChest(LEFT_MISSING)
    for _, s in ipairs({ 2, 3 }) do
        local nm = nameAt(s)
        if nm and nm ~= SP.sapling then
            local e = emptySlot(4, 16)
            if e then
                sel(s)
                turtle.transferTo(e)
            end
            if count(s) > 0 then dropSlot(s, LEFT_MISSING, LEFT_FULL) end
        end
    end
    for s = 4, 16 do
        if nameAt(s) == SP.sapling then stowSaplings(s) end
    end
    topUp()
    -- 5. everything else into the left chest; a full chest is waited for only
    -- when the turtle is almost full
    local allIn = unloadLeft()
    while not allIn and freeSlots() < MIN_FREE_SLOTS do
        chestWait(LEFT_FULL)
        allIn = unloadLeft()
    end
    leftFull = not allIn
    if leftFull then leftFullNote() else clearCond("chest") end
    -- 6.
    face(0)
    sel(4)
    nextText = ""
    draw()
end

-- 8.5 Getting back inside ---------------------------------------------------------
local function inwardDir()
    for d = 0, 3 do
        if inBounds(pos.u + HDV[d][1], pos.v + HDV[d][2]) then return d end
    end
end

-- One forward move while outside (no blocked rule): only into air, after
-- digging oak leaves or logs. Takes a fix after the move.
local function outsideForward(tu, tv)
    local n = look("f")
    if diggable(n) then dig("f"); n = look("f") end
    if n ~= nil then return false end
    ensureMoveFuel()
    if not turtle.forward() then return false end
    pos.u, pos.v, pos.h = tu, tv, 0
    draw()
    local p = getFix()
    if not samePos(p, tu, tv, 0) then mismatch(p) end
    return true
end

local function tryInward()
    local d = inwardDir()
    if not d then return false end
    face(d)
    return outsideForward(pos.u + HDV[d][1], pos.v + HDV[d][2])
end

local function tryAlong(d)
    local tu, tv = pos.u + HDV[d][1], pos.v + HDV[d][2]
    if not oneOut(tu, tv, 0) then return false end -- end of that edge
    face(d)
    return outsideForward(tu, tv)
end

-- B step 2: up to 3 cells to each side, trying the inward step after each.
local function edgeSearch()
    local inD = inwardDir()
    for _, side in ipairs({ (inD + 1) % 4, (inD + 3) % 4 }) do
        local n = 0
        for _ = 1, 3 do
            if not tryAlong(side) then break end
            n = n + 1
            if tryInward() then return true end
        end
        for _ = 1, n do
            if not tryAlong((side + 2) % 4) then return false end -- this cell is the new start
        end
    end
    return false
end

local OUTSIDE_MSG = "Cannot get back into the farm. Clear the way."

local function getBackB()
    allowOutside = true
    if tryInward() or edgeSearch() then
        clearCond("outside")
        return
    end
    raise("outside", "crit", "Turtle outside farm", OUTSIDE_MSG .. " At " .. where() .. ".")
    local lastSearch = os.clock()
    while true do
        waitRetry(OUTSIDE_MSG .. " Retrying in %ds", BLOCKED_RETRY, "outside")
        if tryInward() then break end
        if os.clock() - lastSearch >= EDGE_SEARCH_RETRY then
            if edgeSearch() then break end
            lastSearch = os.clock()
        end
    end
    clearCond("outside")
end

-- Reverses the single move of A with back(); never gives up.
local function reverseBack()
    local first = true
    while true do
        ensureMoveFuel()
        if turtle.back() then
            resolved("outside")
            return
        end
        if first then
            raise("outside", "crit", "Turtle outside farm",
                "Cannot step back at " .. where() .. ": something is in the way. Clear it.")
            first = false
        end
        waitRetry("Cannot step back: something is in the way. Clear it. Retrying in %ds", BLOCKED_RETRY, "outside")
    end
end

local function inconsistent()
    raise("gps", "warn", "GPS readings inconsistent", "Check the GPS host coordinates. At " .. where() .. ".")
    setStatus("GPS readings inconsistent")
end

-- A: started up one block outside, heading not measured. p = the fix there.
local function getBackA(p)
    allowOutside = true
    while true do
        local inward, along = {}, {}
        for d = 0, 3 do
            local tu, tv = pos.u + HDV[d][1], pos.v + HDV[d][2]
            if inBounds(tu, tv) then inward[#inward + 1] = d
            elseif oneOut(tu, tv, 0) then along[#along + 1] = d end -- outward and past-corner are skipped
        end
        for _, d in ipairs(along) do inward[#inward + 1] = d end
        local moved = false
        for _, d in ipairs(inward) do
            face(d)
            local n = look("f")
            if diggable(n) then dig("f"); n = look("f") end
            if n == nil then
                ensureMoveFuel()
                if turtle.forward() then moved = true; break end
            end
        end
        if moved then
            local q = getFix()
            local dx, dy, dz = q.x - p.x, q.y - p.y, q.z - p.z
            if dy ~= 0 or math.abs(dx) + math.abs(dz) ~= 1 then
                inconsistent()
                reverseBack()
                waitRetry("GPS readings inconsistent. Check the GPS hosts. Retrying in %ds", GPS_RETRY, "gps")
                error(RECOVER, 0)
            end
            hd = deltaToHd(dx, dz)
            hdKnown = true
            saveState()
            pos = toFarm(q)
            draw()
            if inBounds(pos.u, pos.v) then
                clearCond("outside")
                return
            end
            if not oneOut(pos.u, pos.v, pos.h) then
                reverseBack()
                pos = toFarm(p)
                local r = getFix()
                if not samePos(r, pos.u, pos.v, pos.h) then mismatch(r) end
            end
            getBackB()
            return
        end
        raise("outside", "crit", "Turtle outside farm", OUTSIDE_MSG .. " At " .. where() .. ".")
        waitRetry(OUTSIDE_MSG .. " Retrying in %ds", BLOCKED_RETRY, "outside")
    end
end

-- 8.3 Heading probe -------------------------------------------------------------------
local function addProbeLog(u, v)
    state.probeLogs = state.probeLogs or {}
    for _, c in ipairs(state.probeLogs) do if c[1] == u and c[2] == v then return end end
    table.insert(state.probeLogs, { u, v })
    saveState()
end

local function probe()
    local origin = getFix()
    local o = toFarm(origin)
    pos = o
    allowOutside = true
    local fails = 0
    while true do
        ensureMoveFuel(2)
        local seen = {}
        for _ = 1, 4 do
            seen[hd] = look("f") or "air"
            turn(true)
        end
        local cands = {}
        for d = 0, 3 do
            local name = seen[d]
            if name == "air" or diggable(name) then
                local tu, tv = o.u + HDV[d][1], o.v + HDV[d][2]
                cands[#cands + 1] = { d = d, inF = inBounds(tu, tv) and 0 or 1,
                    rank = (name == "air" and 0) or (name == SP.leaves and 1) or 2, path = isPath(tu, tv) and 0 or 1 }
            end
        end
        table.sort(cands, function(a, b)
            if a.inF ~= b.inF then return a.inF < b.inF end
            if a.rank ~= b.rank then return a.rank < b.rank end
            if a.path ~= b.path then return a.path < b.path end
            return a.d < b.d
        end)
        local moved = false
        for _, c in ipairs(cands) do
            face(c.d)
            local name = look("f")
            if name == SP.leaves then
                dig("f")
            elseif name == SP.log then
                addProbeLog(o.u, o.v)
                dig("f")
            end
            if look("f") == nil then
                face((hd + 2) % 4)
                ensureMoveFuel(2)
                if turtle.back() then moved = true; break end
            end
        end
        if moved then
            clearCond("blocked")
            local p = getFix()
            local dx, dy, dz = origin.x - p.x, origin.y - p.y, origin.z - p.z
            if dy ~= 0 or math.abs(dx) + math.abs(dz) ~= 1 then
                inconsistent()
                local n = look("f")
                if diggable(n) then dig("f"); n = look("f") end
                if n == nil then ensureMoveFuel(); turtle.forward() end
                waitRetry("GPS readings inconsistent. Check the GPS hosts. Retrying in %ds", GPS_RETRY, "gps")
                error(RECOVER, 0)
            end
            hd = deltaToHd(dx, dz)
            hdKnown = true
            saveState()
            pos = toFarm(p)
            draw()
            if inBounds(pos.u, pos.v) then return end
            -- one block outside: step back inside (facing the origin)
            local n = look("f")
            if diggable(n) then dig("f"); n = look("f") end
            local back = false
            if n == nil then
                ensureMoveFuel()
                back = turtle.forward()
            end
            if back then
                pos = { u = o.u, v = o.v, h = 0 }
                draw()
                local q = getFix()
                if not samePos(q, o.u, o.v, 0) then mismatch(q) end
                return
            end
            getBackB()
            return
        end
        fails = fails + 1
        local msg = "Blocked at " .. cellText(o.u, o.v, o.h) .. ": no free cell around me to find my heading. "
            .. "Clear one."
        if fails >= 2 then raise("blocked", "warn", "Turtle blocked", msg .. " (" .. where() .. ")") end
        waitRetry(msg .. " Retrying in %ds", BLOCKED_RETRY, "blocked")
    end
end

-- 8.4 Recovery -------------------------------------------------------------------------
local function recovery()
    hdKnown = false
    allowOutside = false
    nextText = "Finding my position"
    draw()
    local outside = false
    while true do
        local p = getFix()
        pos = toFarm(p)
        posKnown = true
        draw()
        if legal(pos.u, pos.v, pos.h) then break end
        if oneOut(pos.u, pos.v, pos.h) then
            getBackA(p)
            outside = true
            break
        end
        local msg = ("Outside the farm at %d %d %d. Put me back home. At home? Check GPS hosts or tree_farm setup.")
            :format(p.x, p.y, p.z)
        raise("outside", "crit", "Turtle outside farm", ("I am outside the farm at %d %d %d. Put me back at home. "
            .. "If I am at home, the GPS host coordinates are wrong or the farm moved: check the hosts, "
            .. "or run tree_farm setup."):format(p.x, p.y, p.z))
        waitRetry(msg .. " Again in %ds", GPS_RETRY, "outside")
    end
    clearCond("outside")
    if not outside then
        if isTree(pos.u, pos.v) then
            local saved = state.tree and state.tree[1] == pos.u and state.tree[2] == pos.v
            climbColumn(saved and "tree" or "once")
            if saved then
                state.tree = nil
                saveState()
            end
        end
        probe()
    end
    allowOutside = false
    if isTree(pos.u, pos.v) then
        face(columnOf(pos.u) < pos.u and 3 or 1)
        step("f")
    end
    if state.tree then
        local t = state.tree
        checkTree(t[1], t[2], true)
        state.tree = nil
        saveState()
    end
    if state.probeLogs and #state.probeLogs > 0 then
        for _, c in ipairs(state.probeLogs) do
            for d = 0, 3 do checkTree(c[1] + HDV[d][1], c[2] + HDV[d][2]) end
        end
        state.probeLogs = nil
        saveState()
    end
    if stopFlag then setStatus("Stopping at home") end
    goHome()
    checkpoint()
    homeRoutine()
    setStatus("")
end

-- Route (3.3) -----------------------------------------------------------------------------
local function checkStop()
    if stopFlag and not stopping then
        stopping = true
        setStatus("Stopping at home")
        error(STOPRUN, 0)
    end
end

local function outOfFuelForRun()
    if unlimited() then return false end
    if fuel() < lowMark then burnTo(lowMark, ALL_SLOTS) end
    return fuel() < lowMark and logsHeld() == 0
end

local function routeMove(d)
    checkStop()
    if outOfFuelForRun() then error(REFILL, 0) end
    face(d)
    step("f")
end

local function saplingSlot()
    if nameAt(2) == SP.sapling then return 2 end
    if nameAt(3) == SP.sapling then return 3 end
    for s = 1, 16 do if nameAt(s) == SP.sapling then return s end end
end

-- Counts a skipped square once per run, also across a restart or a reboot.
local function skip(tu, tv, name)
    local k = tu .. "," .. tv
    state.skippedCells = state.skippedCells or {}
    local seen = false
    for _, c in ipairs(state.skippedCells) do if c == k then seen = true end end
    if not seen then
        table.insert(state.skippedCells, k)
        state.skipped = #state.skippedCells
        saveState()
    end
    setStatus("Skipped " .. cellText(tu, tv) .. ": " .. tostring(name))
end

local function harvestSquare(tu, tv)
    local name = look("f")
    if name == SP.log then
        local free = 0
        for s = 4, 16 do if count(s) == 0 then free = free + 1 end end
        if free < MIN_FREE_SLOTS or outOfFuelForRun() then error(REFILL, 0) end
        fell(tu, tv)
    elseif name == nil or name == SP.sapling or name == SP.leaves then
        -- nothing
    else
        skip(tu, tv, name)
    end
end

local function plantSquare(tu, tv)
    local name = look("f")
    if name == SP.leaves then
        dig("f")
        name = look("f")
    end
    if name == nil then
        local k = tu .. "," .. tv
        if noPlant[k] then return end
        local s = saplingSlot()
        if not s then
            if state.restocked then error(SHORT, 0) end -- at most one restock return per plant phase
            state.restocked = true
            error(REFILL, 0)
        end
        sel(s)
        turtle.place()
        if look("f") == SP.sapling then
            state.planted = (state.planted or 0) + 1
            saveState()
        else
            noPlant[k] = true
            setStatus("Could not plant at " .. cellText(tu, tv))
        end
    elseif name == SP.sapling or name == SP.log then
        -- leave it
    else
        skip(tu, tv, name)
    end
end

local function doSquare(tu, tv, kind, d)
    checkStop()
    face(d)
    if kind == "harvest" then harvestSquare(tu, tv) else plantSquare(tu, tv) end
end

local function routeBody(kind)
    for k = 0, N do
        local u = 3 * k
        local v0, v1, dv, dh = 0, D, 1, 0
        if k % 2 == 1 then v0, v1, dv, dh = D, 0, -1, 2 end
        if pos.u ~= u or pos.v ~= v0 or pos.h ~= 0 then programError("route out of step") end
        checkpoint()
        for v = v0 + dv, v1 - dv, dv do
            routeMove(dh)
            if u > 0 then doSquare(u - 1, v, kind, 3) end
            if u < W then doSquare(u + 1, v, kind, 1) end
        end
        routeMove(dh)
        if k < N then
            for _ = 1, 3 do routeMove(1) end
        end
    end
end

-- Runs one route from home and comes back; returns "done" or "refill".
local function runRoute(kind)
    nextText = (kind == "harvest") and "Harvesting" or "Planting"
    setStatus("")
    local ok, e = pcall(routeBody, kind)
    local why
    if ok then why = "done"
    elseif e == REFILL then why = "refill"
    elseif e == STOPRUN then why = "stop"
    elseif e == SHORT then
        why = "done"
        setStatus("Saplings ran out again: the rest is left for the next cycle. Put oak saplings in the left chest.")
    else error(e, 0) end
    if why ~= "stop" then
        state.returning = why
        saveState()
    end
    goHome()
    checkpoint()
    homeRoutine()
    if why == "stop" then error(STOP, 0) end
    return why
end

-- Cycle (6) ---------------------------------------------------------------------------------
local function advance(from)
    if from == "harvest" then
        state.treesLast, state.trees = state.trees or 0, 0
        state.phase, state.waitLeft = "wait_plant", cfg.plantDelay
    elseif from == "plant" then
        state.plantedLast, state.planted = state.planted or 0, 0
        state.phase, state.waitLeft = "wait_harvest", cfg.harvestDelay
    elseif from == "wait_plant" then
        state.phase, state.waitLeft, state.skipped, state.skippedCells, state.restocked = "plant", nil, 0, nil, nil
        noPlant = {}
    else
        state.phase, state.waitLeft, state.skipped, state.skippedCells, state.restocked = "harvest", nil, 0, nil, nil
        noPlant = {}
    end
    state.returning = nil
    saveState()
    draw()
end

local function departFuel()
    if unlimited() then return end
    while fuel() < departMin do
        burnTo(departMin, COLLECTED_THEN_1)
        if fuel() >= departMin then break end
        raise("fuel", "warn", "Out of fuel", "Low fuel at home: " .. fuel() .. " of " .. departMin
            .. " needed for a run. Put oak logs in slot 1.")
        waitRetry("Low fuel: put oak logs in slot 1. Retrying in %ds", HOME_RETRY, "fuel")
    end
    clearCond("fuel")
end

local function departure(kind)
    if stopFlag then error(STOP, 0) end
    homeRoutine()
    checkpoint()
    departFuel()
    if kind == "plant" and countItem(SP.sapling) == 0 then return false end
    return true
end

local function countdown()
    local what = (state.phase == "wait_plant") and "plant" or "harvest"
    state.waitLeft = state.waitLeft or 0
    local sinceTry = 0
    while state.waitLeft > 0 do
        if leftFull and sinceTry >= HOME_RETRY and atHome() then
            -- try the full left chest again (a missing one is left for the next home routine)
            sinceTry = 0
            face(3)
            if chestOk() and unloadLeft() then
                leftFull = false
                clearCond("chest")
            end
            face(0)
            sel(4)
        end
        sinceTry = sinceTry + 1
        nextText = ("Next: %s in %d:%02d"):format(what, math.floor(state.waitLeft / 60), state.waitLeft % 60)
        draw()
        if stopFlag then
            saveState()
            error(STOP, 0)
        end
        sleep(1)
        state.waitLeft = state.waitLeft - 1
        if state.waitLeft % 5 == 0 then saveState() end
    end
end

local function cycle()
    while true do
        local ph = state.phase
        if ph == "harvest" or ph == "plant" then
            if departure(ph) then
                state.returning = nil
                saveState()
                if runRoute(ph) == "done" then advance(ph) end
            else
                setStatus("No saplings: planting skipped. " .. (topUpNote or "Put oak saplings in the left chest."))
                advance("plant")
            end
        else
            countdown()
            advance(ph)
        end
    end
end

-- Program structure (11.1) ------------------------------------------------------------------
local finalText

local function worker()
    term.clear()
    local needRecovery = not hdKnown
    while true do
        local ok, e = pcall(function()
            if needRecovery then
                recovery()
                needRecovery = false
                if stopFlag then error(STOP, 0) end
                if (state.phase == "harvest" or state.phase == "plant") and state.returning == "done" then
                    advance(state.phase)
                end
            end
            cycle()
        end)
        if ok then return end
        if e == RECOVER then
            needRecovery = true
            hdKnown = false
        elseif e == STOP or e == STOPRUN then
            if not posKnown then finalText = "Stopped before finding my position. Run tree_farm to resume."
            elseif atHome() then finalText = "Stopped at home. Run tree_farm to resume."
            else finalText = "Stopped at " .. where() .. ", not at home. Run tree_farm to resume." end
            return
        elseif e == PROGERR then
            finalText = progErrText
            return
        else
            error(e, 0)
        end
    end
end

local function keyListener()
    while true do
        local _, key = os.pullEvent("key")
        if key == keys.q then stopFlag = true end
    end
end

-- First-run setup (5) ----------------------------------------------------------------------
local function ask(prompt, lo, hi, default)
    while true do
        write(prompt .. " [" .. default .. "]: ")
        local line = read()
        if line == nil then line = "" end
        line = line:gsub("^%s+", ""):gsub("%s+$", "")
        if line == "" then return default end
        local n = tonumber(line)
        if n and n == math.floor(n) and n >= lo and n <= hi then return n end
        print("Please enter a whole number " .. lo .. "-" .. hi .. ".")
    end
end

local function pressEnter(msg)
    print(msg)
    write("Press Enter when done. ")
    read()
end


local function runSetup()
    term.clear()
    term.setCursorPos(1, 1)
    print("Tree farm setup")
    -- 1. equipment
    local missing = {}
    if not hasWirelessModem() then missing[#missing + 1] = "an ender (wireless) modem" end
    if turtle.getEquippedLeft and turtle.getEquippedRight then
        local l, r = turtle.getEquippedLeft(), turtle.getEquippedRight()
        if not ((l and l.name == PICKAXE) or (r and r.name == PICKAXE)) then
            missing[#missing + 1] = "a diamond pickaxe"
        end
    end
    if #missing > 0 then
        print("Missing: " .. table.concat(missing, " and ") .. ". Equip it (see the README) and run tree_farm again.")
        return false
    end
    local nc = notify.config()
    if type(nc) == "table" then
        if not nc.found then
            print("Note: no basehub.cfg, so alerts use channel 4210 and an empty key.")
        elseif nc.problem then
            print("Note: basehub.cfg " .. tostring(nc.problem) .. ".")
        end
    end
    while true do
        -- 2. size
        local strips = ask("Number of strips (1-16)", 1, 16, 4)
        local length = ask("Strip length, saplings in a row, not counting end paths (1-64)", 1, 64, 14)
        print(("Farm is %d wide x %d deep including paths"):format(3 * strips + 1, length + 2))
        -- 3. chests (behind, then left), then face front again
        while true do
            turtle.turnRight(); turtle.turnRight()
            local behind = chestOk()
            turtle.turnRight()
            local left = chestOk()
            turtle.turnRight()
            if behind and left then break end
            local m = {}
            if not behind then m[#m + 1] = "no chest behind me (logs)" end
            if not left then m[#m + 1] = "no chest on my left (saplings and the rest)" end
            pressEnter("Problem: " .. table.concat(m, ", ") .. ". First check I am on the home block, facing into "
                .. "the farm (up the first path); if not, press Ctrl+T, place me so and run tree_farm again. "
                .. "Otherwise place the chest at my height.")
        end
        -- 4. fuel
        while not unlimited() and fuel() < 2 do
            burnTo(2, ALL_SLOTS)
            if fuel() < 2 then pressEnter("I need fuel: put oak logs in slot 1.") end
        end
        -- 5. facing from two GPS fixes
        local facing, p0
        while not facing do
            p0 = getFix()
            local n = look("f")
            if diggable(n) then dig("f"); n = look("f") end
            if n ~= nil then
                pressEnter("Something is in front of me (" .. n .. "). Clear the first path block.")
            elseif not turtle.forward() then
                pressEnter("I cannot move forward. Clear the first path block.")
            else
                local p1 = getFix()
                while not turtle.back() do
                    print("Cannot move back home: clear the home block.")
                    sleep(1)
                end
                local dx, dy, dz = p1.x - p0.x, p1.y - p0.y, p1.z - p0.z
                if dy == 0 and math.abs(dx) + math.abs(dz) == 1 then
                    for _, f in ipairs(FACINGS) do
                        if FVEC[f][1] == dx and FVEC[f][2] == dz then facing = f end
                    end
                else
                    pressEnter("GPS readings inconsistent, check host coordinates.")
                end
            end
        end
        -- 6. confirm
        print(("Home %d %d %d, facing %s."):format(p0.x, p0.y, p0.z, facing))
        write("Correct? (y/n): ")
        local a = (read() or ""):lower()
        if a:sub(1, 1) == "y" then
            setup = { version = 1, home = { p0.x, p0.y, p0.z }, facing = facing, strips = strips, length = length }
            writeFile(SETUP_FILE, textutils.serialise(setup))
            initGeometry()
            state = freshState()
            hd, hdKnown, posKnown = 0, true, true
            pos = { u = 0, v = 0, h = 0 }
            saveState()
            return true
        end
        print("Setup again.")
    end
end

-- Main ---------------------------------------------------------------------------------------
local function main()
    local err
    cfg, err = loadConfig()
    if not cfg then
        print(err)
        print("Fix tree_farm.cfg, then run tree_farm.")
        notify.crit("tree_farm bad config", err)
        return
    end
    if args[1] == "setup" then
        for _, p in ipairs({ SETUP_FILE, STATE_FILE, STATE_TMP }) do
            if fs.exists(p) then fs.delete(p) end
        end
    end
    setup = readTable(SETUP_FILE)
    if not validSetup(setup) then
        setup = nil
        if not runSetup() then return end
    else
        initGeometry()
        state = loadState()
        if not state then
            state = freshState()
        end
        hd = (facingIndex(state.heading or setup.facing) - f0) % 4
        hdKnown = false
    end
    parallel.waitForAny(worker, keyListener, notify.loop)
    term.clear()
    term.setCursorPos(1, 1)
    if finalText then print(finalText) end
end

local ok, err = pcall(main)
if not ok then
    if tostring(err):find("Terminated", 1, true) then
        term.clear()
        term.setCursorPos(1, 1)
        print("Stopped. Run tree_farm to resume.")
        return
    end
    notify.crit("tree_farm error", tostring(err))
    error(err, 0)
end
