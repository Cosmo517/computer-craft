-- Auto-start the base status hub when this computer boots (or its chunk reloads).
-- If the hub crashes it is restarted after 5 s. Ctrl+T stops it for good
-- (until the next boot). To disable auto-start, rename or delete this file.
while true do
  if shell.run("status_hub") then break end -- normal exit (Ctrl+T): don't restart
  print("status_hub stopped with an error. Restarting in 5 s (Ctrl+T to cancel).")
  sleep(5)                                    -- Ctrl+T here also ends this loop
end
