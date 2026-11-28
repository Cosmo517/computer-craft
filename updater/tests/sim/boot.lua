-- boot.lua: one boot of a simulated computer whose disk is a real folder.
-- Driven by updater/tests/boot.py (which sets HOST and OPTS); test code only.
local Sim = dofile(OPTS.root .. "/updater/tests/sim/ccsim.lua")

local function readHost(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a"); f:close()
    return s
end

-- GitHub: a git repo's branches, or this working tree "as if released"
local function headerOf(text)
    return tonumber((text or ""):match("^%-%-%s*version:%s*(%d+)%s*\r?\n"))
end
local function worktree(branch, path)
    local body = readHost(OPTS.root .. "/" .. path)
    if path == "manifest.lua" and body then
        body = body:gsub('(path%s*=%s*"([^"]+)"%s*,%s*version%s*=%s*)%d+(%s*,%s*size%s*=%s*)%d+',
            function(pre, p, mid)
                local b = readHost(OPTS.root .. "/" .. p) or ""
                return pre .. (headerOf(b) or 0) .. mid .. #b
            end)
        body = body:gsub('(path%s*=%s*"([^"]+)"%s*,%s*size%s*=%s*)%d+', function(pre, p)
            return pre .. #(readHost(OPTS.root .. "/" .. p) or "")
        end)
    end
    return body
end
local github = OPTS.repo and function(branch, path) return HOST.git_show(branch, path) end or worktree

local c = Sim.new({ github = github, capacity = OPTS.disk })
for _, rel in ipairs(HOST.files) do c:put(rel, readHost(OPTS.dir .. "/" .. rel)) end
for _, rel in ipairs(HOST.dirs) do c.dirs[rel] = true end
if not c.files["startup.lua"] and not c.files["startup"] then
    local u = github("release", "updater/startup.lua")
    if u then
        c:put("startup.lua", u)
        print("(empty computer: put startup.lua from release on it, like the wget line)")
    end
end
local before = c:snapshot()

for _, l in ipairs(OPTS.inputs) do c.inputs[#c.inputs + 1] = l end
for _, r in ipairs(OPTS.runs) do
    c.programResults[#c.programResults + 1] = (r == "ok" and true) or r
end
for key, kind in pairs(OPTS.faults) do
    local k, times = kind:match("^(%w+)x(%d+)$")
    c.faults[key] = k and { kind = k, times = tonumber(times) } or kind
end
c.httpDisabled = OPTS.http_off
c.crashAfter = OPTS.crash_after
c.terminateAt = OPTS.ctrl_t
if OPTS.terminate_default and not c.terminateAt then c.terminateAt = OPTS.terminate_default end

local result, err = c:boot(OPTS.arg)

print("---- screen (51 wide) ----")
for _, l in ipairs(c:bootOutput()) do print("| " .. l) end
print("---- result: " .. result .. (err and (" " .. err) or "") .. string.format("  (simulated time %.1f s)", c.time))
if result == "crash" then print("     power cut after " .. (OPTS.crash_after or 0) .. " disk changes; boot again to see recovery") end
print("---- downloads (" .. #c.requests .. ") ----")
for _, u in ipairs(c.requests) do print("  " .. u) end
print("---- shell.run ----")
for _, r in ipairs(c.runs) do print(string.format("  %.1f s  %s -> %s", r.time, r.name, tostring(r.result))) end
print("---- disk changes ----")
local after = c:snapshot()
local keys = {}
for k in pairs(before) do keys[k] = true end
for k in pairs(after) do keys[k] = true end
local sorted = {}
for k in pairs(keys) do sorted[#sorted + 1] = k end
table.sort(sorted)
local n = 0
for _, k in ipairs(sorted) do
    local a, b = before[k], after[k]
    if a ~= b then
        n = n + 1
        local what = (a == nil and "added  ") or (b == nil and "removed") or "changed"
        local size = type(b) == "string" and (" (" .. #b .. " bytes)") or ""
        print("  " .. what .. " " .. k .. size)
    end
end
if n == 0 then print("  (none)") end
if #c.wide > 0 then print("!! lines wider than 51: " .. #c.wide) end
print(string.format("---- disk used %d of %d bytes", c:used(), c.capacity))
io.stdout:flush()

-- hand the disk back to boot.py
OUT_FILES, OUT_DIRS = {}, {}
for p, v in pairs(c.files) do OUT_FILES[#OUT_FILES + 1] = p end
for d in pairs(c.dirs) do if d ~= "" then OUT_DIRS[#OUT_DIRS + 1] = d end end
table.sort(OUT_DIRS)
function WRITE_FILE(p)
    local f = assert(io.open(OPTS.dir .. "/" .. p, "wb"))
    f:write(c.files[p]); f:close()
end
