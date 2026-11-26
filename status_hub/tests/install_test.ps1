<#
  Tests for ..\..\install.ps1 (acceptance A19). Runs a COPY of the installer
  and its sources in a temp folder, against temp "computer" folders only.
  Never touches the repo's install-backups or any Minecraft folder.
  usage: powershell -NoProfile -ExecutionPolicy Bypass -File status_hub\tests\install_test.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("status_hub_install_test_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
if ($tmp -match 'PrismLauncher|\\saves\\|computercraft\\computer') { throw "refusing to test in $tmp" }
$repo = Join-Path $tmp 'repo'
$pass = 0; $fail = 0

function Check([string]$name, [bool]$cond, $detail = $null) {
  if ($cond) { $script:pass++; Write-Output "PASS $name" }
  else { $script:fail++; Write-Output ("FAIL $name" + $(if ($null -ne $detail) { "  ($detail)" } else { '' })) }
}

# fake repo: the installer plus the files it copies
foreach ($f in @('install.ps1', 'libs\notify.lua', 'libs\ButtonManager.lua', 'status_hub\hublib.lua', 'status_hub\startup.lua',
    'status_hub\status_hub.lua', 'status_hub\hubsend.lua', 'super_smelter\smelter.cfg', 'super_smelter\super_smelter.lua',
    'wool_farm\wool_farm.lua', 'player_info\player_info.lua')) {
  $dst = Join-Path $repo $f
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
  Copy-Item -LiteralPath (Join-Path $root $f) -Destination $dst
}
$inst = Join-Path $repo 'install.ps1'
$n = 0
function New-Computer { $script:n++; $d = Join-Path $tmp "computer\$script:n"; New-Item -ItemType Directory -Force -Path $d | Out-Null; return $d }
function Install([hashtable]$a) {
  try { $o = & $inst @a *>&1 | Out-String; return @{ ok = $true; out = $o } }
  catch { return @{ ok = $false; out = $_.Exception.Message } }
}
function Names([string]$d) { return @(Get-ChildItem -LiteralPath $d -Force | ForEach-Object { $_.Name } | Sort-Object) -join ',' }
function DirHash([string]$d) {
  return (@(Get-ChildItem -LiteralPath $d -Force -Recurse -File | Sort-Object FullName | ForEach-Object {
    $_.FullName.Substring($d.Length) + '=' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join ';')
}
function Order([string]$out) {
  return @($out -split "`r?`n" | Where-Object { $_ -match '^(new|updated|same|kept) +(\S+)' } | ForEach-Object { $Matches[2] }) -join ','
}
function Backups { $b = Join-Path $repo 'install-backups'; if (Test-Path $b) { return @(Get-ChildItem $b -Directory) } else { return @() } }

try {
  # --- no folder is ever assumed -----------------------------------------------------------
  $p = Start-Process powershell -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $inst, '-Program', 'hub') `
    -Wait -PassThru -NoNewWindow -RedirectStandardError (Join-Path $tmp 'err.txt') -RedirectStandardOutput (Join-Path $tmp 'out.txt')
  Check "no -ComputerDir: refused (mandatory, no default)" ($p.ExitCode -ne 0)
  $r = Install @{ Program = 'hub'; ComputerDir = (Join-Path $tmp 'does-not-exist') }
  Check "missing computer folder: refused" (-not $r.ok -and $r.out -match 'not found') $r.out
  Check "missing computer folder is not created" (-not (Test-Path (Join-Path $tmp 'does-not-exist')))

  # --- hub into an empty computer ----------------------------------------------------------
  $c = New-Computer
  $r = Install @{ Program = 'hub'; ComputerDir = $c; WhatIf = $true }
  Check "-WhatIf on an empty computer copies nothing" ($r.ok -and (Names $c) -eq '' -and (Backups).Count -eq 0) $r.out
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "hub installs" $r.ok $r.out
  Check "hub gets exactly its files" ((Names $c) -eq 'ButtonManager.lua,hublib.lua,notify.lua,startup.lua,status_hub.lua') (Names $c)
  Check "hub copy order, entry point last" ((Order $r.out) -eq 'notify.lua,ButtonManager.lua,hublib.lua,startup.lua,status_hub.lua') (Order $r.out)
  Check "files are the sources" ((Get-FileHash (Join-Path $c 'status_hub.lua')).Hash -eq (Get-FileHash (Join-Path $root 'status_hub\status_hub.lua')).Hash)
  Check "basehub.cfg reminder when missing" ($r.out -match 'Reminder: create basehub.cfg')
  Check "installer never creates basehub.cfg" (-not (Test-Path (Join-Path $c 'basehub.cfg')))
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "second run: all identical, nothing backed up" ($r.ok -and $r.out -match '0 copied, 5 unchanged, 0 backed up' -and (Backups).Count -eq 0) $r.out

  # --- data files, backups, -WhatIf with changes -----------------------------------------------
  $data = @{ 'hub_state' = '{ v = 1 }'; 'hub_state.tmp' = 't'; 'hub_state.bad' = 'b'; 'ui_state.dat' = 'u'; 'basehub.cfg' = '{ channel = 4210, key = "x" }';
    'basehub.cfg.bak' = 'old'; 'nav.db' = 'n'; 'radar.db.1' = 'r'; 'hud.cfg' = 'h'; 'visits.db' = 'v'; 'marks.txt' = 'm'; 'smelter.log' = 'l' }
  foreach ($k in $data.Keys) { Set-Content -LiteralPath (Join-Path $c $k) -Value $data[$k] -NoNewline }
  Set-Content -LiteralPath (Join-Path $c 'hublib.lua') -Value 'old hublib' -NoNewline
  Set-Content -LiteralPath (Join-Path $c 'startup.lua') -Value 'shell.run("mine")' -NoNewline
  $h0 = DirHash $c
  $r = Install @{ Program = 'hub'; ComputerDir = $c; WhatIf = $true; ReplaceStartup = $true }
  Check "-WhatIf with changes: nothing changed, no backups" ($r.ok -and (DirHash $c) -eq $h0 -and (Backups).Count -eq 0) $r.out
  Check "B1: -WhatIf -ReplaceStartup reports the startup.lua it would replace" ($r.out -match 'would update startup.lua') $r.out
  $r = Install @{ Program = 'hub'; ComputerDir = $c; WhatIf = $true }
  Check "B1: -WhatIf reports a changed file as an update, not 'same'" ($r.ok -and $r.out -match 'would update hublib.lua' -and
    $r.out -notmatch 'same +hublib.lua' -and $r.out -match 'same +notify.lua') $r.out
  Check "B1: -WhatIf warns about a different startup.lua" ($r.out -match 'kept +startup.lua: yours differs') $r.out
  Check "B1: -WhatIf data-file check still sees the data files" ($r.out -match 'Data files untouched: .*hub_state') $r.out
  Check "B1: still nothing changed" ((DirHash $c) -eq $h0 -and (Backups).Count -eq 0)
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "changed file updated" ($r.ok -and (Get-Content (Join-Path $c 'hublib.lua') -Raw) -ne 'old hublib') $r.out
  $b = Backups
  Check "old copy backed up to install-backups\<timestamp>-hub-<computer>" ($b.Count -eq 1 -and $b[0].Name -match '^\d{8}-\d{6}-hub-\d+$' -and
    (Get-Content (Join-Path $b[0].FullName 'hublib.lua') -Raw) -eq 'old hublib')
  $same = $true
  foreach ($k in $data.Keys) { if ((Get-Content -LiteralPath (Join-Path $c $k) -Raw) -ne $data[$k]) { $same = $false } }
  Check "all data files byte-identical" $same
  Check "no reminder when basehub.cfg exists" ($r.out -notmatch 'Reminder')
  Check "different non-empty startup.lua kept without -ReplaceStartup" ((Get-Content (Join-Path $c 'startup.lua') -Raw) -eq 'shell.run("mine")' -and $r.out -match 'ReplaceStartup')
  Remove-Item -Recurse -Force (Join-Path $repo 'install-backups')
  Start-Sleep -Milliseconds 1100
  $r = Install @{ Program = 'hub'; ComputerDir = $c; ReplaceStartup = $true }
  $b = Backups
  Check "-ReplaceStartup backs up then replaces" ($r.ok -and $b.Count -eq 1 -and (Get-Content (Join-Path $b[0].FullName 'startup.lua') -Raw) -eq 'shell.run("mine")' -and
    (Get-FileHash (Join-Path $c 'startup.lua')).Hash -eq (Get-FileHash (Join-Path $root 'status_hub\startup.lua')).Hash) $r.out

  # --- empty startup.lua, and a "startup" file or folder ---------------------------------------
  $c = New-Computer
  Set-Content -LiteralPath (Join-Path $c 'startup.lua') -Value "  `r`n `t" -NoNewline
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "whitespace-only startup.lua replaced without the switch" ((Get-FileHash (Join-Path $c 'startup.lua')).Hash -eq (Get-FileHash (Join-Path $root 'status_hub\startup.lua')).Hash) $r.out
  $c = New-Computer
  Set-Content -LiteralPath (Join-Path $c 'startup') -Value 'print("old style")' -NoNewline
  $r = Install @{ Program = 'hub'; ComputerDir = $c; ReplaceStartup = $true }
  Check "a file named startup: startup.lua skipped even with the switch" ($r.ok -and -not (Test-Path (Join-Path $c 'startup.lua')) -and
    (Get-Content (Join-Path $c 'startup') -Raw) -eq 'print("old style")' -and $r.out -match "named 'startup'") $r.out
  $c = New-Computer
  New-Item -ItemType Directory -Path (Join-Path $c 'startup') | Out-Null
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "a folder named startup: startup.lua skipped" ($r.ok -and -not (Test-Path (Join-Path $c 'startup.lua')) -and (Test-Path (Join-Path $c 'startup') -PathType Container)) $r.out

  # --- phase 1 installs of the other programs -----------------------------------------------------
  $c = New-Computer
  $r = Install @{ Program = 'smelter'; ComputerDir = $c }
  Check "smelter installs cleanly" $r.ok $r.out
  Check "smelter files" ((Names $c) -eq 'hubsend.lua,notify.lua,smelter.cfg,super_smelter.lua') (Names $c)
  Check "smelter order, entry last" ((Order $r.out) -eq 'notify.lua,hubsend.lua,smelter.cfg,super_smelter.lua') (Order $r.out)
  Check "missing smelter.cfg is copied" ((Get-FileHash (Join-Path $c 'smelter.cfg')).Hash -eq (Get-FileHash (Join-Path $root 'super_smelter\smelter.cfg')).Hash)
  Check "phase 1: missing startup.lua skipped" ($r.out -match 'startup.lua: not in this build')
  Check "phase 1: entry without notify is installed with a note" ($r.out -match 'sends no notifications yet')
  Set-Content -LiteralPath (Join-Path $c 'smelter.cfg') -Value 'my settings' -NoNewline
  Set-Content -LiteralPath (Join-Path $c 'smelter_state') -Value 's' -NoNewline
  $r = Install @{ Program = 'smelter'; ComputerDir = $c }
  Check "existing smelter.cfg byte-identical" ($r.ok -and (Get-Content (Join-Path $c 'smelter.cfg') -Raw) -eq 'my settings' -and $r.out -match 'kept +smelter.cfg') $r.out
  $c = New-Computer
  $r = Install @{ Program = 'wool'; ComputerDir = $c }
  Check "wool installs cleanly with exactly its files" ($r.ok -and (Names $c) -eq 'ButtonManager.lua,hubsend.lua,notify.lua,wool_farm.lua' -and
    (Order $r.out) -eq 'notify.lua,ButtonManager.lua,hubsend.lua,wool_farm.lua') $r.out
  $c = New-Computer
  $r = Install @{ Program = 'player_info'; ComputerDir = $c }
  Check "player_info installs cleanly with exactly its files" ($r.ok -and (Names $c) -eq 'hubsend.lua,notify.lua,player_info.lua' -and
    (Order $r.out) -eq 'notify.lua,hubsend.lua,player_info.lua') $r.out
  $c = New-Computer
  $r = Install @{ Program = 'hubsend'; ComputerDir = $c }
  Check "hubsend installs notify.lua then hubsend.lua" ($r.ok -and (Names $c) -eq 'hubsend.lua,notify.lua' -and (Order $r.out) -eq 'notify.lua,hubsend.lua') $r.out

  # --- B8: installs in the same second never share a backup folder --------------------------------------
  Remove-Item -Recurse -Force (Join-Path $repo 'install-backups') -ErrorAction SilentlyContinue
  $ca = New-Computer; $cb = New-Computer
  $okAll = $true
  foreach ($pair in @(@($ca, 'A1'), @($cb, 'B1'), @($ca, 'A2'))) {
    Set-Content -LiteralPath (Join-Path $pair[0] 'hubsend.lua') -Value $pair[1] -NoNewline
    $r = Install @{ Program = 'hubsend'; ComputerDir = $pair[0] }
    if (-not $r.ok) { $okAll = $false }
  }
  $texts = @(Backups | ForEach-Object { Get-Content -LiteralPath (Join-Path $_.FullName 'hubsend.lua') -Raw } | Sort-Object) -join ','
  Check "B8: one backup folder per install, none overwritten" ($okAll -and (Backups).Count -eq 3 -and $texts -eq 'A1,A2,B1') $texts
  Check "B8: backup folder names the computer folder" (@(Backups | Where-Object { $_.Name -match "-hubsend-$n(-\d+)?$" }).Count -ge 1)

  # --- B12: a folder in the way aborts before anything is copied ---------------------------------------
  $c = New-Computer
  New-Item -ItemType Directory -Path (Join-Path $c 'status_hub.lua') | Out-Null
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "B12: folder named like a file: aborts, nothing copied" (-not $r.ok -and $r.out -match 'in the way' -and (Names $c) -eq 'status_hub.lua') $r.out

  # --- a missing source aborts before anything is copied ---------------------------------------------
  Remove-Item (Join-Path $repo 'status_hub\hublib.lua')
  $c = New-Computer
  $r = Install @{ Program = 'hub'; ComputerDir = $c }
  Check "missing source: aborts, nothing copied" (-not $r.ok -and $r.out -match 'hublib.lua' -and (Names $c) -eq '') $r.out
}
finally {
  Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}
Write-Output "$pass passed, $fail failed"
if ($fail -eq 0) { Write-Output 'ALL TESTS PASSED' } else { exit 1 }
