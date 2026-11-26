-- strict.lua (copy of navhud/tests/sim/strict.lua, plus the test globals):
-- loaded last; any new global write or read of an undefined global is reported.
local known = {}
for k in pairs(_G) do known[k] = true end
known.SCENARIO, known.POST, known.MOCK_RUN = true, true, true
known.SIM, known.colors, known.colours = true, true, true
setmetatable(_G, {
  __newindex = function(t, k, v) if not known[k] then print("STRICT: global write " .. tostring(k)) end rawset(t, k, v) end,
  __index = function(_, k) if not known[k] then print("STRICT: undefined global read " .. tostring(k)) end return nil end,
})
