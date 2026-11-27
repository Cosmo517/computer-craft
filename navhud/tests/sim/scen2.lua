-- Scenario 2: reload the nav.db written by scenario 1; chat box found by the type scan.
MOCK.hideChatType = true
function SCENARIO()
  wear("steve", 0.3, 64, 0.3, 270) -- lower-case wearer name: matching must be case-insensitive
  tick()
  say("Steve", "!nav Storage")
  tick(2)
  check("reloaded graph navigates", chatHas("Steve", "Navigating to Storage"), lastChat("Steve"))
  check("route drawn after reload", count("nav.seg.") > 0)
  say("Steve", "!nav list")
  tick(2)
  check("reloaded dests", chatHas("Steve", "Destinations: Storage$"), lastChat("Steve"))
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
