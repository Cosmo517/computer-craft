-- Scenario 3: corrupt nav.db is backed up as nav.db.bad and we start empty.
local f = io.open(package.path:match("^(.-)/%?%.lua") .. "/nav.db", "wb")
f:write("{ nodes = { [1] = { x = 'oops' } } }")
f:close()
function SCENARIO()
  tick()
  check("bad file backed up", fs.exists("nav.db.bad"))
  check("original moved away", not fs.exists("nav.db"))
  wear("Steve", 0.3, 64, 0.3, 0)
  say("Steve", "!wp")
  tick(2)
  check("empty graph usable", chatHas("Steve", "Node 1 placed"), lastChat("Steve"))
  check("new nav.db saved", fs.exists("nav.db"))
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
