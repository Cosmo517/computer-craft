-- Scenario 18: !hud settings (Part 5). Starts with a corrupt hud.cfg (see run_all.py).
local S, A = "Steve", "Alex"
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
-- vertical extent of a rect element in anchor-relative pixels
local function span(id) local e = el(id); return e and e.pos[2], e and e.pos[4] end

function SCENARIO()
  wear(S, 0.5, 64, 0.5, 270)
  tick(2)
  check("corrupt hud.cfg: default HUD", el("hud.status") and el("hud.status").pos[1] == 4)
  check("corrupt hud.cfg: an alert in the alerts panel", el("hud.alerts.l2") and
    el("hud.alerts.l2").text:find("^#%d+ navhud: Unreadable file: hud.cfg") and el("hud.alerts.l1").text == "ALERTS (1)",
    el("hud.alerts.l2") and el("hud.alerts.l2").text)
  check("alerts panel top-right", el("hud.alerts.bg") and el("hud.alerts.bg").anchor[1] == 1 and el("hud.alerts.bg").anchor[2] == 0)
  -- a corridor and a destination to navigate to
  say(S, "!nav record"); tick()
  for x = 1, 20 do wear(S, x + 0.5, 64, 0.5, 270); tick() end
  say(S, "!nav stop"); tick(2)
  say(S, "!dest Storage"); tick(2)
  wear(S, 0.5, 64, 0.5, 270)
  say(S, "!nav storage"); tick(2)
  check("card shown", el("hud.card.bg") ~= nil)

  wear(A, 3.5, 64, 3.5, 0)
  say(A, "!hud card off"); tick(2)
  check("untrusted can't change the HUD", toastHas("Only trusted players can change the HUD"), newestToast())
  check("card still shown", el("hud.card.bg") ~= nil)
  unwear(A)

  say(S, "!hud"); tick(2)
  check("!hud lists settings", toastHas("status on tl, card on tr, alerts on tr") and toastHas("radar on tl, messages on bottom")
    and toastHas("route default"), newestToast())
  local short = true
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and #e.text > 60 then short = false end end
  check("!hud toast lines at most 60 characters", short)
  -- the card and the alerts panel share the top-right corner without overlapping
  local cb1, cb2 = span("hud.card.bg")
  local ab1 = span("hud.alerts.bg")
  check("alerts panel below the card", ab1 and cb2 and ab1 > cb2, tostring(ab1) .. " vs " .. tostring(cb2))
  say(S, "!hud alerts off"); tick(2)
  check("!hud alerts off hides the panel", count("hud.alerts.") == 0, count("hud.alerts."))
  say(S, "!hud move alert topleft"); tick(1)
  say(S, "!hud alerts on"); tick(2)
  check("!hud move alert topleft (alias)", el("hud.alerts.bg") and el("hud.alerts.bg").anchor[1] == 0)
  local r1 = span("hud.alerts.bg")
  check("alerts stacked under the status line", r1 and r1 >= 14, r1)
  say(S, "!hud move alerts topright"); tick(2)
  say(S, "!hud card off"); tick(2)
  check("card off: no card elements", count("hud.card.") == 0, count("hud.card."))
  check("card off: route lines still drawn", count("nav.seg.") > 0)
  check("hud.cfg rewritten and valid", (readFile("hud.cfg") or ""):find("card") ~= nil)
  say(S, "!hud card on"); tick(2)
  check("card back", el("hud.card.bg") ~= nil)

  -- move the messages next to the card (top-right): they stack below it
  say(S, "!hud move messages topright"); tick(2)
  local c1, c2 = span("hud.card.bg")
  local m1 = span("hud.msg.bg")
  check("messages anchored top-right", el("hud.msg.bg") and el("hud.msg.bg").anchor[1] == 1 and el("hud.msg.bg").anchor[2] == 0)
  check("messages below the card, no overlap", m1 and c2 and m1 > c2, tostring(m1) .. " vs " .. tostring(c2))
  -- both to the bottom-right: above the hotbar margin, stacked
  say(S, "!hud move card bottomright"); tick(1)
  say(S, "!hud move messages br"); tick(2)
  c1, c2 = span("hud.card.bg")
  m1 = span("hud.msg.bg")
  local _, m2 = span("hud.msg.bg")
  check("card bottom-right above the hotbar", el("hud.card.bg").anchor[2] == 1 and c2 <= -52, c2)
  check("messages stacked above the card", m2 and m2 < c1, tostring(m2) .. " vs " .. tostring(c1))
  check("status untouched", el("hud.status").pos[1] == 4 and el("hud.status").pos[2] == 4)
  say(S, "!hud move status bottomleft"); tick(2)
  check("status bottom-left", el("hud.status").anchor[1] == 0 and el("hud.status").anchor[2] == 1 and el("hud.status").pos[2] < -52)

  -- colours
  say(S, "!hud color route red"); tick(2)
  check("route colour", el("nav.seg.1") and el("nav.seg.1").color % 0x1000000 == 0xFF5555, el("nav.seg.1") and ("%X"):format(el("nav.seg.1").color))
  check("pole follows the route colour", el("nav.dest.pole") == nil or el("nav.dest.pole").color == 0xFFFF5555)
  say(S, "!hud color stranger 00AAFF"); tick(2)
  say(S, "!hud color trusted gold"); tick(2)
  say(S, "!nav off"); tick(2)
  say(S, "!base set 60"); tick(2)
  say(S, "!radar demo"); tick(2)
  wait(10)
  local strangerOk, friendOk = false, false
  for i = 1, 8 do
    local e = el("hud.radar.l" .. i)
    if e and e.text:find("^DemoStranger") then strangerOk = e.color == 0xFF00AAFF end
    if e and e.text:find("^DemoFriend") then friendOk = e.color == 0xFFFFAA00 end
  end
  check("stranger colour on the panel", strangerOk)
  check("trusted colour on the panel", friendOk)
  say(S, "!esp on"); tick(2)
  local espOk = false
  for i = 1, 8 do local e = el("nav.esp.line." .. i); if e and e.color == 0xFF00AAFF then espOk = true end end
  check("stranger colour on ESP", espOk)
  say(S, "!radar off"); tick(2)
  say(S, "!hud radar off"); tick(2)
  say(S, "!radar on"); tick(2)
  check("radar panel hidden by !hud", count("hud.radar.") == 0)
  say(S, "!hud messages off"); tick(2)
  say(S, "!nav status"); tick(2)
  check("messages hidden", count("hud.msg.") == 0)
  say(S, "!hud move card middle"); tick(2)
  check("bad corner: usage in chat", chatHas(S, "Type !hud help"), lastChat(S))
  say(S, "!hud reset"); tick(2)
  check("reset: status back at 4,4", el("hud.status").pos[1] == 4 and el("hud.status").pos[2] == 4 and el("hud.status").anchor[2] == 0)
  check("reset: messages back", el("hud.msg.bg") and el("hud.msg.bg").anchor[1] == 0.5)
  check("reset saved", (readFile("hud.cfg") or ""):find("bottom\"") ~= nil and not (readFile("hud.cfg") or ""):find("route ="))
  say(S, "!radar demo off"); tick(2)
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
