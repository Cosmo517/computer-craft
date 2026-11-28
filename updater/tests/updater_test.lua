-- updater_test.lua: updater/startup.lua against a simulated computer and a
-- simulated GitHub serving a fixture tree. Run with updater/tests/run.py.
-- ROOT (the repo folder) is set by the runner.
local ROOT = assert(ROOT, "run through updater/tests/run.py")
local Sim = dofile(ROOT .. "/updater/tests/sim/ccsim.lua")

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("PASS " .. name)
    else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end

local function readRepo(path)
    local f = assert(io.open(ROOT .. "/" .. path, "rb"), path)
    local s = f:read("*a"); f:close()
    return s
end

local function headerOf(text)
    return tonumber(text:match("^%-%-%s*version:%s*(%d+)%s*\r?\n"))
end

------------------------------------------------------------------
-- The fixture: a frozen manifest and small generated program files, so these
-- tests depend only on the updater's code, never on the repo's current
-- versions, program lists or config contents (the release script runs them
-- whatever is being released). The only file taken from the repo is the
-- updater, with its header set to version 1. The repo's own manifest is
-- checked against the expected program table in manifest_test.lua.
------------------------------------------------------------------

local TEMPLATE = [==[
-- fixture manifest (frozen copy of the layout at the time of writing)
return {
    updater = { path = "updater/startup.lua", version = 1, size = 0 },
    files = {
        ["ButtonManager.lua"] = { path = "libs/ButtonManager.lua", version = 1, size = 0 },
        ["notify.lua"]        = { path = "libs/notify.lua", version = 1, size = 0 },
        ["wool_farm.lua"]     = { path = "wool_farm/wool_farm.lua", version = 1, size = 0 },
        ["super_smelter.lua"] = { path = "super_smelter/super_smelter.lua", version = 1, size = 0 },
        ["player_info.lua"]   = { path = "player_info/player_info.lua", version = 1, size = 0 },
        ["status_hub.lua"]    = { path = "status_hub/status_hub.lua", version = 1, size = 0 },
        ["hublib.lua"]        = { path = "status_hub/hublib.lua", version = 1, size = 0 },
        ["navhud.lua"]        = { path = "navhud/src/navhud.lua", version = 1, size = 0 },
        ["navlib.lua"]        = { path = "navhud/src/navlib.lua", version = 1, size = 0 },
        ["navstore.lua"]      = { path = "navhud/src/navstore.lua", version = 1, size = 0 },
        ["radarlib.lua"]      = { path = "navhud/src/radarlib.lua", version = 1, size = 0 },
        ["sitelib.lua"]       = { path = "navhud/src/sitelib.lua", version = 1, size = 0 },
        ["hudcfg.lua"]        = { path = "navhud/src/hudcfg.lua", version = 1, size = 0 },
        ["visitlib.lua"]      = { path = "navhud/src/visitlib.lua", version = 1, size = 0 },
    },
    configs = {
        ["wool.cfg"]    = { path = "wool_farm/wool.cfg", size = 0, fill = true },
        ["smelter.cfg"] = { path = "super_smelter/smelter.cfg", size = 0 },
    },
    programs = {
        wool_farm     = { files = { "ButtonManager.lua", "wool_farm.lua" }, configs = { "wool.cfg" } },
        super_smelter = { files = { "super_smelter.lua" }, configs = { "smelter.cfg" } },
        player_info   = { files = { "player_info.lua" } },
        status_hub    = { files = { "notify.lua", "ButtonManager.lua", "hublib.lua", "status_hub.lua" } },
        navhud        = { files = { "navlib.lua", "navstore.lua", "radarlib.lua", "sitelib.lua", "hudcfg.lua",
                                    "visitlib.lua", "navhud.lua" } },
    },
}
]==]
local PATHS = {}
for p in TEMPLATE:gmatch('path%s*=%s*"([^"]+)"') do PATHS[#PATHS + 1] = p end

-- a program file of about `size` bytes: header, then one big table (so a
-- file cut short anywhere is not valid Lua, like most real files)
local function fakeProgram(path, size, extra)
    local parts = { "-- version: 1\n-- fixture copy of " .. path .. "\n", extra or "", "local M = {\n" }
    local n = #table.concat(parts)
    while n < size - 20 do parts[#parts + 1] = '    "filler line to give the file a realistic size",\n'; n = n + 55 end
    parts[#parts + 1] = "}\nreturn M\n"
    return table.concat(parts)
end
-- a config: comments first, the table last (so a file cut in half returns nothing)
local function fakeConfig(path, settings)
    return "-- fixture copy of " .. path .. "\n-- comment lines like the real one\n-- (delete it to get the defaults)\n"
        .. "-- more comment to give it some length\n" .. settings
end
local FIXTURE = {}
for _, p in ipairs(PATHS) do
    if p == "updater/startup.lua" then
        FIXTURE[p] = "-- version: 1\n" .. readRepo(p):gsub("^[^\n]*\n", "", 1)
    elseif p == "wool_farm/wool.cfg" then
        FIXTURE[p] = fakeConfig(p, 'return {\n    retrieve = "",  -- blank, as shipped\n    deposit  = "",\n'
            .. '    shears   = "",\n}\n')
    elseif p == "super_smelter/smelter.cfg" then
        FIXTURE[p] = fakeConfig(p, "return {\n    itemsPerFuel = 8,\n    sleepInterval = 0.5,\n}\n")
    elseif p == "navhud/src/navhud.lua" then
        FIXTURE[p] = fakeProgram(p, 40000)                 -- big enough for the full-disk tests
    elseif p == "wool_farm/wool_farm.lua" then
        FIXTURE[p] = fakeProgram(p, 6000, 'local retrieveChestName = "minecraft:chest_4"\n')
    else
        FIXTURE[p] = fakeProgram(p, 4000)
    end
end
local function fixture(path) return assert(FIXTURE[path], path) end

------------------------------------------------------------------
-- simulated GitHub
------------------------------------------------------------------

-- the manifest as tools/release.ps1 writes it for this tree
local function releaseManifest(tree)
    local text = TEMPLATE:gsub('(path%s*=%s*"([^"]+)"%s*,%s*version%s*=%s*)%d+(%s*,%s*size%s*=%s*)%d+',
        function(pre, path, mid)
            local b = assert(tree[path], path)
            return pre .. assert(headerOf(b), "no header: " .. path) .. mid .. #b
        end)
    return (text:gsub('(path%s*=%s*"([^"]+)"%s*,%s*size%s*=%s*)%d+', -- configs: size only
        function(pre, path) return pre .. #assert(tree[path], path) end))
end

local function newGithub()
    local gh = { release = {}, main = {} }
    for _, p in ipairs(PATHS) do gh.release[p] = FIXTURE[p]; gh.main[p] = FIXTURE[p] end
    gh.release["manifest.lua"] = releaseManifest(gh.release)
    gh.main["manifest.lua"] = TEMPLATE
    gh.serve = function(branch, path) return gh[branch] and gh[branch][path] end
    return gh
end

local function publish(gh) gh.release["manifest.lua"] = releaseManifest(gh.release) end

local function bump(gh, path, v)
    local b = gh.release[path]
    gh.release[path] = "-- version: " .. v .. "\n" .. b:gsub("^[^\n]*\n", "") .. "\n-- bumped to " .. v .. "\n"
    publish(gh)
    return gh.release[path]
end

------------------------------------------------------------------
-- computers
------------------------------------------------------------------

local ALL = {}
local function newComputer(gh, opts)
    local c = Sim.new({ github = gh.serve, capacity = opts and opts.capacity })
    c:put("startup.lua", gh.release["updater/startup.lua"])
    ALL[#ALL + 1] = c
    return c
end

local function has(c, text) return c:output():find(text, 1, true) ~= nil end
local function bootHas(c, text) return table.concat(c:bootOutput(), "\n"):find(text, 1, true) ~= nil end

local function filesOnly(c)
    local s = {}
    for p, v in pairs(c.files) do s[p] = v end
    return s
end

local function sameFiles(a, b)
    for k, v in pairs(a) do if b[k] ~= v then return false, "changed: " .. k end end
    for k in pairs(b) do if a[k] == nil then return false, "added: " .. k end end
    return true
end

local function names(c)
    local r = {}
    for p in pairs(c.files) do r[#r + 1] = p end
    table.sort(r)
    return table.concat(r, ",")
end

local function lastRun(c) return c.runs[#c.runs] end

local function onlyManifest(c)
    return #c.requests == 1 and c.requests[1]:match("/release/manifest%.lua$") ~= nil, table.concat(c.requests, " ")
end

-- programs and their files, from the fixture manifest
local FM = assert(loadstring(TEMPLATE))()
local SPEC, SRC, PROGRAMS = {}, {}, {}
for prog, p in pairs(FM.programs) do
    PROGRAMS[#PROGRAMS + 1] = prog
    local list = {}
    for _, f in ipairs(p.files) do list[#list + 1] = f; SRC[f] = FM.files[f].path end
    for _, f in ipairs(p.configs or {}) do list[#list + 1] = f; SRC[f] = FM.configs[f].path end
    table.sort(list)
    SPEC[prog] = list
end
table.sort(PROGRAMS)

-- data files each program keeps (never written by the updater)
local DATA = {
    wool_farm = { "chest_wool_data", "chest_wool_data.tmp", "activity_log.dat", "ui_state.dat", "basehub.cfg" },
    super_smelter = { "smelter_setup", "smelter_stats", "smelter_state", "smelter.log", "smelter.log.old" },
    player_info = { "player_data.txt", "marks.txt" },
    status_hub = { "basehub.cfg", "hub_state", "hub_state.tmp", "hub_state.bad" },
    navhud = { "nav.db", "nav.db.bak1", "radar.db", "hud.cfg", "visits.db" },
}

-- A computer with `prog` installed from release (first boot answered).
local function installed(gh, prog, opts)
    local c = newComputer(gh, opts)
    c.inputs = { prog }
    local r = c:boot()
    assert(r == "ok", "install of " .. prog .. " failed: " .. tostring(r) .. "\n" .. c:output())
    return c
end

------------------------------------------------------------------
-- 0. smoke: if the updater cannot even install a program, say why and stop
-- (the release script shows this line when it refuses an updater)
------------------------------------------------------------------
do
    local c = newComputer(newGithub())
    c.inputs = { "player_info" }
    local r, err = c:boot()
    local ok = r == "ok" and #c.runs == 1
    check("smoke: the updater boots, installs and starts a program", ok,
        "(error: " .. tostring(err or r) .. ")")
    if not ok then
        print(pass .. " passed, " .. fail .. " failed")
        return
    end
end

------------------------------------------------------------------
-- 1. AC1 fresh computer: choose, all files arrive, it starts
------------------------------------------------------------------
do
    local gh = newGithub()
    for i, prog in ipairs(PROGRAMS) do
        local c = newComputer(gh)
        c.inputs = { tostring(i) }
        local r = c:boot()
        local expect = { ".update/branch", ".update/installed", "startup.lua", "update.cfg" }
        for _, f in ipairs(SPEC[prog]) do expect[#expect + 1] = f end
        table.sort(expect)
        check("AC1 " .. prog .. ": boot ok", r == "ok", r)
        check("AC1 " .. prog .. ": exactly its files arrive", names(c) == table.concat(expect, ","), names(c))
        local same = true
        for _, f in ipairs(SPEC[prog]) do if c:get(f) ~= fixture(SRC[f]) then same = false end end
        check("AC1 " .. prog .. ": files are byte-identical to the repo", same)
        check("AC1 " .. prog .. ": it starts, with every file present",
            #c.runs == 1 and lastRun(c).name == prog and lastRun(c).files[prog .. ".lua"])
        check("AC1 " .. prog .. ": update.cfg saved", c:get("update.cfg"):find('program = "' .. prog .. '"', 1, true)
            and c:get("update.cfg"):find('branch = "release"', 1, true), c:get("update.cfg"))
        check("AC1 " .. prog .. ": programs listed", bootHas(c, i .. ". " .. prog) and bootHas(c, "5. wool_farm"))
        check("AC1 " .. prog .. ": manifest fetched once, then each file and the updater once", #c.requests == 1 + #SPEC[prog] + 1, #c.requests)
        check("AC1 " .. prog .. ": all downloads binary", c.binaryRequests == #c.requests)
        check("AC1 " .. prog .. ": boot output fits 19 rows", #c:bootOutput() <= 19, #c:bootOutput())
        local work = false
        for p in pairs(c.files) do if p:find("^%.update/") and p ~= ".update/branch" and p ~= ".update/installed" then work = true end end
        check("AC1 " .. prog .. ": no backups or leftovers on a fresh install", not work)
    end
    -- typing the name, after a wrong answer
    local c = newComputer(gh)
    c.inputs = { "9", "banana", "status_hub" }
    check("AC1: wrong answers are asked again; a name works", c:boot() == "ok" and lastRun(c).name == "status_hub")
    -- deleting update.cfg asks again
    c.files["update.cfg"] = nil
    c.inputs = { "player_info" }
    check("deleted update.cfg: asks again", c:boot() == "ok" and bootHas(c, "Choose this computer's program")
        and lastRun(c).name == "player_info")
    -- a broken update.cfg asks again
    c:put("update.cfg", "{ program = ")
    c.inputs = { "navhud" }
    check("broken update.cfg: says so and asks again", c:boot() == "ok" and bootHas(c, "update.cfg is broken")
        and lastRun(c).name == "navhud")
    -- no answer: waits at the prompt, Ctrl+T cancels, nothing installed
    c = newComputer(gh)
    c.terminateAt = 60
    check("first boot with no answer: Ctrl+T cancels", c:boot() == "terminated" and names(c) == "startup.lua", names(c))
end

------------------------------------------------------------------
-- 2. AC2 nothing newer: only the manifest is downloaded
------------------------------------------------------------------
do
    local gh = newGithub()
    for _, prog in ipairs(PROGRAMS) do
        local c = installed(gh, prog)
        local before = filesOnly(c)
        local r = c:boot()
        local only, reqs = onlyManifest(c)
        check("AC2 " .. prog .. ": only the manifest is downloaded", r == "ok" and only, reqs)
        check("AC2 " .. prog .. ": nothing changes", sameFiles(before, filesOnly(c)))
        check("AC2 " .. prog .. ": says up to date and starts", bootHas(c, "Up to date.") and #c.runs == 1)
    end
end

------------------------------------------------------------------
-- 3. AC3 one file bumped: only it is replaced, one backup kept
------------------------------------------------------------------
do
    local gh = newGithub()
    local c = installed(gh, "navhud")
    for _, n in ipairs(DATA.navhud) do c:put(n, "data " .. n) end
    local before = filesOnly(c)
    local v2 = bump(gh, "navhud/src/navlib.lua", 2)
    check("AC3: boot ok", c:boot() == "ok")
    check("AC3: downloads the manifest and navlib.lua only", #c.requests == 2 and c.requests[2]:match("/navlib%.lua$"),
        table.concat(c.requests, " "))
    check("AC3: navlib.lua replaced", c:get("navlib.lua") == v2)
    check("AC3: backup of the old navlib.lua kept", c:get(".update/old/navlib.lua") == before["navlib.lua"])
    local others = true
    for p, v in pairs(before) do if p ~= "navlib.lua" and c:get(p) ~= v then others = false end end
    check("AC3: every other file byte-identical", others)
    local extra = {}
    for p in pairs(c.files) do if before[p] == nil and p ~= ".update/old/navlib.lua" then extra[#extra + 1] = p end end
    check("AC3: no other files left behind", #extra == 0, table.concat(extra, ","))
    check("AC3: says what changed", bootHas(c, "updated navlib.lua v1 -> v2"))
    local v3 = bump(gh, "navhud/src/navlib.lua", 3)
    c:boot()
    check("AC3: next bump keeps one backup (the previous version)", c:get("navlib.lua") == v3
        and c:get(".update/old/navlib.lua") == v2)
    -- "differs, not just lower": a lower released version is installed too
    gh.release["navhud/src/navlib.lua"] = before["navlib.lua"]
    publish(gh)
    c:boot()
    check("AC3: a lower released version replaces a higher local one (rollback)",
        c:get("navlib.lua") == before["navlib.lua"] and c:get(".update/old/navlib.lua") == v3)
    -- a local file without a header (copied by hand long ago) is replaced
    c:put("navstore.lua", "-- old copy without header\nreturn {}\n")
    c:boot()
    check("AC3: a local file without a header is replaced", c:get("navstore.lua") == gh.release["navhud/src/navstore.lua"])
end

------------------------------------------------------------------
-- 4. AC4 failed, truncated, non-compiling or stale downloads: no change
------------------------------------------------------------------
do
    local gh0 = newGithub()
    local base = installed(gh0, "status_hub")
    local cases = {
        { "file offline", "hublib.lua", "offline", "Unknown host" },
        { "file 404", "hublib.lua", "404", "Not Found" },
        { "file hangs", "hublib.lua", "hang", "no answer in 20 s" },
        { "file truncated", "hublib.lua", "truncate", "not valid Lua" },
        { "file is an HTML page", "hublib.lua", "garbage", "not valid Lua" },
        { "file does not compile", "hublib.lua", { kind = "body", body = "-- version: 2\nlocal x = = 1\n" }, "not valid Lua" },
        { "stale file (GitHub cache)", "hublib.lua", "STALE", "got version 1, want 2" },
        { "file without header", "hublib.lua", { kind = "body", body = "return {}\n" }, "got version none, want 2" },
        { "first of two files fails", "ButtonManager.lua", "truncate", "not valid Lua" },
        { "updater download fails", "updater/startup.lua", "truncate", "not valid Lua" },
    }
    for _, case in ipairs(cases) do
        local gh = newGithub()
        local c = Sim.new({ github = gh.serve })
        ALL[#ALL + 1] = c
        for p, v in pairs(base.files) do c:put(p, v) end
        local oldBM = gh.release["libs/ButtonManager.lua"]
        bump(gh, "libs/ButtonManager.lua", 2)
        bump(gh, "status_hub/hublib.lua", 2)
        bump(gh, "updater/startup.lua", 2)
        local fault = case[3]
        if fault == "STALE" then fault = { kind = "body", body = gh0.release["status_hub/hublib.lua"] } end
        c.faults[case[2]] = fault
        local before = filesOnly(c)
        local t0 = c.time
        local r = c:boot()
        local same, diff = sameFiles(before, filesOnly(c))
        check("AC4 " .. case[1] .. ": no file changes", r == "ok" and same, diff or r)
        check("AC4 " .. case[1] .. ": says why", bootHas(c, "Update failed, nothing changed:") and bootHas(c, case[4]),
            table.concat(c:bootOutput(), " | "))
        check("AC4 " .. case[1] .. ": installed copy starts", #c.runs == 1 and bootHas(c, "Starting the installed copy."))
        check("AC4 " .. case[1] .. ": no leftovers in .update", c.files[".update/journal"] == nil
            and not c.dirs[".update/new"])
        if case[1] == "file hangs" then
            check("AC4 hung request: gives up after 20 s, boot goes on", c.time - t0 >= 20 and c.time - t0 < 30, c.time - t0)
        end
        if case[1]:find("stale") then check("AC4 stale: cache hint", bootHas(c, "GitHub can serve old files")) end
        -- once the fault is gone, the next boot updates
        c.faults = {}
        c:boot()
        check("AC4 " .. case[1] .. ": next good boot updates", c:get("hublib.lua") == gh.release["status_hub/hublib.lua"]
            and c:get("ButtonManager.lua") ~= oldBM)
    end
    -- truncated at a line end: still valid Lua with the right header; only the size gives it away
    local gh = newGithub()
    local c = installed(gh, "navhud")
    gh.release["navhud/src/hudcfg.lua"] = "-- version: 2\nlocal a = 1\nlocal b = 2\nreturn {}\n"
    publish(gh)
    c.faults["hudcfg.lua"] = { kind = "body", body = "-- version: 2\nlocal a = 1\n" }
    local before = filesOnly(c)
    c:boot()
    check("AC4 truncated but still valid Lua: rejected by size", sameFiles(before, filesOnly(c))
        and bootHas(c, "hudcfg.lua: got 26 bytes, want 48"), table.concat(c:bootOutput(), " | "))
end

------------------------------------------------------------------
-- 5. AC5 offline / bad manifest: the installed copy starts
------------------------------------------------------------------
do
    local gh = newGithub()
    local base = installed(gh, "wool_farm")
    local function variant(label, setup, why)
        local c = Sim.new({ github = gh.serve })
        ALL[#ALL + 1] = c
        for p, v in pairs(base.files) do c:put(p, v) end
        setup(c)
        local before = filesOnly(c)
        local r = c:boot()
        check("AC5 " .. label .. ": installed copy starts, nothing changes",
            r == "ok" and #c.runs == 1 and lastRun(c).name == "wool_farm" and sameFiles(before, filesOnly(c)), r)
        check("AC5 " .. label .. ": says why", bootHas(c, why), table.concat(c:bootOutput(), " | "))
    end
    variant("offline", function(c) c.faults["*"] = "offline" end, "manifest: Unknown host")
    variant("HTTP disabled", function(c) c.httpDisabled = true end, "HTTP is disabled in the mod config")
    variant("domain blocked", function(c) c.faults["*"] = "blocked" end, "Domain not permitted")
    variant("manifest hangs", function(c) c.faults["manifest.lua"] = "hang" end, "manifest: no answer in 20 s")
    variant("manifest 404", function(c) c.faults["manifest.lua"] = "404" end, "manifest: Not Found")
    variant("manifest is HTML", function(c) c.faults["manifest.lua"] = "garbage" end, "bad manifest: it is not valid Lua")
    variant("manifest truncated", function(c) c.faults["manifest.lua"] = "truncate" end, "bad manifest")
    variant("manifest errors", function(c) c.faults["manifest.lua"] = { kind = "body", body = "error('x')" } end,
        "bad manifest: it is not valid Lua")
    variant("manifest not a table", function(c) c.faults["manifest.lua"] = { kind = "body", body = "return 5" } end,
        "bad manifest: a section is missing")
    variant("manifest without updater", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = gh.release["manifest.lua"]:gsub("updater =", "updaterX =") }
    end, "bad manifest: bad updater entry")
    variant("manifest overwriting a data file", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = gh.release["manifest.lua"]:gsub('%["wool_farm.lua"%]', '["chest_wool_data"]') }
    end, "bad manifest: bad file entry chest_wool_data")
    variant("manifest with a path outside the repo", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = gh.release["manifest.lua"]:gsub('"libs/notify.lua"', '"../x/notify.lua"') }
    end, "bad manifest: bad file entry notify.lua")
    variant("manifest with a config fill that is not true/false", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = gh.release["manifest.lua"]:gsub("fill = true", 'fill = "yes"') }
    end, "bad manifest: bad config entry wool.cfg")
    variant("manifest without the program", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = gh.release["manifest.lua"]:gsub("\n%s*wool_farm%s*=%s*{[^\n]*", "") }
    end, "wool_farm is not in the manifest")
    -- the manifest's own environment is empty: it cannot touch the computer
    variant("manifest calling fs", function(c)
        c.faults["manifest.lua"] = { kind = "body", body = "fs.delete('chest_wool_data') return {}" }
    end, "bad manifest: it is not valid Lua")
end

------------------------------------------------------------------
-- 6. not installed yet: retries every 30 s; Ctrl+T cancels
------------------------------------------------------------------
do
    local gh = newGithub()
    local c = newComputer(gh)
    c:put("update.cfg", '{ program = "navhud", branch = "release" }')
    c.faults["*"] = { kind = "offline", times = 3 }
    local r = c:boot()
    check("not installed + offline: retries until online, then installs and starts",
        r == "ok" and #c.runs == 1 and c:get("navhud.lua") ~= nil and c.time >= 90, c.time)
    check("not installed + offline: says so", bootHas(c, "navhud is not installed yet.")
        and bootHas(c, "Retrying in 30 s (Ctrl+T to cancel)."))
    c = newComputer(gh)
    c:put("update.cfg", '{ program = "navhud", branch = "release" }')
    c.faults["*"] = "offline"
    c.terminateAt = 100
    r = c:boot()
    check("not installed + offline: Ctrl+T cancels the retries", r == "terminated" and #c.runs == 0
        and names(c) == "startup.lua,update.cfg", names(c))
    -- first boot, the list cannot be fetched at first
    c = newComputer(gh)
    c.faults["manifest.lua"] = { kind = "offline", times = 1 }
    c.inputs = { "player_info" }
    r = c:boot()
    check("first boot offline: retries the list, then asks and installs",
        r == "ok" and bootHas(c, "Cannot get the list: manifest: Unknown host") and lastRun(c).name == "player_info")
end

------------------------------------------------------------------
-- 7. AC6 config and data files byte-identical after any update
------------------------------------------------------------------
do
    for _, prog in ipairs(PROGRAMS) do
        local gh = newGithub()
        local c = installed(gh, prog)
        local keep = {}
        for _, n in ipairs(DATA[prog]) do keep[n] = "user data of " .. n .. "\0\255\r\n" end
        for _, f in ipairs(SPEC[prog]) do if f:match("%.cfg$") then keep[f] = "-- my own settings\nreturn {}\n" end end
        for n, v in pairs(keep) do c:put(n, v) end
        for _, f in ipairs(SPEC[prog]) do if not f:match("%.cfg$") then bump(gh, SRC[f], 2) end end
        bump(gh, "updater/startup.lua", 2)
        -- and a config file that changed in the repo
        for _, f in ipairs(SPEC[prog]) do
            if f:match("%.cfg$") then gh.release[SRC[f]] = gh.release[SRC[f]] .. "\n-- changed\n" end
        end
        local r = c:boot()
        local ok = true
        for n, v in pairs(keep) do if c:get(n) ~= v then ok = false end end
        local updated = true
        for _, f in ipairs(SPEC[prog]) do if not f:match("%.cfg$") and c:get(f) ~= gh.release[SRC[f]] then updated = false end end
        check("AC6 " .. prog .. ": every program file updated", r == "ok" and updated)
        check("AC6 " .. prog .. ": config and data files byte-identical", ok)
        local cfgReq = false
        for _, u in ipairs(c.requests) do if u:match("%.cfg$") then cfgReq = true end end
        check("AC6 " .. prog .. ": an existing config is not even downloaded", not cfgReq)
    end
    -- a missing config is downloaded again
    local gh = newGithub()
    local c = installed(gh, "super_smelter")
    c.files["smelter.cfg"] = nil
    c:boot()
    check("a deleted config is downloaded again", c:get("smelter.cfg") == fixture("super_smelter/smelter.cfg")
        and #c.requests == 2)
end

------------------------------------------------------------------
-- 8. the updater updates itself, effective next boot
------------------------------------------------------------------
do
    local gh = newGithub()
    local c = installed(gh, "player_info")
    local old = c:get("startup.lua")
    local new = bump(gh, "updater/startup.lua", 2)
    c:boot()
    check("self: startup.lua replaced, backup kept", c:get("startup.lua") == new and c:get(".update/old/startup.lua") == old)
    check("self: says it applies from the next boot", bootHas(c, "The new updater runs from the next boot."))
    check("self: no 'startup' file left", c.files["startup"] == nil)
    c:boot()
    local only = onlyManifest(c)
    check("self: next boot runs the new updater, nothing more to do", c.bootedFrom == "startup.lua" and only
        and bootHas(c, "Up to date."))
    -- a stale updater download is refused like any other
    bump(gh, "updater/startup.lua", 3)
    c.faults["updater/startup.lua"] = { kind = "body", body = new }
    c:boot()
    check("self: stale updater refused", c:get("startup.lua") == new and bootHas(c, "startup.lua: got version 2, want 3"))
    -- a file or folder named "startup" (CC would run it instead): never touched
    c.faults = {}
    c:put("startup", "print('mine')")
    c.bootFile = "startup.lua"
    bump(gh, "player_info/player_info.lua", 2)
    c:boot()
    check("self: skipped when a 'startup' file exists; the rest updates", c:get("startup") == "print('mine')"
        and c:get("startup.lua") == new and c:get("player_info.lua") == gh.release["player_info/player_info.lua"]
        and bootHas(c, "Not updating startup.lua"))
end

------------------------------------------------------------------
-- 9. power cut at every point of an update; a full disk
------------------------------------------------------------------
local function crashSweep(label, prepare, inputs)
    -- reference run without a cut
    local ref, gh = prepare()
    local start = ref:snapshot()
    local startFiles = filesOnly(ref)
    ref.inputs = { inputs }
    assert(ref:boot() == "ok", ref:output())
    local total = ref.mutations
    local final = filesOnly(ref)
    local bad = {}
    for n = 1, total do
        local c = Sim.new({ github = gh.serve })
        for p, v in pairs(start) do if p:sub(-1) == "/" then c.dirs[p:sub(1, -2)] = true else c:put(p, v) end end
        c.inputs = { inputs }
        c.crashAfter = n
        local r = c:boot()
        if r ~= "crash" then bad[#bad + 1] = n .. ":no crash(" .. tostring(r) .. ")" end
        -- 1) it can still boot an updater
        local name = (c.files["startup"] and "startup") or (c.files["startup.lua"] and "startup.lua")
        local src = name and c.files[name]
        if not (src and loadstring(src) and headerOf(src)) then bad[#bad + 1] = n .. ":unbootable" end
        -- 2) offline reboot: starts, and every program file is wholly old or wholly new
        c.faults["*"] = "offline"
        c.inputs = { inputs }
        c.terminateAt = 200 -- not installed yet: it retries forever, so Ctrl+T it
        r = c:boot()
        c.terminateAt = nil
        local okOld, okNew = true, true
        for p, v in pairs(final) do
            if not p:find("^%.update/") and p ~= "update.cfg" and p ~= "startup.lua" then
                if c.files[p] ~= v then okNew = false end
                if c.files[p] ~= startFiles[p] then okOld = false end
            end
        end
        if not (okOld or okNew) then bad[#bad + 1] = n .. ":mixed" end
        if r ~= "ok" and not (r == "terminated") then bad[#bad + 1] = n .. ":offline boot " .. tostring(r) end
        -- 3) online reboot: ends exactly where an uninterrupted update ends
        c.faults = {}
        c.inputs = { inputs }
        c:boot()
        local same, diff = sameFiles(final, filesOnly(c))
        if not same then bad[#bad + 1] = n .. ":" .. diff end
    end
    check(label .. ": power cut at each of " .. total .. " disk changes recovers", #bad == 0 and total > 10,
        table.concat(bad, " "))
end

do
    crashSweep("crash during update (2 files + updater)", function()
        local gh = newGithub()
        local c = installed(gh, "status_hub")
        bump(gh, "status_hub/hublib.lua", 2)
        bump(gh, "libs/notify.lua", 2)
        bump(gh, "updater/startup.lua", 2)
        c:boot() -- leave a backup from an earlier update in place
        bump(gh, "status_hub/hublib.lua", 3)
        bump(gh, "libs/ButtonManager.lua", 2)
        bump(gh, "updater/startup.lua", 3)
        return c, gh
    end, "status_hub")
    crashSweep("crash during first install", function()
        local gh = newGithub()
        return newComputer(gh), gh
    end, "wool_farm")

    -- full disk
    local gh = newGithub()
    local c = installed(gh, "navhud", { capacity = 1000000 })
    for _, n in ipairs(DATA.navhud) do c:put(n, "data") end
    bump(gh, "navhud/src/navhud.lua", 2)
    c.capacity = c:used() + 20000
    local before = filesOnly(c)
    c:boot()
    check("disk full (too little free space): nothing changes, says so, starts",
        sameFiles(before, filesOnly(c)) and bootHas(c, "disk full:") and #c.runs == 1, table.concat(c:bootOutput(), " | "))
    -- just enough by the free-space check, but folders and the journal tip it over
    for d in pairs(c.dirs) do if d:find("^%.update") then c.dirs[d] = nil end end
    c.capacity = c:used() + #gh.release["navhud/src/navhud.lua"] + 1100
    before = filesOnly(c)
    c:boot()
    check("disk full while saving (Out of space): nothing changes", sameFiles(before, filesOnly(c))
        and bootHas(c, "could not save the downloads") and #c.runs == 1, table.concat(c:bootOutput(), " | "))
    -- a disk that silently drops writes: caught by reading back
    c.capacity = 1000000
    c.silentFullAt = c:used() + 1000
    before = filesOnly(c)
    c:boot()
    check("writes silently lost: caught by read-back, nothing changes", sameFiles(before, filesOnly(c))
        and bootHas(c, "could not save the downloads"))
    c.silentFullAt = nil
    c:boot()
    check("disk fixed: next boot updates", c:get("navhud.lua") == gh.release["navhud/src/navhud.lua"])
end

------------------------------------------------------------------
-- 10. another branch (a test computer on main)
------------------------------------------------------------------
do
    local gh = newGithub()
    local c = installed(gh, "navhud")
    c:put("update.cfg", '{ program = "navhud", branch = "main" }')
    -- on main the manifest versions are stale: navlib changed without a bump
    gh.main["navhud/src/navlib.lua"] = gh.main["navhud/src/navlib.lua"] .. "\n-- work in progress\n"
    local before = filesOnly(c)
    local r = c:boot()
    check("main: every program file (and the updater) is downloaded", r == "ok" and #c.requests == 1 + 1 + 7, #c.requests)
    check("main: the changed file is replaced, backup kept", c:get("navlib.lua") == gh.main["navhud/src/navlib.lua"]
        and c:get(".update/old/navlib.lua") == before["navlib.lua"])
    local others = true
    for p, v in pairs(before) do if p ~= "navlib.lua" and p ~= "update.cfg" and p ~= ".update/branch" and c:get(p) ~= v then others = false end end
    check("main: unchanged files untouched (no backups)", others and c.files[".update/old/navhud.lua"] == nil)
    check("main: says which branch", bootHas(c, "Updater: navhud (main)"))
    gh.main["navhud/src/navhud.lua"] = "-- version: 1\nlocal = broken\n"
    gh.main["navhud/src/navlib.lua"] = gh.main["navhud/src/navlib.lua"] .. "-- more\n"
    before = filesOnly(c)
    c:boot()
    check("main: a file that does not compile: nothing changes", sameFiles(before, filesOnly(c))
        and bootHas(c, "navhud.lua: not valid Lua"))
    -- choosing on main from the start: delete update.cfg, run "startup main"
    c = newComputer(gh)
    c.inputs = { "status_hub" }
    r = c:boot("main")
    check("'startup main' on first boot: saves branch main", r == "ok" and c:get("update.cfg"):find('branch = "main"', 1, true)
        and c:get("status_hub.lua") == gh.main["status_hub/status_hub.lua"])
    c = newComputer(gh)
    check("'startup' with a bad branch name: refuses", c:boot("../x") == "ok" and bootHas(c, "Bad branch name"))
end

------------------------------------------------------------------
-- 11. running the program (restart after an error, stop on a normal exit)
------------------------------------------------------------------
do
    local gh = newGithub()
    local c = installed(gh, "status_hub")
    c.programResults = { false, false, true }
    local t0 = c.time
    local r = c:boot()
    check("run: two crashes restart after 5 s each, normal exit stops", r == "ok" and #c.runs == 3
        and c.runs[3].time - c.runs[1].time >= 10)
    check("run: restart message", bootHas(c, "status_hub stopped with an error.")
        and bootHas(c, "Restarting in 5 s (Ctrl+T to cancel)."))
    check("run: updates checked at boot only", #c.requests == 1)
    c.programResults = { false }
    c.terminateAt = 3
    r = c:boot()
    check("run: Ctrl+T during the 5 s wait stops", r == "terminated" and #c.runs == 1)
    c.terminateAt = nil
end

------------------------------------------------------------------
-- 13. playtest round 1
------------------------------------------------------------------
local function changedSince(before, c)
    local r = {}
    for p, v in pairs(before) do if c.files[p] ~= v then r[#r + 1] = p end end
    for p in pairs(c.files) do if before[p] == nil then r[#r + 1] = p end end
    table.sort(r)
    return table.concat(r, ",")
end

do -- B3: a truncated, empty or comment-only config is never installed
    for _, case in ipairs({ { "truncated", "truncate" }, { "empty", "empty" },
            { "comment only", { kind = "body", body = "-- just a comment\n" } } }) do
        local gh = newGithub()
        local c = installed(gh, "wool_farm")
        c.files["wool.cfg"] = nil
        c.faults["wool.cfg"] = case[2]
        local before = filesOnly(c)
        c:boot()
        check("B3 config " .. case[1] .. " on release: nothing changes", changedSince(before, c) == ""
            and bootHas(c, "Update failed, nothing changed:") and bootHas(c, "wool.cfg:"), changedSince(before, c))
        c.faults = {}
        c:boot()
        check("B3 config " .. case[1] .. ": next good boot installs the full file", c:get("wool.cfg") == fixture("wool_farm/wool.cfg"))
    end
    -- a fresh install is all or nothing too
    local gh = newGithub()
    local c = newComputer(gh)
    c.inputs = { "wool_farm" }
    c.faults["wool.cfg"] = { kind = "truncate", times = 1 }
    c:boot()
    check("B3 fresh install with a truncated wool.cfg: retried, then the full file", c:get("wool.cfg") == fixture("wool_farm/wool.cfg")
        and bootHas(c, "wool_farm is not installed yet."))
    -- on main there is no size in the manifest: the config must still return a table
    c = installed(gh, "wool_farm")
    c:put("update.cfg", '{ program = "wool_farm", branch = "main" }')
    c.files["wool.cfg"] = nil
    c.faults["wool.cfg"] = { kind = "body", body = "-- cut short\n-- retrieve = " }
    local before = filesOnly(c)
    c:boot()
    check("B3 config without a table on main: refused", changedSince(before, c) == "" and bootHas(c, "wool.cfg: does not return settings"),
        table.concat(c:bootOutput(), " | "))
end

do -- B4: switching branch ends with that branch's files, even at the same version
    local gh = newGithub()
    local c = installed(gh, "status_hub")
    c:put("update.cfg", '{ program = "status_hub", branch = "main" }')
    gh.main["status_hub/hublib.lua"] = gh.main["status_hub/hublib.lua"] .. "\n-- main only\n"
    c:boot()
    check("B4 on main: main's hublib.lua", c:get("hublib.lua") == gh.main["status_hub/hublib.lua"])
    c:put("update.cfg", '{ program = "status_hub", branch = "release" }')
    c.faults["notify.lua"] = "truncate"
    local before = filesOnly(c)
    c:boot()
    check("B4 back to release, a download fails: nothing changes", changedSince(before, c) == "")
    c.faults = {}
    c:boot()
    check("B4 back to release: release's hublib.lua again (same version number)",
        c:get("hublib.lua") == gh.release["status_hub/hublib.lua"] and bootHas(c, "updated hublib.lua"))
    check("B4 back to release: says it checked every file", bootHas(c, "Branch changed: checking every file."))
    c:boot()
    check("B4 next boot on release: only the manifest again", (onlyManifest(c)))
    -- choosing again after deleting update.cfg works the same
    c:put("update.cfg", '{ program = "status_hub", branch = "main" }')
    c:boot()
    c.files["update.cfg"] = nil
    c.inputs = { "status_hub" }
    c:boot()
    check("B4 delete update.cfg and choose on release: release files", c:get("hublib.lua") == gh.release["status_hub/hublib.lua"])
end

do -- B5: migrating an existing, hand-edited computer
    local gh = newGithub()
    local c = newComputer(gh)
    local edited = fixture("wool_farm/wool_farm.lua"):gsub("^[^\n]*\n", ""):gsub("minecraft:chest_4", "minecraft:chest_71")
    c:put("wool_farm.lua", edited)                    -- an old copy, edited by hand
    local bm = fixture("libs/ButtonManager.lua")    -- already carries the current header
    c:put("ButtonManager.lua", bm .. "-- hand edit\n")
    c:put("chest_wool_data", "data")
    c.inputs = { "wool_farm" }
    local t0 = c.time
    c:boot()
    check("B5 migration: the program is updated and starts", c:get("wool_farm.lua") == fixture("wool_farm/wool_farm.lua") and #c.runs == 1)
    check("B5 migration: pre-updater originals kept in .update/orig/", c:get(".update/orig/wool_farm.lua") == edited
        and c:get(".update/orig/ButtonManager.lua") == bm .. "-- hand edit\n")
    check("B5 migration: a file with the current header but edited is replaced too",
        c:get("ButtonManager.lua") == bm)
    check("B5 migration: new config announced, with time to read it", bootHas(c, "NEW wool.cfg: shipped blank")
        and bootHas(c, "Fill it in for this computer: edit wool.cfg") and bootHas(c, "Old copies of replaced files: .update/orig/") and c.runs[1].time - t0 >= 20, c.runs[1].time - t0)
    check("B5 migration: data byte-identical", c:get("chest_wool_data") == "data")
    local v2 = bump(gh, "wool_farm/wool_farm.lua", 2)
    c:boot()
    bump(gh, "wool_farm/wool_farm.lua", 3)
    c:boot()
    check("B5 two releases later: the hand-edited original is still there, old/ has v2",
        c:get(".update/orig/wool_farm.lua") == edited and c:get(".update/old/wool_farm.lua") == v2)
    -- a fresh computer gets no pause and no orig folder
    local f = newComputer(gh)
    f.inputs = { "wool_farm" }
    f:boot()
    local orig = false
    for p in pairs(f.files) do if p:find("^%.update/orig/") then orig = true end end
    check("B5 fresh computer: no originals, no pause", not orig and f.runs[1].time < 5, f.runs[1].time)
    -- any program: the hand-written file is kept
    local s = newComputer(gh)
    s:put("player_info.lua", "-- my own version\nreturn 1\n")
    s.inputs = { "player_info" }
    s:boot()
    check("B5 player_info: own player_info.lua kept in .update/orig/", s:get(".update/orig/player_info.lua") == "-- my own version\nreturn 1\n")
    -- a config that works as shipped (no fill = true) is created without a "fill it in" notice
    local sm = newComputer(gh)
    sm:put("super_smelter.lua", "-- my own smelter\nreturn 1\n")
    sm.inputs = { "super_smelter" }
    local s0 = sm.time
    sm:boot()
    check("F7 migration: optional smelter.cfg created, not announced as needing work",
        sm:get("smelter.cfg") == fixture("super_smelter/smelter.cfg") and not bootHas(sm, "Fill it in")
        and not bootHas(sm, "NEW smelter.cfg") and #sm.runs == 1, sm.runs[1] and sm.runs[1].time - s0)end

do -- B8: a 'startup' file beside the updater
    local gh = newGithub()
    local c = installed(gh, "navhud")
    c:put("startup", "print('old')")
    c.bootFile = "startup.lua"
    c:boot()
    check("B8 a file named 'startup': warns that CC runs it instead", bootHas(c, "CC runs the file 'startup' first"))
end

do -- B13: failure messages stay on screen a moment before the program starts
    local gh = newGithub()
    local c = installed(gh, "status_hub")
    c.faults["*"] = "offline"
    local t0 = c.time
    c:boot()
    check("B13 failure: pause before starting the installed copy", c.runs[1].time - t0 >= 2 + 5, c.runs[1].time - t0)
    c.faults = {}
    t0 = c.time
    c:boot()
    check("B13 up to date: no pause", c.runs[1].time - t0 < 2, c.runs[1].time - t0)
end

do -- B14: clearer messages
    local gh = newGithub()
    local c = newComputer(gh)
    c.inputs = { "", "9", " Status_Hub " }
    c:boot()
    check("B14 wrong answer: says what to type", bootHas(c, "Type a number from 1 to 5, or a name."))
    check("B14 name: any case, spaces ignored", lastRun(c) and lastRun(c).name == "status_hub")
    c:put("update.cfg", '{ program = "gone", branch = "release" }')
    c.terminateAt = 40
    c:boot()
    check("B14 unknown program in update.cfg: says to delete update.cfg", bootHas(c, "gone is not in the manifest")
        and bootHas(c, "Delete update.cfg to choose again."))
    c.terminateAt = nil
    c:put("update.cfg", '{ program = "status_hub", branch = "release" }')
    c:boot("main")
    local t0 = c.time
    c:boot("main")
    check("B14 'startup main' with update.cfg present: says it is ignored", bootHas(c, "update.cfg says branch release")
        and bootHas(c, "delete update.cfg first"))
    check("B14 that notice stays on screen (5 s pause)", c.runs[1].time - t0 >= 5, c.runs[1].time - t0)
end

do -- R4: a power cut while switching branch, then switching back
    local gh = newGithub()
    gh.main["status_hub/hublib.lua"] = gh.main["status_hub/hublib.lua"] .. "\n-- main only\n"
    local probe = installed(gh, "status_hub")
    local start = probe:snapshot()
    probe:put("update.cfg", '{ program = "status_hub", branch = "main" }')
    probe:boot()
    local total = probe.mutations
    local bad = {}
    for n = 1, total do
        local c = Sim.new({ github = gh.serve })
        for p, v in pairs(start) do if p:sub(-1) == "/" then c.dirs[p:sub(1, -2)] = true else c:put(p, v) end end
        c:put("update.cfg", '{ program = "status_hub", branch = "main" }')
        c.crashAfter = n
        c:boot()
        c:put("update.cfg", '{ program = "status_hub", branch = "release" }') -- back, before any main boot
        c:boot()
        if c:get("hublib.lua") ~= gh.release["status_hub/hublib.lua"] then bad[#bad + 1] = n end
    end
    check("R4 power cut at each of " .. total .. " disk changes of a switch to main, then back: release files",
        #bad == 0 and total > 5, table.concat(bad, " "))
end

do -- R5: a startup *folder* (CC runs it after startup.lua) is fine
    local gh = newGithub()
    local c = installed(gh, "navhud")
    c.dirs["startup"] = true
    c:put("startup/mine.lua", "print('mine')")
    c.bootFile = "startup.lua"
    local new = bump(gh, "updater/startup.lua", 2)
    c:boot()
    check("R5 startup folder: no false warning", not bootHas(c, "CC runs the file 'startup' first"))
    check("R5 startup folder: never touched; self-update skipped with an accurate message",
        c:get("startup/mine.lua") == "print('mine')" and c:get("startup.lua") ~= new
        and bootHas(c, "Not updating startup.lua while a folder"))
end

do -- R7: choosing the wrong program first still keeps a hand-edited original
    local gh = newGithub()
    local c = newComputer(gh)
    local edited = fixture("wool_farm/wool_farm.lua"):gsub("^[^\n]*\n", ""):gsub("chest_4", "chest_71")
    c:put("wool_farm.lua", edited)
    c.inputs = { "player_info" }
    c:boot()
    check("R7 wrong program first: the hand-edited file is left alone", c:get("wool_farm.lua") == edited)
    c.files["update.cfg"] = nil
    c.inputs = { "wool_farm" }
    c:boot()
    check("R7 then the right one: original kept in .update/orig/, with the notice",
        c:get(".update/orig/wool_farm.lua") == edited and bootHas(c, "Old copies of replaced files: .update/orig/"))
    c:boot()
    check("R7 next boot: up to date, only the manifest", (onlyManifest(c)) and bootHas(c, "Up to date."))
    -- an identical file from before the updater is adopted, not downloaded every boot
    local d = newComputer(gh)
    d:put("player_info.lua", fixture("player_info/player_info.lua"))
    d.inputs = { "player_info" }
    d:boot()
    d:boot()
    check("R7 identical pre-updater file: adopted, second boot only the manifest", (onlyManifest(d)))
end

do -- R7: a power cut after the journal still shows the notices at the next boot
    local gh = newGithub()
    local function fresh()
        local c = newComputer(gh)
        c:put("wool_farm.lua", "-- my own farm\nreturn 1\n")
        c:put("ButtonManager.lua", "-- my own BM\nreturn {}\n")
        c.inputs = { "wool_farm" }
        return c
    end
    local ref = fresh()
    ref:boot()
    local tried, missed = 0, {}
    for n = 1, ref.mutations do
        local c = fresh()
        c.crashAfter = n
        c:boot()
        if c.files[".update/journal"] then
            tried = tried + 1
            c:boot()
            if not (bootHas(c, "Finishing an interrupted update.") and bootHas(c, "Old copies of replaced files: .update/orig/")
                    and bootHas(c, "NEW wool.cfg: shipped blank.")) then
                missed[#missed + 1] = n
            end
        end
    end
    check("R7 power cut after the journal (" .. tried .. " points): both notices shown when it is finished",
        tried > 0 and #missed == 0, table.concat(missed, " "))
end

do -- harness: stale and empty faults
    local gh = newGithub()
    local c = installed(gh, "navhud")
    bump(gh, "navhud/src/navlib.lua", 2)
    local before = filesOnly(c)
    c.faults["navlib.lua"] = "stale"
    c:boot()
    check("fault stale: refused", changedSince(before, c) == "" and bootHas(c, "navlib.lua: got version 1, want 2"))
    c.faults["navlib.lua"] = "empty"
    c:boot()
    check("fault empty: refused", changedSince(before, c) == "" and bootHas(c, "navlib.lua:"))
end

------------------------------------------------------------------
-- 12. messages fit a 51x19 terminal
------------------------------------------------------------------
do
    local wide = {}
    for _, c in ipairs(ALL) do for _, l in ipairs(c.wide) do wide[#wide + 1] = l end end
    check("every line printed in every scenario fits 51 columns", #wide == 0, table.concat(wide, " | "))
    local lens = 0
    for _, c in ipairs(ALL) do lens = lens + #c.out end
    check("(scenarios printed " .. lens .. " lines)", lens > 100)
end

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
