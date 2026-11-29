-- check_release.lua: is this release tree one the computers will accept?
-- TREE: a folder with manifest.lua (as it will be released) and every file it
-- lists, byte for byte. Uses the tree's own updater, on simulated computers.
-- Prints one line per problem; sets PROBLEMS.
local Sim = dofile(ROOT .. "/updater/tests/sim/ccsim.lua")
PROBLEMS = 0
local function problem(text) PROBLEMS = PROBLEMS + 1; print("  " .. text) end
local function read(p)
    local f = io.open(TREE .. "/" .. p, "rb")
    if not f then return nil end
    local s = f:read("*a"); f:close()
    return s
end

local manifestText = read("manifest.lua")
local fn, err = loadstring(manifestText or "", "=manifest.lua")
local ok, m = false, nil
-- A bare word such as `fill = ture` reads a global, which the updater sees as
-- nil without a word: here it is an error that names it.
local strict = setmetatable({}, { __index = function(_, k)
    error("unknown name " .. tostring(k) .. " (a typo? true/false and text in quotes)", 2)
end })
if fn then setfenv(fn, strict); ok, m = pcall(fn) end
if not fn then problem("manifest.lua: not valid Lua: " .. tostring(err)) end
if fn and not ok then problem(tostring(m)) end -- "manifest.lua:<line>: ..."
if fn and ok and type(m) ~= "table" then problem("manifest.lua: does not return a table") end
if type(m) ~= "table" then m = {} end

-- every entry has only the fields the updater knows (a misspelt one, such as
-- `fil = true`, would be ignored on the computers)
local FIELDS = {
    updater = { path = "string", version = "number", size = "number" },
    files = { path = "string", version = "number", size = "number" },
    configs = { path = "string", size = "number", fill = "boolean" },
    programs = { files = "table", configs = "table", basehub = "boolean" },
}
local function fields(where, e, allowed)
    if type(e) ~= "table" then return end
    local keys = {}
    for k in pairs(e) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local want = allowed[k]
        if not want then
            problem("manifest.lua: " .. where .. ": unknown field " .. k)
        elseif type(e[k]) ~= want then
            problem("manifest.lua: " .. where .. ": " .. k .. " must be a " .. want)
        end
    end
end
fields("updater", m.updater, FIELDS.updater)
for _, section in ipairs({ "files", "configs", "programs" }) do
    if type(m[section]) == "table" then
        local names = {}
        for name in pairs(m[section]) do names[#names + 1] = tostring(name) end
        table.sort(names)
        for _, name in ipairs(names) do fields(section .. " " .. name, m[section][name], FIELDS[section]) end
    end
end

-- every listed Lua file compiles (configs must also return a table)
local function compiles(name, path, isConfig)
    local body = read(path)
    if not body then problem(path .. ": missing"); return end
    local f, e = loadstring(body, "=" .. path)
    if not f then problem(path .. ": not valid Lua: " .. tostring(e)); return end
    if isConfig then
        setfenv(f, {})
        local okc, t = pcall(f)
        if not okc or type(t) ~= "table" then problem(path .. ": must return a table of settings") end
    end
end
if type(m.updater) == "table" and type(m.updater.path) == "string" then compiles("startup.lua", m.updater.path) end
for name, e in pairs(type(m.files) == "table" and m.files or {}) do
    if type(e) == "table" and type(e.path) == "string" then compiles(name, e.path) end
end
for name, e in pairs(type(m.configs) == "table" and m.configs or {}) do
    if type(e) == "table" and type(e.path) == "string" then compiles(name, e.path, true) end
end

-- the reason the updater gave, from its screen
local function reason(c)
    local out = c:bootOutput()
    for i, l in ipairs(out) do
        if l == "Update failed, nothing changed:" and out[i + 1] then return out[i + 1] end
        if l:find("^Cannot get the list: ") then return l:gsub("^Cannot get the list: ", "") end
        if l:find("^%(error: ") or l:find("^%(startup does not compile") then return "updater crashed: " .. l end
    end
    return out[#out] or "no output"
end

local updaterPath = type(m.updater) == "table" and m.updater.path
local updater = type(updaterPath) == "string" and read(updaterPath)
local serve = function(branch, path) if branch == "release" then return read(path) end end
local names = {}
for name in pairs(type(m.programs) == "table" and m.programs or {}) do names[#names + 1] = tostring(name) end
table.sort(names)
if not updater then
    problem("no updater to test with")
else
    if #names == 0 then names = { "(any)" } end
    for _, name in ipairs(names) do
        -- a fresh computer: only the updater, then choose the program
        local c = Sim.new({ github = serve })
        c:put("startup.lua", updater)
        c.inputs = { name }
        c.terminateAt = 300 -- a computer that cannot install retries forever
        local r = c:boot()
        local run = c.runs[1]
        if not (r == "ok" and run and run.name == name and run.result) then
            problem("a new " .. name .. " computer would not install: " .. reason(c))
        else
            -- and the next boot finds it up to date
            c.terminateAt = 300
            r = c:boot()
            if not (r == "ok" and #c.requests == 1 and table.concat(c:bootOutput(), "\n"):find("Up to date.", 1, true)) then
                problem("a " .. name .. " computer's second boot is not clean: " .. reason(c))
            end
        end
    end
end
