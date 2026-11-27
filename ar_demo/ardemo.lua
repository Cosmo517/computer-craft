-- Simple CC: AR demo: lines, boxes, items and billboard text.
-- Needs an AR Controller next to the computer, and linked goggles being worn.
-- Run:  ardemo      (stop navhud first: this clears the controller)

local ar = peripheral.find("ar_controller")
assert(ar, "No ar_controller found.")

-- Flips 3D text. If the text is invisible or upside down, change to 0.
local TEXT_XROT = 180

-- Colours are 0xAARRGGBB. AA is opacity and must not be 00.
local RED, GREEN, YELLOW, WHITE = 0xFFFF4040, 0xFF40FF40, 0xFFFFFF40, 0xFFFFFFFF

-- Each element needs a unique id. Drawing the same id again replaces it.
-- Positions are world coordinates (the same as F3).

local function line(id, color, x1, y1, z1, x2, y2, z2)
  ar.drawLine3D(id, color, x1, y1, z1, x2, y2, z2)
end

-- Wireframe box: x,y,z is the lowest corner, w,h,d are the sizes.
local function box(id, color, x, y, z, w, h, d)
  local function corner(i)
    return x + (i % 2) * w, y + (math.floor(i / 2) % 2) * h, z + math.floor(i / 4) * d
  end
  local edges = { {0,1},{2,3},{4,5},{6,7}, {0,2},{1,3},{4,6},{5,7}, {0,4},{1,5},{2,6},{3,7} }
  for n, e in ipairs(edges) do
    local x1, y1, z1 = corner(e[1])
    line(id .. "." .. n, color, x1, y1, z1, corner(e[2]))
  end
end

-- Item model that turns to face you. name is e.g. "minecraft:diamond".
local function item(id, name, x, y, z, size)
  ar.drawItemIcon3D(id, x, y, z, 0, 0, size or 1, name)
  ar.setBillboard(id, true)
end

-- Text that turns to face you.
local function text(id, str, color, x, y, z, size)
  ar.drawText3D(id, color, x, y, z, TEXT_XROT, 0, size or 2, str, true)
  ar.setBillboard(id, true)
end

---------------------------------------------------------------------------
-- Demo: draws everything a few blocks in front of you.
---------------------------------------------------------------------------
local p = ar.getWearers()[1]
assert(p, "Nobody is wearing linked goggles.")

-- Flat "forward" direction from where you are looking.
local fx, fz = -math.sin(math.rad(p.yaw)), math.cos(math.rad(p.yaw))
local function at(forward, right, up)
  return p.x + fx * forward - fz * right, p.y + up, p.z + fz * forward + fx * right
end

ar.clear()

-- Line on the floor, pointing away from you.
local x1, y1, z1 = at(2, 0, 0.1)
line("floor", GREEN, x1, y1, z1, at(8, 0, 0.1))

-- 1x1x1 box on the left.
local x, y, z = at(5, -2, 0)
box("box", RED, x - 0.5, y, z - 0.5, 1, 1, 1)

-- Item floating on the right.
x, y, z = at(5, 2, 1)
item("gem", "minecraft:diamond", x, y, z)

-- Billboard text above each of them.
x, y, z = at(5, -2, 1.5)
text("boxLabel", "Box", YELLOW, x, y, z)
x, y, z = at(5, 2, 1.8)
text("gemLabel", "Diamond", WHITE, x, y, z)

ar.update() -- nothing shows until this is called

print("Drawn. Press Enter to clear.")
read()
ar.clear()
ar.update()
