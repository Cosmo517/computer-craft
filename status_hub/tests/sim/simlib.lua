-- simlib.lua: shared mocks for the status hub tests and the UI harness.
--   SIM.now            simulated clock (epoch ms), used by every mock os.epoch
--   SIM.newFs(files)   in-memory CC fs (nothing is written to disk); F.failWrites,
--                      F.failReads (hub_state* only: open throws), F.failMoves
--   SIM.newSender(opt) a real notify.lua instance with its own globals
--   SIM.copy(v)        deep copy (CC copies modem messages)
--   SIM.check/SIM.done test counters ("N passed, M failed")
SIM = {}
SIM.dir = package.path:match("^(.-)/%?%.lua")
SIM.now = 1767225600000 -- 2026-01-01 00:00 UTC

colors = { white = 1, orange = 2, magenta = 4, lightBlue = 8, yellow = 16, lime = 32, pink = 64, gray = 128,
    lightGray = 256, cyan = 512, purple = 1024, blue = 2048, brown = 4096, green = 8192, red = 16384, black = 32768 }
colours = colors

function SIM.copy(v, seen)
    if type(v) ~= "table" then return v end
    seen = seen or {}
    if seen[v] then return seen[v] end
    local t = {}
    seen[v] = t
    for k, x in pairs(v) do t[SIM.copy(k, seen)] = SIM.copy(x, seen) end
    return t
end

local SIDES = { "bottom", "top", "back", "front", "right", "left" }
function SIM.sides() return { unpack(SIDES) } end

-- In-memory fs ------------------------------------------------------------------
function SIM.newFs(files)
    local F = { files = files or {}, dirs = {}, failWrites = false, failReads = false, failMoves = false }
    local fs = {}
    local function norm(p)
        p = tostring(p):gsub("\\", "/")
        local parts = {}
        for part in p:gmatch("[^/]+") do
            if part == ".." then table.remove(parts) elseif part ~= "." then parts[#parts + 1] = part end
        end
        return table.concat(parts, "/")
    end
    function fs.combine(...)
        local t = {}
        for _, p in ipairs({ ... }) do if p ~= "" then t[#t + 1] = p end end
        return norm(table.concat(t, "/"))
    end
    function fs.getDir(p) p = norm(p); return p:match("^(.*)/[^/]*$") or "" end
    function fs.getName(p) p = norm(p); return p:match("([^/]*)$") end
    function fs.isDir(p) p = norm(p); return p == "" or F.dirs[p] == true end
    function fs.exists(p) p = norm(p); return F.files[p] ~= nil or fs.isDir(p) end
    function fs.delete(p) p = norm(p); F.files[p] = nil; F.dirs[p] = nil end
    function fs.makeDir(p) F.dirs[norm(p)] = true end
    function fs.move(a, b)
        a, b = norm(a), norm(b)
        if F.failMoves then error("Access denied", 2) end
        if F.files[b] ~= nil then error("File exists", 2) end
        if F.files[a] == nil then error("No such file", 2) end
        F.files[b], F.files[a] = F.files[a], nil
    end
    function fs.open(p, mode)
        p = norm(p)
        if mode == "r" then
            if F.failReads and p:find("^hub_state") then error("injected read failure: " .. p, 2) end
            local data = F.files[p]
            if data == nil or fs.isDir(p) then return nil, p .. ": No such file" end
            local pos = 1
            return {
                readAll = function() local r = data:sub(pos); pos = #data + 1; return r end,
                readLine = function()
                    if pos > #data then return nil end
                    local e = data:find("\n", pos, true) or (#data + 1)
                    local l = data:sub(pos, e - 1); pos = e + 1; return l
                end,
                close = function() end,
            }
        elseif mode == "w" or mode == "a" then
            if F.failWrites then return nil, "Out of space" end
            local buf = { mode == "a" and (F.files[p] or "") or "" }
            return {
                write = function(s) buf[#buf + 1] = tostring(s) end,
                writeLine = function(s) buf[#buf + 1] = tostring(s) .. "\n" end,
                flush = function() F.files[p] = table.concat(buf) end,
                close = function() F.files[p] = table.concat(buf) end,
            }
        end
        error("unsupported mode " .. tostring(mode))
    end
    return fs, F
end

-- A sender: notify.lua loaded with its own globals -----------------------------------
-- opt: cid, cfg (basehub.cfg text or nil), sides ({ back = "modem" }), shell (false = none),
--      onTransmit(rec, S), sleep (function)
function SIM.newSender(opt)
    opt = opt or {}
    local S = { cid = opt.cid or 1, sides = opt.sides or { back = "modem" }, sent = {}, throw = false, printed = 0 }
    local fsT, F = SIM.newFs({ ["basehub.cfg"] = opt.cfg })
    S.fsData = F
    local env = setmetatable({}, { __index = _G })
    env.os = setmetatable({ epoch = function() return SIM.now end, getComputerID = function() return S.cid end,
        startTimer = opt.startTimer, pullEvent = opt.pullEvent }, { __index = os })
    env.fs = fsT
    if opt.shell == false then env.shell = false
    else env.shell = { getRunningProgram = function() return opt.prog or "prog.lua" end } end
    env.redstone = { getSides = SIM.sides }
    env.peripheral = {
        getType = function(side) return S.sides[side] end,
        call = function(side, method, ...)
            if S.sides[side] ~= "modem" then error("No peripheral attached", 2) end
            if method == "transmit" then
                if S.throw then error("transmit failed") end
                local ch, reply, msg = ...
                local rec = { side = side, ch = ch, reply = reply, msg = SIM.copy(msg), t = SIM.now }
                S.sent[#S.sent + 1] = rec
                if opt.onTransmit then opt.onTransmit(rec, S) end
            end
        end,
    }
    env.print = function() S.printed = S.printed + 1 end
    env.printError = env.print
    env.write = env.print
    env.sleep = opt.sleep or function() error("sleep called outside loop") end
    local f = assert(loadfile(SIM.dir .. "/notify.lua"))
    setfenv(f, env)
    S.notify = f()
    S.env = env
    -- messages sent since the last call to S.take()
    S.taken = 0
    function S.take()
        local out = {}
        for i = S.taken + 1, #S.sent do out[#out + 1] = S.sent[i].msg end
        S.taken = #S.sent
        return out
    end
    function S.last() return S.sent[#S.sent] and S.sent[#S.sent].msg end
    return S
end

-- Mock monitor / terminal ------------------------------------------------------------------
-- w, h = size at text scale 0.5 (a 4x3 advanced monitor is 79x38).
function SIM.newMonitor(w, h)
    local M = { baseW = w, baseH = h, scale = 1, x = 1, y = 1, fgc = colors.white, bgc = colors.black, writes = 0 }
    local function size()
        M.w = math.max(1, math.floor(M.baseW * 0.5 / M.scale + 0.5))
        M.h = math.max(1, math.floor(M.baseH * 0.5 / M.scale + 0.5))
        M.ch, M.fg, M.bg = {}, {}, {}
        for y = 1, M.h do
            M.ch[y], M.fg[y], M.bg[y] = {}, {}, {}
            for x = 1, M.w do M.ch[y][x], M.fg[y][x], M.bg[y][x] = " ", colors.white, colors.black end
        end
    end
    size()
    local api = {}
    function api.getSize() return M.w, M.h end
    function api.setCursorPos(x, y) M.x, M.y = math.floor(x), math.floor(y) end
    function api.getCursorPos() return M.x, M.y end
    function api.write(s)
        s = tostring(s)
        M.writes = M.writes + 1
        for i = 1, #s do
            local x = M.x + i - 1
            if M.y >= 1 and M.y <= M.h and x >= 1 and x <= M.w then
                M.ch[M.y][x], M.fg[M.y][x], M.bg[M.y][x] = s:sub(i, i), M.fgc, M.bgc
            end
        end
        M.x = M.x + #s
    end
    function api.clear()
        for y = 1, M.h do for x = 1, M.w do M.ch[y][x], M.fg[y][x], M.bg[y][x] = " ", M.fgc, M.bgc end end
    end
    function api.clearLine()
        if M.y >= 1 and M.y <= M.h then
            for x = 1, M.w do M.ch[M.y][x], M.fg[M.y][x], M.bg[M.y][x] = " ", M.fgc, M.bgc end
        end
    end
    function api.setTextColor(c) M.fgc = c end
    function api.setBackgroundColor(c) M.bgc = c end
    function api.getTextColor() return M.fgc end
    function api.getBackgroundColor() return M.bgc end
    api.setTextColour, api.setBackgroundColour = api.setTextColor, api.setBackgroundColor
    api.getTextColour, api.getBackgroundColour = api.getTextColor, api.getBackgroundColor
    function api.isColor() return true end
    api.isColour = api.isColor
    function api.setCursorBlink() end
    function api.setTextScale(s)
        if type(s) ~= "number" or s < 0.5 or s > 5 then error("Expected number in range 0.5-5", 2) end
        M.scale = s; size()
    end
    function api.getTextScale() return M.scale end
    function api.scroll(n)
        for _ = 1, n do
            table.remove(M.ch, 1); table.remove(M.fg, 1); table.remove(M.bg, 1)
            local r1, r2, r3 = {}, {}, {}
            for x = 1, M.w do r1[x], r2[x], r3[x] = " ", M.fgc, M.bgc end
            M.ch[M.h], M.fg[M.h], M.bg[M.h] = r1, r2, r3
        end
    end
    M.api = api
    function M.resize(nw, nh) M.baseW, M.baseH = nw, nh; size() end
    function M.row(y) return table.concat(M.ch[y] or {}) end
    function M.lines()
        local out = {}
        for y = 1, M.h do out[y] = M.row(y) end
        return out
    end
    function M.find(text)
        for y = 1, M.h do
            local x = M.row(y):find(text, 1, true)
            if x then return x, y end
        end
    end
    return M
end

-- Test counters ---------------------------------------------------------------------
SIM.pass, SIM.fail = 0, 0
function SIM.check(name, cond, detail)
    local say = SIM.out or print -- the UI harness sets SIM.out (print is the mock terminal there)
    if cond then
        SIM.pass = SIM.pass + 1
        say("PASS " .. name)
    else
        SIM.fail = SIM.fail + 1
        say("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
    end
end
function SIM.done()
    local say = SIM.out or print
    say(SIM.pass .. " passed, " .. SIM.fail .. " failed")
    if SIM.fail == 0 then say("ALL TESTS PASSED") end
end
