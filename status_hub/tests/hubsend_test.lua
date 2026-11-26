-- hubsend_test.lua: runs the real hubsend.lua with the sender mocks (B5, B12).
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")
local check = SIM.check

local function run(cfg, sides, ...)
    local S = SIM.newSender({ cid = 20, cfg = cfg, sides = sides })
    local printed = {}
    S.env.print = function(s) printed[#printed + 1] = tostring(s) end
    S.env.printError = S.env.print
    S.env.require = function(name) assert(name == "notify"); return S.notify end
    local f = assert(loadfile(SIM.dir .. "/hubsend.lua"))
    setfenv(f, S.env)
    f(...)
    return S, table.concat(printed, "\n")
end
local GOOD = '{ channel = 4210, key = "k" }'

local S, out = run(GOOD, nil, "warn", "Test", "Hello")
check("sends one warn with title and detail", #S.sent == 1 and S.sent[1].msg.events[1].title == "Test"
    and S.sent[1].msg.events[1].detail == "Hello" and S.sent[1].msg.src == "hubsend")
check("says what it sent", out:find('Sent warn "Test" on channel 4210', 1, true) ~= nil, out)

S, out = run(GOOD, nil, "warn", "Fuel", "is", "out")
check("B12: extra words: nothing sent, says to use quotes", #S.sent == 0 and out:find("quotes", 1, true) ~= nil, out)

S, out = run("channel = 4300, key = [[secret]]", nil, "warn", "T")
check("B5: broken file is not reported as missing", out:find("not found", 1, true) == nil
    and out:find("is not a { ... } table", 1, true) ~= nil, out)
check("B5: empty key warned", out:find("key is empty", 1, true) ~= nil, out)
S, out = run("{ channel = [[4300]], Key = [[secret]] }", nil, "warn", "T")
check("B5: wrong field types reported", out:find("channel must be", 1, true) ~= nil
    and out:find("unknown setting Key", 1, true) ~= nil, out)
S, out = run(nil, nil, "warn", "T")
check("missing file reported as not found", out:find("basehub.cfg not found", 1, true) ~= nil, out)
S, out = run(GOOD, {}, "crit", "T")
check("no modem: nothing sent, says so", #S.sent == 0 and out:find("No modem", 1, true) ~= nil, out)
S, out = run(GOOD, nil, "loud", "T")
check("bad severity: usage", #S.sent == 0 and out:find("Usage", 1, true) ~= nil)
SIM.done()
