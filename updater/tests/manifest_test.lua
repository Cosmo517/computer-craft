-- manifest_test.lua: the repo's manifest.lua against the expected program table
-- (which files and configs each program gets). Run with updater/tests/run.py.
-- Not part of the release gate: adding or changing a program means updating
-- this table too.
local ROOT = assert(ROOT, "run through updater/tests/run.py")
local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("PASS " .. name)
    else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end
local function readRepo(path)
    local f = io.open(ROOT .. "/" .. path, "rb")
    if not f then return nil end
    local s = f:read("*a"); f:close()
    return s
end
local function headerOf(text)
    return text and tonumber(text:match("^%-%-%s*version:%s*(%d+)%s*\r?\n"))
end

local SPEC = {
    navhud = { "hudcfg.lua", "navhud.lua", "navlib.lua", "navstore.lua", "radarlib.lua", "sitelib.lua", "visitlib.lua" },
    player_info = { "player_info.cfg", "player_info.lua" },
    status_hub = { "ButtonManager.lua", "hublib.lua", "notify.lua", "status_hub.lua" },
    super_smelter = { "smelter.cfg", "super_smelter.lua" },
    tree_farm = { "notify.lua", "tree_farm.cfg", "tree_farm.lua" },
    wool_farm = { "ButtonManager.lua", "wool.cfg", "wool_farm.lua" },
}
local m = assert(loadstring(assert(readRepo("manifest.lua"))))()
for prog, want in pairs(SPEC) do
    local p = m.programs[prog]
    local got = {}
    for _, f in ipairs(p and p.files or {}) do got[#got + 1] = f end
    for _, f in ipairs(p and p.configs or {}) do got[#got + 1] = f end
    table.sort(got)
    check("manifest: " .. prog .. " has the expected files", table.concat(got, ",") == table.concat(want, ","), table.concat(got, ","))
end
local n = 0
for _ in pairs(m.programs) do n = n + 1 end
check("manifest: exactly the 6 programs (no ar_demo, hubsend)", n == 6 and not m.programs.ar_demo and not m.programs.hubsend)
local missing = {}
for name, e in pairs(m.files) do if not headerOf(readRepo(e.path)) then missing[#missing + 1] = name end end
check("every program file has a -- version: N header", #missing == 0, table.concat(missing, ","))
check("the updater has a -- version: N header", headerOf(readRepo(m.updater.path)) ~= nil)
for name, e in pairs(m.configs or {}) do
    local body = readRepo(e.path)
    local f = body and loadstring(body)
    local ok, t = false, nil
    if f then setfenv(f, {}); ok, t = pcall(f) end
    check("config " .. name .. " returns a table", ok and type(t) == "table")
end
print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
