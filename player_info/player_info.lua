-- version: 2
-- Player Info utility. Requires Advanced Peripherals (chat box + player detector).

-- Settings: player_info.cfg (optional; a missing file means these defaults).
-- A broken file stops the program with a message (a normal exit).
local CONFIG_FILE = "player_info.cfg"
local DEFAULTS = {
    chatBox = "",              -- peripheral name; "" = find it automatically
    playerDetector = "",       -- peripheral name; "" = find it automatically
    chatPrefix = "Player Info",
    chatBrackets = "[]",       -- exactly 2 characters; "" = the Advanced Peripherals default
    chatBracketColor = "",     -- "" = the Advanced Peripherals default
    chatRange = 0,             -- blocks; 0 = the Advanced Peripherals default
    chatUtf = false,
    trackInterval = 30,        -- seconds between position checks
}

-- The settings, or nil and the lines to show.
local function loadSettings()
    local cfg = {}
    for k, v in pairs(DEFAULTS) do cfg[k] = v end
    if not fs.exists(CONFIG_FILE) then return cfg end
    local function broken(why)
        return nil, { "player_info: " .. CONFIG_FILE .. " is broken:", "  " .. why,
            "Fix it (edit " .. CONFIG_FILE .. "), or delete it to",
            "use the defaults. Then run player_info again." }
    end
    local h = fs.open(CONFIG_FILE, "r")
    if not h then return broken("it cannot be read") end
    local text = h.readAll() or ""
    h.close()
    local fn, err = load(text, "=" .. CONFIG_FILE, "t", {})
    if not fn then return broken(tostring(err)) end
    local ok, t = pcall(fn)
    if not ok then return broken(tostring(t)) end
    if type(t) ~= "table" then return broken("it must return a table") end
    for k, v in pairs(t) do
        if DEFAULTS[k] == nil then return broken("unknown setting " .. tostring(k)) end
        if type(v) ~= type(DEFAULTS[k]) then return broken(k .. " must be a " .. type(DEFAULTS[k])) end
        cfg[k] = v
    end
    if cfg.chatRange < 0 then return broken("chatRange must be 0 or more") end
    if cfg.trackInterval <= 0 then return broken("trackInterval must be more than 0") end
    -- Advanced Peripherals refuses any other length (and then sends nothing).
    -- It counts Java chars: bytes, or with chatUtf the UTF-16 units of the
    -- decoded text (one per UTF-8 character, two for a 4-byte one, e.g. emoji).
    local brackets = cfg.chatBrackets
    local length = #brackets
    if cfg.chatUtf then
        length = #brackets:gsub("[\128-\191]", "") + #brackets:gsub("[^\240-\247]", "")
    end
    if brackets ~= "" and length ~= 2 then
        return broken('chatBrackets must be 2 characters, e.g. "[]"')
    end
    return cfg
end

-- Base alerts to the status hub (works without notify.lua or a modem).
-- Never sends marks, positions, whispers or command replies.
local okNotify, notify = pcall(require, "notify")
if not okNotify then
    notify = setmetatable({ loop = function() while true do sleep(3600) end end },
        { __index = function() return function() end end })
end
notify.setup("players")
local DEVICE_HOLD = 30 -- seconds without a device before "device missing"

local settings, settingsProblem = loadSettings()
if not settings then
    for _, line in ipairs(settingsProblem) do print(line) end
    notify.crit("Player Info stopped", settingsProblem[1] .. " " .. settingsProblem[2])
    return
end

-- Peripherals: on any side or over a wired network. Advanced Peripherals
-- names the types chat_box / player_detector (older versions: chatBox /
-- playerDetector).
local KINDS = {
    { key = "chatBox", label = "Chat Box", plural = "Chat Boxes", types = { chat_box = true, chatBox = true } },
    { key = "playerDetector", label = "Player Detector", plural = "Player Detectors", types = { player_detector = true, playerDetector = true } },
}

local function isKind(name, kind)
    for _, t in ipairs({ peripheral.getType(name) }) do
        if kind.types[t] then return true end
    end
    return false
end

-- The peripheral, or nil, "wait" or "stop", and the lines to show.
local function findPeripheral(kind)
    local want = settings[kind.key]
    if want ~= "" then
        if not peripheral.isPresent(want) then
            return nil, "wait", { "player_info: no peripheral named " .. want,
                "(" .. kind.key .. " in " .. CONFIG_FILE .. ")." }
        end
        if not isKind(want, kind) then
            return nil, "stop", { "player_info: " .. want .. " is not a " .. kind.label .. ".",
                "Fix " .. kind.key .. " (edit " .. CONFIG_FILE .. "), or",
                "set it to \"\" to find it automatically." }
        end
        return peripheral.wrap(want)
    end
    local found = {}
    for _, name in ipairs(peripheral.getNames()) do
        if isKind(name, kind) then found[#found + 1] = name end
    end
    if #found == 1 then return peripheral.wrap(found[1]) end
    if #found == 0 then
        return nil, "wait", { "player_info: no " .. kind.label .. " found.",
            "Attach one (on a side or by wired modem)." }
    end
    table.sort(found)
    return nil, "stop", { "player_info: " .. #found .. " " .. kind.plural .. " found:",
        "  " .. table.concat(found, ", "),
        "Pick one: set " .. kind.key .. " = \"<name>\" in",
        CONFIG_FILE .. " (edit " .. CONFIG_FILE .. ")." }
end

local chatbox, detector
local waitingSince = os.clock()
while true do
    local cb, cbHow, cbLines = findPeripheral(KINDS[1])
    local pd, pdHow, pdLines = findPeripheral(KINDS[2])
    local stop = (cbHow == "stop" and cbLines) or (pdHow == "stop" and pdLines)
    if stop then
        for _, line in ipairs(stop) do print(line) end
        notify.crit("Player Info stopped", table.concat(stop, " "))
        return
    end
    if cb and pd then
        chatbox, detector = cb, pd
        break
    end
    for _, line in ipairs(cbLines or pdLines) do print(line) end
    print("Waiting for it (Ctrl+T to stop).")
    local timer = os.startTimer(5) -- keeps notify's heartbeat going while waiting
    while true do -- until something is attached
        local ev, id = os.pullEventRaw()
        if ev == "terminate" then
            print("player_info stopped.")
            return
        end
        if ev == "peripheral" then break end
        if ev == "timer" and id == timer then
            if os.clock() - waitingSince >= DEVICE_HOLD then
                notify.raise("devices", "warn", "Device missing", table.concat(cbLines or pdLines, " "))
            end
            notify.tick()
            timer = os.startTimer(5)
        end
    end
end
notify.clear("devices")

-- Chat settings, as Advanced Peripherals takes them (nil = its default)
local chat_prefix = settings.chatPrefix
local chat_brackets = settings.chatBrackets ~= "" and settings.chatBrackets or nil
local chat_bracket_color = settings.chatBracketColor ~= "" and settings.chatBracketColor or nil
local chat_range = settings.chatRange > 0 and settings.chatRange or nil
local chat_utf_support = settings.chatUtf or nil
local track_interval = settings.trackInterval

-- File names
local player_data_file = "player_data.txt"
local marks_file = "marks.txt"

-- Commands (ordered so `help` is stable)
local help_commands = {
    { "help", "- Displays a list of all commands and their actions" },
    { "where", "[player] - Says the location of the players dimension and coordinates" },
    { "when", "[player] - Says the time the player was last online, or when the player joined" },
    { "afk", "[player] - Checks if the player is afk" },
    { "whois", "[player] - Summary: status, location, last online, playtime, aliases" },
    { "distance", "[player] [player/mark] - Distance between two players or a mark; second defaults to you" },
    { "playtime", "[player] - Total tracked time the player has spent online" },
    { "mark", "[name] - Saves your current position as a private named mark" },
    { "marks", "- Lists your saved marks (whispered)" },
    { "unmark", "[name] - Deletes one of your marks" },
    { "renamemark", "[old] [new] - Renames one of your marks" },
    { "movemark", "[name] - Moves one of your marks to your current position" },
    { "share", "[player] [mark] - Copies one of your marks to another player" },
    { "tell", "[player] [mark] - Whispers a mark's coordinates to a player without giving them the mark" },
    { "announce", "[mark] - Announces a mark's coordinates to everyone in chat" },
    { "top", "- Top 5 players by playtime" },
    { "afklist", "- Lists online players who are afk" },
    { "since", "[player] - How long the player has been afk" },
    { "stats", "- Totals: known players, online, marks, playtime" },
    { "list", "- Not implemented" },
    { "find", "[structure name] - Not implemented" },
    { "alias", "[add/remove] [player] [alias] - Adds or removes a nickname; 'alias list [player]' shows them" },
}

-- Saving / Loading data

local function save(filename, data)
    local handle, err = fs.open(filename, 'w')
    if handle then
        handle.write(textutils.serialise(data))
        handle.close()
    else
        error("Failed to save data: " .. tostring(err), 2)
    end
end

local function load(filename, default_value)
    local handle = fs.open(filename, 'r')
    if handle then
        local data = handle.readAll()
        handle.close()

        return textutils.unserialize(data)
    end

    return default_value
end

-- Load data before starting
local player_data = load(player_data_file, {})
local marks = load(marks_file, {}) -- player -> { mark name -> { x, y, z, dimension } }

-- Migrate the old shared format (mark name -> { x, y, z, dimension, owner })
-- to per-player marks. Entries from the old format are recognised by a numeric x.
do
    local migrated = {}
    for key, value in pairs(marks) do
        if type(value) == "table" and type(value.x) == "number" then
            local owner = value.owner or "unknown"
            migrated[owner] = migrated[owner] or {}
            migrated[owner][key] = { x = value.x, y = value.y, z = value.z, dimension = value.dimension }
        else
            migrated[key] = value
        end
    end
    marks = migrated
end

-- Helper player data functions

local function find_player(name)
    for username, data in pairs(player_data) do
        if username == name then
            return username
        end

        if data.aliases then
            for _, alias in ipairs(data.aliases) do
                if alias == name then
                    return username
                end
            end
        end
    end

    return nil
end

local function update_last_online(player)
    if player_data[player] == nil then
        player_data[player] = {}
        player_data[player].position = { x = 0, y = 0, z = 0}
    end
    player_data[player].last_online = tonumber(os.epoch("utc"))
end

local function calculate_last_epoch(player)
    if player_data[player] == nil or player_data[player].last_online == nil then return nil end
    local last_epoch = player_data[player].last_online

    local diff = math.floor(tonumber((os.epoch("utc")) - last_epoch) / 1000) -- seconds

    local days = math.floor(diff / 86400)
    diff = diff % 86400

    local hours = math.floor(diff / 3600)
    diff = diff % 3600


    local minutes = math.floor(diff / 60)

    if days > 0 then
        return string.format("%d day%s, %d hour%s ago",
        days, days == 1 and "" or "s",
        hours, hours == 1 and "" or "s")
    elseif hours > 0 then
        return string.format("%d hour%s, %d minute%s ago",
        hours, hours == 1 and "" or "s",
        minutes, minutes == 1 and "" or "s")
    else
        return string.format("%d minute%s ago",
        minutes, minutes == 1 and "" or "s")
    end
end

local function get_dimension(dimension)
    return string.match(dimension, ":(.*)") or dimension
end

local function format_duration(seconds)
    seconds = math.floor(seconds)
    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)

    if days > 0 then
        return string.format("%dd %dh %dm", days, hours, minutes)
    elseif hours > 0 then
        return string.format("%dh %dm", hours, minutes)
    end
    if minutes == 0 then return "<1m" end
    return string.format("%dm", minutes)
end

-- Total seconds online, including the current session if they're online.
local function get_playtime(player)
    local data = player_data[player]
    if not data then return 0 end
    local total = data.playtime or 0
    if data.session_start then
        total = total + (os.epoch("utc") - data.session_start) / 1000
    end
    return total
end

local function start_session(player)
    if player_data[player] == nil then
        player_data[player] = { position = { x = 0, y = 0, z = 0 } }
    end
    player_data[player].session_start = os.epoch("utc")
end

local function end_session(player)
    local data = player_data[player]
    if data and data.session_start then
        data.playtime = (data.playtime or 0) + (os.epoch("utc") - data.session_start) / 1000
        data.session_start = nil
    end
    if data then
        data.is_afk = false
        data.afk_since = nil
    end
end

local function format_pos(pos)
    return string.format("(%d, %d, %d)", math.floor(pos.x), math.floor(pos.y), math.floor(pos.z))
end


local function is_player_online(name)
    local online_players = detector.getOnlinePlayers()
    for i, player in ipairs(online_players) do
        if name == player then
            return true
        end
    end

    return false
end

-- Helper Chatbox functions

local function sendMessage(message)
    chatbox.sendMessage(message, chat_prefix,
    chat_brackets, chat_bracket_color,
    chat_range, chat_utf_support)
end

local function sendMessageToPlayer(message, player)
    chatbox.sendMessageToPlayer(message, player, chat_prefix,
    chat_brackets, chat_bracket_color,
    chat_range, chat_utf_support)
end

-- Player Detector Functions

local function playerJoining()
    while true do
        local event, username, dimension = os.pullEvent("playerJoin")
        local stripped_dimension = get_dimension(dimension)
        sendMessage("Player " .. username .. " joined the server in the dimension " .. stripped_dimension)
        notify.info(tostring(username) .. " joined", "in " .. tostring(stripped_dimension))
        update_last_online(username)
        start_session(username)
        save(player_data_file, player_data)
    end
end

local function playerLeaving()
    while true do
        local event, username, dimension = os.pullEvent("playerLeave")
        local stripped_dimension = get_dimension(dimension)
        sendMessage("Player " .. username .. " left the server in the dimension " .. stripped_dimension)
        notify.info(tostring(username) .. " left", "from " .. tostring(stripped_dimension))
        update_last_online(username)
        end_session(username)
        save(player_data_file, player_data)
    end
end


-- Helper Chatbox Functions

-- Resolves a name/alias to a known player, messaging the reason on failure.
local function resolve(input_name, usage)
    if not input_name then sendMessage("Usage: " .. usage) return nil end
    local player_name = find_player(input_name)
    if not player_name then sendMessage("Unknown player: " .. input_name) return nil end
    return player_name
end

-- Resolves a token to a point { x, y, z, dimension } and a display label.
-- Tries an online player first, then a saved mark. Returns nil, reason on failure.
-- Marks are private: only the caller's own marks are looked up. The third
-- return value is true when the point came from a mark.
local function get_point(token, caller)
    local player_name = find_player(token)
    if player_name then
        if not is_player_online(player_name) then
            return nil, player_name .. " is not online"
        end
        local pos = detector.getPlayerPos(player_name)
        if not pos or not pos.x then
            return nil, "can't locate " .. player_name
        end
        return pos, player_name, false
    end

    local mark = marks[caller] and marks[caller][token]
    if mark then
        return mark, "mark '" .. token .. "'", true
    end

    return nil, "unknown player or mark: " .. token
end

local function whois(input_name)
    local player_name = resolve(input_name, "whois [player]")
    if not player_name then return end

    local data = player_data[player_name]
    local online = is_player_online(player_name)
    local parts = {}

    local status = online and "online" or "offline"
    if online and data.is_afk then status = status .. " (afk)" end
    table.insert(parts, player_name .. " is " .. status)

    local pos
    if online then
        pos = detector.getPlayerPos(player_name)
        if pos and not pos.x then pos = nil end
    end
    if pos then
        table.insert(parts, "in the " .. get_dimension(pos.dimension) .. " at " .. format_pos(pos))
    elseif data.position and data.position.dimension then
        table.insert(parts, "last seen in the " .. data.position.dimension .. " at " .. format_pos(data.position))
    end

    if not online then
        local ago = calculate_last_epoch(player_name)
        if ago then table.insert(parts, "last online " .. ago) end
    end

    table.insert(parts, "playtime " .. format_duration(get_playtime(player_name)))

    if data.aliases and #data.aliases > 0 then
        table.insert(parts, "aliases: " .. table.concat(data.aliases, ", "))
    end

    sendMessage(table.concat(parts, " | "))
end

local function distance(first, second, caller)
    if not first then sendMessage("Usage: distance [player] [player/mark]") return end
    second = second or caller

    local a, a_label, a_is_mark = get_point(first, caller)
    if not a then sendMessage("Can't measure: " .. a_label) return end
    local b, b_label, b_is_mark = get_point(second, caller)
    if not b then sendMessage("Can't measure: " .. b_label) return end

    -- Involving a private mark means the answer reveals its location, so whisper it.
    local reply = sendMessage
    if a_is_mark or b_is_mark then
        reply = function(message) sendMessageToPlayer(message, caller) end
    end

    if get_dimension(a.dimension) ~= get_dimension(b.dimension) then
        reply(a_label .. " (" .. get_dimension(a.dimension) .. ") and " ..
            b_label .. " (" .. get_dimension(b.dimension) .. ") are in different dimensions.")
        return
    end

    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    local total = math.sqrt(dx * dx + dy * dy + dz * dz)
    local flat = math.sqrt(dx * dx + dz * dz)
    local vertical = math.floor(math.abs(dy) + 0.5)
    local vertical_text
    if vertical == 0 then
        vertical_text = "same height"
    else
        vertical_text = vertical .. (dy > 0 and " above" or " below")
    end
    reply(string.format("%s is %d blocks from %s (%d horizontal, %s).",
        a_label, math.floor(total + 0.5), b_label,
        math.floor(flat + 0.5), vertical_text))
end

local function playtime(input_name)
    local player_name = resolve(input_name, "playtime [player]")
    if not player_name then return end
    sendMessage(player_name .. " has played " .. format_duration(get_playtime(player_name)) .. " since tracking began.")
end

-- Marks are private: marks[player][mark_name]. Every mark command only touches
-- the caller's own marks and whispers its reply to them.

local function my_marks(caller)
    if not marks[caller] then marks[caller] = {} end
    return marks[caller]
end

local function addMark(name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not name then reply("Usage: mark [name]") return end
    if find_player(name) then reply("'" .. name .. "' is a player name, pick another mark name.") return end
    if my_marks(caller)[name] then reply("Mark '" .. name .. "' already exists. Use unmark first.") return end
    if not is_player_online(caller) then reply("You must be online to set a mark.") return end

    local pos = detector.getPlayerPos(caller)
    if not pos or not pos.x then reply("Couldn't read your position.") return end

    my_marks(caller)[name] = { x = pos.x, y = pos.y, z = pos.z, dimension = pos.dimension }
    save(marks_file, marks)
    reply("Mark '" .. name .. "' saved at " .. format_pos(pos) .. " in the " .. get_dimension(pos.dimension) .. ".")
end

local function removeMark(name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not name then reply("Usage: unmark [name]") return end
    if not my_marks(caller)[name] then reply("You have no mark named '" .. name .. "'.") return end
    my_marks(caller)[name] = nil
    save(marks_file, marks)
    reply("Mark '" .. name .. "' removed.")
end

local function listMarks(caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    local mine = my_marks(caller)
    local names = {}
    for name in pairs(mine) do table.insert(names, name) end
    table.sort(names)

    if #names == 0 then
        reply("You have no marks. Use 'mark [name]' to save your position.")
        return
    end

    local entries = {}
    for _, name in ipairs(names) do
        local m = mine[name]
        table.insert(entries, name .. " " .. format_pos(m) .. " " .. get_dimension(m.dimension))
    end
    reply(table.concat(entries, " | "))
end

local function renameMark(old_name, new_name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not (old_name and new_name) then reply("Usage: renamemark [old] [new]") return end
    local mine = my_marks(caller)
    if not mine[old_name] then reply("You have no mark named '" .. old_name .. "'.") return end
    if mine[new_name] or find_player(new_name) then
        reply("Name '" .. new_name .. "' is already in use.")
        return
    end

    mine[new_name] = mine[old_name]
    mine[old_name] = nil
    save(marks_file, marks)
    reply("Mark '" .. old_name .. "' renamed to '" .. new_name .. "'.")
end

local function moveMark(name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not name then reply("Usage: movemark [name]") return end
    local mark = my_marks(caller)[name]
    if not mark then reply("You have no mark named '" .. name .. "'.") return end
    if not is_player_online(caller) then reply("You must be online to move a mark.") return end

    local pos = detector.getPlayerPos(caller)
    if not pos or not pos.x then reply("Couldn't read your position.") return end

    mark.x, mark.y, mark.z, mark.dimension = pos.x, pos.y, pos.z, pos.dimension
    save(marks_file, marks)
    reply("Mark '" .. name .. "' moved to " .. format_pos(pos) .. " in the " .. get_dimension(pos.dimension) .. ".")
end

-- Copies one of the caller's marks into another player's marks.
local function shareMark(input_name, mark_name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not (input_name and mark_name) then reply("Usage: share [player] [mark]") return end

    local target = find_player(input_name)
    if not target then reply("Unknown player: " .. input_name) return end
    if target == caller then reply("That's you! The mark is already yours.") return end

    local mark = my_marks(caller)[mark_name]
    if not mark then reply("You have no mark named '" .. mark_name .. "'.") return end

    if my_marks(target)[mark_name] then
        reply(target .. " already has a mark named '" .. mark_name .. "'. Rename yours first with renamemark.")
        return
    end

    my_marks(target)[mark_name] = { x = mark.x, y = mark.y, z = mark.z, dimension = mark.dimension }
    save(marks_file, marks)
    reply("Shared mark '" .. mark_name .. "' with " .. target .. ".")

    if is_player_online(target) then
        sendMessageToPlayer(caller .. " shared a mark with you: '" .. mark_name .. "' at " ..
            format_pos(mark) .. " in the " .. get_dimension(mark.dimension) .. ". See it with 'marks'.", target)
    end
end

-- Whispers a mark's coordinates to a player without giving them the mark.
local function tellMark(input_name, mark_name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not (input_name and mark_name) then reply("Usage: tell [player] [mark]") return end

    local target = find_player(input_name)
    if not target then reply("Unknown player: " .. input_name) return end
    if not is_player_online(target) then reply(target .. " is not online.") return end

    local mark = my_marks(caller)[mark_name]
    if not mark then reply("You have no mark named '" .. mark_name .. "'.") return end

    sendMessageToPlayer(caller .. " says '" .. mark_name .. "' is at " .. format_pos(mark) ..
        " in the " .. get_dimension(mark.dimension) .. ".", target)
    reply("Told " .. target .. " where '" .. mark_name .. "' is.")
end

-- Announces a mark's coordinates to everyone in chat.
local function announceMark(mark_name, caller)
    local function reply(message) sendMessageToPlayer(message, caller) end
    if not mark_name then reply("Usage: announce [mark]") return end

    local mark = my_marks(caller)[mark_name]
    if not mark then reply("You have no mark named '" .. mark_name .. "'.") return end

    sendMessage(caller .. " announces '" .. mark_name .. "' is at " .. format_pos(mark) ..
        " in the " .. get_dimension(mark.dimension) .. ".")
end

local function top()
    local entries = {}
    for name in pairs(player_data) do
        table.insert(entries, { name = name, time = get_playtime(name) })
    end

    if #entries == 0 then sendMessage("No players are known yet.") return end

    table.sort(entries, function(a, b) return a.time > b.time end)

    local parts = {}
    for i = 1, math.min(5, #entries) do
        table.insert(parts, i .. ". " .. entries[i].name .. " " .. format_duration(entries[i].time))
    end
    sendMessage("Top playtime: " .. table.concat(parts, " | "))
end

local function afkList()
    local afk = {}
    for _, name in ipairs(detector.getOnlinePlayers()) do
        if player_data[name] and player_data[name].is_afk then
            table.insert(afk, name)
        end
    end

    if #afk == 0 then
        sendMessage("Nobody is afk.")
    else
        table.sort(afk)
        sendMessage("AFK: " .. table.concat(afk, ", "))
    end
end

local function afkSince(input_name)
    local player_name = resolve(input_name, "since [player]")
    if not player_name then return end
    if not is_player_online(player_name) then sendMessage("Player " .. player_name .. " is not online.") return end

    local data = player_data[player_name]
    if data.is_afk and data.afk_since then
        local seconds = (os.epoch("utc") - data.afk_since) / 1000
        sendMessage(player_name .. " has been afk for " .. format_duration(seconds) .. ".")
    else
        sendMessage(player_name .. " is not afk.")
    end
end

local function listAliases(input_name)
    if input_name then
        local player_name = resolve(input_name, "alias list [player]")
        if not player_name then return end

        local aliases = player_data[player_name].aliases
        if aliases and #aliases > 0 then
            sendMessage(player_name .. " is also known as: " .. table.concat(aliases, ", "))
        else
            sendMessage(player_name .. " has no aliases.")
        end
        return
    end

    local names = {}
    for username, data in pairs(player_data) do
        if data.aliases and #data.aliases > 0 then
            table.insert(names, username)
        end
    end
    table.sort(names)

    if #names == 0 then sendMessage("No aliases set.") return end

    local entries = {}
    for _, name in ipairs(names) do
        table.insert(entries, name .. ": " .. table.concat(player_data[name].aliases, ", "))
    end
    sendMessage(table.concat(entries, " | "))
end

local function stats()
    local known, total_playtime, mark_count = 0, 0, 0
    for name in pairs(player_data) do
        known = known + 1
        total_playtime = total_playtime + get_playtime(name)
    end
    for _, owned in pairs(marks) do
        for _ in pairs(owned) do mark_count = mark_count + 1 end
    end

    sendMessage(string.format("%d known players (%d online) | %d marks | %s total playtime",
        known, #detector.getOnlinePlayers(), mark_count, format_duration(total_playtime)))
end


local function findPlayer(input_name)
    if not input_name then sendMessage("Usage: where [player]") return end
    local player_name = find_player(input_name)
    if not player_name then sendMessage("Unknown player: " .. input_name) return end
    if not is_player_online(player_name) then sendMessage("Player ".. player_name .. " is not online.") return end
    local player = detector.getPlayerPos(player_name)
    local stripped_dimension = get_dimension(player.dimension)
    local message = "Player " .. player.name .. " is located in the " .. stripped_dimension .. " at (" .. player.x .. ", " .. player.y .. ", " .. player.z .. ")."
    sendMessage(message)
end

local function checkPlayerLastOnline(input_name)
    if not input_name then sendMessage("Usage: when [player]") return end
    local player_name = find_player(input_name)
    if not player_name then sendMessage("Unknown player: " .. input_name) return end

    local message = calculate_last_epoch(player_name)
    if message ~= nil then
        sendMessage(player_name .. " was last online " .. message)
    else
        sendMessage("Failed to calculate when " .. player_name .. " was last online.")
    end
end

local function checkPlayerAfk(input_name)
    if not input_name then sendMessage("Usage: afk [player]") return end
    local player_name = find_player(input_name)
    if not player_name then sendMessage("Unknown player: " .. input_name) return end
    if not is_player_online(player_name) then sendMessage("Player ".. player_name .. " is not online.") return end

    local is_afk = player_data[player_name].is_afk

    if is_afk then
        sendMessage("Player " .. player_name .. " is afk")
    else
        sendMessage("Player ".. player_name .. " is not afk")
    end
end

local function list_commands(username)
    for _, entry in ipairs(help_commands) do
        local message = entry[1] .. " " .. entry[2]
        sendMessageToPlayer(message, username)
        sleep(0.5)
    end
end

local function list_structures()
    sendMessage("This feature is not yet implemented.")
end

local function find_structure(structure_name)
    sendMessage("This feature is not yet implemented.")
end

local function add_alias(real_username, alias_name)
    local exists, owner = find_player(alias_name)

    if find_player(alias_name) then
        sendMessage("Name '" .. alias_name .. "' is already in use.")
        return
    end

    table.insert(player_data[real_username].aliases, alias_name)
    sendMessage("Alias '" .. alias_name .. "' has been added for " .. real_username)
end
local function remove_alias(real_username, alias_name)
    for i, alias in ipairs(player_data[real_username].aliases) do
        if alias == alias_name then
            table.remove(player_data[real_username].aliases, i)
            sendMessage("Alias " .. alias_name .. " has been removed for " .. real_username)
            return
        end
    end

    sendMessage("Alias " .. alias_name .. " was not found for " .. real_username)
end

local function edit_alias(action, real_username, alias_name)
    -- Check if player has an alias section
    if not player_data[real_username] then print("Player ".. real_username .. " not recognized") return end
    if not player_data[real_username].aliases then player_data[real_username].aliases = {} end

    if action == "add" then
        add_alias(real_username, alias_name)
    elseif action == "remove" then
        remove_alias(real_username, alias_name)
    else
        sendMessage("I don't understand: " .. action.. ". The correct usage is 'alias [add/remove] [player] [alias]")
    end
end

local function decodeChatMessage(words, player)
    local action_word = words[1]

    if action_word == "where" then
        findPlayer(words[2])
    elseif action_word == "when" then
        checkPlayerLastOnline(words[2])
    elseif action_word == "afk" then
        checkPlayerAfk(words[2])
    elseif action_word == "whois" then
        whois(words[2])
    elseif action_word == "distance" then
        distance(words[2], words[3], player)
    elseif action_word == "playtime" then
        playtime(words[2])
    elseif action_word == "mark" then
        addMark(words[2], player)
    elseif action_word == "unmark" then
        removeMark(words[2], player)
    elseif action_word == "marks" then
        listMarks(player)
    elseif action_word == "renamemark" then
        renameMark(words[2], words[3], player)
    elseif action_word == "movemark" then
        moveMark(words[2], player)
    elseif action_word == "share" then
        shareMark(words[2], words[3], player)
    elseif action_word == "tell" then
        tellMark(words[2], words[3], player)
    elseif action_word == "announce" then
        announceMark(words[2], player)
    elseif action_word == "top" then
        top()
    elseif action_word == "afklist" then
        afkList()
    elseif action_word == "since" then
        afkSince(words[2])
    elseif action_word == "stats" then
        stats()
    elseif action_word == "help" then
        list_commands(player)
    elseif action_word == "list" then
        list_structures()
    elseif action_word == "find" then
        find_structure(words[2])
    elseif action_word == "alias" then
        if words[2] == "list" then
            listAliases(words[3])
            return
        end
        if not (words[2] and words[3] and words[4]) then
            sendMessage("Usage: alias [add/remove] [player] [alias] or alias list [player]")
            return
        end
        edit_alias(words[2], words[3], words[4])
    end
end

-- Chatbox Functions

local function listenChat()
    while true do
        local event, username, message, uuid, isHidden, messageUtf8 = os.pullEvent("chat")
        local words = {}
        for word in string.gmatch(message,"%S+") do
            table.insert(words, word)
        end
        decodeChatMessage(words, username)
    end
end


-- Misc tasks

local function update_player_data(player_pos)
    if player_data[player_pos.name] == nil then return nil end
    local player_name = player_pos.name
    local player_dimension = player_pos.dimension
    local player_x = player_pos.x
    local player_y = player_pos.y
    local player_z = player_pos.z

    local current_x = player_data[player_name].position.x or 0
    local current_y = player_data[player_name].position.y or 0
    local current_z = player_data[player_name].position.z or 0

    if player_x == current_x and player_y == current_y and player_z == current_z then
        -- Unmoved since the previous check, so they've been still for at least one interval.
        if not player_data[player_name].is_afk or not player_data[player_name].afk_since then
            player_data[player_name].afk_since = os.epoch("utc") - track_interval * 1000
        end
        player_data[player_name].is_afk = true
    else
        player_data[player_name].is_afk = false
        player_data[player_name].afk_since = nil
    end

    player_data[player_name].position.dimension = get_dimension(player_dimension)
    player_data[player_name].position.x = player_x
    player_data[player_name].position.y = player_y
    player_data[player_name].position.z = player_z
    save(player_data_file, player_data)
end

local function trackPlayer()
    -- On startup, drop sessions for players who logged off while we weren't running.
    for username in pairs(player_data) do
        if not is_player_online(username) then
            player_data[username].session_start = nil
        end
    end

    while true do
        local online_players = detector.getOnlinePlayers()
        for i, player in ipairs(online_players) do
            -- Register players already online when the script started so
            -- commands can find them without waiting for a join/leave event.
            if player_data[player] == nil then
                update_last_online(player)
            end
            if player_data[player].session_start == nil then
                start_session(player)
            end

            local player_pos = detector.getPlayerPos(player)
            if player_pos and player_pos.x then
                update_player_data(player_pos)
            end
        end
        sleep(track_interval)
    end
end


-- Ctrl+T: a normal exit (the updater does not restart it). Any other error
-- is reported, then raised again.
local okRun, runErr = pcall(parallel.waitForAny, playerJoining, playerLeaving, listenChat, trackPlayer, notify.loop)
if not okRun then
    if tostring(runErr):find("Terminated", 1, true) then
        print("player_info stopped.")
        return
    end
    notify.crit("Player Info crashed", tostring(runErr))
    error(runErr, 0)
end
