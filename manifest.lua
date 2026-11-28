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
-- programs: name = the program to run (its <name>.lua must be in files)
return {
    updater = { path = "updater/startup.lua", version = 1, size = 0 },

    files = {
        ["ButtonManager.lua"] = { path = "libs/ButtonManager.lua", version = 1, size = 0 },
        ["notify.lua"]        = { path = "libs/notify.lua", version = 1, size = 0 },
        ["wool_farm.lua"]     = { path = "wool_farm/wool_farm.lua", version = 1, size = 0 },
        ["super_smelter.lua"] = { path = "super_smelter/super_smelter.lua", version = 1, size = 0 },
        ["player_info.lua"]   = { path = "player_info/player_info.lua", version = 1, size = 0 },
        ["status_hub.lua"]    = { path = "status_hub/status_hub.lua", version = 1, size = 0 },
        ["hublib.lua"]        = { path = "status_hub/hublib.lua", version = 1, size = 0 },
        ["navhud.lua"]        = { path = "navhud/src/navhud.lua", version = 1, size = 0 },
        ["navlib.lua"]        = { path = "navhud/src/navlib.lua", version = 1, size = 0 },
        ["navstore.lua"]      = { path = "navhud/src/navstore.lua", version = 1, size = 0 },
        ["radarlib.lua"]      = { path = "navhud/src/radarlib.lua", version = 1, size = 0 },
        ["sitelib.lua"]       = { path = "navhud/src/sitelib.lua", version = 1, size = 0 },
        ["hudcfg.lua"]        = { path = "navhud/src/hudcfg.lua", version = 1, size = 0 },
        ["visitlib.lua"]      = { path = "navhud/src/visitlib.lua", version = 1, size = 0 },
    },

    configs = {
        ["wool.cfg"]    = { path = "wool_farm/wool.cfg", size = 0, fill = true },
        ["smelter.cfg"] = { path = "super_smelter/smelter.cfg", size = 0 },
        ["player_info.cfg"] = { path = "player_info/player_info.cfg", size = 0 },
    },

    programs = {
        wool_farm     = { files = { "ButtonManager.lua", "wool_farm.lua" }, configs = { "wool.cfg" } },
        super_smelter = { files = { "super_smelter.lua" }, configs = { "smelter.cfg" } },
        player_info   = { files = { "player_info.lua" }, configs = { "player_info.cfg" } },
        status_hub    = { files = { "notify.lua", "ButtonManager.lua", "hublib.lua", "status_hub.lua" } },
        navhud        = { files = { "navlib.lua", "navstore.lua", "radarlib.lua", "sitelib.lua", "hudcfg.lua",
                                    "visitlib.lua", "navhud.lua" } },
    },
}
