-- Scenario 6: a slow chat box (one message per 2.5 s) and 10 commands in 5 s.
-- Chat must never deliver stale or out-of-order replies; the HUD toast must always be current.
MOCK.chatInterval = 2.5
NAVHUD_DEBUG = {}
local P = "Steve"
function SCENARIO()
  wear(P, 0.5, 64, 0.5, 0)
  tick()
  local cmdTime = {}
  local toastOk = true
  for k = 1, 10 do
    cmdTime[k] = os.clock()
    say(P, "!dest remove name" .. k)
    tick(2) -- 0.5 s between commands
    local t = newestToast()
    if not (t and t:find("'name" .. k .. "'")) then toastOk = false; print("  toast after cmd " .. k .. ": " .. tostring(t)) end
  end
  check("toast always shows the newest reply", toastOk)
  check("toast shows at most 3 lines", el("hud.msg.4") == nil and el("hud.msg.3") ~= nil)
  check("toast panel anchored bottom-centre", el("hud.msg.bg") and el("hud.msg.bg").anchor[1] == 0.5 and el("hud.msg.bg").anchor[2] == 1)
  tick(40) -- 10 s: let chat drain and toasts expire

  local lastK, ordered, fresh = 0, true, true
  for _, m in ipairs(MOCK.chat) do
    local k = tonumber(m.msg:match("'name(%d+)'"))
    if k then
      if k <= lastK then ordered = false end
      lastK = k
      local age = m.t - cmdTime[k]
      if age > 4 + 1e-9 then fresh = false; print("  stale: name" .. k .. " age " .. age) end
      print(("  chat t=%.2f  reply to command %d (%.2f s after it)"):format(m.t, k, age))
    end
  end
  check("some chat replies were delivered", #MOCK.chat >= 2, #MOCK.chat)
  check("chat replies in command order (no stale out-of-order)", ordered)
  check("no chat reply older than 4 s when sent", fresh)
  local maxAge = 0
  for _, a in ipairs(NAVHUD_DEBUG.sentAges or {}) do maxAge = math.max(maxAge, a) end
  check("program's own send ages <= 4 s", maxAge <= 4 + 1e-9, maxAge)
  check("chat queue never exceeded 2", (NAVHUD_DEBUG.maxQueue or 0) <= 2, NAVHUD_DEBUG.maxQueue)
  check("the last command's reply reached chat", lastK == 10, lastK)
  check("toasts expired", el("hud.msg.1") == nil and el("hud.msg.bg") == nil)
  local u = MOCK.updates
  tick(8)
  check("idle after toasts expire: no updates", MOCK.updates == u, MOCK.updates - u)

  -- help: one message per command, to the asker only, none on the shared HUD,
  -- all delivered despite the slow chat box
  wear("Alex", 5.5, 64, 5.5, 0)
  local before = #MOCK.chat
  say(P, "!nav help")
  tick(2)
  check("help is not shown on the HUD", el("hud.msg.1") == nil)
  say(P, "!nav status") -- an ordinary reply is not held up behind the help
  tick(24)
  local gotStatus = false
  for i = before + 1, #MOCK.chat do if MOCK.chat[i].msg:find("nodes, ") then gotStatus = true end end
  check("a reply during help still arrives", gotStatus)
  tick(320) -- 80 s
  local lines, onlyAsker, oneEach = 0, true, true
  for i = before + 1, #MOCK.chat do
    local m = MOCK.chat[i]
    if m.msg:find("^!") then
      lines = lines + 1
      if m.user ~= P then onlyAsker = false end
      if select(2, m.msg:gsub("!%a+ ", "")) > 1 then oneEach = false end
    end
  end
  check("every help line delivered once", lines == 23, lines)
  check("help went only to the asker", onlyAsker)
  check("one command per message", oneEach)
  unwear("Alex")

  -- two wearers: toasts carry the player's name
  wear("Alex", 5.5, 64, 5.5, 0)
  say(P, "!nav status")
  tick(1)
  check("toast prefixed with name when 2 wearers", newestToast() and newestToast():find("^Steve: "), newestToast())
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
