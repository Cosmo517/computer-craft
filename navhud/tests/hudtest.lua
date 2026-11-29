-- Headless checks for hudcfg. Run in CC:  hudtest
local H = require "hudcfg"

local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then pass = pass + 1; print("PASS " .. name)
  else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end

do
  local c = H.new()
  check("defaults", c.elements.status.corner == "topleft" and c.elements.card.corner == "topright" and
    c.elements.radar.corner == "topleft" and c.elements.messages.corner == "bottom" and c.elements.card.on)
  check("default colours are nil (built-in)", next(c.colors) == nil)
  check("parseColor: name", H.parseColor("Red") == 0xFF5555 and H.parseColor("dark red") == 0xAA0000)
  check("parseColor: hex", H.parseColor("00aaff") == 0x00AAFF and H.parseColor("#FF0000") == 0xFF0000)
  check("parseColor: bad", H.parseColor("blurple") == nil and H.parseColor("12345") == nil)
end

do
  local c = H.new()
  local ch, msg = H.command(c, "card off")
  check("card off", ch and c.elements.card.on == false and msg == "HUD: card off.", msg)
  ch = H.command(c, "nav on")
  check("alias nav = card", ch and c.elements.card.on)
  ch, msg = H.command(c, "move radar top-right")
  check("move with a dash", ch and c.elements.radar.corner == "topright", msg)
  ch = H.command(c, "move msg BR")
  check("move alias", ch and c.elements.messages.corner == "bottomright")
  ch, msg = H.command(c, "move radar middle")
  check("move: bad corner -> usage", not ch and msg:find("^Usage"), msg)
  ch, msg = H.command(c, "color route gold")
  check("colour by name", ch and c.colors.route == 0xFFAA00, msg)
  ch, msg = H.command(c, "colour stranger FF00FF")
  check("colour by hex", ch and c.colors.stranger == 0xFF00FF and msg == "HUD: stranger colour FF00FF.", msg)
  ch, msg = H.command(c, "color trusted nope")
  check("colour: unknown", not ch and msg:find("Unknown colour"), msg)
  ch = H.command(c, "color route default")
  check("colour back to default", ch and c.colors.route == nil)
  ch, msg = H.command(c, "")
  check("list", not ch and msg:find("^HUD: status on topleft, card on topright, alerts on topright, radar on topright"), msg)
  local ll = H.listLines(c)
  check("listLines: short corner names", ll[1] == "status on tl, card on tr, alerts on tr" and
    ll[2] == "radar on tr, messages on br", ll[1] .. " / " .. ll[2])
  ch = H.command(c, "alert off")
  check("alias alert = alerts", ch and c.elements.alerts.on == false)
  H.command(c, "alerts on")
  local worst = H.new()
  for _, e in ipairs(H.ELEMENTS) do worst.elements[e] = { on = false, corner = "bottomright" } end
  worst.colors = { route = 0xFFFFFF, trusted = 0xFFFFFF, stranger = 0xFFFFFF }
  local longest = 0
  for _, l in ipairs(H.listLines(worst)) do longest = math.max(longest, #l) end
  check("listLines: at most 60 characters", longest <= 60, longest)
  check("usage names alerts", H.USAGE:find("card|alerts|radar", 1, true) ~= nil)
  check("listLines: 3 short lines", #H.listLines(c) == 3 and #H.listLines(c)[3] <= 60)
  ch, msg = H.command(c, "sparkles on")
  check("unknown element -> usage", not ch and msg:find("^Usage"))
  local c2 = H.deserialize(H.serialize(c))
  check("save/load round trip", c2.elements.radar.corner == "topright" and c2.colors.stranger == 0xFF00FF and
    c2.elements.messages.corner == "bottomright")
  ch = H.command(c, "reset")
  check("reset", ch and c.elements.radar.corner == "topleft" and next(c.colors) == nil)
end

do
  local c, w = H.deserialize(nil)
  check("missing file: defaults, no warning", c.elements.card.on and w == nil)
  c, w = H.deserialize('{ elements = { card = { on = false, corner = "topleft" } }, colors = {} }')
  check("old hud.cfg (no alerts entry): alerts default", w == nil and c.elements.alerts.on and
    c.elements.alerts.corner == "topright" and c.elements.card.on == false)
  c, w = H.deserialize("{{{ not lua")
  check("corrupt file: defaults + warning", c.elements.card.corner == "topright" and w ~= nil)
  c, w = H.deserialize('{ elements = { card = { on = false, corner = "nowhere" }, bogus = 1 }, colors = { route = "red", trusted = 255 } }')
  check("partly bad file: good parts kept", c.elements.card.on == false and c.elements.card.corner == "topright" and
    c.colors.trusted == 255 and c.colors.route == nil and w ~= nil)
end

do
  -- layout
  local c = H.new()
  local boxes = { status = { w = 44, h = 14 }, card = { w = 108, h = 45 }, radar = { w = 100, h = 35 },
    messages = { w = 200, h = 30 } }
  local pos = H.layout(c, boxes, 50)
  check("default: status at the top-left corner", pos.status.x == 0 and pos.status.y == 0 and pos.status.ax == 0)
  check("default: radar stacked under status", pos.radar.y == 14 and pos.radar.ay == 0)
  check("default: card top-right", pos.card.ax == 1 and pos.card.x == -108 and pos.card.y == 0)
  check("default: messages bottom centre above the hotbar", pos.messages.ax == 0.5 and pos.messages.ay == 1 and
    pos.messages.y == -80 and pos.messages.x == -100)
  H.command(c, "move card bottomright"); H.command(c, "move messages bottomright"); H.command(c, "move radar bottomright")
  pos = H.layout(c, boxes, 50)
  check("bottom stack: card lowest, just above the margin", pos.card.y == -50 - 45)
  check("bottom stack: radar above card", pos.radar.y == pos.card.y - 35)
  check("bottom stack: messages on top", pos.messages.y == pos.radar.y - 30)
  check("bottom right anchors", pos.card.ax == 1 and pos.card.ay == 1 and pos.messages.x == -200)
  local nb = { card = boxes.card, messages = boxes.messages }
  pos = H.layout(c, nb, 50)
  check("hidden elements leave no gap", pos.messages.y == -50 - 45 - 30)
end

print(("%d passed, %d failed"):format(pass, fail))
if fail == 0 then print("ALL TESTS PASSED") else print("SOME TESTS FAILED") end
return fail == 0
