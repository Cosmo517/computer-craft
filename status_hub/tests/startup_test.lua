-- startup_test.lua: runs status_hub/startup.lua with fake shell.run / sleep (like NavHUD's startup_test).
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")
local check = SIM.check
local src = assert(io.open(SIM.dir .. "/startup.lua")):read("*a")
local function run(results, terminateOnSleep)
    local runs, sleeps, i, printed = 0, {}, 0, {}
    shell = { run = function(p) assert(p == "status_hub"); runs = runs + 1; i = i + 1; return results[i] end }
    sleep = function(s) sleeps[#sleeps + 1] = s; if terminateOnSleep then error("Terminated", 0) end end
    local _print = print
    print = function(s) printed[#printed + 1] = s end
    local ok, err = pcall(assert(loadstring(src, "startup")))
    print = _print
    return runs, sleeps, ok, err, printed
end
local r, s, ok = run({ true })
check("clean exit (Ctrl+T in the hub): runs once, no restart", r == 1 and #s == 0 and ok)
local p
r, s, ok, _, p = run({ false, false, true })
check("two crashes: restarted twice after 5 s each", r == 3 and #s == 2 and s[1] == 5 and s[2] == 5 and ok)
check("restart message", p[1] == "status_hub stopped with an error. Restarting in 5 s (Ctrl+T to cancel).", p[1])
local err
r, s, ok, err = run({ false, false }, true)
check("Ctrl+T during the 5 s wait stops for good", r == 1 and not ok and err == "Terminated", err)
SIM.done()
