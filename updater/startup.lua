-- version: 2
-- startup.lua: the updater. At every boot it brings this computer's program
-- up to date from GitHub, then runs it (restarting it 5 s after a crash).
-- Install on a computer (one line):
--   wget https://raw.githubusercontent.com/Cosmo517/computer-craft/release/updater/startup.lua startup.lua
-- update.cfg holds the program and branch: delete it to choose again. To
-- choose on another branch: delete update.cfg, then run "startup main".
-- Programs that send base alerts offer to create basehub.cfg; to set it up
-- again: "startup basehub".
-- One backup of every replaced file is kept in .update/old/, and the files
-- that were here before the updater in .update/orig/ (see README.md).

local REPO_URL = "https://raw.githubusercontent.com/Cosmo517/computer-craft/"
local SETTINGS = "update.cfg"
local SELF = "startup.lua"
local SELF_ALT = "startup"      -- the new updater waits here while it replaces SELF
local WORK = ".update"
local NEW = WORK .. "/new"      -- checked downloads, before they replace anything
local OLD = WORK .. "/old"      -- one backup of each replaced file
local ORIG = WORK .. "/orig"    -- files that were here before the updater, kept for good
local JOURNAL = WORK .. "/journal"
local BRANCH_FILE = WORK .. "/branch" -- the branch the installed files came from
local INSTALLED = WORK .. "/installed" -- names of the files the updater put here
local HTTP_TIMEOUT = 20         -- seconds per download
local RETRY_SECONDS = 30        -- while the program is not installed yet
local RESTART_SECONDS = 5       -- after the program stops with an error
local FAIL_PAUSE = 5            -- seconds to read why an update failed
local NOTICE_PAUSE = 20         -- seconds to read a notice (new config, kept originals)
local BASEHUB = "basehub.cfg"   -- base alert settings (read by notify.lua); never downloaded
local NOBASEHUB = WORK .. "/nobasehub" -- "N: never ask here" at the setup gate
local BASEHUB_TMP = WORK .. "/basehub.tmp"
local GATE_SECONDS = 20         -- the setup gate runs the program after this
local DEFAULT_CHANNEL = 4210    -- as notify.lua

local args = { ... }

------------------------------------------------------------------
-- Files (binary mode: downloads are stored byte for byte)
------------------------------------------------------------------

local function readFile(path)
    if not fs.exists(path) or fs.isDir(path) then return nil end
    local h = fs.open(path, "rb")
    if not h then return nil end
    local data = h.readAll()
    h.close()
    return data or ""
end

-- Writes, then reads back: false if the disk is full or the write failed.
local function writeFile(path, data)
    local ok = pcall(function()
        local h = assert(fs.open(path, "wb"))
        h.write(data)
        h.close()
    end)
    return ok and readFile(path) == data
end

-- The "-- version: N" header on the first line, or nil.
local function header(text)
    local first = text and text:match("^[^\n]*")
    local v = first and first:match("^%-%-%s*version:%s*(%d+)%s*\r?$")
    return v and tonumber(v)
end

local function validBranch(s)
    return type(s) == "string" and s:match("^[%w_%-%./]+$") ~= nil and not s:find("..", 1, true)
end

-- Waits for a key press or `seconds`, so a message can be read (an
-- unattended computer just goes on).
local function pause(seconds)
    print("Press a key, or wait " .. seconds .. " s.")
    local timer = os.startTimer(seconds)
    while true do
        local ev, a = os.pullEvent()
        if ev == "key" or (ev == "timer" and a == timer) then
            os.cancelTimer(timer)
            return
        end
    end
end

------------------------------------------------------------------
-- Downloads
------------------------------------------------------------------

-- The body of url, or nil and why. Never waits longer than HTTP_TIMEOUT.
-- (A connection closed before the end is reported by CC as a failure.)
local function fetch(url)
    if not http then return nil, "HTTP is disabled in the mod config" end
    local ok, err = http.request({ url = url, binary = true })
    if ok == false then return nil, tostring(err) end
    local timer = os.startTimer(HTTP_TIMEOUT)
    while true do
        local ev, a, b, c = os.pullEvent()
        if ev == "http_success" and a == url then
            os.cancelTimer(timer)
            local body = b.readAll()
            b.close()
            return body or ""
        elseif ev == "http_failure" and a == url then
            os.cancelTimer(timer)
            if c then c.close() end
            return nil, tostring(b or "download failed")
        elseif ev == "timer" and a == timer then
            return nil, "no answer in " .. HTTP_TIMEOUT .. " s"
        end
    end
end

local function validName(s)
    return type(s) == "string" and s:match("^[%w_%-][%w_%-%.]*$") ~= nil
end

local function validPath(s)
    return type(s) == "string" and s:match("^[%w_%-%./]+$") ~= nil and not s:find("..", 1, true)
end

local function validSize(e)
    return e.size == nil or (type(e.size) == "number" and e.size >= 0)
end

local function versioned(e)
    return type(e) == "table" and validPath(e.path) and type(e.version) == "number"
        and e.version >= 0 and e.version % 1 == 0 and validSize(e)
end

-- nil if the manifest is usable, else what is wrong with it.
local function checkManifest(m)
    if type(m) ~= "table" or type(m.files) ~= "table" or type(m.programs) ~= "table" then
        return "a section is missing"
    end
    if not versioned(m.updater) then return "bad updater entry" end
    m.configs = m.configs or {}
    if type(m.configs) ~= "table" then return "bad configs" end
    for name, e in pairs(m.files) do
        -- program files are .lua: a data or config file can never be overwritten
        if not (validName(name) and name:match("%.lua$") and name ~= SELF and versioned(e)) then
            return "bad file entry " .. tostring(name)
        end
    end
    for name, e in pairs(m.configs) do
        if not (validName(name) and name ~= SELF and name ~= SELF_ALT and name ~= SETTINGS
                and not m.files[name] and type(e) == "table" and validPath(e.path) and validSize(e)
                and (e.fill == nil or type(e.fill) == "boolean")) then
            return "bad config entry " .. tostring(name)
        end
    end
    if next(m.programs) == nil then return "no programs" end
    for prog, p in pairs(m.programs) do
        if type(prog) ~= "string" or not prog:match("^[%w_]+$") or type(p) ~= "table"
                or type(p.files) ~= "table" or (p.configs ~= nil and type(p.configs) ~= "table")
                or (p.basehub ~= nil and type(p.basehub) ~= "boolean") then
            return "bad program " .. tostring(prog)
        end
        local hasEntry = false
        for _, f in ipairs(p.files) do
            if not m.files[f] then return prog .. ": unknown file " .. tostring(f) end
            if f == prog .. ".lua" then hasEntry = true end
        end
        if not hasEntry then return prog .. ": " .. prog .. ".lua not listed" end
        for _, c in ipairs(p.configs or {}) do
            if not m.configs[c] then return prog .. ": unknown config " .. tostring(c) end
        end
    end
end

local function getManifest(branch)
    local text, err = fetch(REPO_URL .. branch .. "/manifest.lua")
    if not text then return nil, "manifest: " .. err end
    local fn = load(text, "=manifest", "t", {})
    local ok, m = false, nil
    if fn then ok, m = pcall(fn) end
    local bad = not ok and "it is not valid Lua" or checkManifest(m)
    if bad then return nil, "bad manifest: " .. bad end
    return m
end

------------------------------------------------------------------
-- Replacing files
--
-- 1. Every download is written to .update/new/ and read back.
-- 2. .update/journal lists them (written to journal.tmp, then renamed):
--    from here on the update is rolled forward, even after a reboot.
-- 3. finish(): each old file is moved to .update/old/ (replacing the backup
--    before it) and the new one moved into place. Only renames and deletes,
--    so a full disk cannot stop it. finish() may run again from any point.
--    A file that was here before the updater ("orig") goes to .update/orig/
--    instead, once, and is never deleted.
-- The updater itself first moves its new copy to "startup" (which CC runs
-- in preference to startup.lua), so there is always a working one to boot.
------------------------------------------------------------------

local function keepBackup(name)
    fs.delete(OLD .. "/" .. name)
    fs.move(name, OLD .. "/" .. name)
end

local function readInstalled()
    local set = {}
    -- a whole list ends with "." (a half-written one does not)
    local function whole(text) return text and text:sub(-3) == "\n.\n" and text or nil end
    local text = whole(readFile(INSTALLED)) or whole(readFile(INSTALLED .. ".tmp")) or ""
    for name in text:gmatch("[^\n]+") do if name ~= "." then set[name] = true end end
    return set
end

-- Saves the list whole: written to .tmp and read back first, so a reboot
-- part-way leaves either the old list or the new one (read from .tmp).
local function saveInstalled(set)
    local names = {}
    for name in pairs(set) do names[#names + 1] = name end
    table.sort(names)
    if writeFile(INSTALLED .. ".tmp", "\n" .. table.concat(names, "\n") .. "\n.\n") then
        fs.delete(INSTALLED)
        fs.move(INSTALLED .. ".tmp", INSTALLED)
    end
end

-- Applies the journal. Returns what to tell the user: { kept = bool, notes = { config names } }.
local function finish()
    local text = readFile(JOURNAL)
    if not text then return { notes = {} } end
    fs.makeDir(OLD)
    fs.makeDir(ORIG)
    local told, installed, branch = { notes = {} }, readInstalled(), nil
    for line in text:gmatch("[^\n]+") do
        local kind, name = line:match("^(%a+) ([%w_%-%./]+)$")
        local new = NEW .. "/" .. tostring(name)
        if kind == "branch" then
            branch = name
        elseif kind == "note" then
            told.notes[#told.notes + 1] = name
        elseif kind == "cfg" then
            if fs.exists(new) and not fs.exists(name) then fs.move(new, name) end
        elseif kind == "self" then
            if fs.exists(new) and not fs.exists(SELF_ALT) then fs.move(new, SELF_ALT) end
            if not fs.exists(new) and fs.exists(SELF_ALT) then
                if fs.exists(SELF) then keepBackup(SELF) end
                fs.move(SELF_ALT, SELF)
            end
        elseif kind == "file" or kind == "orig" then
            installed[name] = true
            if kind == "orig" then told.kept = true end
            if fs.exists(new) then
                if fs.exists(name) then
                    if kind == "orig" and not fs.exists(ORIG .. "/" .. name) then
                        fs.move(name, ORIG .. "/" .. name)
                    else
                        keepBackup(name)
                    end
                end
                fs.move(new, name)
            end
        end
    end
    -- remembered before the journal goes, so a reboot here repeats this too
    saveInstalled(installed)
    if branch then writeFile(BRANCH_FILE, branch) end
    fs.delete(NEW)
    fs.delete(JOURNAL)
    return told
end

-- The notices after an update (also after one finished at the next boot).
local function tell(told)
    if told.kept then print("Old copies of replaced files: .update/orig/") end
    for _, name in ipairs(told.notes) do
        print("NEW " .. name .. ": shipped blank.")
        print("Fill it in for this computer: edit " .. name)
    end
    if told.kept or #told.notes > 0 then pause(NOTICE_PAUSE) end
end

-- At boot: complete an update a reboot interrupted, or drop a half-made one.
local function recover()
    if fs.exists(JOURNAL) then
        print("Finishing an interrupted update.")
        local ok, told = pcall(finish)
        if ok then tell(told) else print("Could not finish it: " .. tostring(told)) end
    else
        fs.delete(NEW)
        fs.delete(JOURNAL .. ".tmp")
    end
end

local function install(changes, branch, notes)
    local need = 0
    for _, c in ipairs(changes) do need = need + #c.body end
    local free = fs.getFreeSpace("/")
    if type(free) == "number" and free < need + 1024 then
        return false, "disk full: " .. math.ceil((need + 1024 - free) / 1024) .. " KB more needed"
    end
    fs.delete(NEW)
    local ok = pcall(fs.makeDir, NEW) and pcall(fs.makeDir, OLD) and pcall(fs.makeDir, ORIG)
    local lines = { "branch " .. branch }
    for _, c in ipairs(changes) do
        ok = ok and writeFile(NEW .. "/" .. c.name, c.body)
        lines[#lines + 1] = c.kind .. " " .. c.name
    end
    for _, name in ipairs(notes) do lines[#lines + 1] = "note " .. name end
    ok = ok and writeFile(JOURNAL .. ".tmp", table.concat(lines, "\n") .. "\n")
    ok = ok and pcall(fs.move, JOURNAL .. ".tmp", JOURNAL)
    if not ok then
        fs.delete(NEW)
        fs.delete(JOURNAL .. ".tmp")
        return false, "could not save the downloads (disk full?)"
    end
    return true, finish()
end

------------------------------------------------------------------
-- Update check
------------------------------------------------------------------

local STALE_HINT = "(GitHub can serve old files for ~5 min.)"

-- nil if a download may be installed, else why not (and a hint).
local function verify(w, body, release)
    local fn = load(body, "=" .. w.name, "t", {})
    if not fn then return "not valid Lua (cut short?)" end
    if w.kind == "cfg" then
        -- a config is a Lua table: anything else is a broken download
        local ok, t = pcall(fn)
        if not ok or type(t) ~= "table" then return "does not return settings (cut short?)" end
    elseif release then
        local v = header(body)
        if v ~= w.entry.version then
            return "got version " .. tostring(v or "none") .. ", want " .. w.entry.version, STALE_HINT
        end
    end
    if release and w.entry.size and #body ~= w.entry.size then
        return "got " .. #body .. " bytes, want " .. w.entry.size
    end
end

local function describe(c)
    local v = c.kind ~= "cfg" and header(c.body)
    local was = c.old and header(c.old)
    local text = (c.old and "  updated " or "  new     ") .. c.name
    if v then text = text .. (was and was ~= v and (" v" .. was .. " -> v") or " v") .. v end
    return text
end

-- true, a message, nil and the manifest's program entry, or false, why and a
-- hint (then nothing was changed).
local function update(s, m)
    local release = s.branch == "release"
    if fs.exists(JOURNAL) then return false, "an earlier update is unfinished" end
    local from = readFile(BRANCH_FILE)
    from = from and from:match("^%s*(.-)%s*$")
    -- Not yet checked against this branch (first run, or the branch changed):
    -- compare every file, not just the versions. Other branches: always.
    local full = not release or from ~= s.branch
    local installed = readInstalled() -- a file not in it was here before the updater
    local wasInstalled = fs.exists(s.program .. ".lua")
    if not m then
        local err
        m, err = getManifest(s.branch)
        if not m then return false, err end
    end
    local prog = m.programs[s.program]
    if not prog then return false, s.program .. " is not in the manifest.", "Delete update.cfg to choose again." end
    if release and from and from ~= s.branch then print("Branch changed: checking every file.") end

    local wanted = { { name = SELF, entry = m.updater, kind = "self" } }
    for _, f in ipairs(prog.files) do wanted[#wanted + 1] = { name = f, entry = m.files[f], kind = "file" } end
    for _, c in ipairs(prog.configs or {}) do
        if not fs.exists(c) then wanted[#wanted + 1] = { name = c, entry = m.configs[c], kind = "cfg" } end
    end

    local changes, adopted = {}, {}
    for _, w in ipairs(wanted) do
        local have = readFile(w.name)
        if fs.isDir(w.name) then return false, w.name .. " is a folder" end
        -- release: only what differs from the manifest; otherwise every file.
        -- A file the updater did not put here is always compared.
        local foreign = w.kind == "file" and have ~= nil and not installed[w.name]
        if w.kind == "cfg" or full or foreign or header(have) ~= w.entry.version then
            local body, err = fetch(REPO_URL .. s.branch .. "/" .. w.entry.path)
            if not body then return false, w.name .. ": " .. err end
            local problem, hint = verify(w, body, release)
            if problem then return false, w.name .. ": " .. problem, hint end
            if body ~= have then
                w.body, w.old = body, have
                if foreign then w.kind = "orig" end
                changes[#changes + 1] = w
            elseif foreign then
                adopted[#adopted + 1] = w.name -- identical: counts as the updater's from now on
            end
        end
    end
    local function remember()
        pcall(fs.makeDir, WORK)
        if from ~= s.branch then writeFile(BRANCH_FILE, s.branch) end
        if #adopted > 0 then
            local set = readInstalled()
            for _, name in ipairs(adopted) do set[name] = true end
            saveInstalled(set)
        end
    end

    for i = #changes, 1, -1 do
        if changes[i].kind == "self" and fs.exists(SELF_ALT) then
            print("Not updating startup.lua while a " .. (fs.isDir(SELF_ALT) and "folder" or "file"))
            print("named 'startup' exists (rename it to update).")
            table.remove(changes, i)
        end
    end
    if #changes == 0 then
        remember()
        return true, "Up to date.", nil, prog
    end
    local notes = {}
    for _, c in ipairs(changes) do
        -- only a config that must be filled in (fill = true) needs a notice
        if c.kind == "cfg" and wasInstalled and c.entry.fill then notes[#notes + 1] = c.name end
    end
    local ok, told = install(changes, s.branch, notes)
    if not ok then return false, told end
    remember()
    local selfUpdated = false
    for _, c in ipairs(changes) do
        print(describe(c))
        if c.kind == "self" then selfUpdated = true end
    end
    if selfUpdated then print("The new updater runs from the next boot.") end
    tell(told)
    return true, "Updated.", nil, prog
end

------------------------------------------------------------------
-- Settings and first start
------------------------------------------------------------------

local function loadSettings()
    local text = readFile(SETTINGS)
    if not text then return nil end
    local s = textutils.unserialise(text)
    if type(s) == "table" and type(s.program) == "string" and s.program:match("^[%w_]+$")
            and (s.branch == nil or validBranch(s.branch)) then
        return { program = s.program, branch = s.branch or "release" }
    end
    print(SETTINGS .. " is broken; choose again.")
end

local function choose(branch)
    print("Choose this computer's program.")
    local m, err
    while true do
        m, err = getManifest(branch)
        if m then break end
        print("Cannot get the list: " .. err)
        print("Retrying in " .. RETRY_SECONDS .. " s (Ctrl+T to cancel).")
        sleep(RETRY_SECONDS)
    end
    local names = {}
    for name in pairs(m.programs) do names[#names + 1] = name end
    table.sort(names)
    for i, name in ipairs(names) do print(i .. ". " .. name) end
    local pick
    while true do
        write("Program number (1-" .. #names .. "): ")
        local answer = (read() or ""):match("^%s*(.-)%s*$"):lower()
        pick = names[tonumber(answer) or 0]
        for _, name in ipairs(names) do
            if name:lower() == answer then pick = name end
        end
        if pick then break end
        print("Type a number from 1 to " .. #names .. ", or a name.")
    end
    local s = { program = pick, branch = branch }
    if not writeFile(SETTINGS, textutils.serialise(s)) then
        print("Could not save " .. SETTINGS .. " (disk full?).")
    end
    return s, m
end

------------------------------------------------------------------
-- basehub.cfg: the channel and key notify.lua sends base alerts with.
-- Offered after a successful update of a program flagged basehub = true
-- in the manifest, when there is no basehub.cfg. Never overwritten, except
-- by "startup basehub" (redo). Every line fits a turtle (39 columns).
------------------------------------------------------------------

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end

-- The values in basehub.cfg, or the defaults for any that are missing or bad.
local function basehubValues()
    local cur = { channel = DEFAULT_CHANNEL, key = "" }
    local t = textutils.unserialise(readFile(BASEHUB) or "")
    if type(t) == "table" then
        local c = t.channel
        if type(c) == "number" and c == math.floor(c) and c >= 0 and c <= 65534 then cur.channel = c end
        if type(t.key) == "string" then cur.key = t.key end
    end
    return cur
end

local function showValues(v)
    local text = "channel " .. v.channel .. ", key \"" .. v.key .. "\""
    if #text <= 39 then print(text) else print("channel " .. v.channel .. ",") print("key \"" .. v.key .. "\"") end
end

-- Asks for channel and key until they are confirmed. redo: Enter keeps the
-- current key and a lone "-" empties it; otherwise Enter means no key.
local function basehubAsk(cur, redo)
    print("Alerts need an ender modem on a side.")
    print("Use the SAME channel and key on every")
    print("computer.")
    while true do
        local v = {}
        while not v.channel do
            write("Channel [" .. cur.channel .. "]: ")
            local a = trim(read())
            local n = tonumber(a)
            if a == "" then v.channel = cur.channel
            elseif a:match("^%d+$") and n and n <= 65534 then v.channel = n
            else print("Type a whole number from 0 to 65534.") end
        end
        while not v.key do
            write(redo and "Key (Enter keeps it, - for none): " or "Key (any word, Enter for none): ")
            local a = trim(read())
            if redo and a == "" then v.key = cur.key -- kept as it is, even a hand-written long one
            else
                if redo and a == "-" then a = "" end
                if #a <= 32 and not a:find("[^\32-\126]") then v.key = a
                else print("At most 32 letters, digits or signs.") end
            end
        end
        if v.key == "" then
            print("No key: anyone on this channel can")
            print("send alerts.")
        end
        showValues(v)
        write("Save? (Y/n): ")
        if not trim(read()):lower():match("^n") then return v end
    end
end

-- Writes v to a temporary file, reads it back, then moves it into place:
-- a power cut never leaves half a basehub.cfg. Without redo, an existing
-- basehub.cfg is never replaced; with redo it is first copied to .old.
local function basehubSave(v, redo)
    fs.delete(BASEHUB_TMP)
    if not writeFile(BASEHUB_TMP, textutils.serialise({ channel = v.channel, key = v.key })) then
        fs.delete(BASEHUB_TMP)
        print("Could not save " .. BASEHUB .. " (disk full?).")
        return false
    end
    if fs.exists(BASEHUB) then
        if not redo then fs.delete(BASEHUB_TMP) return false end
        fs.delete(BASEHUB .. ".old")
        fs.copy(BASEHUB, BASEHUB .. ".old")
        fs.delete(BASEHUB)
    end
    fs.move(BASEHUB_TMP, BASEHUB)
    print("Saved " .. BASEHUB .. ".")
    return true
end

-- The gate: Enter sets up, N never asks here again, 20 s runs the program.
local function basehubGate()
    -- Discard input queued before the gate (pause() ends on a key and
    -- leaves its char: an "n" that dismissed a notice must not count).
    local drain = os.startTimer(0)
    repeat local ev, a = os.pullEvent() until ev == "timer" and a == drain
    print("Base alerts are not set up")
    print("(no " .. BASEHUB .. ").")
    print("Enter: set up now    N: never ask here")
    print("Skipping in " .. GATE_SECONDS .. " s.")
    local timer = os.startTimer(GATE_SECONDS)
    while true do
        local ev, a = os.pullEvent()
        if ev == "timer" and a == timer then return end
        if ev == "key" and (a == keys.enter or a == keys.numPadEnter) then break end
        if ev == "char" and (a == "n" or a == "N") then
            os.cancelTimer(timer)
            pcall(fs.makeDir, WORK)
            if writeFile(NOBASEHUB, "") then print("Not asking again here.") end
            print("To set up later: startup basehub")
            return
        end
    end
    os.cancelTimer(timer)
    basehubSave(basehubAsk({ channel = DEFAULT_CHANNEL, key = "" }, false), false)
end

-- After a successful update: the gate, or a warning for a broken file.
local function basehubBoot(prog)
    if prog.basehub ~= true then return end
    if fs.exists(BASEHUB) then
        if not fs.isDir(BASEHUB) and type(textutils.unserialise(readFile(BASEHUB) or "")) ~= "table" then
            print(BASEHUB .. " is broken: edit it, or")
            print("run: startup basehub")
            pause(FAIL_PAUSE)
        end
        return
    end
    if not fs.exists(NOBASEHUB) then basehubGate() end
end

-- "startup basehub": set up again. No network; does not run the program.
local function basehubRedo()
    fs.delete(NOBASEHUB)
    if fs.isDir(BASEHUB) then print(BASEHUB .. " is a folder: remove it first.") return end
    if fs.exists(BASEHUB) then
        print("Now: (Enter keeps a value)")
        showValues(basehubValues())
    else
        print("No " .. BASEHUB .. " yet.")
    end
    -- "Enter keeps it" only when there is a file to keep values from
    local v = basehubAsk(basehubValues(), fs.exists(BASEHUB))
    local t = textutils.unserialise(readFile(BASEHUB) or "")
    local same = type(t) == "table" and t.channel == v.channel and t.key == v.key
    if same then for k in pairs(t) do if k ~= "channel" and k ~= "key" then same = false end end end
    if same then
        print("No change: " .. BASEHUB .. " kept as it is.") -- byte for byte (it may be hand-written)
        return
    end
    if basehubSave(v, true) then print("Reboot to use it.") end
end

-- A problem in the setup never stops the program from starting (Ctrl+T still stops it).
local function protect(fn, arg)
    local ok, err = pcall(fn, arg)
    if not ok then
        if tostring(err):find("Terminated", 1, true) then error(err, 0) end
        print("Alert setup failed: " .. tostring(err))
    end
end

------------------------------------------------------------------
-- Boot
------------------------------------------------------------------

if args[1] == "basehub" then -- never a branch name
    protect(basehubRedo)
    return
end

recover()
local running = shell.getRunningProgram and shell.getRunningProgram() or SELF
if fs.exists(SELF_ALT) and not fs.isDir(SELF_ALT) and fs.getName(running) ~= SELF_ALT then
    print("CC runs the file 'startup' first, so this")
    print("updater only runs by hand. Delete 'startup'.")
end
local settings, manifest = loadSettings(), nil
if settings and args[1] and args[1] ~= settings.branch then
    print(SETTINGS .. " says branch " .. settings.branch .. ": to use")
    print(args[1] .. ", delete update.cfg first.")
    pause(FAIL_PAUSE)
end
if not settings then
    local branch = args[1] or "release"
    if not validBranch(branch) then
        print("Bad branch name: " .. tostring(branch))
        return
    end
    settings, manifest = choose(branch)
end

print("Updater: " .. settings.program .. " (" .. settings.branch .. ")")
local updated = nil -- this boot's program entry, once the update succeeded
while true do
    local ok, msg, hint, prog = update(settings, manifest)
    manifest = nil
    if ok then
        print(msg)
        updated = prog
        break
    end
    print("Update failed, nothing changed:")
    print(msg)
    if hint then print(hint) end
    if fs.exists(settings.program .. ".lua") then
        print("Starting the installed copy.")
        pause(FAIL_PAUSE)
        break
    end
    print(settings.program .. " is not installed yet.")
    print("Retrying in " .. RETRY_SECONDS .. " s (Ctrl+T to cancel).")
    sleep(RETRY_SECONDS)
end
if updated then protect(basehubBoot, updated) end

while true do
    if shell.run(settings.program) then break end -- normal exit (Ctrl+T): don't restart
    print(settings.program .. " stopped with an error.")
    print("Restarting in " .. RESTART_SECONDS .. " s (Ctrl+T to cancel).")
    sleep(RESTART_SECONDS)
end
