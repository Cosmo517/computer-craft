-- loaded last: any new global write or read of an undefined global during the program is an error
local known = {}
for k in pairs(_G) do known[k] = true end
known.SCENARIO, known.POST, known.MOCK_RUN = true, true, true
setmetatable(_G, {
  __newindex = function(t, k, v) print("STRICT: global write " .. tostring(k)); rawset(t, k, v) end,
  __index = function(_, k) if not known[k] then print("STRICT: undefined global read " .. tostring(k)) end return nil end,
})
