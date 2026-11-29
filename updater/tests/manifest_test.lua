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
    navhud = { "ButtonManager.lua", "hubapp.lua", "hublib.lua", "hubui.lua", "hudcfg.lua", "navhud.lua", "navlib.lua",
               "navstore.lua", "notify.lua", "radarlib.lua", "sitelib.lua", "visitlib.lua" },
    player_info = { "notify.lua", "player_info.cfg", "player_info.lua" },
    super_smelter = { "notify.lua", "smelter.cfg", "super_smelter.lua" },
    tree_farm = { "notify.lua", "tree_farm.cfg", "tree_farm.lua" },
    wool_farm = { "ButtonManager.lua", "notify.lua", "wool.cfg", "wool_farm.lua" },
}
-- every program sends base alerts, so the updater offers basehub.cfg setup
local BASEHUB = { navhud = true, player_info = true, super_smelter = true, tree_farm = true, wool_farm = true }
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
check("manifest: exactly the 5 programs (no ar_demo, hubsend, status_hub)", n == 5 and not m.programs.ar_demo
    and not m.programs.hubsend and not m.programs.status_hub)
check("manifest: status_hub.lua is gone", m.files["status_hub.lua"] == nil)
for prog, p in pairs(m.programs) do
    check("manifest: " .. prog .. " basehub flag", p.basehub == (BASEHUB[prog] or nil), tostring(p.basehub))
end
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
