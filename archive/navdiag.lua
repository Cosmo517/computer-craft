-- Why does navhud show nothing? Isolates what differs from drawtest.
-- Stop navhud first (Ctrl+T), then run:  navdiag
-- Stand on flat floor, look at the floor ahead. Answers go to navdiag_results.txt.

local ar = peripheral.find("ar_controller")
assert(ar, "no ar_controller")
local OUT = "navdiag_results.txt"
local function log(s) local f = fs.open(OUT, "a"); f.writeLine(s); f.close() end
local function ask(q)
  write("  ? " .. q .. " ")
  local a = read()
  log("Q: " .. q); log("A: " .. a)
end
local function step(title, what)
  print(); print("== " .. title); print("  " .. what); log("\n== " .. title)
end

log("---------- navdiag run " .. os.date("%H:%M:%S") .. " ----------")
local w = ar.getWearers()[1]
assert(w, "no wearer")
log(("wearer %s at %.1f %.1f %.1f eyeY %.2f yaw %.0f"):format(w.name, w.x, w.y, w.z, w.eyeY, w.yaw))
local lx, lz = w.lookX, w.lookZ
local len = math.sqrt(lx * lx + lz * lz); lx, lz = lx / len, lz / len
local fy = math.floor(w.y + 0.01)

ar.clear(); ar.update(); sleep(0.5)

step("A. 2D text, plain ids", "Expect two lines of text top-left: 'A1 plain' and 'A2 plain'.")
ar.drawText2D("a1", 0xFFFFFFFF, 4, 4, "A1 plain", false)
ar.drawText2D("a2", 0xFFFFFF55, 4, 16, "A2 plain", false)
ar.update()
ask("Do you see A1 and A2? (y/n)")

step("B. 2D text, dotted ids (like navhud)", "Expect 'B1 dotted' and 'B2 dotted' below them.")
ar.drawText2D("hud.status", 0xFFFFFFFF, 4, 40, "B1 dotted", false)
ar.drawText2D("hud.card.l1", 0xFFFFFF55, 4, 52, "B2 dotted", false)
ar.update()
ask("Do you see B1 and B2? (y/n)")

step("C. After setLabel('NavHUD')", "Label set, then another update. Expect 'C1' at y=76 AND A/B still there.")
ar.setLabel("NavHUD")
ar.drawText2D("c1", 0xFF55FF55, 4, 76, "C1 after setLabel", false)
ar.update()
ask("Do you see C1 and are A/B still visible? (y/n)")

step("D. 3D lines on the floor ahead", "Green line (plain id) and yellow line (dotted id), side by side on the floor, 2 to 8 blocks ahead.")
local function at(f, s, up) return w.x + lx * f + (-lz) * s, fy + up, w.z + lz * f + lx * s end
local x1, y1, z1 = at(2, -0.7, 0.1)
local x2, y2, z2 = at(8, -0.7, 0.1)
ar.drawLine3D("d1", 0xFF00FF00, x1, y1, z1, x2, y2, z2)
x1, y1, z1 = at(2, 0.7, 0.1)
x2, y2, z2 = at(8, 0.7, 0.1)
ar.drawLine3D("nav.seg.1", 0xFFFFFF00, x1, y1, z1, x2, y2, z2)
ar.update()
ask("Which lines do you see: green, yellow, both, none?")

step("E. Fading alpha (navhud's route style)", "Magenta line pieces fading out, 2 to 12 blocks ahead, centred.")
for i = 1, 5 do
  local a = math.floor(0xFF - (0xFF - 0x40) * (i - 1) / 4 + 0.5)
  local ax, ay, az = at(2 + (i - 1) * 2, 0, 0.1)
  local bx, by, bz = at(4 + (i - 1) * 2, 0, 0.1)
  ar.drawLine3D("nav.seg." .. (i + 1), a * 0x1000000 + 0xFF00FF, ax, ay, az, bx, by, bz)
end
ar.update()
ask("Do you see the magenta fading line? (y/n)")

step("F. Billboard label + pole at a destination", "White text 'DEST - 12m' about 10 blocks ahead, and a tall green pole.")
local tx, ty, tz = at(10, 0, 0)
ar.drawText3D("nav.dest.label", 0xFFFFFFFF, tx, ty + 2.2, tz, 0, 0, 1, "DEST - 12m", true)
ar.setBillboard("nav.dest.label", true)
ar.drawLine3D("nav.dest.pole", 0xFF00FF00, tx, ty + 0.1, tz, tx, ty + 4, tz)
ar.update()
ask("Do you see the label and the pole? (label/pole/both/none)")

step("G. Rapid updates like navhud (4/s for 8 s, redrawing the same ids)", "Watch whether everything above stays visible or flickers away.")
local t0 = os.clock()
local n = 0
while os.clock() - t0 < 8 do
  ar.drawText2D("hud.status", 0xFFFFFFFF, 4, 40, "B1 dotted " .. n, false)
  ar.delete("does.not.exist")
  ar.update()
  n = n + 1
  sleep(0.25)
end
ask("During the 8 seconds, did anything vanish or flicker? What?")

ar.clear(); ar.update()
print("\nDone. Results in " .. OUT)
