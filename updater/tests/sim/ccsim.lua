-- ccsim.lua: a simulated ComputerCraft computer for testing updater/startup.lua.
-- Test code only (never shipped). Runs under Lua 5.1 / LuaJIT (lupa).
--
--   local Sim = dofile(".../ccsim.lua")
--   local c = Sim.new{ github = function(branch, path) return body_or_nil end }
--   c:put("startup.lua", text)          -- files on the computer
--   c.inputs = { "2" }                  -- lines typed at read()
--   c:boot()                            -- power on: runs startup / startup.lua
--
-- What is simulated (CC:Tweaked behaviour as documented / as in its rom):
--   fs     open r/rb/w/wb/a/ab, exists, isDir, delete (recursive, no error if
--          missing), move/copy (error if the target exists), makeDir, list,
--          getSize, getFreeSpace (capacity minus files, each file or folder
--          counting at least 500 bytes, like CC), combine, getName, getDir.
--          fs.open for writing creates missing parent folders and empties the
--          file at once; every write lands immediately (so a power cut leaves
--          what was written so far). Writing past the capacity raises
--          "Out of space".
--   http   http.request{url, binary} queues http_success / http_failure
--          (with a response handle for HTTP errors) after a delay; nothing
--          at all for a hung request. http = nil when disabled.
--   os     startTimer/cancelTimer/pullEvent/pullEventRaw/queueEvent/epoch/
--          clock on a virtual clock (sleeping costs no real time); pullEvent
--          raises "Terminated" on a terminate event. sleep, read, write, print.
--   shell  shell.run(name) runs nothing real: it checks <name>.lua exists and
--          compiles, records the run and returns the next of c.programResults
--          (default true = normal exit).
--   boot   runs "startup" if that file exists, else "startup.lua" (as CC's
--          rom startup does), with only CC-style globals (no setfenv,
--          loadstring or io; reading an unknown global is an error).
-- Fault injection: c.faults (see http below), c.httpDisabled, c.crashAfter
-- (power cut after N changes to the disk), c.capacity, c.silentFullAt
-- (writes past this many used bytes are silently dropped), c.terminateAt.

local Sim = {}
Sim.__index = Sim

local CRASH = setmetatable({}, { __tostring = function() return "SIM: power cut" end })
Sim.CRASH = CRASH
local MIN_SIZE = 500
local WIDTH = 51

local function norm(p)
    p = tostring(p):gsub("\\", "/")
    local parts = {}
    for part in p:gmatch("[^/]+") do
        if part == ".." then parts[#parts] = nil elseif part ~= "." then parts[#parts + 1] = part end
    end
    return table.concat(parts, "/")
end

local function parent(p)
    return p:match("^(.*)/[^/]*$") or ""
end

function Sim.new(opts)
    opts = opts or {}
    local c = setmetatable({}, Sim)
    c.files, c.dirs = {}, { [""] = true }
    c.capacity = opts.capacity or 1000000
    c.github = opts.github or function() return nil end
    c.faults = opts.faults or {}
    c.inputs, c.programResults = {}, {}
    c.out, c.wide = {}, {}
    c.requests, c.runs = {}, {}
    c.time, c.seq, c.queue, c.timerId = 0, 0, {}, 0
    c.mutations, c.boots = 0, 0
    c.line = nil
    c.hooks = {}
    return c
end

------------------------------------------------------------------
-- helpers for tests
------------------------------------------------------------------

function Sim:put(path, data)
    path = norm(path)
    local d = parent(path)
    while d ~= "" do self.dirs[d] = true; d = parent(d) end
    self.files[path] = data
end

function Sim:get(path) return self.files[norm(path)] end

-- A copy of the whole disk: { [path] = contents, [dir .. "/"] = true }.
function Sim:snapshot()
    local s = {}
    for p, v in pairs(self.files) do s[p] = v end
    for d in pairs(self.dirs) do if d ~= "" then s[d .. "/"] = true end end
    return s
end

function Sim:used()
    local n = 0
    for _, v in pairs(self.files) do n = n + math.max(#v, MIN_SIZE) end
    for d in pairs(self.dirs) do if d ~= "" then n = n + MIN_SIZE end end
    return n
end

function Sim:output() return table.concat(self.out, "\n") end

------------------------------------------------------------------
-- terminal
------------------------------------------------------------------

function Sim:emit(text)
    for piece, nl in tostring(text):gmatch("([^\n]*)(\n?)") do
        if piece == "" and nl == "" then break end
        self.line = (self.line or "") .. piece
        if nl == "\n" then self:newline() end
    end
end

function Sim:newline()
    local l = self.line or ""
    if #l > WIDTH then self.wide[#self.wide + 1] = l end
    self.out[#self.out + 1] = l
    self.line = nil
    for _, h in ipairs(self.hooks) do
        if not h.done and l:find(h.text, 1, true) then
            h.done = true
            for _, ev in ipairs(h.events) do self:push(h.delay, ev) end
        end
    end
end

-- Scripted keyboard: when a printed line contains `text` (the first time),
-- queue the events `delay` seconds later, e.g.
--   c:onText("Skipping in", 1, { "key", Sim.keys.enter })
--   c:onText("Press a key", 0, { "key", Sim.keys.n }, { "char", "n" })  (like a real key press)
function Sim:onText(text, delay, ...)
    self.hooks[#self.hooks + 1] = { text = text, delay = delay or 0, events = { ... } }
end

-- key codes as CC:Tweaked's keys API (GLFW numbering)
Sim.keys = { enter = 257, numPadEnter = 335, n = 78, y = 89, space = 32 }

------------------------------------------------------------------
-- power
------------------------------------------------------------------

function Sim:alive()
    if self.dead then error(CRASH, 0) end
end

-- Counts one change to the disk; cuts the power when c.crashAfter is reached.
function Sim:mutate()
    self:alive()
    self.mutations = self.mutations + 1
    if self.crashAfter and self.mutations >= self.crashAfter then
        self.dead = true
        error(CRASH, 0)
    end
end

------------------------------------------------------------------
-- events and time
------------------------------------------------------------------

function Sim:push(delay, ev)
    self.seq = self.seq + 1
    self.queue[#self.queue + 1] = { t = self.time + delay, seq = self.seq, ev = ev }
end

function Sim:pull()
    self:alive()
    local best, bi
    for i, q in ipairs(self.queue) do
        if not best or q.t < best.t or (q.t == best.t and q.seq < best.seq) then best, bi = q, i end
    end
    if not best then error("SIM: the computer would wait forever (no events left)", 0) end
    table.remove(self.queue, bi)
    if best.t > self.time then self.time = best.t end
    return best.ev
end

------------------------------------------------------------------
-- the CC environment
------------------------------------------------------------------

function Sim:makeEnv()
    local c = self
    local env = {}

    -- fs --------------------------------------------------------------
    local fs = {}
    function fs.combine(a, b) return norm(a .. "/" .. b) end
    function fs.getName(p) p = norm(p); return p:match("[^/]*$") end
    -- as CC: the parent path, "" for a top-level name, ".." for ""
    function fs.getDir(p)
        p = norm(p)
        if p == "" then return ".." end
        return parent(p)
    end
    function fs.exists(p) c:alive(); p = norm(p); return c.files[p] ~= nil or c.dirs[p] == true end
    function fs.isDir(p) c:alive(); return c.dirs[norm(p)] == true end
    function fs.getSize(p)
        c:alive(); p = norm(p)
        if c.dirs[p] then return 0 end
        if not c.files[p] then error("/" .. p .. ": No such file", 2) end
        return #c.files[p]
    end
    function fs.getFreeSpace() c:alive(); return math.max(0, c.capacity - c:used()) end
    function fs.list(p)
        c:alive(); p = norm(p)
        if not c.dirs[p] then error("/" .. p .. ": Not a directory", 2) end
        local r = {}
        local function add(path)
            if parent(path) == p and path ~= "" then r[#r + 1] = path:match("[^/]*$") end
        end
        for f in pairs(c.files) do add(f) end
        for d in pairs(c.dirs) do add(d) end
        table.sort(r)
        return r
    end
    local function mkdirs(p)
        local chain = {}
        while p ~= "" and not c.dirs[p] do
            if c.files[p] then error("/" .. p .. ": File exists", 3) end
            chain[#chain + 1] = p; p = parent(p)
        end
        for i = #chain, 1, -1 do c.dirs[chain[i]] = true end
    end
    function fs.makeDir(p)
        c:mutate(); mkdirs(norm(p))
    end
    function fs.delete(p)
        c:mutate(); p = norm(p)
        c.files[p] = nil
        if p ~= "" then c.dirs[p] = nil end
        for f in pairs(c.files) do if f:sub(1, #p + 1) == p .. "/" then c.files[f] = nil end end
        for d in pairs(c.dirs) do if d:sub(1, #p + 1) == p .. "/" then c.dirs[d] = nil end end
    end
    local function transfer(a, b, keep, name)
        c:mutate(); a, b = norm(a), norm(b)
        if not fs.exists(a) then error("/" .. a .. ": No such file", 3) end
        if fs.exists(b) then error("/" .. b .. ": File exists", 3) end
        if b:sub(1, #a + 1) == a .. "/" then error("Can't " .. name .. " a directory inside itself", 3) end
        mkdirs(parent(b))
        local moves = {}
        if c.files[a] then moves[a] = b end
        if c.dirs[a] then
            for f in pairs(c.files) do if f:sub(1, #a + 1) == a .. "/" then moves[f] = b .. f:sub(#a + 1) end end
        end
        local dirs = {}
        if c.dirs[a] then
            dirs[a] = b
            for d in pairs(c.dirs) do if d:sub(1, #a + 1) == a .. "/" then dirs[d] = b .. d:sub(#a + 1) end end
        end
        for from, to in pairs(dirs) do c.dirs[to] = true; if not keep then c.dirs[from] = nil end end
        for from, to in pairs(moves) do
            c.files[to] = c.files[from]
            if not keep then c.files[from] = nil end
        end
    end
    function fs.move(a, b) transfer(a, b, false, "move") end
    function fs.copy(a, b)
        local need = 0
        for f, v in pairs(c.files) do
            local na = norm(a)
            if f == na or f:sub(1, #na + 1) == na .. "/" then need = need + math.max(#v, MIN_SIZE) end
        end
        if c:used() + need > c.capacity then c:mutate(); error("Out of space", 2) end
        transfer(a, b, true, "copy")
    end
    function fs.open(p, mode)
        c:alive(); p = norm(p)
        if mode == "r" or mode == "rb" then
            if c.dirs[p] or not c.files[p] then return nil, "/" .. p .. ": No such file" end
            local data, pos, closed = c.files[p], 1, false
            local h = {}
            function h.readAll()
                if closed then error("attempt to use a closed file", 2) end
                local r = data:sub(pos); pos = #data + 1
                return r
            end
            function h.readLine()
                if pos > #data then return nil end
                local l, e = data:match("^([^\n]*)\n?()", pos)
                pos = e
                return (l:gsub("\r$", ""))
            end
            function h.read(n)
                if pos > #data then return nil end
                n = n or 1
                local r = data:sub(pos, pos + n - 1); pos = pos + n
                return r
            end
            function h.close() closed = true end
            return h
        elseif mode == "w" or mode == "wb" or mode == "a" or mode == "ab" then
            if c.dirs[p] then return nil, "/" .. p .. ": Cannot write to directory" end
            c:mutate()
            mkdirs(parent(p))
            if mode:sub(1, 1) == "w" or not c.files[p] then c.files[p] = "" end
            local closed = false
            local h = {}
            function h.write(s)
                if closed then error("attempt to use a closed file", 2) end
                s = type(s) == "number" and string.char(s) or tostring(s)
                c:alive()
                c.mutations = c.mutations + 1
                if c.crashAfter and c.mutations >= c.crashAfter then
                    c.files[p] = c.files[p] .. s:sub(1, math.floor(#s / 2)) -- half of it reached the disk
                    c.dead = true
                    error(CRASH, 0)
                end
                local room = c.capacity - c:used() + math.max(#c.files[p], MIN_SIZE) - #c.files[p]
                if c.silentFullAt then
                    local keep = math.max(0, c.silentFullAt - c:used())
                    c.files[p] = c.files[p] .. s:sub(1, keep)
                    return
                end
                if #s > room then
                    c.files[p] = c.files[p] .. s:sub(1, math.max(0, room))
                    error("Out of space", 2)
                end
                c.files[p] = c.files[p] .. s
            end
            h.writeLine = function(s) h.write(tostring(s) .. "\n") end
            h.flush = function() end
            function h.close() closed = true end
            return h
        end
        error("Unsupported mode " .. tostring(mode), 2)
    end
    env.fs = fs

    -- os / time ----------------------------------------------------------
    local os_ = {}
    function os_.startTimer(t)
        c:alive()
        c.timerId = c.timerId + 1
        c:push(math.max(t, 0.05), { "timer", c.timerId })
        return c.timerId
    end
    function os_.cancelTimer(id)
        for i = #c.queue, 1, -1 do
            local e = c.queue[i].ev
            if e[1] == "timer" and e[2] == id then table.remove(c.queue, i) end
        end
    end
    function os_.queueEvent(...) c:alive(); c:push(0, { ... }) end
    function os_.pullEventRaw(filter)
        while true do
            local ev = c:pull()
            if filter == nil or ev[1] == filter then return (unpack or table.unpack)(ev) end
        end
    end
    function os_.pullEvent(filter)
        while true do
            local ev = c:pull()
            if ev[1] == "terminate" then error("Terminated", 0) end
            if filter == nil or ev[1] == filter then return (unpack or table.unpack)(ev) end
        end
    end
    function os_.epoch() return math.floor(c.time * 1000) end
    function os_.clock() return c.time end
    function os_.time() return (c.time / 50) % 24 end
    function os_.getComputerID() return 1 end
    env.os = os_
    function env.sleep(t)
        local id = os_.startTimer(t or 0)
        while true do
            local _, got = os_.pullEvent("timer")
            if got == id then return end
        end
    end

    -- terminal ------------------------------------------------------------
    function env.write(s) c:alive(); c:emit(s) end
    function env.print(...)
        c:alive()
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        c:emit(table.concat(parts, "\t") .. "\n")
    end
    function env.read()
        c:alive()
        if #c.inputs == 0 then
            c:emit("<waiting for input>\n")
            -- wait like a real read(): only a terminate event can end it
            while true do os_.pullEvent("__never__") end
        end
        local l = table.remove(c.inputs, 1)
        c:emit(l .. "\n")
        return l
    end

    -- http -----------------------------------------------------------------
    -- c.faults[key] = kind or { kind = .., times = n, body = .., delay = .. }
    -- key: "*" (every URL), "manifest.lua", a file name or a repo path
    -- (matched against the end of the URL). Kinds: offline (Unknown host),
    -- blocked (request refused at once), 404, hang (no answer ever),
    -- truncate (a success with only the first half of the body: real CC
    -- reports a dropped connection as a failure, so this stands for a
    -- short file on the server), garbage (an HTML page), empty (an empty
    -- body), stale (an older copy: header one lower, contents differ),
    -- body (serve f.body instead), slow (answer after f.delay s).
    local function faultFor(url)
        for key, f in pairs(c.faults) do
            if key == "*" or url:sub(-#key - 1) == "/" .. key then
                if type(f) == "string" then return { kind = f } end
                if f.times == nil or f.times > 0 then
                    if f.times then f.times = f.times - 1 end
                    return f
                end
            end
        end
    end
    local function response(body, code)
        local h, closed = {}, false
        function h.readAll()
            if closed then error("attempt to use a closed file", 2) end
            local b = body; body = ""
            return b
        end
        function h.close() closed = true end
        function h.getResponseCode() return code end
        function h.getResponseHeaders() return {} end
        return h
    end
    local prefix = "https://raw.githubusercontent.com/Cosmo517/computer-craft/"
    local http = {}
    function http.request(opts)
        c:alive()
        local url = type(opts) == "table" and opts.url or opts
        c.requests[#c.requests + 1] = url
        c.binaryRequests = (c.binaryRequests or 0) + ((type(opts) == "table" and opts.binary) and 1 or 0)
        local f = faultFor(url) or {}
        if f.kind == "blocked" then
            c:push(0, { "http_failure", url, "Domain not permitted" })
            return false, "Domain not permitted"
        end
        if f.kind == "offline" then c:push(2, { "http_failure", url, "Unknown host" }); return true end
        if f.kind == "hang" then return true end
        local body
        if url:sub(1, #prefix) == prefix then
            local branch, path = url:sub(#prefix + 1):match("^([^/]+)/(.+)$")
            body = branch and c.github(branch, path)
        end
        if f.kind == "404" or body == nil then
            c:push(0.3, { "http_failure", url, "Not Found", response("404: Not Found", 404) })
            return true
        end
        if f.kind == "truncate" then body = body:sub(1, math.floor(#body / 2)) end
        if f.kind == "garbage" then body = "<!DOCTYPE html><html><body>Rate limited</body></html>" end
        if f.kind == "body" then body = f.body end
        if f.kind == "empty" then body = "" end
        if f.kind == "stale" then -- an older copy: header one lower, contents differ
            local v = tonumber(body:match("^%-%-%s*version:%s*(%d+)")) or 1
            body = "-- version: " .. (v - 1) .. "\n" .. body:gsub("^[^\n]*\n", "", 1) .. "-- older copy\n"
        end
        c:push(f.kind == "slow" and f.delay or 0.3, { "http_success", url, response(body, 200) })
        return true
    end
    if not c.httpDisabled then env.http = http end

    -- shell ------------------------------------------------------------------
    local shell = {}
    function shell.run(name, ...)
        c:alive()
        local path = c.files[name] and name or name .. ".lua"
        local src = c.files[path]
        local run = { name = name, time = c.time, files = {} }
        for p in pairs(c.files) do run.files[p] = true end
        c.runs[#c.runs + 1] = run
        if not src then c:emit("No such program\n"); run.result = false; return false end
        local f, err = loadstring(src, "@" .. path)
        if not f then c:emit(tostring(err) .. "\n"); run.result = false; return false end
        local r = table.remove(c.programResults, 1)
        if r == nil then r = true end
        if r == "error" or r == "terminate" then -- like os.run: the error is printed, run returns false
            c:emit((r == "terminate" and "Terminated" or name .. ".lua:1: simulated crash") .. "\n")
            r = false
        end
        run.result = r
        return r
    end
    function shell.getRunningProgram() return c.running end
    env.shell = shell

    -- textutils (as CC:Tweaked: unserialise = load("return " .. s) in an empty env)
    local function ser(v, indent, seen)
        local t = type(v)
        if t == "table" then
            if seen[v] then error("Cannot serialize table with repeated entries", 0) end
            seen[v] = true
            local keys = {}
            for k in pairs(v) do keys[#keys + 1] = k end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            local parts = {}
            for _, k in ipairs(keys) do
                local key
                if type(k) == "string" and k:match("^[%a_][%w_]*$") then key = k
                else key = "[" .. ser(k, "", seen) .. "]" end
                parts[#parts + 1] = indent .. "  " .. key .. " = " .. ser(v[k], indent .. "  ", seen) .. ","
            end
            if #parts == 0 then return "{}" end
            return "{\n" .. table.concat(parts, "\n") .. "\n" .. indent .. "}"
        elseif t == "string" then return string.format("%q", v)
        elseif t == "number" or t == "boolean" or t == "nil" then return tostring(v)
        else error("Cannot serialize type " .. t, 0) end
    end
    local textutils = {}
    function textutils.serialise(v) return ser(v, "", {}) end
    function textutils.unserialise(s)
        local f = loadstring("return " .. s, "unserialize")
        if not f then return nil end
        setfenv(f, {})
        local ok, r = pcall(f)
        if ok then return r end
        return nil
    end
    textutils.serialize, textutils.unserialize = textutils.serialise, textutils.unserialise
    env.textutils = textutils

    -- Lua (CC:Tweaked's Cobalt: load with mode and env; no loadstring/setfenv)
    function env.load(chunk, name, mode, e)
        if type(chunk) ~= "string" then error("sim load: only strings are supported", 2) end
        if mode == "t" and chunk:byte(1) == 27 then return nil, "attempt to load a binary chunk" end
        local f, err = loadstring(chunk, name)
        if not f then return nil, err end
        setfenv(f, e or env)
        return f
    end
    for _, k in ipairs({ "assert", "error", "ipairs", "next", "pairs", "pcall", "xpcall", "rawequal", "rawget",
        "rawset", "select", "setmetatable", "getmetatable", "tonumber", "tostring", "type", "unpack" }) do
        env[k] = _G[k]
    end
    env.string, env.table, env.math, env.coroutine = string, table, math, coroutine
    env._G = env
    local keys = {}
    for k, v in pairs(Sim.keys) do keys[k] = v end
    env.keys = keys
    env.colors = setmetatable({}, { __index = function() return 1 end })
    env.colours = env.colors
    setmetatable(env, {
        __index = function(_, k)
            if k == "http" then return nil end -- nil in CC when HTTP is disabled
            error("SIM: unknown global '" .. tostring(k) .. "'", 2)
        end,
    })
    return env
end

------------------------------------------------------------------
-- boot
------------------------------------------------------------------

-- Power on and run the startup file. Returns "ok", "terminated", "crash" or
-- "error" (and the message). Afterwards the computer is off.
function Sim:boot(...)
    self.dead = false
    self.mutations = 0
    self.queue = {}
    self.boots = self.boots + 1
    self.requests, self.runs = {}, {}
    self.out[#self.out + 1] = "=== boot " .. self.boots .. " ==="
    self.bootStart = #self.out
    if self.terminateAt then self:push(self.terminateAt, { "terminate" }) end
    local name = self.bootFile or (self.files["startup"] and "startup") or (self.files["startup.lua"] and "startup.lua")
    self.running = name
    self.bootedFrom = name
    if not name then self.out[#self.out + 1] = "(no startup file: the computer just shows a prompt)"; return "nostartup" end
    local env = self:makeEnv()
    local f, err = loadstring(self.files[name], "@" .. name)
    if not f then
        self.out[#self.out + 1] = "(startup does not compile: " .. tostring(err) .. ")"
        return "error", err
    end
    setfenv(f, env)
    local ok, e = pcall(f, ...)
    if self.line then self:newline() end
    self.dead = true
    self.crashAfter = nil
    if ok then return "ok" end
    if e == CRASH then return "crash" end
    if e == "Terminated" then return "terminated" end
    self.out[#self.out + 1] = "(error: " .. tostring(e) .. ")"
    return "error", tostring(e)
end

-- The lines printed during the last boot.
function Sim:bootOutput()
    local r = {}
    for i = (self.bootStart or 0) + 1, #self.out do r[#r + 1] = self.out[i] end
    return r
end

return Sim
