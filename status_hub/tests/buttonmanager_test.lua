-- buttonmanager_test.lua: the optional list itemColors[index] and that lists without it draw as before.
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")
local check = SIM.check
local BM = require("ButtonManager")

local M = SIM.newMonitor(20, 6)
M.api.setTextScale(0.5)
BM.init(M.api, {
    { id = "plain", type = "list", x1 = 1, y1 = 1, x2 = 10, y2 = 3, items = { "a", "b", "c" } },
    { id = "col", type = "list", x1 = 11, y1 = 1, x2 = 20, y2 = 3, items = { "r", "w", "g" },
      itemColors = { colors.red, nil, colors.green } },
    { id = "themed", type = "list", x1 = 1, y1 = 4, x2 = 10, y2 = 6, items = { "t" }, itemTextColor = colors.yellow,
      itemColors = {} },
})
BM.drawAll()
check("list without itemColors: default white text", M.fg[1][1] == colors.white and M.fg[2][1] == colors.white)
check("itemColors[1] = red", M.fg[1][11] == colors.red and M.row(1):sub(11, 11) == "r")
check("missing entry falls back to the list colour", M.fg[2][11] == colors.white)
check("itemColors[3] = green", M.fg[3][11] == colors.green)
check("empty itemColors keeps itemTextColor", M.fg[4][1] == colors.yellow)
BM.updateControl("col", { selected = 1 })
check("selected row uses the selected colours", M.fg[1][11] == colors.black and M.bg[1][11] == colors.lightBlue)
BM.updateControl("col", { itemColors = { colors.orange, colors.orange, colors.orange }, selected = 3 })
check("updateControl changes row colours", M.fg[1][11] == colors.orange and M.fg[2][11] == colors.orange)
local items = {}
local cols = {}
for i = 1, 10 do items[i] = "row" .. i; cols[i] = (i % 2 == 0) and colors.red or colors.lime end
BM.updateControl("plain", { items = items, itemColors = cols })
check("scrolling list: colour follows the item index", M.row(2):sub(1, 4) == "row1" and M.fg[2][1] == colors.lime)
BM.scrollList("plain", 1)
check("after scroll", M.row(2):sub(1, 4) == "row2" and M.fg[2][1] == colors.red)
SIM.done()
