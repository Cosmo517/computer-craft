-- Scenario 20: NavHUD as the base status hub (merged-hud-alerts.md): the
-- alerts panel, !alerts / !ack, trust, idle, own alerts, wrong key, no modem.
-- basehub.cfg key "k", radar.db with Steve trusted, a wireless modem on back
-- (see run_all.py).
MOCK.modemSide = "back"
local S, A = "Steve", "Alex"

local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function state() return textutils.unserialize(readFile("hub_state") or "") end
local function recordsTitled(title)
  local st, out = state(), {}
  for _, r in ipairs(st and st.records or {}) do if r.title == title then out[#out + 1] = r end end
  return out
end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat, 1, true) then return true end end
  return false
end
local function panelText()
  local t = {}
  for i = 1, 6 do local e = el("hud.alerts.l" .. i); if e then t[#t + 1] = e.text end end
  return table.concat(t, " | ")
end
local function panelId(i) local e = el("hud.alerts.l" .. i); return e and tonumber(e.text:match("^#(%d+)")) end
local function chatSince(n, user)
  local t = {}
  for i = n + 1, #MOCK.chat do if MOCK.chat[i].user == user then t[#t + 1] = MOCK.chat[i].msg end end
  return t
end

-- senders: snapshots as notify.lua makes them
local src = {}
local function sender(name, cid, key)
  src[name .. cid] = { name = name, cid = cid, n = 0, seq = 0, conds = {}, events = {}, key = key or "k" }
  return src[name .. cid]
end
local function send(s)
  s.n = s.n + 1
  local ev = {}
  for i, e in ipairs(s.events) do ev[i] = e end
  hubMsg({ p = "basehub", v = 1, kind = "snap", key = s.key, src = s.name, cid = s.cid, boot = 1000 + s.cid,
    n = s.n, hb = 10, conds = s.conds, events = ev })
end
local function event(s, sev, title)
  s.seq = s.seq + 1
  s.events = { { seq = s.seq, sev = sev, title = title, detail = "", age = 0 } }
  send(s)
end

function SCENARIO()
  wear(S, 0.5, 64, 0.5, 270)
  tick(4)
  check("modem opened on the hub channel", MOCK.open[4210] == true)
  check("no alerts: no panel", count("hud.alerts.") == 0, panelText())

  local sm = sender("smelter", 5)
  sm.conds = { fuel = { sev = "crit", title = "Out of fuel", detail = "12 items queued" } }
  send(sm); tick(2)
  check("a crit from another computer is in the panel", panelText():find("^ALERTS %(1%) | #%d+ smelter: Out of fuel$"), panelText())
  check("crit is red", el("hud.alerts.l2") and el("hud.alerts.l2").color == 0xFFFF5555)
  check("title colour", el("hud.alerts.l1") and el("hud.alerts.l1").color == 0xFFFFFF55)
  local fuelId = panelId(2)

  local tf = sender("tree_farm", 6)
  for i = 1, 4 do event(tf, "warn", "Warn " .. i); tick(1) end
  event(tf, "info", "Just info"); tick(2)
  check("crit first, newest warns next, +N more",
    panelText() == ("ALERTS (5) | #%d smelter: Out of fuel | #%d tree_farm: Warn 4 | #%d tree_farm: Warn 3 | +2 more (!alerts)"):format(
      fuelId, panelId(3) or -1, panelId(4) or -1), panelText())
  check("warn is orange", el("hud.alerts.l3").color == 0xFFFFAA00)
  check("info never in the panel", not panelText():find("Just info"))
  local warn4 = panelId(3)

  -- idle: heartbeats and own heartbeats change nothing on the goggles
  wait(8)
  local updates = MOCK.updates
  for _ = 1, 8 do send(sm); send(tf); wait(2.5) end
  check("unchanged heartbeats: no AR update while idle", MOCK.updates == updates, MOCK.updates - updates)

  -- trust
  wear(A, 3.5, 64, 3.5, 0)
  say(A, "!alerts"); tick(2)
  check("untrusted: !alerts refused", toastHas("Only trusted players can see alerts."), newestToast())
  say(A, "!ack all"); tick(2)
  check("untrusted: !ack refused", toastHas("Only trusted players can acknowledge alerts."), newestToast())
  check("untrusted: nothing changed", panelText():find("ALERTS (5)", 1, true) ~= nil, panelText())
  unwear(A)

  -- !alerts
  local c0 = #MOCK.chat
  say(S, "!alerts"); tick(2)
  check("!alerts toast", toastHas("Alerts: 5 active, 5 unacked (chat)"), newestToast())
  tick(24)
  local lines = chatSince(c0, S)
  check("!alerts: header and 5 lines in chat", #lines == 6 and lines[1] == "5 active, 5 unacked", table.concat(lines, " / "))
  check("!alerts list line", lines[2] == ("#%d CRIT smelter: Out of fuel (%s)"):format(fuelId, lines[2]:match("%((%d+s)%)") or "?"), lines[2])

  c0 = #MOCK.chat
  say(S, "!alerts " .. fuelId); tick(8)
  lines = chatSince(c0, S)
  check("!alerts <n> toast", toastHas("#" .. fuelId .. " sent in chat"), newestToast())
  check("!alerts <n>: one message with the details", #lines == 1 and lines[1]:find("CRIT smelter (computer 5): Out of fuel - 12 items queued", 1, true)
    and #lines[1] <= 240, lines[1])

  -- !ack
  say(S, "!ack " .. fuelId); tick(2)
  check("acked condition reply", toastHas("Acked #" .. fuelId .. " CRIT smelter: Out of fuel. Listed until fixed."), newestToast())
  check("acked condition leaves the panel", not panelText():find("Out of fuel"), panelText())
  local saved = recordsTitled("Out of fuel")[1]
  check("chat ack saved at once", saved and saved.ackSev == "crit")
  say(S, "#" .. fuelId); tick(1) -- not a command: ignored
  say(S, "!ack #" .. fuelId); tick(2)
  check("already acked", toastHas("#" .. fuelId .. " is already acked."), newestToast())
  say(S, "!ack 999"); tick(2)
  check("unknown number", toastHas("No alert #999."), newestToast())
  say(S, "!ack foo"); tick(2)
  check("bad arguments", toastHas("Usage: !ack <n> or !ack all"), newestToast())
  say(S, "!alerts what"); tick(2)
  check("bad !alerts arguments", toastHas("That didn't work. Type !alerts help."), newestToast())

  -- !ack all leaves an alert younger than 5 s
  event(tf, "warn", "Brand new"); tick(1)
  local newId = panelId(2)
  say(S, "!ack all"); tick(2)
  check("!ack all keeps the new one", toastHas("Acked 4 alerts. 1 new alert left: !alerts"), newestToast())
  check("... and it stays in the panel with its number", panelText() == ("ALERTS (1) | #%d tree_farm: Brand new"):format(newId), panelText())
  say(S, "!ack all"); tick(1)
  check("all too young", toastHas("1 new alert left: !alerts"), newestToast())
  wait(5)
  say(S, "!ack all"); tick(2)
  check("then acked", toastHas("Acked 1 alert."), newestToast())
  check("panel gone", count("hud.alerts.") == 0, panelText())
  say(S, "!ack all"); tick(2)
  check("nothing left", toastHas("Nothing to acknowledge."), newestToast())
  say(S, "!ack " .. warn4); tick(2)
  check("acked event is no longer active", toastHas("#" .. warn4 .. " is no longer active."), newestToast())

  -- numbers never move: a new alert gets a new number, the old one keeps its own
  event(tf, "crit", "Turtle blocked"); tick(2)
  check("a new alert gets a new number", panelId(2) and panelId(2) > newId, panelText())
  local blockedId = panelId(2)
  event(tf, "crit", "Turtle blocked"); tick(2)
  check("a repeat keeps its number", panelId(2) == blockedId, panelText())

  -- !alerts sources and forget
  local tf9 = sender("tree_farm", 9)
  send(tf9); tick(2)
  c0 = #MOCK.chat
  say(S, "!alerts sources"); tick(16)
  lines = chatSince(c0, S)
  check("!alerts sources toast", toastHas("4 sources (chat)"), newestToast())
  check("!alerts sources lines", lines[1] == "4 sources" and table.concat(lines, "|"):find("smelter #5 online, heard %d+s ago")
    and table.concat(lines, "|"):find("navhud #7 online"), table.concat(lines, " / "))
  say(S, "!alerts forget tree_farm"); tick(2)
  check("ambiguous forget asks", toastHas("Which one? tree_farm#6, tree_farm#9"), newestToast())
  check("ambiguous forget changes nothing", state().sources["9:tree_farm"] ~= nil and state().sources["6:tree_farm"] ~= nil)
  say(S, "!alerts forget Tree_Farm#9"); tick(2)
  check("forget by name#id", toastHas("Forgot tree_farm#9."), newestToast())
  say(S, "!alerts forget nope"); tick(2)
  check("forget unknown", toastHas("No source 'nope'. See !alerts sources."), newestToast())
  local st = state()
  check("forget saved at once", st and st.sources["9:tree_farm"] == nil and st.sources["6:tree_farm"] ~= nil)

  -- !alert (singular) is the same command
  say(S, "!alert sources"); tick(2)
  check("!alert alias", toastHas("3 sources (chat)"), newestToast())

  -- help
  c0 = #MOCK.chat
  say(S, "!alerts help"); tick(20)
  lines = chatSince(c0, S)
  check("!alerts help: one command per chat message", #lines == 6 and lines[1]:find("^!alerts"), #lines)

  -- wrong key: one warning per computer id, at most 5 per run
  local bad = sender("wool", 12, "wrong")
  send(bad); tick(1); send(bad); tick(2)
  check("wrong key: warning in the panel", panelText():find("navhud: Wrong key: computer 12", 1, true), panelText())
  for cid = 13, 18 do send(sender("x", cid, "")); tick(1) end
  wait(6)
  local n, ids = 0, {}
  for _, r in ipairs(state().records) do
    if r.title:find("^Wrong key: computer") then n = n + 1; ids[r.title] = (ids[r.title] or 0) + r.count end
  end
  check("at most 5 wrong-key warnings, one per computer", n == 5 and ids["Wrong key: computer 12"] == 1, n)

  -- Save failed: once per streak
  MOCK.diskFull = true
  say(S, "!trust Bob"); tick(2)
  say(S, "!trust Carl"); tick(2)
  wait(7)
  MOCK.diskFull = false
  wait(7)
  local sf = recordsTitled("Save failed: radar.db")
  check("save failed once per streak", #sf == 1 and sf[1].count == 1, sf[1] and sf[1].count)
  check("hub_state could not be saved meanwhile: own condition", #recordsTitled("Cannot save alerts") == 1)
  say(S, "!trust Dave"); tick(2)
  MOCK.diskFull = true
  say(S, "!trust Eve"); tick(2)
  MOCK.diskFull = false
  wait(7)
  sf = recordsTitled("Save failed: radar.db")
  check("a new streak warns again", sf[1] and sf[1].count == 2, sf[1] and sf[1].count)

  -- no modem
  MOCK.detachModem()
  wait(12)
  check("no modem: own warning", panelText():find("navhud: No modem for alerts", 1, true), panelText())
  check("panel lines at most 40 characters", #(el("hud.alerts.l2") and el("hud.alerts.l2").text or "") <= 40)
  hubMsg({ p = "basehub" }); tick(1) -- nothing received without a modem (and no error)
  MOCK.attachModem("back")
  wait(14)
  check("modem back: warning cleared", not panelText():find("No modem"), panelText())
  check("modem reopened", MOCK.open[4210] == true)
  say(S, "!hud alerts off"); tick(2)
  check("!hud alerts off", count("hud.alerts.") == 0)
  say(S, "!hud alerts on"); tick(2)
  check("!hud alerts on", count("hud.alerts.") > 0)
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
