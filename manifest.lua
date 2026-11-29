-- manifest.lua: what the updater (updater/startup.lua) installs. Data only.
--
-- Edit the lists by hand (see README.md, "Changing programs"). Do NOT edit
-- version or size: tools/release.ps1 copies them from each file's
-- "-- version: N" header (and its size) when it releases. Keep every entry
-- on one line.
--
-- files:    program files, always replaced by a newer release (name = file
--           name on the computer, path = path in this repo)
-- configs:  downloaded only when missing, never overwritten (no version);
--           fill = true: the program cannot run until it is filled in, so
--           the updater tells the user to edit it when it creates one
-- programs: name = the program to run (its <name>.lua must be in files);
--           basehub = true: it sends base alerts, so the updater offers to
--           create basehub.cfg when there is none
return {
    updater = { path = "updater/startup.lua", version = 1, size = 21304 },

    files = {
        ["ButtonManager.lua"] = { path = "libs/ButtonManager.lua", version = 1, size = 64075 },
        ["notify.lua"]        = { path = "libs/notify.lua", version = 1, size = 9131 },
        ["wool_farm.lua"]     = { path = "wool_farm/wool_farm.lua", version = 1, size = 68744 },
        ["super_smelter.lua"] = { path = "super_smelter/super_smelter.lua", version = 1, size = 78121 },
        ["player_info.lua"]   = { path = "player_info/player_info.lua", version = 1, size = 35587 },
        ["hublib.lua"]        = { path = "status_hub/hublib.lua", version = 1, size = 24174 },
        ["hubapp.lua"]        = { path = "status_hub/hubapp.lua", version = 1, size = 0 },
        ["hubui.lua"]         = { path = "status_hub/hubui.lua", version = 1, size = 0 },
        ["navhud.lua"]        = { path = "navhud/src/navhud.lua", version = 1, size = 77954 },
        ["navlib.lua"]        = { path = "navhud/src/navlib.lua", version = 1, size = 31914 },
        ["navstore.lua"]      = { path = "navhud/src/navstore.lua", version = 1, size = 3249 },
        ["radarlib.lua"]      = { path = "navhud/src/radarlib.lua", version = 1, size = 15833 },
        ["sitelib.lua"]       = { path = "navhud/src/sitelib.lua", version = 1, size = 7578 },
        ["hudcfg.lua"]        = { path = "navhud/src/hudcfg.lua", version = 1, size = 7329 },
        ["visitlib.lua"]      = { path = "navhud/src/visitlib.lua", version = 1, size = 4917 },
        ["tree_farm.lua"]     = { path = "tree_farm/tree_farm.lua", version = 1, size = 0 },
    },

    configs = {
        ["wool.cfg"]    = { path = "wool_farm/wool.cfg", size = 733, fill = true },
        ["smelter.cfg"] = { path = "super_smelter/smelter.cfg", size = 3430 },
        ["player_info.cfg"] = { path = "player_info/player_info.cfg", size = 919 },
        ["tree_farm.cfg"]   = { path = "tree_farm/tree_farm.cfg", size = 0 },
    },

    programs = {
        wool_farm     = { basehub = true, files = { "notify.lua", "ButtonManager.lua", "wool_farm.lua" },
                          configs = { "wool.cfg" } },
        super_smelter = { basehub = true, files = { "notify.lua", "super_smelter.lua" }, configs = { "smelter.cfg" } },
        player_info   = { basehub = true, files = { "notify.lua", "player_info.lua" }, configs = { "player_info.cfg" } },
        navhud        = { basehub = true, files = { "notify.lua", "ButtonManager.lua", "hublib.lua", "hubapp.lua",
                                    "hubui.lua", "navlib.lua", "navstore.lua", "radarlib.lua", "sitelib.lua",
                                    "hudcfg.lua", "visitlib.lua", "navhud.lua" } },
        tree_farm     = { basehub = true, files = { "notify.lua", "tree_farm.lua" }, configs = { "tree_farm.cfg" } },
    },
}
