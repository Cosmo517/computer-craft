-- version: 2
local args             = { ... } -- `super_smelter setup` re-runs the chest picker

-- Base alerts to the status hub (works without notify.lua or a modem)
local okNotify, notify = pcall(require, "notify")
if not okNotify then
    notify = setmetatable({ loop = function() while true do sleep(3600) end end },
        { __index = function() return function() end end })
end
notify.setup("smelter")

local CONFIG_FILE      = "smelter.cfg"
local SETUP_FILE       = "smelter_setup" -- chest/monitor names chosen by the setup wizard
local STATS_FILE       = "smelter_stats"
local STATE_FILE       = "smelter_state" -- fuel commitments + jam blacklist
local LOG_FILE         = "smelter.log"

local SLOT_INPUT       = 1
local SLOT_FUEL        = 2
local SLOT_OUTPUT      = 3

local TIME_REGULAR     = 10
local TIME_FAST        = 5

----------------------- STATE -----------------------
local cfg
local furnaces         = { regular = {}, blast = {}, smoker = {} }
local allFurnaces      = {}

local itemInput, fuelInput, output, monitor

local lifetime         = {
    regular = { items = 0, fuel = 0, fuelValue = 0 },
    blast   = { items = 0, fuel = 0, fuelValue = 0 },
    smoker  = { items = 0, fuel = 0, fuelValue = 0 },
}
local session          = {
    regular = { items = 0, fuel = 0, fuelValue = 0 },
    blast   = { items = 0, fuel = 0, fuelValue = 0 },
    smoker  = { items = 0, fuel = 0, fuelValue = 0 },
    start   = os.epoch("utc"),
}

local paused           = false
local ecoMode          = false
local preferMode       = "soft"
local lastRate         = 0
local lastRateByType   = { regular = 0, blast = 0, smoker = 0 }
local lastStateStr     = nil -- last serialised state written (skip identical writes)
local lastStateWrite   = 0
local rateWindow       = {}
local statusMsg        = "Starting..."
local buttons          = {}
local loopCount        = 0
local etaSeconds       = 0

-- Batched-save state
local statsDirty       = false

-- Eco-mode stall tracking
local ecoStallSince    = nil

-- Warning banner state (unknown fuel, ejected jams). Shown on the
-- monitor for 30s after the last time it was set, then expires.
local unknownFuelSeen  = {}  -- dedupe set so we only print each name once
local warnMsg          = nil
local warnAt           = 0

-- [furnaceName] = fuel value already given for its current batch
local fuelCommitted    = {}
local seeded           = false

-- Jam detection: items a furnace type proved unable to smelt
-- ([type][itemName] = epoch ms of rejection; expires after rejectTtlSec)
local rejectedFor      = { regular = {}, blast = {}, smoker = {} }
local stuckWatch       = {}  -- [furnaceName] = { name, count, since }

local recentEvents     = {}  -- last log lines ("HH:MM:SS  msg"), shown on the monitor

-- Config editor state. While the editor owns the terminal, background
-- code must not print over it (see tprint).
local uiActive         = false
local overrides        = {}  -- settings changed in-program (saved to SETUP_FILE)
local baseCfg          = {}  -- pristine copy of smelter.cfg, for "reset to default"

local function tprint(...)
    if not uiActive then print(...) end
end
local scaledMonitor    = nil -- monitor we've already set text scale on
local lastDrawErr      = nil

-- Row-based blit buffer for flicker-free, low-call-count drawing
local bufferW, bufferH = 0, 0
local rowChars, rowFg, rowBg, rowPrev

----------------------- CONFIG & STATS -----------------------
local function deepCopy(v)
    if type(v) ~= "table" then return v end
    local c = {}
    for k, x in pairs(v) do c[k] = deepCopy(x) end
    return c
end

-- Scalar settings the in-program editor can change. `t` is the Lua type
-- stored; `def` is what the code uses when smelter.cfg doesn't set it.
local SCHEMA = {
    { key = "sleepInterval",   label = "Loop interval (seconds)",      t = "number",  min = 0.1, max = 30,     def = 1.5 },
    { key = "textScale",       label = "Monitor text scale",           t = "number",  choices = { 0.5, 1, 1.5, 2, 3 }, def = 0.5 },
    { key = "outputWarnSlots", label = "Output low warning (slots)",   t = "number",  min = 0,   max = 999,    int = true, def = 6 },
    { key = "itemsPerFuel",    label = "Items per furnace batch",      t = "number",  min = 1,   max = 64,     int = true, def = 8 },
    { key = "hotReloadEvery",  label = "Furnace rescan (every N loops)", t = "number", min = 1,  max = 1000,   int = true, def = 20 },
    { key = "waitAlertSec",    label = "Waiting-for-fuel alert (s)",   t = "number",  min = 5,   max = 3600,   int = true, def = 60 },
    { key = "stuckTimeoutSec", label = "Jam eject timeout (s)",        t = "number",  min = 10,  max = 3600,   int = true, def = 45 },
    { key = "rejectTtlSec",    label = "Jam blacklist time (s)",       t = "number",  min = 30,  max = 86400,  int = true, def = 600 },
    { key = "stateMaxAgeSec",  label = "Max downtime to trust state (s)", t = "number", min = 10, max = 3600,  int = true, def = 120 },
    { key = "logMaxBytes",     label = "Log rotate size (bytes)",      t = "number",  min = 1024, max = 1000000, int = true, def = 32768 },
    { key = "ecoModeDefault",  label = "Eco mode at startup",          t = "boolean", def = false },
    { key = "preferDefault",   label = "Prefer mode at startup",       t = "string",  choices = { "off", "soft", "strict" }, def = "soft" },
}

-- Keys allowed in SETUP_FILE, and the Lua type each must have.
local OVERRIDABLE = {
    itemInput = "string", fuelInput = "string", output = "string", monitor = "string",
    fuelValues = "table", ores = "table", food = "table",
    notSmeltable = "table", emptyContainers = "table",
}
for _, s in ipairs(SCHEMA) do OVERRIDABLE[s.key] = s.t end

-- SETUP_FILE holds everything changed through the setup wizard or the
-- config editor, layered on top of smelter.cfg (which is never rewritten,
-- so its comments survive).
local function saveOverrides()
    local f = fs.open(SETUP_FILE, "w")
    if not f then return false end
    f.write(textutils.serialise(overrides))
    f.close()
    return true
end

local function loadConfig()
    if not fs.exists(CONFIG_FILE) then error("Missing " .. CONFIG_FILE) end
    local fn, err = loadfile(CONFIG_FILE)
    if not fn then error("Config error: " .. tostring(err)) end
    cfg     = fn()
    baseCfg = deepCopy(cfg)

    -- Values saved by the setup wizard / config editor win over the file.
    -- Delete smelter_setup to go back to plain smelter.cfg.
    overrides = {}
    if fs.exists(SETUP_FILE) then
        local f = fs.open(SETUP_FILE, "r")
        if f then
            local data = textutils.unserialise(f.readAll())
            f.close()
            if type(data) == "table" then
                for k, v in pairs(data) do
                    if OVERRIDABLE[k] and type(v) == OVERRIDABLE[k] then
                        cfg[k]       = v
                        overrides[k] = v
                    end
                end
            end
        end
    end

    ecoMode    = cfg.ecoModeDefault or false
    preferMode = cfg.preferDefault or "soft"
end

-- Fills recentEvents from the tail of the log so the monitor's events
-- panel isn't empty after a restart.
local function loadRecentEvents()
    if not fs.exists(LOG_FILE) then return end
    local f = fs.open(LOG_FILE, "r")
    if not f then return end
    while true do
        local line = f.readLine()
        if not line then break end
        recentEvents[#recentEvents + 1] = line:sub(12) -- drop the "YYYY-MM-DD " prefix
        if #recentEvents > 12 then table.remove(recentEvents, 1) end
    end
    f.close()
end

local function loadStats()
    if fs.exists(STATS_FILE) then
        local f = fs.open(STATS_FILE, "r")
        local data = textutils.unserialise(f.readAll())
        f.close()
        if type(data) == "table" then
            for _, t in ipairs({ "regular", "blast", "smoker" }) do
                if data[t] then
                    lifetime[t].items     = data[t].items or 0
                    lifetime[t].fuel      = data[t].fuel or 0
                    lifetime[t].fuelValue = data[t].fuelValue or 0
                end
            end
        end
    end
end

-- Writes lifetime stats to disk immediately. Callers should normally
-- just set statsDirty = true and let the batched flush in mainLoop
-- handle it; this is only called directly on the periodic flush and
-- on shutdown/error.
local function saveStats()
    local f = fs.open(STATS_FILE, "w")
    f.write(textutils.serialise(lifetime))
    f.close()
    statsDirty = false
end

-- Appends a timestamped line to smelter.log. When the log passes
-- cfg.logMaxBytes it's rotated to smelter.log.old (one generation kept).
-- Never throws: logging must not be able to crash the smelter.
local function logEvent(msg)
    pcall(function()
        recentEvents[#recentEvents + 1] = os.date("%H:%M:%S") .. "  " .. tostring(msg)
        if #recentEvents > 12 then table.remove(recentEvents, 1) end

        local maxBytes = (cfg and cfg.logMaxBytes) or 32768
        if fs.exists(LOG_FILE) and fs.getSize(LOG_FILE) > maxBytes then
            if fs.exists(LOG_FILE .. ".old") then fs.delete(LOG_FILE .. ".old") end
            fs.move(LOG_FILE, LOG_FILE .. ".old")
        end
        local f = fs.open(LOG_FILE, "a")
        if f then
            f.writeLine(os.date("%Y-%m-%d %H:%M:%S") .. "  " .. tostring(msg))
            f.close()
        end
    end)
end

-- Persists the in-memory batch tracking so a restart doesn't lose it.
-- Written when it changes, and at least once a minute otherwise (the
-- timestamp lets loadState tell how long we were down).
local function saveState()
    local str = textutils.serialise({ fuelCommitted = fuelCommitted, rejectedFor = rejectedFor })
    local now = os.epoch("utc")
    if str == lastStateStr and now - lastStateWrite < 60000 then return end
    local f = fs.open(STATE_FILE, "w")
    if not f then return end
    f.write(textutils.serialise({
        savedAt       = now,
        fuelCommitted = fuelCommitted,
        rejectedFor   = rejectedFor,
    }))
    f.close()
    lastStateStr   = str
    lastStateWrite = now
end

-- Restores state saved by saveState. Fuel commitments only describe
-- batches that were mid-burn, and a batch is at most ~80s of smelting,
-- so if we were down longer than stateMaxAgeSec they're stale and
-- discarded (trusting them could leave a freshly loaded furnace
-- permanently "fueled" with no fuel). Jam blacklist entries carry their
-- own timestamps and expire normally.
local function loadState()
    if not fs.exists(STATE_FILE) then return end
    local f = fs.open(STATE_FILE, "r")
    if not f then return end
    local data = textutils.unserialise(f.readAll())
    f.close()
    if type(data) ~= "table" then return end

    local now = os.epoch("utc")
    local fresh = type(data.savedAt) == "number"
        and (now - data.savedAt) <= (cfg.stateMaxAgeSec or 120) * 1000
    if fresh and type(data.fuelCommitted) == "table" then
        for name, v in pairs(data.fuelCommitted) do
            if type(v) == "number" then fuelCommitted[name] = v end
        end
    end
    if type(data.rejectedFor) == "table" then
        for _, t in ipairs({ "regular", "blast", "smoker" }) do
            if type(data.rejectedFor[t]) == "table" then
                for item, ts in pairs(data.rejectedFor[t]) do
                    if type(ts) == "number" then rejectedFor[t][item] = ts end
                end
            end
        end
    end
end

local function resetSession()
    for _, t in ipairs({ "regular", "blast", "smoker" }) do
        session[t].items     = 0
        session[t].fuel      = 0
        session[t].fuelValue = 0
    end
    session.start = os.epoch("utc")
    rateWindow = {}
    lastRate = 0
    lastRateByType = { regular = 0, blast = 0, smoker = 0 }
end

local function collated(statTable)
    local c = { items = 0, fuel = 0, fuelValue = 0 }
    for _, t in ipairs({ "regular", "blast", "smoker" }) do
        c.items     = c.items + (statTable[t].items or 0)
        c.fuel      = c.fuel + (statTable[t].fuel or 0)
        c.fuelValue = c.fuelValue + (statTable[t].fuelValue or 0)
    end
    return c
end

----------------------- FUEL VALUE -----------------------
-- Returns value, isKnown. isKnown is false when we fell back to the
-- default guess of 1 because the item wasn't found in cfg.fuelValues.
local function getFuelValue(itemName)
    if not itemName then return 1, false end
    local values = cfg.fuelValues or {}
    if values[itemName] then return values[itemName], true end
    local lower = itemName:lower()
    for name, val in pairs(values) do
        if lower:find(name:lower(), 1, true) then return val, true end
    end
    return 1, false
end

local function setWarn(msg)
    warnMsg = msg
    warnAt  = os.epoch("utc")
end

local function noteUnknownFuel(itemName)
    setWarn("Unknown fuel: " .. itemName)
    if not unknownFuelSeen[itemName] then
        unknownFuelSeen[itemName] = true
        logEvent("Unknown fuel in use: " .. itemName)
        notify.warn("Unknown fuel", itemName)
        tprint(string.format(
            "WARNING: unrecognized fuel '%s' - add it to fuelValues in %s for accurate efficiency tracking.",
            itemName, CONFIG_FILE))
    end
end

----------------------- SAFE PERIPHERAL CALLS (crash resilience) -----------------------
-- Every external peripheral call that can fail at runtime (furnace
-- disconnects, chest chunk-unloads, etc.) goes through pcall so a
-- single bad call degrades gracefully instead of killing the whole
-- program via the top-level pcall.

local function safeItemDetail(peri, slot)
    local ok, detail = pcall(peri.getItemDetail, slot)
    if ok then return detail end
    return nil
end

local function safeList(inv)
    if not inv then return {} end
    local ok, list = pcall(inv.list)
    if ok and list then return list end
    return {}
end

local function safeSize(inv)
    if not inv then return 0 end
    local ok, size = pcall(inv.size)
    if ok and size then return size end
    return 0
end

local function safePush(pushFn, ...)
    local ok, moved = pcall(pushFn, ...)
    if ok then return moved or 0 end
    return 0
end

----------------------- PERIPHERALS -----------------------
local function wrap(name)
    if name and peripheral.isPresent(name) then
        return peripheral.wrap(name)
    end
    return nil
end

local function findFurnaces()
    local oldCount = #allFurnaces
    furnaces = { regular = {}, blast = {}, smoker = {} }
    allFurnaces = {}

    for _, name in ipairs(peripheral.getNames()) do
        local t = peripheral.getType(name)
        local entry = { name = name, peri = nil, type = nil }

        if t == "minecraft:furnace" then
            entry.type = "regular"
            table.insert(furnaces.regular, entry)
        elseif t == "minecraft:blast_furnace" then
            entry.type = "blast"
            table.insert(furnaces.blast, entry)
        elseif t == "minecraft:smoker" then
            entry.type = "smoker"
            table.insert(furnaces.smoker, entry)
        end

        if entry.type then
            entry.peri = peripheral.wrap(name) -- only wrap what we actually use
            table.insert(allFurnaces, entry)
        end
    end

    if #allFurnaces ~= oldCount then
        local msg = string.format("Hot-reload: %d furnaces (R:%d B:%d S:%d)",
            #allFurnaces, #furnaces.regular, #furnaces.blast, #furnaces.smoker)
        tprint(msg)
        logEvent(msg)
        if #allFurnaces < oldCount then
            notify.warn("Furnaces disconnected", string.format("was %d, now %d", oldCount, #allFurnaces))
        end
    end
end

----------------------- SNAPSHOT (perf + resilience) -----------------------
-- Query every furnace's slot contents exactly ONCE per loop iteration.
-- All the "read-only" functions below (getCounts, calculateETA,
-- getEmptyTargets, distributeFuel's target selection, pullOutputs'
-- pre-check) read from this snapshot instead of hitting the
-- peripheral again. Functions that actually move items still call
-- the real peripheral API, but as they do so they patch the
-- snapshot in-memory so later checks in the SAME tick stay correct
-- without an extra query.
--
-- If a furnace fails to respond at all (pcall failure on every slot
-- query), it's marked broken=true so it gets skipped everywhere this
-- tick, and the caller is told to refresh the furnace list.
local function snapshotFurnaces()
    local snap = {}
    local anyBroken = false
    for _, f in ipairs(allFurnaces) do
        -- One list() call per furnace (each peripheral call costs about a
        -- game tick). list() gives { name, count } per occupied slot,
        -- which is all the rest of the script needs.
        local ok, list = pcall(f.peri.list)
        if ok and type(list) == "table" then
            snap[f.name] = { input = list[SLOT_INPUT], fuel = list[SLOT_FUEL], output = list[SLOT_OUTPUT] }
        else
            snap[f.name] = { broken = true }
            anyBroken = true
        end
    end
    return snap, anyBroken
end

----------------------- HELPERS -----------------------
local function countItems(inv)
    local total = 0
    for _, item in pairs(safeList(inv)) do total = total + item.count end
    return total
end

local function freeSlots(inv)
    if not inv then return 0 end
    local used = 0
    for _ in pairs(safeList(inv)) do used = used + 1 end
    return safeSize(inv) - used
end

local function matchesAny(lower, keys)
    for _, key in ipairs(keys or {}) do
        if lower:find(key, 1, true) then return true end
    end
    return false
end

-- Categories:
--   ore   -> blast furnace preferred, regular furnace OK
--   food  -> smoker preferred, regular furnace OK
--   other -> regular furnace ONLY (blast/smoker can't smelt arbitrary items)
--   junk  -> matches an ore/food key but is already cooked / not smeltable
--            (cfg.notSmeltable); moved straight to the output chest
local function itemCategory(itemName)
    if not itemName then return "other" end
    local lower = itemName:lower()
    local cat = "other"
    if matchesAny(lower, cfg.ores) then
        cat = "ore"
    elseif matchesAny(lower, cfg.food) then
        cat = "food"
    end
    if cat ~= "other" and matchesAny(lower, cfg.notSmeltable) then return "junk" end
    return cat
end

local function isRejected(ftype, itemName)
    local t = rejectedFor[ftype][itemName]
    if not t then return false end
    if os.epoch("utc") - t > (cfg.rejectTtlSec or 600) * 1000 then
        rejectedFor[ftype][itemName] = nil -- expired: give it another chance
        return false
    end
    return true
end

-- An item no furnace will take: pre-classified junk, or one a regular
-- furnace already proved it can't smelt.
local function isJunk(itemName)
    return itemCategory(itemName) == "junk" or isRejected("regular", itemName)
end

local function isEmptyContainer(itemName)
    for _, n in ipairs(cfg.emptyContainers or { "minecraft:bucket" }) do
        if n == itemName then return true end
    end
    return false
end

local function getCounts(ftype, snap)
    local list = furnaces[ftype] or {}
    local active, waiting, empty = 0, 0, 0
    for _, f in ipairs(list) do
        local s = snap[f.name]
        if not s or s.broken then
            empty = empty + 1
        else
            local inp, fuel = s.input, s.fuel
            if inp and inp.count > 0 then
                -- The fuel slot empties the moment an item starts burning,
                -- so a furnace is also "fueled" if we've committed fuel to
                -- its current batch.
                local fueled = (fuel and fuel.count > 0) or (fuelCommitted[f.name] or 0) > 0
                if not fueled then
                    waiting = waiting + 1
                else
                    active = active + 1
                end
            else
                empty = empty + 1
            end
        end
    end
    return active, waiting, empty, #list
end

----------------------- ETA -----------------------
local function calculateETA(snap)
    local totalSeconds = 0

    for _, f in ipairs(allFurnaces) do
        local s = snap[f.name]
        local inp = s and not s.broken and s.input or nil
        if inp and inp.count > 0 then
            local t = (f.type == "regular") and TIME_REGULAR or TIME_FAST
            totalSeconds = totalSeconds + (inp.count * t)
        end
    end

    if itemInput then
        for _, item in pairs(safeList(itemInput)) do
            local cat = itemCategory(item.name)
            local speed = TIME_REGULAR
            if cat == "ore" and #furnaces.blast > 0 then
                speed = TIME_FAST
            elseif cat == "food" and #furnaces.smoker > 0 then
                speed = TIME_FAST
            end
            if not isJunk(item.name) then
                totalSeconds = totalSeconds + (item.count * speed)
            end
        end
    end

    local active = select(1, getCounts("regular", snap))
        + select(1, getCounts("blast", snap))
        + select(1, getCounts("smoker", snap))
    if active < 1 then active = 1 end
    etaSeconds = math.ceil(totalSeconds / math.max(active, 1))
end

local function formatETA(sec)
    if not sec or sec <= 0 then return "N/A" end
    local m = math.floor(sec / 60)
    local s = sec % 60
    if m > 0 then return string.format("%dm %02ds", m, s) end
    return string.format("%ds", s)
end

----------------------- CORE LOGIC -----------------------
-- Recomputes items/min over the last 60s. Called every tick so the
-- readout decays to 0 when nothing is being produced.
local function updateRate()
    local cutoff = os.epoch("utc") - 60000
    while #rateWindow > 0 and rateWindow[1].time < cutoff do
        table.remove(rateWindow, 1)
    end
    local total  = 0
    local byType = { regular = 0, blast = 0, smoker = 0 }
    for _, e in ipairs(rateWindow) do
        total = total + e.count
        for t in pairs(byType) do byType[t] = byType[t] + (e.byType[t] or 0) end
    end
    lastRate       = total
    lastRateByType = byType
end

local function pullOutputs(snap)
    local movedTotal = 0
    local movedByType = { regular = 0, blast = 0, smoker = 0 }

    for _, f in ipairs(allFurnaces) do
        local s = snap[f.name]
        -- Fuels like lava leave an empty container (bucket) in the fuel
        -- slot, which would block every later fuel push. Clear it out.
        if s and not s.broken and s.fuel and isEmptyContainer(s.fuel.name) then
            if safePush(f.peri.pushItems, cfg.output, SLOT_FUEL) > 0 then
                logEvent("Cleared " .. s.fuel.name .. " from fuel slot of " .. f.name)
                s.fuel = nil
            end
        end
        if s and not s.broken and s.output then
            local transferred = safePush(f.peri.pushItems, cfg.output, SLOT_OUTPUT)
            if transferred > 0 then
                movedByType[f.type] = movedByType[f.type] + transferred
                movedTotal = movedTotal + transferred
            end
        end
    end

    if movedTotal > 0 then
        for t, amt in pairs(movedByType) do
            lifetime[t].items = lifetime[t].items + amt
            session[t].items  = session[t].items + amt
        end
        statsDirty = true

        table.insert(rateWindow, {
            time   = os.epoch("utc"),
            count  = movedTotal,
            byType = { regular = movedByType.regular, blast = movedByType.blast, smoker = movedByType.smoker },
        })
    end
    return movedTotal
end

-- Only fuel furnaces that actually have items waiting, so fuel never
-- gets burned (and counted against efficiency stats) for zero
-- smelting output.
--
-- Fuel is sized by VALUE, not raw item count: getFuelValue() already
-- represents "how many items this one fuel item can smelt" (that's
-- how fuelValues in the config is calibrated - e.g. coal=8 because
-- one coal smelts 8 items in vanilla, in either furnace type, since
-- burn time and smelt time scale together). So a furnace with N items
-- waiting needs total fuel VALUE >= N, however many units of
-- whatever fuel that takes - 1 coal (value 8) or 16 sticks (value
-- 0.5 each) for an 8-item batch, not just "1 of whatever's in the
-- chest". maxFuelBuffer caps how much value we'll commit to one
-- furnace per pass, so a huge backlog still trickles in over several
-- loop ticks instead of committing everything at once.
--
-- IMPORTANT: "how much value is needed" is tracked in fuelCommitted
-- below rather than by reading the furnace's fuel slot. Minecraft
-- consumes a fuel item into its internal burn-timer the instant it
-- starts burning, so the fuel slot reads back as ~0 almost
-- immediately even though the furnace still has plenty of burn power
-- left (CC:Tweaked's furnace peripheral has no way to query
-- remaining burn ticks). Trusting the slot count would make the
-- script think the furnace is out of fuel right after the first
-- piece starts burning and top it up again - leaving a real leftover
-- fuel item sitting in the slot once the batch finishes.
-- (fuelCommitted is declared in the STATE section so getCounts can see it too)

local function distributeFuel(snap)
    if paused then return 0 end
    local totalFuel = countItems(fuelInput)

    local itemsPer     = cfg.itemsPerFuel or 8
    local maxFuelValue = cfg.maxFuelBuffer or itemsPer

    -- Compute how much fuel VALUE (~items smeltable) each furnace still needs
    local targets      = {}
    for _, f in ipairs(allFurnaces) do
        local s = snap[f.name]
        if not s or s.broken then
            -- unknown state this tick; leave its commitment tracker as-is
        elseif not s.input or s.input.count == 0 then
            -- furnace is idle / batch finished - reset for the next batch
            fuelCommitted[f.name] = 0
        else
            local committed      = fuelCommitted[f.name] or 0
            local neededValue    = math.min(s.input.count, maxFuelValue)
            local remainingValue = neededValue - committed
            if remainingValue > 0 then
                table.insert(targets, { f = f, remainingValue = remainingValue })
            end
        end
    end
    -- (checked after the loop, so idle furnaces reset their commitment even
    -- while the fuel chest is empty: a stale one would hide a stuck furnace)
    if totalFuel == 0 or #targets == 0 then return 0 end

    local distributed = 0
    local byTypeCount = { regular = 0, blast = 0, smoker = 0 }
    local byTypeValue = { regular = 0, blast = 0, smoker = 0 }

    for _, tgt in ipairs(targets) do
        local f = tgt.f
        local remainingValue = tgt.remainingValue
        if remainingValue > 0 then
            for slot, item in pairs(safeList(fuelInput)) do
                if remainingValue <= 0 then break end
                local value, known = getFuelValue(item.name)
                if not known then noteUnknownFuel(item.name) end
                if value <= 0 then value = 1 end -- safety: never divide by zero/negative
                local unitsNeeded = math.ceil(remainingValue / value)
                local unitsToSend = math.min(unitsNeeded, item.count)
                if unitsToSend > 0 then
                    local moved = safePush(fuelInput.pushItems, f.name, slot, unitsToSend, SLOT_FUEL)
                    if moved > 0 then
                        local movedValue = value * moved
                        remainingValue = remainingValue - movedValue
                        distributed = distributed + moved
                        byTypeCount[f.type] = byTypeCount[f.type] + moved
                        byTypeValue[f.type] = byTypeValue[f.type] + movedValue
                        fuelCommitted[f.name] = (fuelCommitted[f.name] or 0) + movedValue
                        -- keep snapshot in sync for the rest of this tick
                        local s = snap[f.name]
                        local prevCount = (s.fuel and s.fuel.count) or 0
                        s.fuel = { name = item.name, count = prevCount + moved }
                    end
                end
            end
        end
    end

    if distributed > 0 then
        for t, amt in pairs(byTypeCount) do
            lifetime[t].fuel      = lifetime[t].fuel + amt
            lifetime[t].fuelValue = lifetime[t].fuelValue + byTypeValue[t]
            session[t].fuel       = session[t].fuel + amt
            session[t].fuelValue  = session[t].fuelValue + byTypeValue[t]
        end
        statsDirty = true
    end
    return distributed
end

local function getEmptyTargets(category, snap, itemName)
    local candidates = {}
    local function add(list, ftype)
        if isRejected(ftype, itemName) then return end
        for _, f in ipairs(list) do
            local s = snap[f.name]
            if s and not s.broken and (not s.input or s.input.count == 0) then
                table.insert(candidates, f)
            end
        end
    end

    if category == "ore" then
        add(furnaces.blast, "blast")
        if preferMode ~= "strict" then add(furnaces.regular, "regular") end
    elseif category == "food" then
        add(furnaces.smoker, "smoker")
        if preferMode ~= "strict" then add(furnaces.regular, "regular") end
    else
        -- Anything else can only be trusted to smelt in a regular
        -- furnace; blast furnaces and smokers reject most recipes and
        -- would jam. (Prefer mode only affects ore/food routing.)
        add(furnaces.regular, "regular")
    end
    return candidates
end

local function distributeItems(snap)
    if paused then return 0 end
    local totalItems = countItems(itemInput)
    if totalItems == 0 then
        ecoStallSince = nil
        return 0
    end

    -- Don't load furnaces with items they can't actually smelt yet.
    -- getEmptyTargets only considers furnaces with input.count == 0
    -- (i.e. no residual fuel committed to them either, per
    -- distributeFuel's reset-on-idle logic), so if the fuel chest is
    -- completely empty there's nothing to fuel a fresh batch with -
    -- hold items back until fuel is available again.
    if countItems(fuelInput) == 0 then
        return 0
    end

    -- Don't load more items if the output chest is completely full -
    -- without this, furnaces would keep smelting into their own
    -- output slots (which fill up too) with nowhere for pullOutputs
    -- to send the results. outputWarnSlots already gives an earlier
    -- visual warning; this is the hard stop once output is truly out
    -- of room.
    if freeSlots(output) == 0 then
        return 0
    end

    if ecoMode then
        local emptyCount = 0
        for _, f in ipairs(allFurnaces) do
            local s = snap[f.name]
            if s and not s.broken and (not s.input or s.input.count == 0) then
                emptyCount = emptyCount + 1
            end
        end
        if totalItems < emptyCount * (cfg.itemsPerFuel or 8) and emptyCount > 0 then
            local now = os.epoch("utc")
            if not ecoStallSince then
                ecoStallSince = now
            elseif now - ecoStallSince >= (cfg.ecoStallTimeoutMs or 60000) then
                -- Stalled too long waiting to fill a "clean" batch;
                -- force a distribution pass this tick instead of
                -- holding items back indefinitely.
                ecoStallSince = nil
            else
                return 0
            end
        else
            ecoStallSince = nil
        end
    else
        ecoStallSince = nil
    end

    local distributed = 0
    local itemsPer = cfg.itemsPerFuel or 8

    -- NOTE: each target only ever receives at most `itemsPer` items per
    -- pass, regardless of how many are waiting or how few targets exist.
    -- Any leftover stays queued in itemInput and gets picked up again
    -- next loop tick once furnaces free up (or more targets appear).
    -- This is what stops a single furnace - e.g. your only blast
    -- furnace - from having an entire 64-item stack dumped into it at
    -- once just because it was the only empty target available.
    for slot, item in pairs(safeList(itemInput)) do
        -- junk is handled by sweepJunk, never loaded into a furnace
        if not isJunk(item.name) then
            local cat = itemCategory(item.name)
            local targets = getEmptyTargets(cat, snap, item.name)

            local remaining = item.count
            for _, f in ipairs(targets) do
                if remaining <= 0 then break end
                local toSend = math.min(itemsPer, remaining)
                local moved = safePush(itemInput.pushItems, f.name, slot, toSend, SLOT_INPUT)
                remaining = remaining - moved
                distributed = distributed + moved
                if moved > 0 then
                    local s = snap[f.name]
                    local prevCount = (s.input and s.input.count) or 0
                    s.input = { name = item.name, count = prevCount + moved }
                end
            end
        end
    end
    return distributed
end

-- Moves items nothing can smelt (cooked food, etc., or items a regular
-- furnace has already jammed on) from the input chest to the output
-- chest so they don't sit in the queue forever.
local function sweepJunk()
    if paused or not itemInput or not output then return 0 end
    if freeSlots(output) == 0 then return 0 end
    local moved = 0
    for slot, item in pairs(safeList(itemInput)) do
        if isJunk(item.name) then
            local n = safePush(itemInput.pushItems, cfg.output, slot, item.count)
            if n > 0 then
                moved = moved + n
                setWarn("Unsmeltable moved to output: " .. item.name)
                logEvent(string.format("Moved %d x %s to output (unsmeltable)", n, item.name))
            end
        end
    end
    return moved
end

-- Jam recovery. A furnace that has been fueled, isn't producing output,
-- and whose input count hasn't changed for stuckTimeoutSec is holding
-- something it can't smelt. Eject it to the output chest and remember
-- (for rejectTtlSec) not to send that item to that furnace type again.
-- Skipped while the output chest is full, since that also stalls smelting.
local function ejectStuck(snap)
    if paused then return end
    local now       = os.epoch("utc")
    local timeoutMs = (cfg.stuckTimeoutSec or 45) * 1000
    local outFull   = freeSlots(output) == 0

    for _, f in ipairs(allFurnaces) do
        local s   = snap[f.name]
        local inp = s and not s.broken and s.input or nil
        if inp and inp.count > 0 and (fuelCommitted[f.name] or 0) > 0 and not s.output and not outFull then
            local w = stuckWatch[f.name]
            if not w or w.name ~= inp.name or w.count ~= inp.count then
                stuckWatch[f.name] = { name = inp.name, count = inp.count, since = now }
            elseif now - w.since >= timeoutMs then
                stuckWatch[f.name] = nil
                local moved = safePush(f.peri.pushItems, cfg.output, SLOT_INPUT)
                if moved > 0 then
                    rejectedFor[f.type][inp.name] = now
                    fuelCommitted[f.name] = 0
                    s.input = nil

                    -- The fuel we gave this batch never burned (nothing
                    -- smelted), so return it to the fuel chest and take
                    -- it back out of the efficiency stats.
                    if s.fuel and s.fuel.count > 0 and fuelInput then
                        local fname = s.fuel.name
                        local back  = safePush(f.peri.pushItems, cfg.fuelInput, SLOT_FUEL)
                        if back > 0 then
                            local value = getFuelValue(fname)
                            for _, st in ipairs({ lifetime[f.type], session[f.type] }) do
                                st.fuel      = math.max(0, st.fuel - back)
                                st.fuelValue = math.max(0, st.fuelValue - value * back)
                            end
                            statsDirty = true
                            s.fuel = nil
                            logEvent(string.format("Returned %d x %s to fuel chest from %s", back, fname, f.name))
                        end
                    end
                    local msg = string.format("Jam cleared: %s can't smelt %s", f.type, inp.name)
                    tprint(msg)
                    setWarn(msg)
                    logEvent(msg .. " (" .. f.name .. ", " .. moved .. " items ejected)")
                    notify.warn("Jam cleared", string.format("%s can't smelt %s (%s, %d items)",
                        f.type, inp.name, f.name, moved))
                end
            end
        else
            stuckWatch[f.name] = nil
        end
    end
end

-- On startup (or first loop) we don't know which furnaces were already
-- fueled mid-batch. A furnace with input AND (fuel or output) clearly
-- was, so seed its commitment to avoid double-fueling it after a restart.
local function seedCommitted(snap)
    local maxFuelValue = cfg.maxFuelBuffer or cfg.itemsPerFuel or 8
    for _, f in ipairs(allFurnaces) do
        local s = snap[f.name]
        if s and not s.broken and s.input and s.input.count > 0 and (s.fuel or s.output)
            and (fuelCommitted[f.name] or 0) == 0 then -- don't override restored state
            fuelCommitted[f.name] = math.min(s.input.count, maxFuelValue)
        end
    end
end

----------------------- FLICKER-FREE MONITOR -----------------------
-- Draws into an in-memory per-cell buffer, then flushes each row with a
-- single monitor.blit() call - but ONLY for rows that actually changed
-- since the last frame.
local function initBuffer(w, h)
    bufferW, bufferH = w, h
    rowChars, rowFg, rowBg, rowPrev = {}, {}, {}, {}
    for y = 1, h do
        rowChars[y], rowFg[y], rowBg[y] = {}, {}, {}
        for x = 1, w do
            rowChars[y][x] = " "
            rowFg[y][x]    = "0"
            rowBg[y][x]    = "f"
        end
        rowPrev[y] = nil
    end
end

local function bufferWrite(x, y, text, textCol, bgCol)
    textCol = textCol or colours.white
    bgCol   = bgCol or colours.black
    if y < 1 or y > bufferH then return end
    local fgChar = colours.toBlit(textCol)
    local bgChar = colours.toBlit(bgCol)
    for i = 1, #text do
        local px = x + i - 1
        if px >= 1 and px <= bufferW then
            rowChars[y][px] = text:sub(i, i)
            rowFg[y][px]    = fgChar
            rowBg[y][px]    = bgChar
        end
    end
end

local function flushBuffer()
    if not monitor then return end
    for y = 1, bufferH do
        local text = table.concat(rowChars[y])
        local fg   = table.concat(rowFg[y])
        local bg   = table.concat(rowBg[y])
        local key  = text .. "\1" .. fg .. "\1" .. bg
        if rowPrev[y] ~= key then
            monitor.setCursorPos(1, y)
            monitor.blit(text, fg, bg)
            rowPrev[y] = key
        end
    end
end

-- ---- Dashboard drawing helpers ----
-- Fills a rectangle with a background colour.
local function fillRect(x1, y1, x2, y2, bgCol)
    if x2 < x1 or y2 < y1 then return end
    local line = string.rep(" ", x2 - x1 + 1)
    for y = y1, y2 do
        bufferWrite(x1, y, line, colours.white, bgCol)
    end
end

-- Writes text horizontally centred within [x1,x2] on row y.
local function centerIn(x1, x2, y, text, fgCol, bgCol)
    local width = x2 - x1 + 1
    if #text > width then text = text:sub(1, width) end
    local x = x1 + math.floor((width - #text) / 2)
    bufferWrite(math.max(x1, x), y, text, fgCol, bgCol)
end

-- Draws a coloured "card": a header stripe (with label) over a body
-- of centred lines, filling the whole [x1,y1]-[x2,y2] rectangle.
local function drawTile(x1, y1, x2, y2, headerBg, headerFg, headerText, bodyBg, bodyFg, bodyLines)
    fillRect(x1, y1, x2, y2, bodyBg)
    bufferWrite(x1, y1, string.rep(" ", x2 - x1 + 1), headerFg, headerBg)
    centerIn(x1, x2, y1, headerText, headerFg, headerBg)
    local y = y1 + 1
    for _, line in ipairs(bodyLines) do
        if y > y2 then break end
        centerIn(x1, x2, y, line, bodyFg, bodyBg)
        y = y + 1
    end
end

-- Horizontal gauge from 0 (empty/grey) to 1.0 (full/coloured), used
-- for the efficiency readout - a quick "am I close to ideal" glance
-- instead of just a raw number.
local function drawGauge(x1, x2, y, ratio)
    local width = x2 - x1 + 1
    if width < 1 then return end
    ratio = math.min(math.max(ratio, 0), 1)
    local filled = math.floor(ratio * width + 0.5)
    local barCol = colours.red
    if ratio >= 0.85 then
        barCol = colours.lime
    elseif ratio >= 0.5 then
        barCol = colours.yellow
    end
    if filled > 0 then
        bufferWrite(x1, y, string.rep(" ", filled), colours.white, barCol)
    end
    if filled < width then
        bufferWrite(x1 + filled, y, string.rep(" ", width - filled), colours.white, colours.grey)
    end
end

-- ---- Dashboard helpers ----
local function commas(n)
    local s = tostring(math.floor((n or 0) + 0.5))
    local k
    repeat
        s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
    until k == 0
    return s
end

-- Writes coloured segments { {text, fgColour}, ... } centred in [x1,x2].
local function writeSegments(x1, x2, y, segs, bg)
    local width = x2 - x1 + 1
    local total = 0
    for _, s in ipairs(segs) do total = total + #s[1] end
    if total > width then
        local all = {}
        for _, s in ipairs(segs) do all[#all + 1] = s[1] end
        centerIn(x1, x2, y, table.concat(all), segs[1][2], bg)
        return
    end
    local x = x1 + math.floor((width - total) / 2)
    for _, s in ipairs(segs) do
        bufferWrite(x, y, s[1], s[2], bg)
        x = x + #s[1]
    end
end

-- Splits `width` cells between { busy, waiting, idle } in proportion to
-- the counts (largest-remainder), guaranteeing at least one cell for any
-- state that has furnaces. This is what lets 6 or 64 furnaces share the
-- same bar.
local function splitCells(counts, width)
    local total = counts[1] + counts[2] + counts[3]
    local cells = { 0, 0, 0 }
    if total == 0 then
        cells[3] = width
        return cells
    end
    local rem, used = {}, 0
    for i = 1, 3 do
        local exact = counts[i] / total * width
        cells[i] = math.floor(exact)
        rem[i]   = exact - cells[i]
        if counts[i] > 0 and cells[i] == 0 then cells[i] = 1 end
        used = used + cells[i]
    end
    while used < width do
        local bi, best = 3, -math.huge
        for i = 1, 3 do
            if counts[i] > 0 and rem[i] > best then bi, best = i, rem[i] end
        end
        cells[bi] = cells[bi] + 1
        rem[bi]   = rem[bi] - 1
        used      = used + 1
    end
    while used > width do
        local bi = 1
        for i = 2, 3 do
            if cells[i] > cells[bi] then bi = i end
        end
        cells[bi] = cells[bi] - 1
        used      = used - 1
    end
    return cells
end

-- Returns ratio (0..1 or nil) and display text. Readings are hidden
-- until there's enough fuel value behind them to mean anything, and
-- capped at ">100%" (a ratio over 1 just means leftover heat from fuel
-- counted in an earlier period).
local function effInfo(st, decimals)
    if st.fuelValue < 8 then return nil, "--" end
    local r = st.items / st.fuelValue
    if r > 1 then return 1, ">100%" end
    return r, string.format("%." .. decimals .. "f%%", r * 100)
end

-- One furnace type: a label/rate row, a proportional status bar, and a
-- counts row. Occupies rows y1 .. y1 + 1 + barH. Coloured text on plain
-- black (no grey-on-grey) so it stays readable at any text scale.
local function drawFurnaceRow(x1, x2, y1, barH, label, ftype, accent, snap)
    local a, wa, e, total = getCounts(ftype, snap)

    bufferWrite(x1, y1, label, accent, colours.black)
    bufferWrite(x1 + #label + 1, y1, tostring(total), colours.white, colours.black)
    local _, effTxt = effInfo(session[ftype], 0)
    local right = string.format("%d/min  %s", lastRateByType[ftype] or 0, effTxt)
    bufferWrite(x2 - #right + 1, y1, right, colours.yellow, colours.black)

    local cells = splitCells({ a, wa, e }, x2 - x1 + 1)
    local cols  = { colours.lime, colours.orange, colours.grey }
    local x     = x1
    for i = 1, 3 do
        if cells[i] > 0 then
            for r = 1, barH do
                bufferWrite(x, y1 + r, string.rep(" ", cells[i]), colours.white, cols[i])
            end
            x = x + cells[i]
        end
    end

    local yc = y1 + 1 + barH
    if total == 0 then
        centerIn(x1, x2, yc, "none found", colours.lightGrey, colours.black)
    else
        writeSegments(x1, x2, yc, {
            { a .. " busy", colours.lime },
            { "   ", colours.black },
            { wa .. " wait", colours.orange },
            { "   ", colours.black },
            { e .. " idle", colours.lightGrey },
        }, colours.black)
    end
end

local function drawMonitorUnsafe(snap)
    if not monitor then return end

    -- Set the text scale BEFORE reading the size so the first frame
    -- uses the real (scaled) dimensions. Default 0.5 = 79x38 on a 4x3
    -- monitor; 1 gives larger text (39x19) with a more compact layout.
    if monitor ~= scaledMonitor then
        monitor.setTextScale(cfg.textScale or 0.5)
        scaledMonitor = monitor
        bufferW, bufferH = 0, 0
    end

    local ok, w, h = pcall(monitor.getSize)
    if not ok then return end
    if w ~= bufferW or h ~= bufferH then
        monitor.setBackgroundColour(colours.black)
        monitor.clear()
        initBuffer(w, h)
    end

    buttons = {}
    fillRect(1, 1, w, h, colours.black)

    if w < 30 or h < 18 then
        bufferWrite(1, 1, "Monitor too small", colours.red, colours.black)
        bufferWrite(1, 2, string.format("%dx%d, need 30x18+", w, h), colours.white, colours.black)
        flushBuffer()
        return
    end

    local x1, x2 = 2, w - 1 -- usable width

    local itemsLeft = countItems(itemInput)
    local fuelLeft  = countItems(fuelInput)
    local outUsed   = 0
    for _ in pairs(safeList(output)) do outUsed = outUsed + 1 end
    local outSize   = safeSize(output)
    local freeOut   = outSize - outUsed
    local outLow    = freeOut <= (cfg.outputWarnSlots or 6)
    local outFull   = freeOut == 0
    local noFuel    = fuelLeft == 0

    -- ===== Vertical layout =====
    -- The minimum is 18 rows. Spare rows are handed out in priority
    -- order: breathing room, then thicker bars, then a recent-events panel.
    local extra = h - 18
    local function take(n)
        if extra >= n then
            extra = extra - n
            return n
        end
        return 0
    end
    -- Spare rows go to SPACING first (the events log gets whatever is
    -- left), in three passes so a taller monitor just spreads things out.
    local function grow(cur, cost)
        if cur > 0 and take(cost) > 0 then return cur + 1 end
        return cur
    end
    take(1) -- a blank line above the buttons
    -- pass 1: a row of air under each section, thicker bars
    local gMode  = take(1)
    local gFurn  = take(1)
    local gFlow  = take(1)
    local gBlock = take(2) > 0 and 1 or 0 -- between the three furnace types
    local barH   = take(3) > 0 and 2 or 1
    local gEff   = take(1)                -- between Lifetime and Session
    -- pass 2: double the gaps between the big sections
    gFurn  = grow(gFurn, 1)
    gFlow  = grow(gFlow, 1)
    gBlock = grow(gBlock, 2)
    -- pass 3: only on tall monitors, loosen everything once more
    if extra >= 12 then
        gMode  = grow(gMode, 1)
        gEff   = grow(gEff, 1)
        gFurn  = grow(gFurn, 1)
        gFlow  = grow(gFlow, 1)
        gBlock = grow(gBlock, 2)
    end
    local bh     = 2 + barH

    local yF     = 3 + gMode
    local yFlow  = yF + 3 * bh + 2 * gBlock + gFurn
    local yEff   = yFlow + 2 + gFlow
    local yEff2  = yEff + 1 + gEff
    local btnY1  = h - 2
    local btnY2  = h

    -- ===== Row 1: title bar =====
    fillRect(1, 1, w, 1, colours.yellow)
    bufferWrite(2, 1, "SUPER SMELTER", colours.black, colours.yellow)
    local statusTxt = (statusMsg:gsub("%.", "")):upper()
    bufferWrite(w - #statusTxt, 1, statusTxt, colours.black, colours.yellow)

    -- ===== Row 2: alert, or mode + ETA =====
    -- Output-full and no-fuel (while items are backed up) take priority
    -- since they're the most actionable/urgent.
    if outFull and itemsLeft > 0 then
        fillRect(1, 2, w, 2, colours.red)
        centerIn(1, w, 2, "OUTPUT FULL - clear output", colours.white, colours.red)
    elseif noFuel and itemsLeft > 0 then
        fillRect(1, 2, w, 2, colours.red)
        centerIn(1, w, 2, "OUT OF FUEL - add fuel", colours.white, colours.red)
    elseif outFull then
        centerIn(1, w, 2, "Output chest full", colours.red, colours.black)
    elseif noFuel then
        centerIn(1, w, 2, "Fuel chest empty", colours.red, colours.black)
    elseif warnMsg and os.epoch("utc") - warnAt < 30000 then
        centerIn(1, w, 2, warnMsg, colours.orange, colours.black)
    else
        local modeTxt = (paused and "PAUSED  " or "")
            .. "Eco " .. (ecoMode and "ON" or "OFF") .. "  Prefer " .. preferMode:upper()
        bufferWrite(x1, 2, modeTxt, paused and colours.orange or colours.lime, colours.black)
        local etaTxt = "ETA " .. formatETA(etaSeconds)
        bufferWrite(x2 - #etaTxt + 1, 2, etaTxt, colours.yellow, colours.black)
    end

    -- ===== Furnace types =====
    local types = {
        { "FURNACE", "regular", colours.lightGrey },
        { "BLAST", "blast", colours.orange },
        { "SMOKER", "smoker", colours.lime },
    }
    for i, t in ipairs(types) do
        drawFurnaceRow(x1, x2, yF + (i - 1) * (bh + gBlock), barH, t[1], t[2], t[3], snap)
    end

    -- ===== Flow: items / fuel / output =====
    local gapC = 1
    local colW = math.floor(((x2 - x1 + 1) - 2 * gapC) / 3)
    local cx   = { x1, x1 + colW + gapC, x1 + 2 * (colW + gapC) }
    local cx2  = { cx[1] + colW - 1, cx[2] + colW - 1, x2 }
    local flow = {
        { "ITEMS", commas(itemsLeft), colours.cyan },
        { "FUEL", commas(fuelLeft), noFuel and colours.red or colours.orange },
        { "OUT FREE", string.format("%d/%d", freeOut, outSize), outLow and colours.red or colours.lightBlue },
    }
    for i, f in ipairs(flow) do
        centerIn(cx[i], cx2[i], yFlow, f[1], colours.lightGrey, colours.black)
        centerIn(cx[i], cx2[i], yFlow + 1, f[2], f[3], colours.black)
    end

    -- ===== Efficiency =====
    local life = collated(lifetime)
    local sess = collated(session)
    local function effRow(y, label, labelCol, st)
        local ratio, txt = effInfo(st, 1)
        bufferWrite(x1, y, label, labelCol, colours.black)
        drawGauge(x1 + 9, x2 - 7, y, ratio or 0)
        bufferWrite(x2 - 5, y, string.format("%6s", txt), labelCol, colours.black)
    end
    effRow(yEff, "Lifetime", colours.magenta, life)
    effRow(yEff2, "Session", colours.pink, sess)

    -- ===== Recent events (only when there are rows to spare) =====
    local yEv    = yEff2 + 2
    local evRows = btnY1 - 1 - yEv
    if evRows >= 3 then
        fillRect(x1, yEv, x2, yEv, colours.grey)
        bufferWrite(x1 + 1, yEv, "RECENT EVENTS", colours.white, colours.grey)
        local lines = math.min(evRows - 1, 10)
        if #recentEvents == 0 then
            bufferWrite(x1 + 1, yEv + 1, "No events yet", colours.lightGrey, colours.black)
        else
            for i = 1, math.min(lines, #recentEvents) do
                local ev     = recentEvents[#recentEvents - i + 1]
                local y      = yEv + i
                local msg    = ev:sub(11)
                local lower  = msg:lower()
                local msgCol = (lower:find("error", 1, true) or lower:find("jam", 1, true))
                    and colours.orange or colours.white
                bufferWrite(x1, y, ev:sub(1, 8), colours.lightGrey, colours.black)
                bufferWrite(x1 + 9, y, msg:sub(1, x2 - x1 - 8), msgCol, colours.black)
            end
        end
    end

    -- ===== Buttons: caption on top, state/action below =====
    local function addButton(x, bw, caption, value, id, col, fg)
        fillRect(x, btnY1, x + bw - 1, btnY2, col)
        if caption ~= "" then centerIn(x, x + bw - 1, btnY1, caption, fg, col) end
        centerIn(x, x + bw - 1, btnY1 + 1, value, fg, col)
        table.insert(buttons, { x1 = x, x2 = x + bw - 1, y1 = btnY1, y2 = btnY2, id = id })
    end

    local usable = x2 - x1 + 1
    local bw     = math.floor((usable - 4) / 5)
    local bx     = x1 + math.floor((usable - (5 * bw + 4)) / 2)

    addButton(bx, bw, "", paused and "RESUME" or "PAUSE", "pause",
        paused and colours.green or colours.red, colours.white)
    bx = bx + bw + 1
    addButton(bx, bw, "ECO", ecoMode and "ON" or "OFF", "eco",
        ecoMode and colours.lime or colours.grey, ecoMode and colours.black or colours.white)
    bx = bx + bw + 1
    local prefCol = colours.grey
    if preferMode == "soft" then
        prefCol = colours.cyan
    elseif preferMode == "strict" then
        prefCol = colours.magenta
    end
    addButton(bx, bw, "PREFER", preferMode:upper(), "prefer", prefCol,
        preferMode == "soft" and colours.black or colours.white)
    bx = bx + bw + 1
    addButton(bx, bw, "STATS", "RESET", "reset", colours.blue, colours.white)
    bx = bx + bw + 1
    addButton(bx, bw, "EDIT", "CONFIG", "config", colours.purple, colours.white)

    flushBuffer()
end


-- Any monitor error (detached mid-draw, etc.) must not take down the
-- whole program. Swallow it, force a full redraw next tick, and carry on.
local function drawMonitor(snap)
    local ok, err = pcall(drawMonitorUnsafe, snap)
    if not ok then
        scaledMonitor = nil
        bufferW, bufferH = 0, 0
        if tostring(err) ~= lastDrawErr then
            lastDrawErr = tostring(err)
            printError("Monitor draw error: " .. lastDrawErr)
        end
    end
end

local function handleTouch(x, y)
    for _, b in ipairs(buttons) do
        if y >= b.y1 and y <= b.y2 and x >= b.x1 and x <= b.x2 then
            if b.id == "pause" then
                paused = not paused
                logEvent(paused and "Paused" or "Resumed")
            elseif b.id == "eco" then
                ecoMode = not ecoMode
                logEvent("Eco mode " .. (ecoMode and "ON" or "OFF"))
            elseif b.id == "prefer" then
                if preferMode == "off" then
                    preferMode = "soft"
                elseif preferMode == "soft" then
                    preferMode = "strict"
                else
                    preferMode = "off"
                end
                logEvent("Prefer mode: " .. preferMode)
            elseif b.id == "reset" then
                resetSession()
                logEvent("Session stats reset")
            elseif b.id == "config" then
                os.queueEvent("smelter_config") -- picked up by uiLoop
            end
            return true
        end
    end
    return false
end

----------------------- FIRST-RUN SETUP -----------------------
local SIDE_NAMES    = { top = true, bottom = true, left = true, right = true, front = true, back = true }
local FURNACE_TYPES = { ["minecraft:furnace"] = true, ["minecraft:blast_furnace"] = true, ["minecraft:smoker"] = true }

-- Inventories reachable over the wired network (excludes furnaces and
-- the computer's own sides, which furnaces can't push to by name).
local function listInventories()
    local out = {}
    for _, name in ipairs(peripheral.getNames()) do
        local t = peripheral.getType(name)
        if not SIDE_NAMES[name] and not FURNACE_TYPES[t] then
            local has = {}
            for _, m in ipairs(peripheral.getMethods(name) or {}) do has[m] = true end
            if has.list and has.pushItems and has.size then out[#out + 1] = name end
        end
    end
    table.sort(out)
    return out
end

-- Short "27 slots, 140 items: iron_ore, coal" summary to tell chests apart.
local function describeInventory(name)
    local ok, list = pcall(peripheral.call, name, "list")
    local okS, size = pcall(peripheral.call, name, "size")
    if not ok or type(list) ~= "table" then return "unreadable" end
    local count, kinds, seen = 0, {}, {}
    for _, it in pairs(list) do
        count = count + it.count
        local short = it.name:gsub("^[^:]+:", "")
        if not seen[short] and #kinds < 3 then
            seen[short] = true
            kinds[#kinds + 1] = short
        end
    end
    local s = string.format("%s slots, ", okS and tostring(size) or "?")
    if count == 0 then return s .. "empty" end
    return s .. count .. " items: " .. table.concat(kinds, ", ")
end

-- Interactive picker for the three chests (and the monitor, if there is
-- more than one). Saves the result to smelter_setup so smelter.cfg never
-- needs editing.
local function runSetup()
    term.clear()
    term.setCursorPos(1, 1)
    print("Super Smelter setup")
    print("-------------------")

    local invs = listInventories()
    if #invs < 3 then
        error("Setup needs 3 chests/inventories on the wired network but found "
            .. #invs .. ". Attach wired modems (right-click them so they turn red) and run `super_smelter setup` again.")
    end

    local termW = term.getSize()
    print("Inventories on the network:")
    for i, name in ipairs(invs) do
        local desc = describeInventory(name)
        if #invs <= 7 then
            print(string.format("%d. %s", i, name))
            print("     " .. desc)
        else
            print((string.format("%d. %s (%s)", i, name, desc)):sub(1, termW))
        end
    end
    print("")
    print("Tip: put an item in just the chest you're naming if they look alike.")
    print("")

    local used = {}
    local function ask(prompt)
        while true do
            write(prompt .. ": ")
            local ans = (read() or ""):match("^%s*(.-)%s*$")
            local pick
            local n = tonumber(ans)
            if n and invs[n] then
                pick = invs[n]
            else
                for _, nm in ipairs(invs) do
                    if nm == ans then pick = nm end
                end
            end
            if not pick then
                print("  Enter a number from the list or an exact name.")
            elseif used[pick] then
                print("  Already used as the " .. used[pick] .. ". Pick a different one.")
            else
                used[pick] = prompt
                return pick
            end
        end
    end

    local choice = {}
    choice.itemInput = ask("Item input chest (raw items go in)")
    choice.fuelInput = ask("Fuel chest (coal etc. goes in)")
    choice.output    = ask("Output chest (results land here)")

    local mons = {}
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "monitor" then mons[#mons + 1] = name end
    end
    if #mons > 1 then
        print("")
        print("Monitors:")
        for i, name in ipairs(mons) do print(string.format("%d. %s", i, name)) end
        while true do
            write("Monitor number (Enter for 1): ")
            local ans = read() or ""
            local n = ans == "" and 1 or tonumber(ans)
            if n and mons[n] then
                choice.monitor = mons[n]
                break
            end
            print("  Enter a number from the list.")
        end
    end

    print("")
    print("Item input: " .. choice.itemInput)
    print("Fuel chest: " .. choice.fuelInput)
    print("Output:     " .. choice.output)
    if choice.monitor then print("Monitor:    " .. choice.monitor) end
    write("Save these? (Y/n): ")
    local yn = (read() or ""):lower()
    if yn == "n" or yn == "no" then return runSetup() end

    for k, v in pairs(choice) do
        overrides[k] = v
        cfg[k]       = v
    end
    if not saveOverrides() then error("Couldn't write " .. SETUP_FILE) end
    logEvent("Setup saved: in=" .. choice.itemInput .. " fuel=" .. choice.fuelInput .. " out=" .. choice.output)

    print("Saved to " .. SETUP_FILE .. ".")
    os.sleep(1)
    term.clear()
    term.setCursorPos(1, 1)
end

----------------------- MAIN -----------------------
-- (Re)resolves the chests and monitor by name. Used at startup, on
-- peripheral attach/detach events, and after a crash-restart.
local function rewrapCore()
    itemInput = wrap(cfg.itemInput)
    fuelInput = wrap(cfg.fuelInput)
    output    = wrap(cfg.output)
    monitor   = cfg.monitor and wrap(cfg.monitor) or peripheral.find("monitor")
end

----------------------- CONFIG EDITOR -----------------------
-- Runs on the computer's terminal next to the main loop (see uiLoop), so
-- smelting carries on while you edit. Opened by the CONFIG button on the
-- monitor or by pressing C on the computer. Changes apply immediately
-- and are saved to SETUP_FILE; smelter.cfg itself is never rewritten.

local function uiHeader(title)
    term.setBackgroundColour(colours.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColour(colours.yellow)
    print(title)
    term.setTextColour(colours.white)
    print("")
end

local function uiAsk(prompt)
    write(prompt)
    return (read() or ""):match("^%s*(.-)%s*$")
end

local function uiNote(msg, colour)
    term.setTextColour(colour or colours.lime)
    print(msg)
    term.setTextColour(colours.white)
    os.sleep(1.2)
end

local function fmtVal(v)
    if v == nil then return "(not set)" end
    if type(v) == "table" then return "(list)" end
    return tostring(v)
end

local function applyLive(key)
    if key == "textScale" then scaledMonitor = nil end -- re-apply on next draw
    if key == "monitor" then pcall(rewrapCore) end
end

local function setValue(key, val)
    cfg[key]       = val
    overrides[key] = deepCopy(val)
    saveOverrides()
    applyLive(key)
    logEvent("Config changed: " .. key)
end

local function resetValue(key)
    cfg[key]       = deepCopy(baseCfg[key])
    overrides[key] = nil
    saveOverrides()
    applyLive(key)
    logEvent("Config reset to file default: " .. key)
end

local function editScalar(s)
    local cur = cfg[s.key]
    if cur == nil then cur = s.def end
    uiHeader(s.label)
    print("Current:      " .. fmtVal(cur) .. (overrides[s.key] ~= nil and "  (changed here)" or ""))
    print("File default: " .. fmtVal(baseCfg[s.key] ~= nil and baseCfg[s.key] or s.def))
    print("")
    if s.t == "boolean" then
        print("Enter on or off.")
    elseif s.choices then
        local opts = {}
        for _, c in ipairs(s.choices) do opts[#opts + 1] = tostring(c) end
        print("Options: " .. table.concat(opts, ", "))
    else
        print(string.format("Range %s to %s%s.", s.min, s.max, s.int and ", whole numbers" or ""))
    end
    print("Type 'default' to reset, or just Enter to cancel.")
    local ans = uiAsk("> ")
    if ans == "" then return end
    if ans:lower() == "default" then
        resetValue(s.key)
        return uiNote("Reset to the file default.")
    end

    local val
    if s.t == "boolean" then
        local l = ans:lower()
        if l == "on" or l == "true" or l == "yes" or l == "1" then
            val = true
        elseif l == "off" or l == "false" or l == "no" or l == "0" then
            val = false
        end
    elseif s.choices then
        for _, c in ipairs(s.choices) do
            if tostring(c) == ans:lower() then val = c end
        end
    else
        local n = tonumber(ans)
        if n and n >= s.min and n <= s.max and (not s.int or n == math.floor(n)) then val = n end
    end
    if val == nil then return uiNote("Not a valid value - nothing changed.", colours.red) end
    setValue(s.key, val)
    uiNote("Saved.")
end

local function editSettings()
    while true do
        uiHeader("Settings   (* = changed here)")
        for i, s in ipairs(SCHEMA) do
            local v = cfg[s.key]
            if v == nil then v = s.def end
            print(string.format("%2d. %s: %s%s", i, s.label, fmtVal(v), overrides[s.key] ~= nil and " *" or ""))
        end
        print("")
        local ans = uiAsk("Number to edit, Enter to go back: ")
        if ans == "" then return end
        local s = SCHEMA[tonumber(ans) or 0]
        if s then editScalar(s) end
    end
end

-- Editor for a table setting: kind "map" (item id -> number) or "list"
-- (keywords). Paged to fit the terminal.
local function editCollection(title, key, kind)
    local page = 1
    while true do
        local tbl     = cfg[key] or {}
        local entries = {}
        if kind == "map" then
            for k in pairs(tbl) do entries[#entries + 1] = k end
            table.sort(entries)
        else
            for i, v in ipairs(tbl) do entries[i] = v end
        end
        local _, th = term.getSize()
        local per   = math.max(3, th - 7)
        local pages = math.max(1, math.ceil(#entries / per))
        page = math.max(1, math.min(page, pages))

        uiHeader(string.format("%s (%d/%d)%s", title, page, pages, overrides[key] ~= nil and " *" or ""))
        for i = (page - 1) * per + 1, math.min(#entries, page * per) do
            if kind == "map" then
                print(string.format("%3d. %s = %s", i, entries[i], tostring(tbl[entries[i]])))
            else
                print(string.format("%3d. %s", i, entries[i]))
            end
        end
        print("")
        print("a=add  #=edit  n/p=page  r=reset  Enter=back")
        local ans = uiAsk("> "):lower()

        if ans == "" then
            return
        elseif ans == "n" then
            page = page % pages + 1
        elseif ans == "p" then
            page = (page - 2) % pages + 1
        elseif ans == "r" then
            if uiAsk("Reset to the config-file default? (y/N): "):lower() == "y" then
                resetValue(key)
                uiNote("Reset.")
            end
        elseif ans == "a" then
            local t = deepCopy(tbl)
            if kind == "map" then
                local name = uiAsk("Item id (e.g. minecraft:coal): ")
                if name ~= "" then
                    if not name:find(":", 1, true) then name = "minecraft:" .. name end
                    local v = tonumber(uiAsk("Items one of them smelts (e.g. 8): "))
                    if v and v > 0 then
                        t[name:lower()] = v
                        setValue(key, t)
                        uiNote("Saved.")
                    else
                        uiNote("Value must be a number above 0.", colours.red)
                    end
                end
            else
                local entry = uiAsk("New entry: ")
                if entry ~= "" then
                    t[#t + 1] = entry:lower()
                    setValue(key, t)
                    uiNote("Saved.")
                end
            end
        else
            local n    = tonumber(ans)
            local name = n and entries[n]
            if name then
                local t = deepCopy(tbl)
                if kind == "map" then
                    local v = uiAsk(name .. " = " .. tostring(t[name]) .. "  new value (x removes, Enter keeps): ")
                    if v:lower() == "x" then
                        t[name] = nil
                        setValue(key, t)
                        uiNote("Removed.")
                    elseif tonumber(v) and tonumber(v) > 0 then
                        t[name] = tonumber(v)
                        setValue(key, t)
                        uiNote("Saved.")
                    elseif v ~= "" then
                        uiNote("Not a valid value - nothing changed.", colours.red)
                    end
                elseif uiAsk("Remove '" .. name .. "'? (y/N): "):lower() == "y" then
                    table.remove(t, n)
                    setValue(key, t)
                    uiNote("Removed.")
                end
            end
        end
    end
end

-- Runs fn; a Ctrl+T ("Terminated") must still stop the program, anything
-- else is shown as a message instead of killing the editor.
local function uiSafe(fn)
    local ok, err = pcall(fn)
    if not ok then
        if tostring(err):find("Terminated", 1, true) then error(err, 0) end
        uiNote("Error: " .. tostring(err), colours.red)
    end
end

local function runConfigEditor()
    uiActive = true
    local ok, err = pcall(function()
        while true do
            uiHeader("Super Smelter config   (smelting continues)")
            print("1. Settings (timing, limits, text scale)")
            print("2. Pick chests / monitor again")
            print("3. Fuel values")
            print("4. Ore keywords")
            print("5. Food keywords")
            print("6. Not-smeltable keywords")
            print("7. Empty containers (e.g. buckets)")
            print("")
            print("Changes apply right away and are saved to")
            print(SETUP_FILE .. "; smelter.cfg is left as it is.")
            print("")
            local ans = uiAsk("Choose (Enter to close): ")
            if ans == "" then break end
            if ans == "1" then
                uiSafe(editSettings)
            elseif ans == "2" then
                uiSafe(function()
                    runSetup()
                    scaledMonitor = nil
                    pcall(rewrapCore)
                end)
            elseif ans == "3" then
                uiSafe(function() editCollection("Fuel values", "fuelValues", "map") end)
            elseif ans == "4" then
                uiSafe(function() editCollection("Ore keywords", "ores", "list") end)
            elseif ans == "5" then
                uiSafe(function() editCollection("Food keywords", "food", "list") end)
            elseif ans == "6" then
                uiSafe(function() editCollection("Not-smeltable keywords", "notSmeltable", "list") end)
            elseif ans == "7" then
                uiSafe(function() editCollection("Empty containers", "emptyContainers", "list") end)
            end
        end
    end)
    uiActive = false
    term.setBackgroundColour(colours.black)
    term.setTextColour(colours.white)
    term.clear()
    term.setCursorPos(1, 1)
    if not ok then
        if tostring(err):find("Terminated", 1, true) then error(err, 0) end
        printError("Config editor error: " .. tostring(err))
        logEvent("Config editor error: " .. tostring(err))
    end
end

-- Waits for the CONFIG button (queued by handleTouch) or the C key, then
-- runs the editor. Runs alongside mainLoop via parallel.waitForAny.
local function uiLoop()
    while true do
        local e, p1 = os.pullEvent()
        if e == "smelter_config" or (e == "char" and (p1 == "c" or p1 == "C")) then
            runConfigEditor()
        end
    end
end

local function init()
    loadConfig()
    loadRecentEvents()

    -- First run (names not configured anywhere) or `super_smelter setup`
    if args[1] == "setup" or not (cfg.itemInput and cfg.fuelInput and cfg.output) then
        runSetup()
    end

    loadStats()
    loadState()
    resetSession()

    -- Peripherals can take a few seconds to attach after a world load,
    -- so give them a moment before treating anything as missing.
    for attempt = 1, 10 do
        findFurnaces()
        rewrapCore()
        if #allFurnaces > 0 and itemInput and fuelInput and output then break end
        if attempt == 1 then print("Waiting for furnaces and chests to attach...") end
        os.sleep(1)
    end

    if #allFurnaces == 0 then error("No furnaces found!") end

    local hint = " Run `super_smelter setup` to pick it again."
    if not itemInput then error("Item input '" .. tostring(cfg.itemInput) .. "' not found." .. hint) end
    if not fuelInput then error("Fuel chest '" .. tostring(cfg.fuelInput) .. "' not found." .. hint) end
    if not output then error("Output chest '" .. tostring(cfg.output) .. "' not found." .. hint) end

    print("Super Smelter v3.16 started")
    print(string.format("Regular: %d  Blast: %d  Smoker: %d",
        #furnaces.regular, #furnaces.blast, #furnaces.smoker))
    print("Press C here, or tap CONFIG on the monitor, to edit settings.")
    logEvent(string.format("Started v3.16 - R:%d B:%d S:%d",
        #furnaces.regular, #furnaces.blast, #furnaces.smoker))
end

-- "Waiting" = input loaded but no fuel in the slot and none committed.
-- That's normal for a split second after loading (fuel goes in on the
-- next tick), so only flag furnaces that stay that way for
-- cfg.waitAlertSec. Logs once per furnace per episode and keeps the
-- monitor banner up while any furnace is still stuck.
local waitingSince = {} -- [furnaceName] = epoch ms it was first seen waiting
local waitAlerted  = {} -- [furnaceName] = true once logged for this episode

local function watchWaiting(snap)
    if paused then -- waiting is expected while paused
        waitingSince, waitAlerted = {}, {}
        return 0
    end

    local now     = os.epoch("utc")
    local limitS  = cfg.waitAlertSec or 60
    local fresh   = {}
    local stuck   = 0

    for _, f in ipairs(allFurnaces) do
        local s       = snap[f.name]
        local waiting = false
        if s and not s.broken and s.input and s.input.count > 0 then
            local fueled = (s.fuel and s.fuel.count > 0) or (fuelCommitted[f.name] or 0) > 0
            waiting = not fueled
        end

        if waiting then
            local since = waitingSince[f.name] or now
            waitingSince[f.name] = since
            if now - since >= limitS * 1000 then
                stuck = stuck + 1
                if not waitAlerted[f.name] then
                    waitAlerted[f.name] = true
                    fresh[#fresh + 1] = f.name
                end
            end
        else
            waitingSince[f.name] = nil
            waitAlerted[f.name]  = nil
        end
    end

    if #fresh > 0 then
        local reason = "fuel isn't reaching it"
        if countItems(fuelInput) == 0 then reason = "the fuel chest is empty" end
        local who = (#fresh <= 3) and table.concat(fresh, ", ") or (#fresh .. " furnaces")
        logEvent(string.format("Waiting over %ds for fuel: %s (%s)", limitS, who, reason))
    end
    if stuck > 0 then
        setWarn(string.format("%d furnace%s waiting for fuel %ds+", stuck, stuck == 1 and "" or "s", limitS))
    end
    return stuck
end

----------------------- BASE ALERTS -----------------------
-- Conditions sent to the status hub. Checked at most every EVERY_MS,
-- reading the chests through their own pcall (safeList hides errors as
-- "empty"). A problem must be seen on every check for HOLD_MS before it
-- is raised; it clears at once (notify holds clears for 10 s itself).
local alerts = { EVERY_MS = 5000, HOLD_MS = 10000, last = nil, since = {} }

function alerts.hold(key, active, sev, title, detail, now)
    if not active then
        alerts.since[key] = nil
        notify.clear(key)
        return
    end
    alerts.since[key] = alerts.since[key] or now
    if now - alerts.since[key] >= alerts.HOLD_MS then notify.raise(key, sev, title, detail) end
end

-- { items, used, size } of a chest, or nil if it is missing or does not answer
function alerts.read(inv, withSize)
    if not inv then return nil end
    local ok, list = pcall(inv.list)
    if not ok or type(list) ~= "table" then return nil end
    local r = { items = 0, used = 0 }
    for _, item in pairs(list) do
        r.used = r.used + 1
        r.items = r.items + (type(item) == "table" and tonumber(item.count) or 0)
    end
    if withSize then
        local okSize, n = pcall(inv.size)
        if not okSize or type(n) ~= "number" then return nil end
        r.size = n
    end
    return r
end

-- stuck: furnaces waiting for fuel past waitAlertSec (0 while paused)
function alerts.check(stuck)
    local now = os.epoch("utc")
    if alerts.last and now - alerts.last < alerts.EVERY_MS then return end
    alerts.last = now
    local inp, fuel, out = alerts.read(itemInput), alerts.read(fuelInput), alerts.read(output, true)
    local missing = {}
    if not inp then missing[#missing + 1] = "input " .. tostring(cfg.itemInput) end
    if not fuel then missing[#missing + 1] = "fuel " .. tostring(cfg.fuelInput) end
    if not out then missing[#missing + 1] = "output " .. tostring(cfg.output) end
    alerts.hold("chest", #missing > 0, "crit", "Chest missing", table.concat(missing, ", "), now)
    if #missing > 0 then return end -- fuel, output and waiting stay as they are

    alerts.hold("fuel", not paused and fuel.items == 0 and (inp.items > 0 or stuck > 0), "crit", "Out of fuel",
        string.format("%d items queued, %d furnaces waiting", inp.items, stuck), now)

    local free, warnSlots = out.size - out.used, cfg.outputWarnSlots or 6
    local sev, title
    if free <= 0 then
        sev, title = (not paused and inp.items > 0) and "crit" or "warn", "Output chest full"
    elseif warnSlots > 0 and warnSlots < out.size and free <= warnSlots then
        sev, title = "warn", "Output chest low"
    end
    alerts.hold("output", sev ~= nil, sev, title, string.format("%d of %d slots free", math.max(0, free), out.size), now)

    if stuck > 0 and fuel.items > 0 then
        notify.raise("waiting", "warn", "Furnaces waiting for fuel",
            string.format("%d furnace%s, fuel isn't reaching them", stuck, stuck == 1 and "" or "s"))
    else
        notify.clear("waiting")
    end
end

local function mainLoop()
    while true do
        loopCount = loopCount + 1
        if loopCount % (cfg.hotReloadEvery or 20) == 0 then
            findFurnaces()
        end

        local snap, anyBroken = snapshotFurnaces()
        if anyBroken then
            -- A furnace failed to respond at all this tick: refresh
            -- the furnace list (drops it if it's really gone, keeps
            -- it if it was transient) and re-snapshot so the rest of
            -- this loop iteration works off a consistent list.
            findFurnaces()
            snap = snapshotFurnaces()
        end

        if not seeded then
            seeded = true
            seedCommitted(snap)
        end

        pullOutputs(snap)
        updateRate()
        if not paused then
            ejectStuck(snap)
            sweepJunk()
            distributeFuel(snap)
            distributeItems(snap)
        end
        pcall(alerts.check, watchWaiting(snap))

        calculateETA(snap)

        -- Batch stats to disk instead of writing on every tick that moves items/fuel.
        if statsDirty and (loopCount % (cfg.statsSaveEvery or 20) == 0) then
            saveStats()
        end
        if loopCount % (cfg.statsSaveEvery or 20) == 0 then
            pcall(saveState)
        end

        local active = select(1, getCounts("regular", snap))
            + select(1, getCounts("blast", snap))
            + select(1, getCounts("smoker", snap))

        statusMsg = paused and "PAUSED" or (active > 0 and "Smelting..." or "Idle")

        drawMonitor(snap)

        if not uiActive then -- the config editor owns the terminal while open
            term.setCursorPos(1, 1)
            term.clearLine()
            print(string.format("Smelter v3.16 | %s | Prefer:%s | ETA %s | Rate %d/min",
                statusMsg, preferMode:upper(), formatETA(etaSeconds), lastRate))
        end

        local timer = os.startTimer(cfg.sleepInterval or 1.5)
        while true do
            local e, p1, p2, p3 = os.pullEvent()
            if e == "timer" and p1 == timer then
                break
            elseif e == "monitor_touch" then
                if handleTouch(p2, p3) then
                    drawMonitor(snap) -- redraw immediately using the same snapshot; cheap, just a re-blit of changed cells
                end
            elseif e == "peripheral" or e == "peripheral_detach" then
                -- A peripheral (furnace, chest, monitor, or something
                -- else entirely) was attached or detached. Refresh the
                -- furnace list immediately instead of waiting for the
                -- hotReloadEvery poll, and re-wrap any of our core
                -- chests/monitor if that's what changed.
                findFurnaces()
                rewrapCore() -- re-resolve chests/monitor; cheap
                break -- run a fresh cycle right away instead of waiting for the timer
            end
        end
    end
end

-- Startup errors (bad config, missing peripherals) are fatal. Errors
-- inside the main loop are logged and the loop is restarted after a
-- short pause; only Ctrl+T (Terminated) actually stops the program.
local ok, err = pcall(init)

if ok then
    while true do
        -- mainLoop does the smelting; uiLoop waits for the config editor
        -- to be opened. Either one failing ends the pair (and restarts it).
        ok, err = pcall(parallel.waitForAny, mainLoop, uiLoop, notify.loop)
        uiActive = false

        -- Make sure any pending stats are flushed even if we crashed.
        if statsDirty then pcall(saveStats) end
        pcall(saveState)

        if tostring(err):find("Terminated", 1, true) then
            logEvent("Stopped (terminated)")
            break
        end

        notify.crit("Smelter error, restarting", tostring(err))
        printError("Main loop error (restarting in 5s): " .. tostring(err))
        logEvent("Main loop error, restarting: " .. tostring(err))
        if monitor then
            pcall(function()
                monitor.setBackgroundColour(colours.black)
                monitor.clear()
                monitor.setCursorPos(1, 1)
                monitor.setTextColour(colours.red)
                monitor.write("ERROR: " .. tostring(err))
            end)
        end
        scaledMonitor = nil
        bufferW, bufferH = 0, 0

        os.sleep(5)
        pcall(findFurnaces)
        pcall(rewrapCore)
    end
else
    if statsDirty then pcall(saveStats) end
    logEvent("Fatal startup error: " .. tostring(err))
    if not tostring(err):find("Terminated", 1, true) then notify.crit("Smelter failed to start", tostring(err)) end
    printError(err)
end
