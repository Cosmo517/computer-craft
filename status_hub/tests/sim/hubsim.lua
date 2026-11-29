-- hubsim.lua: drive the real hubapp.lua + hubui.lua (the base status hub inside
-- NavHUD) with a mock monitor, modem, fs and clock, plus real notify.lua
-- senders. A small host loop stands in for NavHUD's main loop (same calls: start,
-- handle, tick every second, stop; chat commands with "chat"). Commands come
-- from the file named by HUBSIM_SCRIPT, or from stdin (interactive). Type
-- "help" for the commands.
-- Run through status_hub/tests/hubsim.py.
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")

local out = function(s) io.write(s, "\n"); io.stdout:flush() end
SIM.out = out
local check = SIM.check
local DIR = SIM.dir

-- Hub computer -----------------------------------------------------------------------------------
local hubFs, hubFsData = SIM.newFs({ ["basehub.cfg"] = '{ channel = 4210, key = "test" }' })
local termMon = SIM.newMonitor(51, 19)
termMon.api.setTextScale(0.5)
local termLog = {}   -- every distinct text written to the terminal, in order
local termSeen = {}
local termWrite = termMon.api.write
termMon.api.write = function(s)
    s = tostring(s)
    if not termSeen[s] and s:find("%S") then termSeen[s] = true; termLog[#termLog + 1] = s end
    return termWrite(s)
end
local devices = {}      -- name -> { type, api }
local monName, modemName = nil, nil
local monitor = nil     -- SIM.newMonitor object
local openCh = {}
local hudSent = {}
local queue, qseq = {}, 0
local tz = 0

local QUEUE_LIMIT = 256 -- CC:Tweaked drops events when a computer already has 256 queued
local droppedEvents = 0
local function queueAt(at, ...)
    local due = 0
    for _, q in ipairs(queue) do if q.at <= at then due = due + 1 end end
    if due >= QUEUE_LIMIT then droppedEvents = droppedEvents + 1 return end
    qseq = qseq + 1
    queue[#queue + 1] = { at = at, seq = qseq, ev = { n = select("#", ...), ... } }
end
local function queueEvent(...) queueAt(SIM.now, ...) end

local function termPrint(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    local s = table.concat(parts, " ")
    local lines = {} -- word wrapped at the terminal width, like CC's print
    for para in (s .. "\n"):gmatch("(.-)\n") do
        local w = require("hublib").wrap(para, termMon.w)
        if #w == 0 then w = { "" } end
        for _, l in ipairs(w) do lines[#lines + 1] = l end
    end
    for _, line in ipairs(lines) do
        local _, y = termMon.api.getCursorPos()
        termMon.api.write(line)
        y = y + 1
        if y > termMon.h then termMon.api.scroll(1); y = termMon.h end
        termMon.api.setCursorPos(1, y)
    end
end

term = termMon.api
print = termPrint
printError = termPrint
write = function(s) termMon.api.write(s) end
fs = hubFs
shell = { getRunningProgram = function() return "navhud.lua" end }
redstone = { getSides = SIM.sides }
local realOs = os
os = setmetatable({}, { __index = realOs })
function os.epoch(kind) if kind == "local" then return SIM.now + tz end return SIM.now end
function os.getComputerID() return 0 end
function os.clock() return SIM.now / 1000 end
local timerId = 0
function os.startTimer(d)
    timerId = timerId + 1
    queueAt(SIM.now + math.max(0, (d or 0) * 1000), "timer", timerId)
    return timerId
end
function os.cancelTimer(id)
    for i = #queue, 1, -1 do
        if queue[i].ev[1] == "timer" and queue[i].ev[2] == id then table.remove(queue, i) end
    end
end
function os.queueEvent(...) queueEvent(...) end
function os.pullEventRaw(filter) return coroutine.yield(filter) end
function os.pullEvent(filter)
    local e = { os.pullEventRaw(filter) }
    if e[1] == "terminate" then error("Terminated", 0) end
    return unpack(e)
end
function sleep(s)
    local id = os.startTimer(s)
    repeat local _, p = os.pullEvent("timer") until p == id
end
os.sleep = sleep

local function newModem()
    local api = {}
    function api.open(ch) openCh[ch] = true end
    function api.close(ch) openCh[ch] = nil end
    function api.closeAll() openCh = {} end
    function api.isOpen(ch) return openCh[ch] == true end
    function api.isWireless() return true end
    function api.transmit(ch, reply, msg)
        hudSent[#hudSent + 1] = { t = SIM.now, ch = ch, reply = reply, msg = SIM.copy(msg) }
    end
    return api
end

local function sortedNames()
    local names = {}
    for n in pairs(devices) do names[#names + 1] = n end
    table.sort(names)
    return names
end
peripheral = {}
function peripheral.getNames() return sortedNames() end
function peripheral.isPresent(n) return devices[n] ~= nil end
function peripheral.getType(n)
    if type(n) == "table" then
        for name, d in pairs(devices) do if d.api == n then return d.type end end
        return nil
    end
    return devices[n] and devices[n].type
end
function peripheral.wrap(n) return devices[n] and devices[n].api end
function peripheral.call(n, method, ...)
    local d = devices[n]
    if not d then error("No peripheral attached", 2) end
    if not d.api[method] then error("No such method " .. tostring(method), 2) end
    return d.api[method](...)
end
function peripheral.find(t)
    for _, n in ipairs(sortedNames()) do
        if devices[n].type == t then return devices[n].api end
    end
end
function peripheral.getName(api)
    for n, d in pairs(devices) do if d.api == api then return n end end
    error("not a peripheral", 2)
end

local monError = false
local function attachMonitor(w, h, side)
    side = side or "top"
    monitor = SIM.newMonitor(w, h)
    local write = monitor.api.write
    monitor.api.write = function(s) if monError then error("monitor write failed (monerror on)", 2) end return write(s) end
    devices[side] = { type = "monitor", api = monitor.api }
    monName = side
end
local function attachModem(side)
    side = side or "back"
    devices[side] = { type = "modem", api = newModem() }
    openCh = {}
    modemName = side
end
attachMonitor(79, 38)
attachModem("back")

-- Hub program ------------------------------------------------------------------------------------------
local hubCo, hubFilter = nil, nil
local hubState = "not started"
local hubErr

local function resumeHub(...)
    local ok, filter = coroutine.resume(hubCo, ...)
    if not ok then
        hubState, hubErr = "crashed", filter
        out("HUB CRASHED: " .. tostring(filter))
    elseif coroutine.status(hubCo) == "dead" then
        hubState = "stopped"
    else
        hubFilter = filter
    end
end

-- The host: NavHUD's calls into the hub, without the navigation. fault
-- (save guard tests): "before" = the host crashes after loading hubapp but
-- before starting it (failreads on: reading hub_state fails during the load).
local fault = "none"
local replies = {}   -- chat command answers: { kind = "say"|"list"|"toast", text }
local function app() return package.loaded["hubapp"] end
local lastHubTick
local function tickAt() return lastHubTick end
local function host()
    local hub
    local ok, err = pcall(function()
        hub = require("hubapp")
        if fault == "before" then error("injected fault before the hub load", 0) end
    end)
    if not ok then
        if hub then pcall(hub.stop) end -- NavHUD's crash path
        error(err, 0)
    end
    local started, why = pcall(hub.start, { dir = "", log = print })
    if not started then print("Alerts off: " .. tostring(why)); hub = nil end
    local lastTick = nil
    local timer, timerDue = os.startTimer(0.25), os.epoch("utc") + 250
    while true do
        local ev = { os.pullEventRaw() }
        if ev[1] == "terminate" then
            if hub then hub.stop() end
            print("NavHUD stopped.")
            return
        elseif ev[1] == "hubsim_crash" then
            if hub then hub.stop() end
            error("NavHUD crashed: injected", 0)
        elseif ev[1] == "chat" then
            local cmd, rest = ev[3]:match("^(%S+)%s*(.-)$")
            local function say(t) replies[#replies + 1] = { kind = "say", text = t } end
            local function list(lines, toast)
                for _, l in ipairs(lines) do replies[#replies + 1] = { kind = "list", text = l } end
                if toast then replies[#replies + 1] = { kind = "toast", text = toast } end
            end
            if hub then hub.command(cmd, rest, say, list) else say("Alerts off") end
        elseif hub then
            hub.handle(ev)
        end
        local t = os.epoch("utc")
        -- like NavHUD's main loop: a lost timer is replaced by the next event after it was due
        if (ev[1] == "timer" and ev[2] == timer) or t >= timerDue then
            timer, timerDue = os.startTimer(0.25), t + 250
        end
        if hub and (lastTick == nil or t - lastTick >= 1000) then
            lastTick, lastHubTick = t, t
            hub.tick()
        end
    end
end

local function startHub()
    for _, m in ipairs({ "notify", "hublib", "hubapp", "hubui", "ButtonManager" }) do package.loaded[m] = nil end
    hubCo = coroutine.create(host)
    hubState, hubErr, hubFilter = "running", nil, nil
    resumeHub()
end

local function deliver(ev)
    if not hubCo or coroutine.status(hubCo) == "dead" then return end
    if hubFilter == nil or hubFilter == ev[1] or ev[1] == "terminate" then resumeHub(unpack(ev, 1, ev.n)) end
end

-- Senders -------------------------------------------------------------------------------------------------
local senders, senderList = {}, {}
local function hubCfgText(key, channel)
    return string.format("{ channel = %d, key = %q }", channel or 4210, key or "test")
end
local function onTransmit(rec)
    if modemName and devices[modemName] and openCh[rec.ch] then
        queueEvent("modem_message", modemName, rec.ch, rec.reply, SIM.copy(rec.msg), 12)
    end
end
local function hubChannel()
    local t = textutils.unserialise(hubFsData.files["basehub.cfg"] or "")
    return type(t) == "table" and type(t.channel) == "number" and t.channel or 4210
end
-- cfg: the sender's basehub.cfg text (nil = the same file as the hub)
local function newSender(name, cid, cfg, loop)
    local S = SIM.newSender({ cid = cid, cfg = cfg or hubFsData.files["basehub.cfg"], onTransmit = onTransmit })
    S.notify.setup(name)
    S.name, S.cfg, S.loop, S.nextTick = name, cfg, loop, SIM.now
    if not senders[name] then senderList[#senderList + 1] = name end
    senders[name] = S
    return S
end

-- Time ---------------------------------------------------------------------------------------------------------
local function popDue()
    local bi
    for i, q in ipairs(queue) do
        if q.at <= SIM.now and (not bi or q.at < queue[bi].at or (q.at == queue[bi].at and q.seq < queue[bi].seq)) then bi = i end
    end
    if bi then return table.remove(queue, bi).ev end
end
local function runUntil(target)
    while true do
        local ev = popDue()
        if ev then
            deliver(ev)
        else
            local ticked = false
            for _, n in ipairs(senderList) do
                local S = senders[n]
                if S.loop and S.nextTick <= SIM.now then
                    S.notify.tick()
                    S.nextTick = S.nextTick + 1000
                    ticked = true
                end
            end
            if not ticked then
                local t
                for _, q in ipairs(queue) do if not t or q.at < t then t = q.at end end
                for _, n in ipairs(senderList) do
                    local S = senders[n]
                    if S.loop and (not t or S.nextTick < t) then t = S.nextTick end
                end
                if not t or t > target then
                    if target > SIM.now then SIM.now = target end
                    return
                end
                SIM.now = math.max(SIM.now, t)
            end
        end
    end
end
local function settle() runUntil(SIM.now) end

-- Output -----------------------------------------------------------------------------------------------------------
local CODE = {}
for name, v in pairs(colors) do
    local i = math.floor(math.log(v) / math.log(2) + 0.5)
    CODE[v] = ("0123456789abcdef"):sub(i + 1, i + 1)
end
local NAMES = {}
for name, v in pairs(colors) do NAMES[name] = v end

local function screen(withColors)
    if not monitor then out("(no monitor)") return end
    out(string.format("+--- monitor %s %dx%d  t=%s ---", monName, monitor.w, monitor.h,
        require("hublib").clock(SIM.now, tz, true)))
    for y = 1, monitor.h do
        out(string.format("%2d|%s|", y, monitor.row(y)))
        if withColors then
            local fg, bg = {}, {}
            for x = 1, monitor.w do fg[x] = CODE[monitor.fg[y][x]] or "?"; bg[x] = CODE[monitor.bg[y][x]] or "?" end
            out("fg|" .. table.concat(fg) .. "|")
            out("bg|" .. table.concat(bg) .. "|")
        end
    end
end

local function tokens(line)
    local t, i = {}, 1
    while i <= #line do
        local c = line:sub(i, i)
        if c:match("%s") then i = i + 1
        elseif c == '"' then
            local j = line:find('"', i + 1, true) or (#line + 1)
            t[#t + 1] = line:sub(i + 1, j - 1)
            i = j + 1
        else
            local j = line:find("%s", i) or (#line + 1)
            t[#t + 1] = line:sub(i, j - 1)
            i = j
        end
    end
    return t
end

local HELP = [[
Commands (times in seconds; text in "double quotes"):
  start | stop (Ctrl+T) | restart          run / stop the hub program
  wait <s>                                 advance the clock (senders with loop tick every 1 s)
  sender <name> [cid] [key] [loop]         new sender (key defaults to the hub's; "loop" = runs notify.loop)
  reboot <name>                            restart a sender's program (new boot, same cid)
  loop <name> on|off                       sender runs notify.loop or not (off = program stopped)
  info|warn|crit <name> "title" ["detail"] [nohud]
  raise <name> <key> warn|crit "title" ["detail"]   |   clear <name> <key>
  raw <lua table>                          transmit any value to the hub (junk tests)
  chat "<!alerts ...|!ack ...>"            a trusted player's chat command; replies go to the reply log
  fault none|before | failreads on|off | failmoves on|off | crash   (save guard tests)
  snapfile <name> | expectsame <name> | expectchanged <name>   remember a file / compare with it
  expectreply "<text>" | expectnoreply "<text>" | replies   chat answers since the last chat command
  expectreplyend "<text>" <max length>     the last (non-toast) answer ends with text
  tap "<text>" [n]                         touch the n-th place where text is on the monitor
  touch <x> <y> | resize <w> <h> | monitor <w> <h> [side] | modem [side]
  detach monitor|modem                     unplug (queues peripheral_detach)
  cfg "<basehub.cfg text>" | put <file> <text> | tz <hours> | failwrites on|off | corrupt <file> | file <name>
  pause <s> (clock jumps, nothing fires) | droptimer | flood <n> | monerror on|off | queue
  screen | colors | term | hud | log       print monitor / with colours / terminal / last HUD message / terminal log
  expect "<text>" | expectnot "<text>" | expectrow <y> "<text>" | expectfg "<text>" <colour>
  expectbg <y> <colour> | expectterm "<text>" | expecthud <lines> [more] [first text]
  expectstate running|stopped|crashed | expectfile <name> | expectnofile <name> | expectnoerrors
  (hud / expecthud read the goggle lines; expecthud "first text" is without the "#id ")
  expecthudrecent <s> | expectlogcount "<text>" <n>
  help | quit]]

local cmds = {}
function cmds.help() out(HELP) end
function cmds.start() startHub(); settle() end
function cmds.stop() queueEvent("terminate"); settle() end
function cmds.restart() cmds.stop(); cmds.start() end
function cmds.wait(a) runUntil(SIM.now + math.floor(tonumber(a[1]) * 1000 + 0.5)) end
function cmds.sender(a)
    local loop = false
    local rest = {}
    for i = 2, #a do if a[i] == "loop" then loop = true else rest[#rest + 1] = a[i] end end
    newSender(a[1], tonumber(rest[1]) or (#senderList + 1), rest[2] and hubCfgText(rest[2], hubChannel()), loop)
    settle()
end
local function S(name)
    local s = senders[name]
    if not s then error("no sender " .. tostring(name), 0) end
    return s
end
function cmds.reboot(a)
    local old = S(a[1])
    SIM.now = SIM.now + 1
    newSender(old.name, old.cid, old.cfg, old.loop)
    settle()
end
function cmds.loop(a) S(a[1]).loop = a[2] == "on"; S(a[1]).nextTick = SIM.now; settle() end
for _, sev in ipairs({ "info", "warn", "crit" }) do
    cmds[sev] = function(a)
        S(a[1]).notify[sev](a[2], a[3], (a[3] == "nohud" or a[4] == "nohud") and { hud = false } or nil)
        settle()
    end
end
function cmds.raise(a) S(a[1]).notify.raise(a[2], a[3], a[4], a[5]); settle() end
function cmds.clear(a) S(a[1]).notify.clear(a[2]); settle() end
function cmds.raw(_, line)
    local expr = line:match("^%s*raw%s+(.*)$")
    local f = assert(loadstring("return " .. expr, "raw"))
    setfenv(f, { SIM = SIM, math = math, string = string })
    queueEvent("modem_message", modemName or "back", hubChannel(), hubChannel(), f(), 5)
    settle()
end
function cmds.tap(a)
    if not monitor then error("no monitor", 0) end
    local n, seen = tonumber(a[2]) or 1, 0
    for y = 1, monitor.h do
        local row, from = monitor.row(y), 1
        while true do
            local x = row:find(a[1], from, true)
            if not x then break end
            seen = seen + 1
            if seen == n then
                queueEvent("monitor_touch", monName, x + math.floor(#a[1] / 2), y)
                settle()
                return
            end
            from = x + 1
        end
    end
    error('text not on the monitor: "' .. a[1] .. '"', 0)
end
function cmds.touch(a) queueEvent("monitor_touch", monName, tonumber(a[1]), tonumber(a[2])); settle() end
function cmds.resize(a)
    monitor.resize(tonumber(a[1]), tonumber(a[2]))
    queueEvent("monitor_resize", monName)
    settle()
end
function cmds.monitor(a)
    attachMonitor(tonumber(a[1]), tonumber(a[2]), a[3])
    queueEvent("peripheral", monName)
    settle()
end
function cmds.modem(a) attachModem(a[1]); queueEvent("peripheral", modemName); settle() end
function cmds.detach(a)
    local name = a[1] == "monitor" and monName or modemName
    if name then
        devices[name] = nil
        if a[1] == "monitor" then monitor, monName = nil, nil else modemName, openCh = nil, {} end
        queueEvent("peripheral_detach", name)
    end
    settle()
end
function cmds.cfg(a) hubFsData.files["basehub.cfg"] = a[1] end
function cmds.chat(a)
    replies = {}
    queueEvent("chat", "Steve", a[1], "uuid", false)
    settle()
end
function cmds.replies() for _, r in ipairs(replies) do out("  [" .. r.kind .. "] " .. r.text) end end
local function replied(text)
    for _, r in ipairs(replies) do if r.text:find(text, 1, true) then return true end end
    return false
end
function cmds.expectreply(a)
    local all = {}
    for _, r in ipairs(replies) do all[#all + 1] = r.text end
    check('reply "' .. a[1] .. '"', replied(a[1]), table.concat(all, " / "))
end
-- the last chat reply: at most <n> characters and ending with <text>
function cmds.expectreplyend(a)
    local last = replies[#replies]
    for i = #replies, 1, -1 do if replies[i].kind ~= "toast" then last = replies[i]; break end end
    local text = last and last.text or ""
    check('last reply ends with "' .. a[1] .. '", at most ' .. a[2] .. " characters",
        text:sub(-#a[1]) == a[1] and #text <= tonumber(a[2]), #text .. ": " .. text)
end
function cmds.expectnoreply(a) check('no reply "' .. a[1] .. '"', not replied(a[1])) end
function cmds.fault(a) fault = a[1] end
function cmds.failreads(a) hubFsData.failReads = a[1] == "on" end
function cmds.failmoves(a) hubFsData.failMoves = a[1] == "on" end
function cmds.crash() queueEvent("hubsim_crash"); settle() end
local snaps = {}
function cmds.snapfile(a) snaps[a[1]] = hubFsData.files[a[1]] end
function cmds.expectchanged(a)
    check("file " .. a[1] .. " changed", hubFsData.files[a[1]] ~= nil and hubFsData.files[a[1]] ~= snaps[a[1]])
end
function cmds.expectsame(a)
    check("file " .. a[1] .. " byte-identical", snaps[a[1]] ~= nil and hubFsData.files[a[1]] == snaps[a[1]],
        tostring(hubFsData.files[a[1]] and #hubFsData.files[a[1]]))
end
function cmds.put(_, line) -- put <file> <text to end of line, [[ ]] allowed>
    local name, text = line:match("^%s*put%s+(%S+)%s(.*)$")
    hubFsData.files[name] = text
end
-- droptimer: the hub's next timer fires while its queue is full, so CC drops it
-- (the clock moves to the moment it fires; nothing else is delivered).
function cmds.droptimer()
    local bi
    for i, q in ipairs(queue) do
        if q.ev[1] == "timer" and (not bi or q.at < queue[bi].at) then bi = i end
    end
    if bi then
        if queue[bi].at > SIM.now then SIM.now = queue[bi].at end
        table.remove(queue, bi)
    end
end
function cmds.pause(a) SIM.now = SIM.now + math.floor(tonumber(a[1]) * 1000 + 0.5) end -- clock runs, nothing fires
function cmds.monerror(a) monError = a[1] == "on" end
function cmds.queue() out("queued events: " .. #queue .. ", dropped (256 limit): " .. droppedEvents) end
function cmds.flood(a) -- flood <n>: n junk modem messages queued at once
    for _ = 1, tonumber(a[1]) do queueEvent("modem_message", modemName or "back", hubChannel(), hubChannel(), "junk", 5) end
    settle()
end
function cmds.tz(a) tz = math.floor(tonumber(a[1]) * 3600000) end
function cmds.failwrites(a) hubFsData.failWrites = a[1] == "on" end
function cmds.corrupt(a) hubFsData.files[a[1]] = "{{{ not a table" end
function cmds.file(a) out(hubFsData.files[a[1]] or "(no file " .. a[1] .. ")") end
function cmds.screen() screen(false) end
function cmds.colors() screen(true) end
function cmds.term()
    out("+--- terminal ---")
    for y = 1, termMon.h do out("|" .. termMon.row(y)) end
end
function cmds.log() for _, l in ipairs(termLog) do out("  " .. l) end end
-- the goggle lines (what NavHUD's alerts panel shows), or nil while the hub is off
local function view()
    local a = app()
    local ok, v = pcall(function() return a and a.view() end)
    return ok and v or nil
end
function cmds.hud()
    local v = view()
    if not v then out("(hub not running)") return end
    out("Goggle lines:")
    for _, l in ipairs(v.lines) do out("  [" .. l.sev .. "] " .. l.text) end
    if v.more > 0 then out("  +" .. v.more .. " more") end
end
-- expectations
local function onScreen(text) return monitor and monitor.find(text) ~= nil end
function cmds.expect(a) check('screen shows "' .. a[1] .. '"', onScreen(a[1])) end
function cmds.expectnot(a) check('screen does not show "' .. a[1] .. '"', not onScreen(a[1])) end
function cmds.expectrow(a)
    local row = monitor and monitor.row(tonumber(a[1])) or ""
    check("row " .. a[1] .. ' has "' .. a[2] .. '"', row:find(a[2], 1, true) ~= nil, row)
end
function cmds.expectfg(a)
    local x, y = monitor.find(a[1])
    local got = x and monitor.fg[y][x]
    check('"' .. a[1] .. '" is ' .. a[2], got == NAMES[a[2]], got and CODE[got])
end
function cmds.expectbg(a)
    local got = monitor.bg[tonumber(a[1])][2]
    check("row " .. a[1] .. " background " .. a[2], got == NAMES[a[2]], CODE[got])
end
function cmds.expectterm(a)
    local rows = {} -- rows joined, so a word-wrapped line still matches
    for y = 1, termMon.h do rows[y] = termMon.row(y):match("^(.-)%s*$") end
    check('terminal shows "' .. a[1] .. '"', table.concat(rows, " "):find(a[1], 1, true) ~= nil)
end
function cmds.expecthud(a)
    local v = view()
    local n, more = tonumber(a[1]), tonumber(a[2] or "0")
    local ok = v and #v.lines == n and v.more == more
    for _, l in ipairs(v and v.lines or {}) do
        if l.text:sub(1, #("#" .. tostring(l.id) .. " ")) ~= "#" .. tostring(l.id) .. " " or #l.text > 40 then ok = false end
    end
    local first = v and v.lines[1] and v.lines[1].text:gsub("^#%d+ ", "")
    if ok and a[3] then ok = first == a[3] end
    check("goggle lines: " .. n .. " lines, +" .. more .. (a[3] and (', first "' .. a[3] .. '"') or ""), ok,
        v and (#v.lines .. " lines, more " .. v.more .. ", first " .. tostring(first)))
end
-- the hub ticked in the last <s> seconds (it recovers after a lost timer)
function cmds.expecthudrecent(a)
    local t = tickAt()
    check("the hub ticked in the last " .. a[1] .. " s", t and SIM.now - t <= tonumber(a[1]) * 1000,
        t and ((SIM.now - t) / 1000 .. " s ago"))
end
function cmds.expectlogcount(a) -- counts lines on the terminal screen now
    local n = 0
    for y = 1, termMon.h do if termMon.row(y):find(a[1], 1, true) then n = n + 1 end end
    check(a[2] .. ' terminal line(s) with "' .. a[1] .. '"', n == tonumber(a[2]), n)
end
function cmds.expectstate(a) check("hub is " .. a[1], hubState == a[1], hubState .. " " .. tostring(hubErr)) end
function cmds.expectfile(a) check("file " .. a[1] .. " exists", hubFsData.files[a[1]] ~= nil) end
function cmds.expectnofile(a) check("no file " .. a[1], hubFsData.files[a[1]] == nil) end
function cmds.expectnoerrors()
    local bad
    for _, l in ipairs(termLog) do if l:find("Error:", 1, true) then bad = l end end
    check("no errors on the hub terminal", bad == nil and hubState ~= "crashed", bad or hubErr)
end

local function runLine(line)
    line = line:gsub("^\239\187\191", ""):gsub("\r$", "") -- UTF-8 BOM (PowerShell pipes add one), CRLF
    if line:match("^%s*$") or line:match("^%s*#") then return true end
    local a = tokens(line)
    local name = table.remove(a, 1)
    if name == "quit" or name == "exit" then return false end
    local fn = cmds[name]
    if not fn then out("unknown command: " .. name .. " (type help)") return true end
    local ok, err = pcall(fn, a, line)
    if not ok then out("HARNESS ERROR: " .. tostring(err)) end
    return true
end

dofile(DIR .. "/strict.lua")

local script = realOs.getenv("HUBSIM_SCRIPT")
if script and script ~= "" then
    for line in io.lines(script) do
        if realOs.getenv("HUBSIM_ECHO") then out("> " .. line) end
        if not runLine(line) then break end
    end
else
    out("Status hub harness. Monitor 79x38 on top, modem on back, basehub.cfg key \"test\". Type help; start to run the hub.")
    while true do
        io.write("> "); io.stdout:flush()
        local line = io.read("*l")
        if not line or not runLine(line) then break end
    end
end
SIM.done()
