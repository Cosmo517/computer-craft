-- Headless checks for visitlib. Run in CC:  visittest
local V = require "visitlib"

local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then pass = pass + 1; print("PASS " .. name)
  else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end
local function P(name, x, z, dim, demo) return { name = name, x = x, y = 64, z = z, dim = dim or "overworld", demo = demo } end
local zones = { { name = "base", x = 0, y = 64, z = 0, r = 50, dim = "overworld" } }

do
  local st = V.newState()
  local ev = V.update(st, zones, { P("Early", 10, 0), P("Out", 100, 0) }, 3)
  check("first sight of a zone: no events (players already inside are taken as is)", #ev == 0)
  ev = V.update(st, zones, { P("Early", 10, 0), P("Out", 49, 0) }, 3)
  check("enter", #ev == 1 and ev[1].kind == "enter" and ev[1].name == "Out" and ev[1].zone == "base")
  ev = V.update(st, zones, { P("Early", 10, 0), P("Out", 52, 0) }, 3)
  check("hysteresis: just outside the edge is still inside", #ev == 0)
  ev = V.update(st, zones, { P("Early", 10, 0), P("Out", 49, 0) }, 3)
  check("walking the border doesn't repeat", #ev == 0)
  ev = V.update(st, zones, { P("Early", 10, 0), P("Out", 54, 0) }, 3)
  check("leave once clearly outside", #ev == 1 and ev[1].kind == "leave" and ev[1].name == "Out")
  ev = V.update(st, zones, { P("Early", 10, 0, "the_nether") }, 3)
  check("other dimension counts as leaving", #ev == 1 and ev[1].kind == "leave" and ev[1].name == "Early")
  V.update(st, zones, { P("Early", 10, 0) }, 3)
  ev = V.update(st, zones, {}, 3)
  check("offline while inside -> leave (offline)", #ev == 1 and ev[1].offline)
  ev = V.update(st, zones, { P("Viewer", 10, 0) }, 3, "viewer")
  check("the viewer is never logged", #ev == 0)
  ev = V.update(st, zones, {}, 3, "viewer")
  check("...also not leaving", #ev == 0)
  local moved = { { name = "base", x = 500, y = 64, z = 0, r = 50, dim = "overworld" } }
  ev = V.update(st, moved, { P("Far", 510, 0) }, 3)
  check("moved zone: new baseline, no events", #ev == 0)
  ev = V.update(st, moved, { P("Far", 510, 0), P("D", 505, 0, nil, true) }, 3)
  check("demo players produce events, marked demo", #ev == 1 and ev[1].demo == true)
  V.forget(st, { "D" })
  ev = V.update(st, moved, { P("Far", 510, 0) }, 3)
  check("forget: no leave event", #ev == 0)
end

do
  local log = {}
  for i = 1, 205 do V.add(log, { kind = "enter", name = "P" .. i, zone = "base" }, 1000 + i, i % 2 == 0) end
  check("cap 200", #log == 200 and log[1].name == "P6", log[1].name)
  V.add(log, { kind = "enter", name = "DemoStranger", zone = "base", demo = true }, 2000, false)
  local latest = V.latest(log, 3)
  check("latest: newest first", latest[1].name == "DemoStranger" and latest[2].name == "P205")
  local s = V.latest(log, 3, true)
  check("latest strangers only", s[1].name == "DemoStranger" and s[2].name == "P205" and s[3].name == "P203")
  local text = V.format(log[#log])
  check("format: demo marked", text:find("DemoStranger %(stranger, demo%) entered base$") ~= nil, text)
  check("format: trusted", V.format(log[#log - 1]):find("%(stranger%)") ~= nil and V.format(log[#log - 2]):find("%(trusted%)") ~= nil)
  check("format: date and time", V.format(log[1]):find("^%d%d%-%d%d %d%d:%d%d ") ~= nil, V.format(log[1]))
  local back = V.deserialize(V.serialize(log))
  check("demo entries never saved", #back == 199 and back[#back].name == "P205")
  check("round trip keeps fields", back[1].name == "P7" and back[1].t == 1007 and back[1].trusted == false and back[2].trusted == true and back[1].kind == "enter")
  check("left (offline) wording", V.format({ t = 0, name = "X", zone = "base", kind = "leave", offline = true, trusted = false }):find("logged off in base"))
  check("corrupt file", V.deserialize("garbage{") == nil)
  local partial = V.deserialize('{ { t = 1, name = "A", zone = "base", kind = "enter" }, { name = 5 }, "x" }')
  check("malformed entries dropped", partial and #partial == 1)
end

print(("%d passed, %d failed"):format(pass, fail))
if fail == 0 then print("ALL TESTS PASSED") else print("SOME TESTS FAILED") end
return fail == 0
