-- Scenario 8: chat sends are main-thread calls that block one game tick, and
-- timer events that fire meanwhile are lost (real CC). 200 s of fake time.
-- Uses the real 17-node graph (copied into sim/).
MOCK.mainThread = true
MOCK.chatInterval = 2.5
MOCK.blockSecs = tonumber(rawget(_G, "BLOCK_SECS")) or 0.3 -- a laggy server tick: the send outlasts the pending timer
local P = "GammerPro2000"
function SCENARIO()
  wear(P, 214.5, 63, -110.5, 0) -- the V's apex; storage is 15 m away
  tick(2)
  say(P, "!nav storage")
  tick(4)
  check("navigating", count("nav.seg.") > 0)
  MOCK.trackGaps = true
  local frozenAt
  -- every 3 s a command, typed just before the next 0.25 s timer is due
  for i = 1, 66 do
    wait(0.22)
    say(P, i % 2 == 0 and "!nav status" or "!nav list")
    wait(2.78)
    if not frozenAt and os.clock() - MOCK.lastUpdateAt > 0.5 then frozenAt = os.clock() - 2.78 end
  end
  local gap = math.max(MOCK.maxUpdateGap or 0, os.clock() - MOCK.lastUpdateAt)
  MOCK.trackGaps = false
  if frozenAt then print(("  FROZE: no frame since about t=%.2f (the command sent then)"):format(frozenAt)) end
  print(("  fake time %.1f s, chat sent %d, blocking calls %d, max gap between frames %.2f s, pending timers %d")
    :format(os.clock(), #MOCK.chat, MOCK.blockedCalls or 0, gap, MOCK.pendingTimers()))
  check("chat sends really blocked (in their own coroutine)", (MOCK.blockedCalls or 0) >= 60, MOCK.blockedCalls)
  check("frames kept coming: max gap <= 0.5 s over 200 s", gap <= 0.5 + 1e-9, gap)
  check("always a pending timer", MOCK.pendingTimers() >= 1)

  say(P, "!nav off")
  wait(0.5)
  check("!nav off cleared the route", count("nav.seg.") == 0)
  say(P, "!nav edit on")
  wait(0.5)
  check("edit on drew boxes", count("nav.edit.box.") > 0)
  wait(5)  -- chat box ready again, so the next reply is really sent
  wait(0.22)
  local sent = #MOCK.chat
  say(P, "!nav edit off")
  wait(0.6)
  check("a reply was sent just now", #MOCK.chat > sent)
  check("edit off removed every edit element within a tick of that send", count("nav.edit.") == 0 and el("hud.edit") == nil,
    count("nav.edit."))
  wait(2.2)
  say(P, "!nav storage")
  wait(0.6)
  check("!nav storage draws a route afterwards", count("nav.seg.") > 0)

  -- watchdog: every pending timer lost (any cause); the next event recovers
  MOCK.dropAllTimers()
  wait(3)
  local u = MOCK.updates
  say(P, "!nav status")
  wait(0.6)
  check("watchdog: frames resume after all timers were lost", MOCK.updates > u + 1, MOCK.updates - u)
  check("watchdog: a timer is pending again", MOCK.pendingTimers() >= 1)
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
