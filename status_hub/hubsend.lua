-- hubsend.lua: send one test notification to the status hub.
--   hubsend warn "Title" "Detail"      (severity: info, warn or crit; detail optional)
-- Put the title and the detail in quotes if they have spaces.
-- Run it on a computer other than the hub (a modem does not hear itself).
-- Needs notify.lua and basehub.cfg beside it, and a modem on a side.
local args = { ... }
local sev, title, detail = args[1], args[2], args[3]
local USAGE = 'Usage: hubsend info|warn|crit "Title" ["Detail"]'
if (sev ~= "info" and sev ~= "warn" and sev ~= "crit") or title == nil then
    print(USAGE)
    return
end
if #args > 3 then
    print(USAGE)
    print("Too many words: put the title and the detail in quotes. Nothing sent.")
    return
end

local ok, notify = pcall(require, "notify")
if not ok then
    printError("notify.lua not found beside hubsend.lua")
    return
end

local modems = {}
for _, side in ipairs(redstone.getSides()) do
    if peripheral.getType(side) == "modem" then modems[#modems + 1] = side end
end
local cfg = notify.config()
if not cfg.found then
    print("basehub.cfg not found: using channel 4210 and an empty key")
elseif cfg.problem then
    print("basehub.cfg " .. cfg.problem .. ": using the defaults for it")
end
if cfg.key == "" then print("Warning: the key is empty; the hub ignores this unless its key is empty too") end
if #modems == 0 then
    printError("No modem on any side of this computer: nothing sent")
    return
end

notify.setup("hubsend")
notify[sev](title, detail)
print("Sent " .. sev .. ' "' .. title .. '" on channel ' .. cfg.channel .. " via " .. table.concat(modems, ", "))
