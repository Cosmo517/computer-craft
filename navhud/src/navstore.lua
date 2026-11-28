-- version: 1
-- navstore: NavHUD's file handling (safe writes, loading with recovery, backups).
-- Uses the CC fs API only; what the files contain is up to the callers.

local store = {}

-- Write text to a temp file, then swap it in. If writing fails (e.g. the disk
-- is full) the old file is left untouched. Returns true or false + error.
function store.writeSafe(path, text)
  local tmp = path .. ".tmp"
  local ok, err = pcall(function()
    local f = fs.open(tmp, "w")
    if not f then error("could not open " .. tmp, 0) end
    local wok, werr = pcall(f.write, text)
    f.close()
    if not wok then error(werr, 0) end
  end)
  if not ok then pcall(fs.delete, tmp); return false, err end
  if fs.exists(path) then fs.delete(path) end
  fs.move(tmp, path)
  return true
end

-- writeSafe that prints a warning on failure. Returns true/false.
function store.save(path, text)
  local ok, err = store.writeSafe(path, text)
  if not ok then print("WARNING: " .. path .. " save failed (" .. tostring(err) .. "); old file kept") end
  return ok
end

-- Whole file as text, or nil. A crash between delete and move in writeSafe
-- leaves only the temp file: that is used.
function store.read(path)
  if not fs.exists(path) and fs.exists(path .. ".tmp") then fs.move(path .. ".tmp", path) end
  if not fs.exists(path) then return nil end
  local f = fs.open(path, "r")
  local text = f and f.readAll()
  if f then f.close() end
  return text
end

-- Load path through parse(text) -> value or nil, err. Missing: fresh().
-- Unreadable: moved to path.bad, then fresh().
-- Returns value, message, status ("loaded" / "missing" / "bad").
function store.load(path, parse, fresh)
  local text = store.read(path)
  if text == nil then return fresh(), "no " .. path .. " yet", "missing" end
  local v, err = parse(text)
  if v then return v, "loaded " .. path, "loaded" end
  local bad = path .. ".bad"
  if fs.exists(bad) then fs.delete(bad) end
  fs.move(path, bad)
  return fresh(), path .. " was unreadable (" .. tostring(err) .. "), moved to " .. bad, "bad"
end

-- Like load, but an unreadable file is replaced by the newest readable
-- backup (path.bak1..bakN) if there is one. Returns value, message, status.
function store.loadWithBackups(path, parse, fresh, backups)
  local v, msg, status = store.load(path, parse, fresh)
  if status ~= "bad" then return v, msg, status end
  for i = 1, backups do
    local bak = path .. ".bak" .. i
    local text = fs.exists(bak) and store.read(bak)
    local bv = text and parse(text)
    if bv then
      fs.copy(bak, path)
      return bv, msg .. "; restored from " .. bak, "restored"
    end
  end
  return v, msg .. ", starting empty", "bad"
end

-- Rolling backups of a good file: bak1 is the newest copy.
function store.rotateBackups(path, n)
  local ok, err = pcall(function()
    for i = n, 2, -1 do
      local older, newer = path .. ".bak" .. i, path .. ".bak" .. (i - 1)
      if fs.exists(newer) then
        if fs.exists(older) then fs.delete(older) end
        fs.move(newer, older)
      end
    end
    local b1 = path .. ".bak1"
    if fs.exists(b1) then fs.delete(b1) end
    fs.copy(path, b1)
  end)
  if not ok then print("WARNING: backup failed: " .. tostring(err)) end
end

return store
