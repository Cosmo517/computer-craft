"""Run a CC Lua program under real Lua 5.1 (lupa) with a tiny CC shim.
usage: python run_lua.py <computer_dir> <program.lua> [extra_shim.lua ...]

Copy of navhud/tests/sim/run_lua.py (NavHUD is a separate repo and is not
changed in phase 1) with the two shim additions the status hub spec asks for:
  * textutils.serialise / unserialise aliases (CC has both spellings)
  * serialising a table that appears twice is an error, as in CC:Tweaked
"""
import sys, os
if os.environ.get('LUA_ENGINE') == 'luajit':
    import lupa.luajit21 as lupa
else:
    import lupa.lua51 as lupa

comp_dir, prog = sys.argv[1], sys.argv[2]
extras = sys.argv[3:]
lua = lupa.LuaRuntime(unpack_returned_tuples=True)

SHIM = r'''
local dir = ...
package.path = dir .. "/?.lua;" .. package.path
textutils = {}
local function ser(v, indent, seen)
  local t = type(v)
  if t == "table" then
    if seen[v] then error("Cannot serialize table with repeated entries", 0) end
    seen[v] = true
    local parts = {}
    for k, val in pairs(v) do
      local key
      if type(k) == "string" and k:match("^[%a_][%w_]*$") then key = k
      else key = "[" .. ser(k, "", seen) .. "]" end
      parts[#parts + 1] = indent .. "  " .. key .. " = " .. ser(val, indent .. "  ", seen) .. ","
    end
    if #parts == 0 then return "{}" end
    return "{\n" .. table.concat(parts, "\n") .. "\n" .. indent .. "}"
  elseif t == "string" then return string.format("%q", v)
  elseif t == "number" then return string.format("%.17g", v)
  elseif t == "boolean" or t == "nil" then return tostring(v)
  else error("Cannot serialize type " .. t, 0) end
end
function textutils.serialize(v) return ser(v, "", {}) end
function textutils.unserialize(s)
  if type(s) ~= "string" then error("bad argument #1 (string expected)", 2) end
  local f = loadstring("return " .. s, "unserialize")
  if not f then return nil end
  setfenv(f, {})
  local ok, r = pcall(f)
  if ok then return r end
  return nil
end
textutils.serialise = textutils.serialize
textutils.unserialise = textutils.unserialize
os.epoch = function() return math.floor(os.clock() * 1000) end
'''
lua.execute(SHIM, comp_dir.replace("\\", "/"))
for extra in extras:
    with open(extra, encoding="utf-8") as f:
        lua.execute(f.read())
with open(os.path.join(comp_dir, prog), encoding="utf-8") as f:
    src = f.read()
fn = lua.eval("function(src, name) local f, e = loadstring(src, '@' .. name); if not f then error(e) end; if MOCK_RUN then return MOCK_RUN(f) end; return f() end")
result = fn(src, prog)
lua.execute("if POST then POST() end")
print("[runner] program returned:", result)
