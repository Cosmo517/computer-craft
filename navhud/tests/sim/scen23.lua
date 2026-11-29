-- Scenario 23: NavHUD crashes after the hub has started (ar.clear fails at
-- start): "NavHUD crashed" is in the saved hub_state, with the old records.
MOCK.crashOnClear = true
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local crash
local run = MOCK_RUN
function MOCK_RUN(f) -- the program exits with an error (startup.lua restarts it); keep it here
  local ok, err = pcall(run, f)
  crash = not ok and tostring(err) or nil
end
function SCENARIO() end
function POST()
  check("the program exited with an error", crash ~= nil and crash:find("simulated crash", 1, true) ~= nil, crash)
  local st = textutils.unserialize(readFile("hub_state") or "")
  local found, old = false, false
  for _, r in ipairs(st and st.records or {}) do
    if r.title == "NavHUD crashed" and r.sev == "crit" and r.detail:find("simulated crash", 1, true) then found = true end
    if r.title == "Old alert" then old = true end
  end
  check("crash alert saved in hub_state", found)
  check("old records kept", old)
  check("numbers continue after the gap", st and st.nextId > 100, st and st.nextId)
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
