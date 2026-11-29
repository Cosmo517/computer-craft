-- Scenario 21: hubapp.lua is missing (see run_all.py; the same runs as scen22
-- without notify.lua). NavHUD starts, navigates and says alerts are off; the
-- hub_state copied from the old hub is left byte-identical (save guard).
local S = "Steve"
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local before = readFile("hub_state")

function SCENARIO()
  wear(S, 0.5, 64, 0.5, 270)
  tick(2)
  say(S, "!nav record"); tick()
  for x = 1, 12 do wear(S, x + 0.5, 64, 0.5, 270); tick() end
  say(S, "!nav stop"); tick(2)
  say(S, "!dest Storage"); tick(2)
  wear(S, 0.5, 64, 0.5, 270)
  say(S, "!nav storage"); tick(2)
  check("navigates without the hub", el("hud.card.bg") ~= nil and count("nav.seg.") > 0)
  check("no alerts panel", count("hud.alerts.") == 0)
  say(S, "!alerts"); tick(2)
  check("!alerts: alerts off", lastChat(S):find("^Alerts off: ") ~= nil, lastChat(S))
  say(S, "!ack all"); tick(2)
  check("!ack: alerts off", lastChat(S):find("^Alerts off: ") ~= nil, lastChat(S))
  MOCK.modemSide = "back"
  os.queueEvent("peripheral", "back")
  tick(8)
  check("hub_state untouched while running", readFile("hub_state") == before)
end
function POST()
  check("prepared hub_state present", before ~= nil and #before > 0)
  check("hub_state byte-identical after Ctrl+T", readFile("hub_state") == before)
  check("no hub_state.tmp", not fs.exists("hub_state.tmp"))
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
