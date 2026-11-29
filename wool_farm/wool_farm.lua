-- version: 2
--[[
    Wool Farm Management System

    - Tracks which chest(s) each wool color is stored in (chest_wool_data,
      persisted separately from UI state)
    - Storage tab: live per-color stock + an overall capacity progress bar
    - Deposit tab: player puts wool in the deposit chest, presses a button,
      the program sorts it into the right chest(s)
    - Retrieve tab: build a cart of (color, amount) requests across
      multiple colors, then submit them all at once
    - Settings tab: on-demand chest scanning (never automatic -- see the
      note below), a manual "Rebalance Now" trigger, and a pause switch
      for shear refilling
    - refillShearsLoop() and rebalanceLoop() both always keep running (via
      parallel.waitForAny alongside the UI loop) -- the shear pause switch
      just skips the refill ACTION for one cycle, it doesn't stop that
      loop itself, and rebalancing has no pause switch at all since it's
      what keeps the farm's automatic collection from backing up

    HOW NEW CHESTS GET ASSIGNED TO A COLOR:
    The farm's automatic wool collection (shearing -> hoppers -> chest)
    happens entirely outside this program -- Lua code never controls that
    part. But every chest here is also connected to the computer network,
    and pushItems works over that network regardless of physical
    adjacency -- no hopper chain required for software-driven transfers.
    That gives two distinct ways a backup chest gets claimed for a color:

    1. Deposit: wool goes into the color's existing backup chests first,
       then its main chests (so deposits don't compete with the hoppers
       for the nearly-full main chests). If all of those are full, the
       program claims an empty backup chest and pushes straight into it.
    2. Rebalancing (rebalanceLoop, always running): periodically checks
       every color's main chest(s) for fullness, treating each one on its
       own (separate hopper-fed banks of the same color are all relieved
       in the same pass). For each nearly-full one, the program relocates
       a chunk of its contents into that color's existing backup chests,
       and claims a fresh empty backup chest for whatever they couldn't
       take -- freeing slots so that chest's hopper can keep depositing
       incoming wool from the farm, even though nothing about the physical
       hopper wiring changed.
    A freshly-claimed chest that ends up receiving nothing is unassigned
    again straight away, so it doesn't sit reserved but empty.

    In both cases the backup chest itself doesn't need to be hopper-wired
    at all -- just connected to the same wired network as the computer.
    Scanning (the Scan button) is a third, read-only way a chest gets
    tracked: if a chest already has recognizable wool in it (e.g. because
    a hopper chain independently overflowed into it), Scan will detect and
    assign it. That one only ever runs on demand, by design -- never
    automatically/periodically.

    STORAGE LOCK:
    Every peripheral call yields, so the UI click handlers and the
    background loops interleave. Anything that moves wool between chests
    or edits chest_wool_data (deposit, retrieve, scan, rebalance) runs
    inside withStorageLock(), a simple cooperative lock: one storage
    operation at a time, others wait their turn. The lock is re-entrant
    for the coroutine already holding it (so e.g. a locked caller can
    call another locked function without deadlocking) and is always
    released, even if the operation errors. Click handlers are wrapped in
    pcall, so a peripheral error (e.g. a disconnected chest) is logged and
    shown in that tab's status label instead of crashing the program.
]]

local ButtonManager = require("ButtonManager")

------------------------------------------------------------------
-- CONFIG: special-purpose chests (peripheral names), read from wool.cfg.
-- These are never used for wool storage -- ignore_chests below is built
-- from them. There are no built-in names: with wool.cfg missing, broken or
-- any chest left blank, the program says what to edit and stops (a normal
-- exit, so it is not restarted) before touching any chest or data. A name
-- that is not a connected inventory makes it wait (see below).
------------------------------------------------------------------

local CONFIG_FILE = "wool.cfg"
local CHESTS = {
    { key = "retrieve", what = "retrieved wool is delivered here" },
    { key = "deposit", what = "player puts wool to deposit here" },
    { key = "shears", what = "spare shears for the dispensers" },
}

-- How to find a chest's peripheral name (CC:Tweaked: right-clicking a wired
-- modem toggles it, so on a connected one the click disconnects the chest).
local HOW_TO_FIND = {
    "Find a name: right-click the chest's wired modem",
    "(chat shows it). If the modem was already on,",
    "that click turns it OFF: right-click it again to",
    "reconnect. Few devices? peripherals lists them.",
}
local CHECK_SECONDS = 5 -- how often a missing chest is looked for again

-- The chest names, or nil and the lines to show.
local function loadChestConfig()
    local howTo = {
        HOW_TO_FIND[1], HOW_TO_FIND[2], HOW_TO_FIND[3], HOW_TO_FIND[4],
        "Then run wool_farm again (or reboot).",
    }
    if not fs.exists(CONFIG_FILE) then
        local lines = {
            "wool_farm: " .. CONFIG_FILE .. " not found. Create it",
            "(edit " .. CONFIG_FILE .. ") with your three special chests:",
            '  return { retrieve = "...", deposit = "...",',
            '           shears = "..." }',
        }
        for _, l in ipairs(howTo) do lines[#lines + 1] = l end
        return nil, lines
    end
    local function broken(why)
        return nil, { "wool_farm: " .. CONFIG_FILE .. " is broken:", "  " .. why,
            "Fix it (edit " .. CONFIG_FILE .. "), then run wool_farm again." }
    end
    local handle = fs.open(CONFIG_FILE, "r")
    if not handle then return broken("it cannot be read") end
    local text = handle.readAll() or ""
    handle.close()
    local fn, err = load(text, "=" .. CONFIG_FILE, "t", {})
    if not fn then return broken(tostring(err)) end
    local ok, cfg = pcall(fn)
    if not ok then return broken(tostring(cfg)) end
    if type(cfg) ~= "table" then return broken("it must return a table") end
    local known = {}
    for _, c in ipairs(CHESTS) do known[c.key] = true end
    for key in pairs(cfg) do
        if not known[key] then return broken("unknown setting " .. tostring(key)) end
    end
    local unset = {}
    for _, c in ipairs(CHESTS) do
        local v = cfg[c.key]
        if v ~= nil and type(v) ~= "string" then return broken(c.key .. " must be a chest name in quotes") end
        if v == nil or v == "" then unset[#unset + 1] = "  " .. c.key .. ": " .. c.what end
    end
    if #unset > 0 then
        local lines = { "wool_farm: set these chests in " .. CONFIG_FILE .. " first:" }
        for _, l in ipairs(unset) do lines[#lines + 1] = l end
        lines[#lines + 1] = "Type each chest's peripheral name between the"
        lines[#lines + 1] = "quotes (edit " .. CONFIG_FILE .. "), like this:"
        lines[#lines + 1] = '  retrieve = "minecraft:chest_12",'
        for _, l in ipairs(howTo) do lines[#lines + 1] = l end
        return nil, lines
    end
    return cfg
end

------------------------------------------------------------------
-- BASE ALERTS to the status hub (works without notify.lua or a modem)
------------------------------------------------------------------
local okNotify, notify = pcall(require, "notify")
if not okNotify then
    notify = setmetatable({ loop = function() while true do sleep(3600) end end },
        { __index = function() return function() end end })
end
notify.setup("wool")

local alert = {
    SHEARS_LOW = 4,          -- "Shears low" at this many spares or fewer
    SHEARS_CRIT_SLEEP = 60,  -- refill loop sleep while "Out of shears" is raised (else 600)
    CHEST_HOLD = 30,         -- seconds of missing chests before the alert
    failing = {},            -- title -> true while a once-per-streak event is failing
    storage = {},            -- itemName -> clean passes since it was last blocked
}

-- Once per streak: sent when the work starts failing, again only after alert.ok.
function alert.fail(title, detail)
    if not alert.failing[title] then
        alert.failing[title] = true
        notify.warn(title, detail)
    end
end
function alert.ok(title) alert.failing[title] = nil end

local chestConfig, configProblem = loadChestConfig()
if not chestConfig then
    for _, line in ipairs(configProblem) do print(line) end
    notify.crit("Wool farm not configured", table.concat({ configProblem[1], configProblem[2], configProblem[3] }, " "))
    return
end

-- One line per configured chest that is not on the network or is not an
-- inventory (only reads peripheral names and types: no chest is used).
local function chestProblems()
    local lines = {}
    for _, c in ipairs(CHESTS) do
        local name = chestConfig[c.key]
        local why
        if not peripheral.isPresent(name) then
            why = "not found"
        else
            why = "not a chest"
            for _, t in ipairs({ peripheral.getType(name) }) do
                if t == "inventory" then why = nil end
            end
        end
        if why then lines[#lines + 1] = "  " .. c.key .. " = " .. name .. ": " .. why end
    end
    return lines
end

-- Waits until all three are there: after a chunk or server restart a chest
-- can be missing for a moment, so this never gives up. Ctrl+T stops it
-- (a normal exit, so the updater does not restart it).
do
    local shown = nil
    local since = os.clock()
    while true do
        local problems = chestProblems()
        if #problems == 0 then break end
        if os.clock() - since >= alert.CHEST_HOLD then
            notify.raise("chests", "crit", "Wool farm waiting for chests", table.concat(problems, ";"))
        end
        local text = table.concat(problems, "\n")
        if text ~= shown then -- print again only when something changed
            shown = text
            print("wool_farm: waiting for these chests in " .. CONFIG_FILE .. ":")
            for _, l in ipairs(problems) do print(l) end
            print("Not found: is its modem on? A chest can also")
            print("be missing for a moment after a restart.")
            print("A wrong name: Ctrl+T, edit " .. CONFIG_FILE .. ",")
            print("then run wool_farm again (or reboot).")
            for _, l in ipairs(HOW_TO_FIND) do print(l) end
            print("Checking every " .. CHECK_SECONDS .. " s (Ctrl+T to stop).")
        end
        local timer = os.startTimer(CHECK_SECONDS)
        while true do
            local ev, a = os.pullEventRaw()
            if ev == "terminate" then
                print("wool_farm stopped.")
                return
            end
            if (ev == "timer" and a == timer) or ev == "peripheral" then break end
        end
        notify.tick()
    end
    notify.clear("chests")
    if shown then print("wool_farm: all chests found, starting.") end
end
local retrieveChestName = chestConfig.retrieve -- retrieved wool is delivered here
local depositChestName = chestConfig.deposit   -- player puts wool to deposit here
local shearsChestName = chestConfig.shears     -- spare shears for the dispensers

-- Chests to never touch or consider for wool storage.
local ignore_chests = {
    [retrieveChestName] = true,
    [depositChestName] = true,
    [shearsChestName] = true,
}

local monitor = peripheral.find("monitor")
if not monitor then
    notify.crit("Wool farm failed to start", "no monitor")
    error("wool_farm: no monitor found (attach an advanced monitor)", 0)
end
monitor.setTextScale(0.5)
monitor.setBackgroundColor(colors.black)
monitor.clear()

------------------------------------------------------------------
-- PERIPHERALS
------------------------------------------------------------------

-- Populated/refreshed by refreshChestList(). chests is the raw list of
-- wrapped peripherals; chestsByName maps peripheral name -> wrapped
-- peripheral for quick lookup by the names stored in chest_wool_data.
local chests = {}
local chestsByName = {}

-- Wraps one of the special-purpose chests above fresh each time it's
-- needed (so a chest reconnected after startup is picked up), with a
-- clear error if it isn't on the network.
local function getConfiguredChest(name, label)
    local chest = peripheral.wrap(name)

    if not chest then
        error(label .. " chest (" .. name .. ") not found -- check it's connected to the network", 0)
    end

    return chest
end

-- Forward declaration: assigned once the UI (and its log list) exists,
-- but domain logic further down needs to be able to call it regardless of
-- definition order -- same trick ButtonManager.lua uses internally for
-- fireEvent/invalidate. Anything logged before the UI exists just prints.
local logMessage

------------------------------------------------------------------
-- SAVE / LOAD (domain data -- separate from ButtonManager's own UI-state
-- save/load, which uses a different file)
------------------------------------------------------------------

-- Atomic: writes to filename..".tmp" first, then swaps it into place, so a
-- crash mid-write can never leave a truncated file behind. Never throws --
-- returns true, or false + the error (and prints it).
local function save(filename, data)
    local tmp = filename .. ".tmp"

    local ok, err = pcall(function()
        local serialized = textutils.serialise(data)
        local handle, openErr = fs.open(tmp, "w")

        if not handle then
            error(tostring(openErr), 0)
        end

        handle.write(serialized)
        handle.close()

        if fs.exists(filename) then
            fs.delete(filename)
        end

        fs.move(tmp, filename)
    end)

    if not ok then
        print("Failed to save " .. filename .. ": " .. tostring(err))
    end

    return ok, err
end

-- Returns the saved table, or default_value if the file is missing,
-- corrupt/truncated, or doesn't contain a table.
local function load(filename, default_value)
    local path = filename

    -- A crash between save()'s delete and move leaves only the .tmp.
    if not fs.exists(path) and fs.exists(filename .. ".tmp") then
        path = filename .. ".tmp"
    end

    local handle = fs.open(path, "r")

    if handle then
        local data = handle.readAll()
        handle.close()

        local value = data and textutils.unserialize(data)

        if type(value) == "table" then
            return value
        end

        print("Warning: " .. path .. " is corrupt or empty -- using defaults")
    end

    return default_value
end

------------------------------------------------------------------
-- STORAGE LOCK (see the header note)
------------------------------------------------------------------

local storageLockOwner = nil -- the coroutine currently holding the lock, or nil

-- Runs fn(...) while holding the storage lock and returns its results.
-- Waits (yielding) until the lock is free. Re-entrant for the coroutine
-- that already holds it. The lock is released even if fn errors; the
-- error is then re-raised to the caller.
local function withStorageLock(fn, ...)
    local me = coroutine.running()

    if storageLockOwner == me then
        return fn(...)
    end

    while storageLockOwner ~= nil do
        sleep(0.1)
    end

    storageLockOwner = me
    local results = table.pack(pcall(fn, ...))
    storageLockOwner = nil

    if not results[1] then
        error(results[2], 0)
    end

    return table.unpack(results, 2, results.n)
end

------------------------------------------------------------------
-- WOOL COLOR TABLE
------------------------------------------------------------------

local WOOL_COLORS = {
    { name = "White",      itemName = "minecraft:white_wool" },
    { name = "Orange",     itemName = "minecraft:orange_wool" },
    { name = "Magenta",    itemName = "minecraft:magenta_wool" },
    { name = "Light Blue", itemName = "minecraft:light_blue_wool" },
    { name = "Yellow",     itemName = "minecraft:yellow_wool" },
    { name = "Lime",       itemName = "minecraft:lime_wool" },
    { name = "Pink",       itemName = "minecraft:pink_wool" },
    { name = "Gray",       itemName = "minecraft:gray_wool" },
    { name = "Light Gray", itemName = "minecraft:light_gray_wool" },
    { name = "Cyan",       itemName = "minecraft:cyan_wool" },
    { name = "Purple",     itemName = "minecraft:purple_wool" },
    { name = "Blue",       itemName = "minecraft:blue_wool" },
    { name = "Brown",      itemName = "minecraft:brown_wool" },
    { name = "Green",      itemName = "minecraft:green_wool" },
    { name = "Red",        itemName = "minecraft:red_wool" },
    { name = "Black",      itemName = "minecraft:black_wool" },
}

local WOOL_ITEM_TO_INFO = {}

for _, entry in ipairs(WOOL_COLORS) do
    WOOL_ITEM_TO_INFO[entry.itemName] = entry
end

local STACK_SIZE = 64
local RETRIEVE_STEP = 64

-- Overflow rebalancing (see the header note): once a color's chest is at
-- least this full, relocate a chunk of its contents into a backup chest
-- over the network so its hopper has room to keep depositing.
local REBALANCE_FULL_THRESHOLD = 0.9
local REBALANCE_CHUNK = STACK_SIZE * 4
local REBALANCE_INTERVAL_SECONDS = 60
local DEFAULT_CHEST_POLL_INTERVAL_SECONDS = 2 -- overridable at runtime via the Settings tab's slider

------------------------------------------------------------------
-- CHEST -> COLOR MAPPING DATA
------------------------------------------------------------------

local chest_wool_data_file = "chest_wool_data"
local chest_wool_data = load(chest_wool_data_file, {})

-- Drop anything malformed so the rest of the code can rely on every
-- entry having main/backup lists.
for itemName, lists in pairs(chest_wool_data) do
    if type(lists) ~= "table" then
        chest_wool_data[itemName] = nil
    else
        lists.main = type(lists.main) == "table" and lists.main or {}
        lists.backup = type(lists.backup) == "table" and lists.backup or {}
    end
end

-- Saves chest_wool_data, logging (not throwing) on failure.
local function saveChestData()
    local ok, err = save(chest_wool_data_file, chest_wool_data)

    if ok then alert.ok("Wool save failed") else alert.fail("Wool save failed", tostring(err)) end

    if not ok and logMessage then
        logMessage("Save error", "Failed to save chest data: " .. tostring(err))
    end
end

-- Removes the first occurrence of `value` from an array; true if found.
local function removeFromList(list, value)
    for i, v in ipairs(list) do
        if v == value then
            table.remove(list, i)
            return true
        end
    end

    return false
end

local function refreshChestList()
    chests = { peripheral.find("minecraft:chest") }
    chestsByName = {}

    for _, chest in ipairs(chests) do
        chestsByName[peripheral.getName(chest)] = chest
    end
end

------------------------------------------------------------------
-- UTILITIES
------------------------------------------------------------------

local function descendingOrder(unsorted_table)
    local sorted = {}

    for name, value in pairs(unsorted_table) do
        table.insert(sorted, { name = name, value = value })
    end

    table.sort(sorted, function(a, b)
        return a.value > b.value -- Descending
    end)

    return sorted
end

local function formatNumber(n)
    local formatted = tostring(math.floor(n))
    local inserted

    repeat
        formatted, inserted = formatted:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
    until inserted == 0

    return formatted
end

------------------------------------------------------------------
-- CHEST SCANNING / ASSIGNMENT
------------------------------------------------------------------

-- Returns the most common (by total count) recognized wool item name in a
-- chest, or nil if it holds no wool.
local function detectChestWool(chest)
    local counts = {}

    for slot, item in pairs(chest.list()) do
        if item and WOOL_ITEM_TO_INFO[item.name] then
            counts[item.name] = (counts[item.name] or 0) + item.count
        end
    end

    local best, bestCount = nil, 0

    for itemName, count in pairs(counts) do
        if count > bestCount then
            best, bestCount = itemName, count
        end
    end

    return best
end

-- chest_wool_data[itemName] is { main = {...}, backup = {...} }:
--   main   -- discovered via scanning (i.e. part of the physical,
--             hopper-fed farm, however many chests that bank has grown to)
--   backup -- claimed on demand by software (deposit overflow, or
--             rebalancing relieving a full main chest) -- these are a
--             shared pool any color can reclaim once emptied back out.
local function isChestAssigned(chestName)
    for _, lists in pairs(chest_wool_data) do
        for _, name in ipairs(lists.main or {}) do
            if name == chestName then
                return true
            end
        end

        for _, name in ipairs(lists.backup or {}) do
            if name == chestName then
                return true
            end
        end
    end

    return false
end

-- Every currently-known, non-ignored chest that isn't assigned to any
-- color AND is completely empty -- the backup pool that deposits (and
-- only deposits -- see the note at the top of this file) can auto-claim.
local function getUnassignedEmptyChests()
    local pool = {}

    for name, chest in pairs(chestsByName) do
        if not ignore_chests[name] and not isChestAssigned(name) then
            local ok, items = pcall(chest.list) -- skip chests that have gone missing

            if ok and next(items) == nil then
                table.insert(pool, name)
            end
        end
    end

    return pool
end

-- Claims one empty, unassigned chest for a color (permanently -- it's
-- added to chest_wool_data right away, before anything is even moved into
-- it) and returns its name, or nil if there's no backup chest available.
-- This is the one piece of "auto-assignment" that's fully software-driven
-- -- no hopper chain required, since it just needs both chests reachable
-- over the network.
local function claimBackupChestFor(itemName)
    local pool = getUnassignedEmptyChests()
    local chosen = pool[1]

    if not chosen then
        return nil
    end

    chest_wool_data[itemName] = chest_wool_data[itemName] or { main = {}, backup = {} }
    table.insert(chest_wool_data[itemName].backup, chosen)

    return chosen
end

-- Re-lists attached chests (picking up newly-connected ones) and assigns
-- any not-yet-assigned chest to a color based on its current contents,
-- as a MAIN chest for that color. Only ever called on demand
-- (startup-if-no-data, or the Scan button) -- never automatically/
-- periodically, by design. Call via withStorageLock.
local function scanChests()
    refreshChestList()

    local newlyAssigned = 0

    for name, chest in pairs(chestsByName) do
        if not ignore_chests[name] and not isChestAssigned(name) then
            local woolName = detectChestWool(chest)

            if woolName then
                chest_wool_data[woolName] = chest_wool_data[woolName] or { main = {}, backup = {} }
                table.insert(chest_wool_data[woolName].main, name)
                newlyAssigned = newlyAssigned + 1
            end
        end
    end

    saveChestData()

    return newlyAssigned
end

------------------------------------------------------------------
-- STOCK / CAPACITY
--
-- getSystemTotals/getColorStock used to call chest.list() live, for every
-- chest, on every refresh (every 15s, plus after every deposit/retrieve
-- and any manual Refresh tap). Each chest.list() is a real network round
-- trip; doing dozens of them back-to-back in one uninterrupted Lua call
-- is exactly the kind of thing CraftOS has no way to time-slice, so the
-- whole program -- monitor taps included -- would hang for however long
-- that full sweep took.
--
-- Instead, chestPollLoop() (below, added to the same parallel.waitForAny
-- as everything else) refreshes exactly one chest's cache entry per
-- tick, sleeping chestPollIntervalSeconds (configurable via the Settings
-- tab's slider) in between. getSystemTotals/getColorStock only ever read
-- this cache -- never chest.list() directly -- so a refresh is now a
-- handful of table lookups, not a chest-by-chest network sweep. The
-- tradeoff: numbers reflect whatever each chest looked like at its last
-- poll, not necessarily right now, and the cache takes one full lap
-- (chest count x interval) to first fill in after startup.
------------------------------------------------------------------

local chestStockCache = {} -- chestName -> { items = <chest.list() result>, capacity = <number> }

local function getChestCapacity(chest)
    return chest.size() * STACK_SIZE
end

-- Re-reads one chest's cache entry right now. Used by the poll loop, and
-- directly after deposit/retrieve/rebalance touch a chest so the display
-- doesn't show stale numbers until the poller comes back around to it.
-- Silently leaves the old entry alone if the chest can't be read.
local function refreshChestCache(name)
    local chest = chestsByName[name]

    if not chest then
        return
    end

    local ok, items = pcall(chest.list)
    local okSize, capacity = pcall(getChestCapacity, chest)

    if ok and okSize then
        chestStockCache[name] = {
            items = items,
            capacity = capacity
        }
    end
end

-- Refreshes the cache for every chest name used as a key in `touched`.
local function refreshTouchedChests(touched)
    for name in pairs(touched) do
        refreshChestCache(name)
    end
end

-- How many non-ignored chests exist vs. how many have been polled at
-- least once -- shown on the Storage tab so "why are these numbers low"
-- has an answer during that first fill-in lap after startup.
local function getChestCacheCoverage()
    local total = 0
    local cached = 0

    for name in pairs(chestsByName) do
        if not ignore_chests[name] then
            total = total + 1

            if chestStockCache[name] then
                cached = cached + 1
            end
        end
    end

    return cached, total
end

local function sumChestListStockAndCapacity(chestNames, itemName)
    local total = 0
    local capacity = 0

    for _, name in ipairs(chestNames) do
        local cached = chestStockCache[name]

        if cached then
            capacity = capacity + cached.capacity

            for slot, item in pairs(cached.items) do
                if item and item.name == itemName then
                    total = total + item.count
                end
            end
        end
    end

    return total, capacity
end

-- Live stock + capacity for one color, summed across every main AND
-- backup chest currently assigned to it.
local function getColorStock(itemName)
    local lists = chest_wool_data[itemName]

    if not lists then
        return 0, 0
    end

    local mainTotal, mainCapacity = sumChestListStockAndCapacity(lists.main or {}, itemName)
    local backupTotal, backupCapacity = sumChestListStockAndCapacity(lists.backup or {}, itemName)

    return mainTotal + backupTotal, mainCapacity + backupCapacity
end

-- How many backup chests are currently in use, across all colors -- a
-- handy at-a-glance number for the Storage tab.
local function countBackupChestsInUse()
    local count = 0

    for _, lists in pairs(chest_wool_data) do
        count = count + #(lists.backup or {})
    end

    return count
end

-- Whole-system totals, from the cache -- including chests not yet
-- assigned to any color, so overall capacity is always accurate even
-- before a backup chest has been scanned/claimed.
local function getSystemTotals()
    local totalStored = 0
    local totalCapacity = 0

    for name in pairs(chestsByName) do
        if not ignore_chests[name] then
            local cached = chestStockCache[name]

            if cached then
                totalCapacity = totalCapacity + cached.capacity

                for slot, item in pairs(cached.items) do
                    if item then
                        totalStored = totalStored + item.count
                    end
                end
            end
        end
    end

    return totalStored, totalCapacity
end

-- Polls exactly one chest per call -- advances through every non-ignored
-- chest in turn, one full lap at a time. Called from chestPollLoop below.
local pollChestNames = {}
local pollIndex = 0

local function pollNextChest()
    -- Rebuild the name list at the start of each lap so newly-scanned or
    -- newly-claimed chests get picked up without a restart.
    if pollIndex >= #pollChestNames then
        pollChestNames = {}

        for name in pairs(chestsByName) do
            if not ignore_chests[name] then
                table.insert(pollChestNames, name)
            end
        end

        table.sort(pollChestNames) -- stable order lap to lap
        pollIndex = 0
    end

    pollIndex = pollIndex + 1

    local name = pollChestNames[pollIndex]

    if name then
        refreshChestCache(name)
    end
end

-- Always running via parallel.waitForAny, same as rebalanceLoop and
-- refillShearsLoop. One chest per tick, sleeping the current slider
-- value in between -- reading it fresh every tick (rather than once at
-- startup) so dragging the slider takes effect on the very next chest,
-- no restart needed.
local function chestPollLoop()
    while true do
        local ok, err = pcall(pollNextChest)

        if not ok then
            print("Chest poll error: " .. tostring(err))
        end

        local interval = ButtonManager.getSlider("chestPollInterval") or DEFAULT_CHEST_POLL_INTERVAL_SECONDS

        sleep(interval)
    end
end

------------------------------------------------------------------
-- DEPOSIT
------------------------------------------------------------------

-- Sorts everything currently in the deposit chest into the right chest(s):
-- the color's backup chests first, then its main chests (which the
-- hoppers are also filling), auto-claiming an empty backup chest (over
-- the network -- no hopper adjacency required) if all of those are full.
-- Returns two tables: { itemName = countMoved }, { itemName = countLeftBehind }.
-- Call via withStorageLock.
local function depositWool()
    local depositChest = getConfiguredChest(depositChestName, "Deposit")
    local moved = {}
    local leftover = {}
    local touched = {} -- chestName -> true, for the cache refresh at the end

    -- Pushes up to `remaining` from `slot` into chestName (skipping chests
    -- that are no longer on the network); returns the amount moved.
    local function pushTo(chestName, slot, remaining)
        if not chestsByName[chestName] then
            return 0
        end

        local justMoved = depositChest.pushItems(chestName, slot, remaining)

        if justMoved > 0 then
            touched[chestName] = true
        end

        return justMoved
    end

    for slot, item in pairs(depositChest.list()) do
        if item then
            if not WOOL_ITEM_TO_INFO[item.name] then
                -- Not a recognized wool item -- leave it for the player to
                -- deal with manually rather than guessing where it goes.
                leftover[item.name] = (leftover[item.name] or 0) + item.count
            else
                local remaining = item.count
                local lists = chest_wool_data[item.name]

                if not lists then
                    lists = { main = {}, backup = {} }
                    chest_wool_data[item.name] = lists
                end

                for _, chestName in ipairs(lists.backup) do
                    if remaining <= 0 then
                        break
                    end

                    remaining = remaining - pushTo(chestName, slot, remaining)
                end

                for _, chestName in ipairs(lists.main) do
                    if remaining <= 0 then
                        break
                    end

                    remaining = remaining - pushTo(chestName, slot, remaining)
                end

                -- Every known chest for this color is full (or there were
                -- none yet) -- claim a fresh empty one and keep going.
                while remaining > 0 do
                    local chosen = claimBackupChestFor(item.name)

                    if not chosen then
                        break
                    end

                    local justMoved = pushTo(chosen, slot, remaining)
                    remaining = remaining - justMoved

                    if justMoved == 0 then
                        -- Pushed 0 items into a chest we just confirmed was
                        -- empty -- something's wrong (e.g. it filled from
                        -- another source in the same tick). Give it back
                        -- to the pool and stop instead of looping forever.
                        removeFromList(lists.backup, chosen)
                        break
                    end

                    logMessage(
                        "Claimed backup chest",
                        "Claimed new chest for " .. WOOL_ITEM_TO_INFO[item.name].name .. ": " .. chosen
                    )
                end

                local movedCount = item.count - remaining

                if movedCount > 0 then
                    moved[item.name] = (moved[item.name] or 0) + movedCount
                end

                if remaining > 0 then
                    leftover[item.name] = (leftover[item.name] or 0) + remaining
                end
            end
        end
    end

    saveChestData()
    refreshTouchedChests(touched)

    return moved, leftover
end

------------------------------------------------------------------
-- OVERFLOW REBALANCING
--
-- The farm's hopper-fed chest(s) fill up on their own, with no player
-- action involved. When one gets close to full, its hopper has nowhere
-- left to push new wool and production backs up. This runs periodically
-- (see rebalanceLoop below, wired into the same parallel.waitForAny as
-- everything else) and relocates a chunk of a nearly-full chest's
-- contents into that color's backup chest(s) over the network -- claiming
-- a fresh one only if the existing ones are full -- freeing slots for the
-- hopper to keep depositing.
------------------------------------------------------------------

local function isChestNearlyFull(chest)
    local count = 0

    for _ in pairs(chest.list()) do
        count = count + 1
    end

    return count >= chest.size() * REBALANCE_FULL_THRESHOLD
end

-- Checks one color's MAIN chests (the ones with a live hopper feeding
-- them) and relocates a chunk out of the first one found nearly full --
-- into the color's existing backup chests first, and only into a freshly
-- claimed backup chest if none of those could take anything. Backup
-- chests aren't checked for fullness here -- nothing auto-fills them
-- beyond what this program itself already controls, so they don't need
-- the same proactive relief.

-- Moves up to one REBALANCE_CHUNK of itemName out of a single main chest:
-- into the color's existing backups first, then into one freshly claimed
-- chest for whatever those couldn't take. Returns the amount moved.
local function relieveMainChest(itemName, lists, chestName, sourceChest)
    local sourceItems = sourceChest.list()
    local remainingToMove = REBALANCE_CHUNK
    local moved = 0
    local touched = { [chestName] = true }

    -- Moves as much of the chunk as destName will take. pushItems
    -- returning 0 means destName is full (or the slot changed under us),
    -- so move on.
    local function pushInto(destName)
        if not chestsByName[destName] then
            return
        end

        for slot, item in pairs(sourceItems) do
            if remainingToMove <= 0 then
                break
            end

            if item.name == itemName and item.count > 0 then
                local justMoved = sourceChest.pushItems(destName, slot, math.min(remainingToMove, item.count))

                if justMoved == 0 then
                    break
                end

                item.count = item.count - justMoved
                remainingToMove = remainingToMove - justMoved
                moved = moved + justMoved
                touched[destName] = true
            end
        end
    end

    -- Is any of this color still in the source chest?
    local function hasWoolLeft()
        for _, item in pairs(sourceItems) do
            if item.name == itemName and item.count > 0 then
                return true
            end
        end

        return false
    end

    for _, backupName in ipairs(lists.backup) do
        if remainingToMove <= 0 then
            break
        end

        pushInto(backupName)
    end

    local noSpare = false

    if remainingToMove > 0 and hasWoolLeft() then
        -- nil here means no spare chest -- the player needs to connect
        -- more backup chests.
        local chosen = claimBackupChestFor(itemName)
        noSpare = chosen == nil

        if chosen then
            pushInto(chosen)

            if not touched[chosen] then
                -- Don't leave a just-claimed chest reserved but empty.
                removeFromList(lists.backup, chosen)
            end
        end
    end

    refreshTouchedChests(touched)

    if moved > 0 then
        logMessage(
            "Rebalanced storage",
            "Freed space in " .. chestName .. " (" .. WOOL_ITEM_TO_INFO[itemName].name .. ") -- moved " ..
            moved .. " into backup storage"
        )
        saveChestData()
    end

    return moved, noSpare
end

-- Each main chest is its own hopper-fed bank, so every one is checked and
-- relieved independently in the same pass -- one chest being full (or
-- failing) never holds up another. Call via withStorageLock
-- (rebalanceAllColors does).
-- Returns the amount moved and the storage state for the alert: "blocked"
-- (a nearly full main chest that still holds this colour, nothing moved
-- from it and no empty chest to claim), else "unknown" (a main chest
-- failed), else "clean". A main chest that is not attached is skipped, so a
-- removed chest cannot keep "Wool storage full" raised for good (if the full
-- one is only unreachable for a while, the alert can clear and come back).
local function rebalanceColor(itemName)
    local lists = chest_wool_data[itemName]

    if not lists then
        return 0, "clean"
    end

    local totalMoved = 0
    local blocked, unknown = false, false

    for _, chestName in ipairs(lists.main) do
        local sourceChest = chestsByName[chestName]

        if sourceChest then
            local ok, result, noSpare = pcall(function()
                if isChestNearlyFull(sourceChest) then
                    return relieveMainChest(itemName, lists, chestName, sourceChest)
                end

                return 0, false
            end)

            if ok then
                totalMoved = totalMoved + result
                if result == 0 and noSpare then blocked = true end
            else
                unknown = true
                alert.rebalanceErr = true
                alert.fail("Rebalance failed", chestName .. ": " .. tostring(result))
                logMessage("Rebalance error", "Could not rebalance " .. chestName .. ": " .. tostring(result))
            end
        end
    end

    return totalMoved, (blocked and "blocked") or (unknown and "unknown") or "clean"
end

-- "Wool storage full": a blocked colour is listed, an unknown pass leaves
-- it, two clean passes in a row remove it. Raised while any is listed.
function alert.storagePass(states)
    for itemName, state in pairs(states) do
        if state == "blocked" then
            alert.storage[itemName] = 0
        elseif state == "clean" and alert.storage[itemName] then
            alert.storage[itemName] = alert.storage[itemName] + 1
            if alert.storage[itemName] >= 2 then alert.storage[itemName] = nil end
        end
    end
    local names = {}
    for _, entry in ipairs(WOOL_COLORS) do
        if alert.storage[entry.itemName] then names[#names + 1] = entry.name end
    end
    if #names > 0 then
        notify.raise("storage", "crit", "Wool storage full",
            table.concat(names, ", ") .. ": connect an empty chest, then tap Scan")
    else
        notify.clear("storage")
    end
end

-- Unassigns any backup chest that's completely empty, across every color
-- -- returning it to the shared pool so any color can claim it next.
-- Mainly a safety net for backups emptied some other way than
-- retrieveWool (which already does this inline as it drains a backup) --
-- e.g. a player manually taking wool out of one in-game.
local function unassignEmptyBackups()
    local unassignedCount = 0

    for itemName, lists in pairs(chest_wool_data) do
        local i = 1

        while lists.backup and i <= #lists.backup do
            local chestName = lists.backup[i]
            local chest = chestsByName[chestName]
            local okList, items = false, nil

            if chest then
                okList, items = pcall(chest.list)
            end

            if okList and next(items) == nil then
                table.remove(lists.backup, i)
                unassignedCount = unassignedCount + 1

                local displayName = WOOL_ITEM_TO_INFO[itemName] and WOOL_ITEM_TO_INFO[itemName].name or itemName
                logMessage(
                    "Unassigned empty backup chest",
                    "Backup chest " .. chestName .. " is empty -- unassigned from " .. displayName
                )
            else
                i = i + 1
            end
        end
    end

    if unassignedCount > 0 then
        saveChestData()
    end

    return unassignedCount
end

-- Frees up empty backups FIRST (so the overflow-relief pass below has the
-- best chance of finding one to claim), then checks every color's main
-- chests for overflow. Call via withStorageLock -- unassignEmptyBackups
-- must never run while a deposit/rebalance has claimed a chest but not
-- pushed into it yet.
local function rebalanceAllColors()
    unassignEmptyBackups()

    local totalMoved = 0
    local states = {}

    for _, entry in ipairs(WOOL_COLORS) do
        local moved, state = rebalanceColor(entry.itemName)
        totalMoved = totalMoved + moved
        states[entry.itemName] = state
    end

    alert.storagePass(states)

    return totalMoved
end

-- Always running via parallel.waitForAny, same as refillShearsLoop.
local function rebalanceLoop()
    while true do
        alert.rebalanceErr = false
        local ok, result = pcall(withStorageLock, rebalanceAllColors)

        if not ok then
            alert.fail("Rebalance failed", tostring(result))
            logMessage("Rebalance error", "Rebalance error: " .. tostring(result))
        elseif not alert.rebalanceErr then
            alert.ok("Rebalance failed") -- a pass with no error at all
        end

        sleep(REBALANCE_INTERVAL_SECONDS)
    end
end

------------------------------------------------------------------
-- RETRIEVE
------------------------------------------------------------------

-- Pulls up to `count` of a color from wherever it's stored into the
-- retrieve chest, draining BACKUP chests first (so they empty out and get
-- freed back into the shared pool sooner) before touching main chests.
-- Returns the amount actually retrieved (may be less than requested if
-- stock runs out). Call via withStorageLock.
local function retrieveWool(itemName, count)
    local lists = chest_wool_data[itemName]

    if not lists then
        return 0
    end

    getConfiguredChest(retrieveChestName, "Retrieve") -- clear error if it's missing

    local remaining = count
    local structureChanged = false
    local touched = {}

    local function drainFrom(chestName)
        local chest = chestsByName[chestName]

        if not chest then
            return
        end

        touched[chestName] = true

        for slot, item in pairs(chest.list()) do
            if remaining <= 0 then
                break
            end

            if item and item.name == itemName then
                local toMove = math.min(remaining, item.count)
                remaining = remaining - chest.pushItems(retrieveChestName, slot, toMove)
            end
        end
    end

    -- Backups first: only advance i when nothing was removed, so
    -- table.remove during iteration never skips an element.
    local i = 1

    while lists.backup and i <= #lists.backup and remaining > 0 do
        local chestName = lists.backup[i]

        drainFrom(chestName)

        local chest = chestsByName[chestName]

        if chest and next(chest.list()) == nil then
            -- Emptied it out -- unassign so it's available to any color
            -- again, instead of sitting reserved but unused.
            table.remove(lists.backup, i)
            structureChanged = true

            logMessage(
                "Unassigned backup chest",
                "Backup chest " .. chestName .. " emptied -- unassigned from " .. WOOL_ITEM_TO_INFO[itemName].name
            )
        else
            i = i + 1
        end
    end

    -- Then mains, if backups didn't cover the whole request.
    for _, chestName in ipairs(lists.main or {}) do
        if remaining <= 0 then
            break
        end

        drainFrom(chestName)
    end

    if structureChanged then
        saveChestData()
    end

    refreshTouchedChests(touched)

    return count - remaining
end

------------------------------------------------------------------
-- SHEAR REFILL (always running -- see the pause flag below)
------------------------------------------------------------------

local shearRefillPaused = false

-- One refill pass. Returns how many shears were actually moved.
-- Re-finds the dispensers (and re-wraps the shears chest) every pass so
-- anything connected after startup is picked up.
local function refillShearsOnce()
    local shearsChest = getConfiguredChest(shearsChestName, "Shears")
    local dispensers = { peripheral.find("minecraft:dispenser") }

    -- List the shears chest once per pass and track what's left locally.
    local shearSlots = {} -- array of { slot = n, count = n }

    for slot, item in pairs(shearsChest.list()) do
        if item then
            table.insert(shearSlots, { slot = slot, count = item.count })
        end
    end

    local shearIndex = 1
    local dispenser_level = {}

    for _, dispenser in pairs(dispensers) do
        local item_count = 0

        for slot, item in pairs(dispenser.list()) do
            item_count = item_count + 1
        end

        dispenser_level[peripheral.getName(dispenser)] = 9 - item_count
    end

    local sorted = descendingOrder(dispenser_level)
    local totalMoved = 0

    for _, dispenser in ipairs(sorted) do
        if dispenser.value ~= 0 then
            local current_missing = dispenser.value

            while current_missing > 0 and shearIndex <= #shearSlots do
                local entry = shearSlots[shearIndex]
                local justMoved = shearsChest.pushItems(dispenser.name, entry.slot, 1)

                if justMoved == 0 then
                    -- Slot emptied elsewhere or dispenser can't take more:
                    -- skip this slot and move on to the next dispenser.
                    shearIndex = shearIndex + 1
                    break
                end

                entry.count = entry.count - justMoved

                if entry.count <= 0 then
                    shearIndex = shearIndex + 1
                end

                current_missing = current_missing - justMoved
                totalMoved = totalMoved + justMoved
            end
        end
    end

    return totalMoved
end

-- Always running via parallel.waitForAny alongside the UI loop -- the
-- pause flag only skips the refill ACTION for one cycle, the loop (and
-- its sleep cadence) never stops.
-- Read-only shears check for the alert, run after every cycle (refilled,
-- failed or paused). An error in it leaves the condition as it was.
-- Returns true while "Out of shears" is raised.
function alert.checkShears()
    local ok, spares, bare = pcall(function()
        local spareCount, anyBare = 0, false
        for _, item in pairs(getConfiguredChest(shearsChestName, "Shears").list()) do
            if item.name == "minecraft:shears" then spareCount = spareCount + item.count end
        end
        for _, dispenser in ipairs({ peripheral.find("minecraft:dispenser") }) do
            local has = false
            for _, item in pairs(dispenser.list()) do
                if item.name == "minecraft:shears" then has = true end
            end
            if not has then anyBare = true end
        end
        return spareCount, anyBare
    end)
    if ok then
        alert.shearsCrit = spares == 0 and bare
        if alert.shearsCrit then
            notify.raise("shears", "crit", "Out of shears", "no spare shears and a dispenser has none")
        elseif spares <= alert.SHEARS_LOW then
            notify.raise("shears", "warn", "Shears low", spares .. " spare shears left")
        else
            notify.clear("shears")
        end
    end
    return alert.shearsCrit
end

local function refillShearsLoop()
    while true do
        if not shearRefillPaused then
            local ok, moved = pcall(refillShearsOnce)

            if ok and moved and moved > 0 then
                logMessage("Refilled shears", "Refilled " .. moved .. " shear(s) into dispensers")
            elseif not ok then
                logMessage("Shear refill error", "Shear refill error: " .. tostring(moved))
            end

            if ok then alert.ok("Shear refill failed") else alert.fail("Shear refill failed", tostring(moved)) end
        end

        sleep(alert.checkShears() and alert.SHEARS_CRIT_SLEEP or 600)
    end
end

------------------------------------------------------------------
-- STARTUP: scan only if there's no existing chest_wool_data at all
------------------------------------------------------------------

local isFreshData = next(chest_wool_data) == nil

if isFreshData then
    -- does its own refreshChestList() + save()
    local ok, err = pcall(withStorageLock, scanChests)

    if not ok then
        print("Startup scan failed: " .. tostring(err))
        refreshChestList()
    end
else
    refreshChestList() -- still need live chest objects even if we trust the saved assignments
end

------------------------------------------------------------------
-- UI
------------------------------------------------------------------

local cart = {} -- array of { itemName, name, amount }

-- Parallel to the "logList" control's items: logEntries[i].detail is the
-- full text for the i-th short title shown in the list, shown in the
-- "logDetail" panel when that row is tapped. Grows in lockstep with
-- logList since every logMessage() call appends to both at once.
--
-- Persisted to its own file (separate from ButtonManager's ui_state.dat,
-- which only tracks a list's *selected* row, not its items) so the log
-- survives a restart. Capped at MAX_LOG_ENTRIES -- unlike the old
-- in-memory-only log, this now lives on disk indefinitely, so an
-- uncapped log would otherwise grow forever over weeks of uptime.
local activity_log_file = "activity_log.dat"
local MAX_LOG_ENTRIES = 200
local logEntries = load(activity_log_file, {})

local controls = {

    { id = "title", type = "label", x1 = 2, y1 = 2, x2 = 77, y2 = 2, text = "Wool Storage System" },

    {
        id = "tabs", type = "tabs",
        x1 = 2, y1 = 4, x2 = 77, y2 = 4, padding = 2,
        tabs = {
            { text = "Storage",  panel = "storagePanel" },
            { text = "Deposit",  panel = "depositPanel" },
            { text = "Retrieve", panel = "retrievePanel" },
            { text = "Settings", panel = "settingsPanel" }
        },
        selected = 1,
        -- Always start on Storage. Without this, ButtonManager.load()
        -- (see below) restores whatever tab was active when the program
        -- last saved state -- so the very next launch after using
        -- Retrieve would boot straight back into Retrieve instead of the
        -- Storage tab declared here, which read like the screen "starting
        -- on Storage then immediately getting overwritten."
        rememberState = false
    },

    ------------------------------------------------------------------
    -- STORAGE: overall capacity + per-color breakdown. Each color gets
    -- its own label + progress bar in a two-column grid (built below,
    -- once WOOL_COLORS is in scope) instead of one cramped list.
    ------------------------------------------------------------------
    {
        id = "storagePanel", type = "panel",
        x1 = 2, y1 = 6, x2 = 77, y2 = 37,
        children = {
            { id = "storageTotals", type = "label", x1 = 2, y1 = 1, x2 = 74, y2 = 2, valign = "top", text = "Loading...", align = "left" },
            { id = "storageProgress", type = "progress", x1 = 2, y1 = 3, x2 = 74, y2 = 4, value = 0, max = 100, showPercent = true },
            { id = "refreshStorage", type = "button", x1 = 2, y1 = 29, x2 = 20, y2 = 31, text = "Refresh", border = true, toggle = false }
        }
    },

    ------------------------------------------------------------------
    -- DEPOSIT: place wool in the deposit chest, then press this.
    ------------------------------------------------------------------
    {
        id = "depositPanel", type = "panel", visible = false,
        x1 = 2, y1 = 6, x2 = 77, y2 = 37,
        children = {
            {
                id = "depositInstructions", type = "label",
                x1 = 2, y1 = 1, x2 = 74, y2 = 4, align = "left",
                text = "Place wool in the deposit chest, then press Start Deposit."
            },
            { id = "startDeposit", type = "button", x1 = 2, y1 = 6, x2 = 24, y2 = 9, text = "Start Deposit", border = true, toggle = false },
            { id = "depositStatus", type = "label", x1 = 2, y1 = 11, x2 = 74, y2 = 30, align = "left", valign = "top", text = "" }
        }
    },

    ------------------------------------------------------------------
    -- RETRIEVE: two columns -- build a request on the left, review/submit
    -- the cart on the right.
    ------------------------------------------------------------------
    {
        id = "retrievePanel", type = "panel", visible = false,
        x1 = 2, y1 = 6, x2 = 77, y2 = 37,
        children = {
            -- Left column: build one request at a time.
            { id = "retrieveColorLabel", type = "label", x1 = 2, y1 = 1, x2 = 35, y2 = 1, text = "Select a color:", align = "left" },
            { id = "retrieveColor", type = "dropdown", x1 = 2, y1 = 2, x2 = 35, y2 = 4, border = true, options = {}, selected = 1 },

            { id = "retrieveAmountLabel", type = "label", x1 = 2, y1 = 6, x2 = 35, y2 = 6, text = "Amount:", align = "left" },
            { id = "retrieveAmount", type = "slider", x1 = 2, y1 = 7, x2 = 35, y2 = 7, min = 0, max = RETRIEVE_STEP, step = RETRIEVE_STEP, showValue = true },

            { id = "retrieveInfo", type = "label", x1 = 2, y1 = 9, x2 = 35, y2 = 10, text = "", align = "left" },

            { id = "addToCart", type = "button", x1 = 2, y1 = 12, x2 = 17, y2 = 14, text = "Add to Cart", border = true, toggle = false },
            { id = "clearCart", type = "button", x1 = 19, y1 = 12, x2 = 35, y2 = 14, text = "Clear Cart", border = true, toggle = false },

            -- Right column: the cart itself.
            { id = "cartLabel", type = "label", x1 = 39, y1 = 1, x2 = 74, y2 = 1, text = "Pending requests:", align = "left" },
            { id = "cartList", type = "list", x1 = 39, y1 = 2, x2 = 74, y2 = 17, selectable = true },

            { id = "removeFromCart", type = "button", x1 = 39, y1 = 19, x2 = 55, y2 = 21, text = "Remove Selected", border = true, toggle = false },
            { id = "submitRetrieve", type = "button", x1 = 57, y1 = 19, x2 = 74, y2 = 21, text = "Submit", border = true, toggle = false },

            { id = "retrieveStatus", type = "label", x1 = 39, y1 = 23, x2 = 74, y2 = 32, align = "left", valign = "top", text = "" }
        }
    },

    ------------------------------------------------------------------
    -- SETTINGS: on-demand scanning, manual rebalance, shear-refill pause,
    -- and a much roomier activity log.
    ------------------------------------------------------------------
    {
        id = "settingsPanel", type = "panel", visible = false,
        x1 = 2, y1 = 6, x2 = 77, y2 = 37,
        children = {
            { id = "scanChestsBtn", type = "button", x1 = 2, y1 = 1, x2 = 24, y2 = 3, text = "Scan for New Chests", border = true, toggle = false },
            { id = "scanStatus", type = "label", x1 = 2, y1 = 4, x2 = 74, y2 = 4, text = "", align = "left" },

            { id = "rebalanceBtn", type = "button", x1 = 2, y1 = 6, x2 = 24, y2 = 8, text = "Rebalance Now", border = true, toggle = false },
            { id = "rebalanceStatus", type = "label", x1 = 2, y1 = 9, x2 = 74, y2 = 9, text = "", align = "left" },

            { id = "pauseShears", type = "checkbox", x1 = 2, y1 = 11, x2 = 40, y2 = 11, text = "Pause shear refill", defaultChecked = false },

            {
                id = "chestPollIntervalLabel", type = "label",
                x1 = 2, y1 = 12, x2 = 31, y2 = 12, align = "left",
                text = "Chest poll interval (sec):"
            },
            {
                id = "chestPollInterval", type = "slider",
                x1 = 33, y1 = 12, x2 = 74, y2 = 12,
                min = 1, max = 10, step = 1, value = DEFAULT_CHEST_POLL_INTERVAL_SECONDS,
                showValue = true
            },

            { id = "logLabel", type = "label", x1 = 2, y1 = 13, x2 = 74, y2 = 13, text = "Activity Log:", align = "left" },
            { id = "logList", type = "list", x1 = 2, y1 = 14, x2 = 30, y2 = 31, selectable = true },

            { id = "logDetailLabel", type = "label", x1 = 33, y1 = 13, x2 = 74, y2 = 13, text = "Details:", align = "left" },
            {
                id = "logDetail", type = "label",
                x1 = 33, y1 = 14, x2 = 74, y2 = 31, align = "left", valign = "top",
                text = "Tap a log entry on the left to see the full details here."
            }
        }
    }

}

-- Populate the retrieve dropdown's options now that WOOL_COLORS exists.
do
    local colorNames = {}

    for _, entry in ipairs(WOOL_COLORS) do
        table.insert(colorNames, entry.name)
    end

    for _, control in ipairs(controls) do
        if control.id == "retrievePanel" then
            for _, child in ipairs(control.children) do
                if child.id == "retrieveColor" then
                    child.options = colorNames
                end
            end
        end
    end
end

-- Build the Storage tab's per-color grid: two columns of 8 rows, each row
-- a label ("Name: stock/capacity") sitting directly above its own progress
-- bar, with a blank line between rows so it doesn't feel cramped. Position
-- is fixed by WOOL_COLORS order rather than re-sorted by stock on every
-- refresh -- a control's position is only computed once at init, so a
-- "sorted" grid would mean either faking reorder by rewriting all 16 pairs
-- of text/progress in sorted order (colors staying in place, values moving
-- around instead) or not resorting at all. Fixed slots per color means you
-- always know where to look for a given color.
do
    local ROWS_PER_COLUMN = 8
    local COL1_X1, COL1_X2 = 2, 36
    local COL2_X1, COL2_X2 = 39, 74
    local TOP_Y = 6
    local ROW_HEIGHT = 3 -- label line + bar line + 1 blank line of breathing room

    local storageColorGrid = {}

    for i, entry in ipairs(WOOL_COLORS) do
        local isCol1 = i <= ROWS_PER_COLUMN
        local x1 = isCol1 and COL1_X1 or COL2_X1
        local x2 = isCol1 and COL1_X2 or COL2_X2
        local row = isCol1 and i or (i - ROWS_PER_COLUMN)
        local labelY = TOP_Y + (row - 1) * ROW_HEIGHT
        local barY = labelY + 1

        table.insert(storageColorGrid, {
            id = "storageColorLabel" .. i, type = "label",
            x1 = x1, y1 = labelY, x2 = x2, y2 = labelY,
            text = entry.name .. ": loading...", align = "left"
        })

        table.insert(storageColorGrid, {
            id = "storageColorBar" .. i, type = "progress",
            x1 = x1, y1 = barY, x2 = x2, y2 = barY,
            value = 0, max = 100, showPercent = true,
            fillColor = colors.lightBlue, emptyColor = colors.gray
        })
    end

    for _, control in ipairs(controls) do
        if control.id == "storagePanel" then
            for _, child in ipairs(storageColorGrid) do
                table.insert(control.children, child)
            end
        end
    end
end

ButtonManager.init(monitor, controls)

-- Now that the UI (and its log list) exists, give logMessage a real body.
-- `title` is the short row shown in the list; `detail` is the full text
-- shown on the right when that row is tapped (see the "logList"
-- itemSelected handler below). If `detail` is omitted it defaults to
-- `title`, for the handful of messages that are already short enough.
local function logEntryTitles()
    local titles = {}

    for _, entry in ipairs(logEntries) do
        table.insert(titles, entry.title)
    end

    return titles
end

function logMessage(title, detail)
    detail = detail or title

    print(detail)

    if ButtonManager.getControl("logList") then
        table.insert(logEntries, { title = title, detail = detail })

        if #logEntries > MAX_LOG_ENTRIES then
            table.remove(logEntries, 1)
            ButtonManager.setListItems("logList", logEntryTitles())
        else
            ButtonManager.appendListItem("logList", title)
        end

        save(activity_log_file, logEntries) -- never throws; prints on failure
    end
end

-- Shared error path for the click handlers below: log the full error and
-- show it in that tab's status label.
local function reportError(labelId, what, err)
    -- Ctrl+T during a button action: stop (wool_farm stopped.), no alert
    if tostring(err):find("Terminated", 1, true) then error(err, 0) end

    local text = what .. " failed: " .. tostring(err)

    logMessage(what .. " error", text)
    notify.warn("Wool " .. what:lower() .. " failed", tostring(err))
    pcall(ButtonManager.setText, labelId, text)
end

------------------------------------------------------------------
-- DISPLAY REFRESH HELPERS
------------------------------------------------------------------

local function refreshStorageDisplay()
    local storedTotal, capacityTotal = getSystemTotals()
    local backupCount = countBackupChestsInUse()
    local cachedCount, totalChests = getChestCacheCoverage()

    local totalsText = formatNumber(storedTotal) .. " / " .. formatNumber(capacityTotal) .. " wool stored"
        .. " (" .. backupCount .. " backup chest" .. (backupCount == 1 and "" or "s") .. " in use)"

    if cachedCount < totalChests then
        totalsText = totalsText .. " -- warming up cache: " .. cachedCount .. "/" .. totalChests .. " chests polled"
    end

    ButtonManager.setText("storageTotals", totalsText)

    ButtonManager.setProgress(
        "storageProgress",
        capacityTotal > 0 and math.floor((storedTotal / capacityTotal) * 100) or 0
    )

    ButtonManager.beginUpdate()

    for i, entry in ipairs(WOOL_COLORS) do
        local stock, capacity = getColorStock(entry.itemName)
        local percent = capacity > 0 and math.floor((stock / capacity) * 100) or 0

        ButtonManager.setText(
            "storageColorLabel" .. i,
            entry.name .. ": " .. formatNumber(stock) .. "/" .. formatNumber(capacity)
        )
        ButtonManager.setProgress("storageColorBar" .. i, percent)
    end

    ButtonManager.endUpdate()
end

local function refreshCartList()
    local rows = {}

    for _, entry in ipairs(cart) do
        table.insert(rows, entry.name .. " x" .. entry.amount)
    end

    ButtonManager.setListItems("cartList", rows)
end

-- Updates the amount slider's max (rounded down to a full stack) and the
-- info label to match whichever color is currently selected in the
-- dropdown.
local function updateRetrieveInfo()
    local index = ButtonManager.getValue("retrieveColor")
    local entry = index and WOOL_COLORS[index]

    if not entry then
        return
    end

    local stock = getColorStock(entry.itemName)
    local maxAmount = math.floor(stock / RETRIEVE_STEP) * RETRIEVE_STEP

    ButtonManager.setProperty("retrieveAmount", "max", maxAmount)

    if ButtonManager.getSlider("retrieveAmount") > maxAmount then
        ButtonManager.setSlider("retrieveAmount", maxAmount)
    end

    if stock < RETRIEVE_STEP then
        ButtonManager.setText("retrieveInfo", entry.name .. " -- " .. formatNumber(stock) .. " in stock (less than one stack)")
    else
        ButtonManager.setText("retrieveInfo", entry.name .. " -- " .. formatNumber(stock) .. " in stock")
    end
end

------------------------------------------------------------------
-- EVENTS (registered before ButtonManager.load(): load() re-fires each
-- restored control's event, so the handlers must already exist)
------------------------------------------------------------------

ButtonManager.on("tabs", "tabChanged", function()
    ButtonManager.save("ui_state.dat")
end)

ButtonManager.on("logList", "itemSelected", function(control, index)
    local entry = logEntries[index]
    ButtonManager.setText("logDetail", entry and entry.detail or "")
end)

ButtonManager.on("refreshStorage", "click", function()
    local ok, err = pcall(refreshStorageDisplay)

    if not ok then
        reportError("storageTotals", "Refresh", err)
    end
end)

ButtonManager.on("startDeposit", "click", function()
    local ok, err = pcall(function()
        local moved, leftover = withStorageLock(depositWool)

        local movedParts = {}

        for itemName, count in pairs(moved) do
            table.insert(movedParts, WOOL_ITEM_TO_INFO[itemName].name .. " x" .. count)
        end

        if #movedParts == 0 then
            ButtonManager.setText("depositStatus", "Nothing to deposit.")
        else
            local summary = "Deposited: " .. table.concat(movedParts, ", ")
            ButtonManager.setText("depositStatus", summary)
            logMessage("Deposited wool", summary)
        end

        for itemName, count in pairs(leftover) do
            local displayName = WOOL_ITEM_TO_INFO[itemName] and WOOL_ITEM_TO_INFO[itemName].name or itemName
            if WOOL_ITEM_TO_INFO[itemName] then
                notify.warn("No space for wool", count .. "x " .. displayName .. " left in the deposit chest")
            end
            logMessage(
                "Deposit overflow",
                "Could not store " .. count .. "x " .. displayName .. " -- left in deposit chest (no space or unrecognized item)"
            )
        end

        refreshStorageDisplay()
    end)

    if not ok then
        reportError("depositStatus", "Deposit", err)
    end
end)

ButtonManager.on("retrieveColor", "changed", function()
    updateRetrieveInfo()
end)

ButtonManager.on("addToCart", "click", function()
    local index = ButtonManager.getValue("retrieveColor")
    local amount = ButtonManager.getSlider("retrieveAmount")

    if not index or not amount or amount <= 0 then
        return
    end

    local entry = WOOL_COLORS[index]
    local existing = nil

    for _, c in ipairs(cart) do
        if c.itemName == entry.itemName then
            existing = c
            break
        end
    end

    if existing then
        existing.amount = existing.amount + amount
    else
        table.insert(cart, { itemName = entry.itemName, name = entry.name, amount = amount })
    end

    refreshCartList()
end)

ButtonManager.on("clearCart", "click", function()
    cart = {}
    refreshCartList()
end)

ButtonManager.on("removeFromCart", "click", function()
    local _, index = ButtonManager.getSelectedItem("cartList")

    if index then
        table.remove(cart, index)
        refreshCartList()
    end
end)

ButtonManager.on("submitRetrieve", "click", function()
    if #cart == 0 then
        ButtonManager.setText("retrieveStatus", "Cart is empty.")
        return
    end

    ButtonManager.confirm(
        "Retrieve " .. #cart .. " wool type(s)?",
        function() -- onYes
            local parts = {}
            local done = 0 -- how many cart entries were fully processed

            local ok, err = pcall(withStorageLock, function()
                for i, entry in ipairs(cart) do
                    local got = retrieveWool(entry.itemName, entry.amount)
                    table.insert(parts, entry.name .. ": " .. got .. "/" .. entry.amount)
                    done = i
                end
            end)

            -- Drop the requests that were processed (all of them, unless
            -- something failed part-way) so re-submitting after an error
            -- doesn't retrieve those again.
            for _ = 1, done do
                table.remove(cart, 1)
            end

            local summary = table.concat(parts, ", ")

            if ok then
                ButtonManager.setText("retrieveStatus", summary)
                logMessage("Retrieved wool", summary)
            else
                if summary ~= "" then
                    err = tostring(err) .. " (done before the error: " .. summary .. ")"
                end

                reportError("retrieveStatus", "Retrieve", err)
            end

            local okUi, uiErr = pcall(function()
                refreshCartList()
                refreshStorageDisplay()
                updateRetrieveInfo()
            end)

            if not okUi then
                reportError("retrieveStatus", "Retrieve display refresh", uiErr)
            end
        end,
        function() -- onNo
            ButtonManager.setText("retrieveStatus", "Retrieval cancelled.")
        end
    )
end)

ButtonManager.on("scanChestsBtn", "click", function()
    local ok, err = pcall(function()
        local newCount = withStorageLock(scanChests)
        local summary = "Scan complete -- " .. newCount .. " new chest(s) assigned."

        ButtonManager.setText("scanStatus", summary)
        logMessage("Scanned chests", summary)

        refreshStorageDisplay()
        updateRetrieveInfo()
    end)

    if not ok then
        reportError("scanStatus", "Scan", err)
    end
end)

ButtonManager.on("rebalanceBtn", "click", function()
    local ok, err = pcall(function()
        local moved = withStorageLock(rebalanceAllColors)
        local summary = moved > 0
            and ("Rebalance moved " .. moved .. " item(s) to relieve full chests.")
            or "Rebalance check complete -- nothing needed moving."

        ButtonManager.setText("rebalanceStatus", summary)
        logMessage("Rebalanced storage", summary)

        refreshStorageDisplay()
    end)

    if not ok then
        reportError("rebalanceStatus", "Rebalance", err)
    end
end)

ButtonManager.on("pauseShears", "toggle", function(control, paused)
    shearRefillPaused = paused
    logMessage("Shear refill", paused and "Shear refill paused" or "Shear refill resumed")
    ButtonManager.save("ui_state.dat")
end)

------------------------------------------------------------------
-- Restore UI state (pause switch, etc.) now that every handler above is
-- registered. The tab itself is excluded from restoration (rememberState
-- = false on the "tabs" control above).
------------------------------------------------------------------
ButtonManager.load("ui_state.dat")

-- Force the Storage tab explicitly. This isn't just about which tab shows
-- first: a control's visible=false only reaches its CHILDREN when
-- setTab()'s hide()/show() cascade actually runs (ButtonManager sets each
-- control's own default visibility independently at init, with no idea
-- what its parent is). Since load() no longer calls setTab for tabs, this
-- call is what makes logList/logDetail/etc. actually get hidden along
-- with their settingsPanel parent -- skip it and they stay visible=true
-- and get drawn over whichever tab actually is showing.
ButtonManager.setTab("tabs", 1)

-- shearRefillPaused may have just been restored from disk via the
-- "toggle" event load() re-fires -- but that handler already sets the
-- local, so nothing further is needed here.

ButtonManager.setListItems("logList", logEntryTitles())

ButtonManager.drawAll()

refreshStorageDisplay()
updateRetrieveInfo()
refreshCartList()

if isFreshData then
    logMessage("Startup", "No existing chest data found -- scanned chests on startup.")
else
    logMessage("Startup", "Loaded existing chest data -- use Scan for New Chests to pick up any new ones.")
end

------------------------------------------------------------------
-- MAIN LOOP + ALWAYS-RUNNING SHEAR REFILL + REBALANCING
------------------------------------------------------------------

local function uiLoop()
    local refreshTimer = os.startTimer(15)

    while true do
        local event, a, b, c = os.pullEvent()

        if event == "monitor_touch" then
            ButtonManager.handleClick(b, c)

            -- A handler that yields (peripheral calls, waiting on the
            -- storage lock) swallows any timer event that fires meanwhile,
            -- which would silently stop the periodic refresh for good --
            -- so restart the timer after every click.
            refreshTimer = os.startTimer(15)

        elseif event == "timer" and a == refreshTimer then
            local ok, err = pcall(refreshStorageDisplay)

            if not ok then
                print("Storage display refresh error: " .. tostring(err))
            end

            refreshTimer = os.startTimer(15)
        end
    end
end

-- Ctrl+T: a normal exit (the updater does not restart it). Any other error
-- is reported, then raised again (so the updater restarts the farm).
local okRun, runErr = pcall(parallel.waitForAny, uiLoop, refillShearsLoop, rebalanceLoop, chestPollLoop, notify.loop)

if not okRun then
    if tostring(runErr):find("Terminated", 1, true) then
        print("wool_farm stopped.")
        return
    end

    notify.crit("Wool farm crashed", tostring(runErr))
    error(runErr, 0)
end
