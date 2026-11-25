-- Runs sim/startup.lua with fake shell.run / sleep.
local src = assert(io.open(package.path:match("^(.-)/%?%.lua") .. "/startup.lua")):read("*a")
local pass, fail = 0, 0
local function check(n, c, d) if c then pass = pass + 1; print("PASS " .. n) else fail = fail + 1; print("FAIL " .. n .. " " .. tostring(d)) end end
local function run(results, terminateOnSleep)
  local runs, sleeps, i = 0, {}, 0
  shell = { run = function(p) assert(p == "navhud"); runs = runs + 1; i = i + 1; return results[i] end }
  sleep = function(s) sleeps[#sleeps + 1] = s; if terminateOnSleep then error("Terminated", 0) end end
  local _print = print; print = function() end
  local ok, err = pcall(assert(loadstring(src, "startup")))
  print = _print
  return runs, sleeps, ok, err
end
local r, s, ok = run({ true })
check("clean exit (Ctrl+T in navhud): runs once, no restart", r == 1 and #s == 0 and ok)
r, s, ok = run({ false, false, true })
check("two crashes: restarted twice after 5 s each", r == 3 and #s == 2 and s[1] == 5 and s[2] == 5 and ok)
local err
r, s, ok, err = run({ false, false }, true)
check("Ctrl+T during the 5 s wait stops for good", r == 1 and not ok and err == "Terminated", err)
print(pass .. " passed, " .. fail .. " failed")
