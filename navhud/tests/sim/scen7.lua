-- Scenario 7: no chat box at all. Replies still appear as HUD toasts.
-- (Commands are injected as chat events directly, as if they came from somewhere.)
MOCK.noChat = true
function SCENARIO()
  wear("Steve", 0.5, 64, 0.5, 0)
  tick()
  say("Steve", "!wp")
  tick()
  check("toast without chat box", newestToast() and newestToast():find("Node 1 placed"), newestToast())
  check("nothing sent to chat", #MOCK.chat == 0)
  local u = MOCK.updates
  tick(30)
  check("toast expired", el("hud.msg.1") == nil)
  check("updates only to show/remove the toast (1 removal)", MOCK.updates - u == 1, MOCK.updates - u)
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
