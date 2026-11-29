<#
  Tests for ..\release.ps1. Builds a throw-away git repo in a temp folder
  (a copy of manifest.lua, the release script and every file the manifest
  lists) with a local bare repo as its "origin", and runs the COPY of the
  script there. Never touches this repo, its remotes or GitHub.
  usage: powershell -NoProfile -ExecutionPolicy Bypass -File tools\tests\release_test.ps1
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("release_test_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
if ($tmp -match 'PrismLauncher|\\saves\\|computercraft\\computer') { throw "refusing to test in $tmp" }
$remote = Join-Path $tmp 'remote.git'
$work = Join-Path $tmp 'work'
$pass = 0; $fail = 0
$utf8 = New-Object Text.UTF8Encoding $false

function Check([string]$name, [bool]$cond, $detail = $null) {
  if ($cond) { $script:pass++; Write-Output "PASS $name" }
  else { $script:fail++; Write-Output ("FAIL $name" + $(if ($null -ne $detail) { "  ($detail)" } else { '' })) }
}
function G {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $o = & git @args 2>&1 } finally { $ErrorActionPreference = $old }
  if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' '): $($o -join ' ')" }
  return @($o | ForEach-Object { "$_" })
}
function Try-G {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $o = & git @args 2>&1 } finally { $ErrorActionPreference = $old }
  if ($LASTEXITCODE -ne 0) { return $null }
  return @($o | ForEach-Object { "$_" })
}
function Release([switch]$Dry, [switch]$Skip) {
  $a = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $work 'tools\release.ps1'))
  if ($Dry) { $a += '-DryRun' }
  if ($Skip) { $a += '-SkipLuaChecks' }
  $out = Join-Path $tmp 'out.txt'; $err = Join-Path $tmp 'err.txt'
  $p = Start-Process powershell -ArgumentList $a -Wait -PassThru -NoNewWindow -WorkingDirectory $work `
    -RedirectStandardOutput $out -RedirectStandardError $err
  $text = (Get-Content -LiteralPath $out -Raw) + (Get-Content -LiteralPath $err -Raw)
  return @{ code = $p.ExitCode; out = "$text" }
}
function RemoteRef([string]$b) { $r = Try-G -C $remote rev-parse -q --verify "refs/heads/$b"; if ($r) { return @($r)[0] } return '' }
function Head { return @(G -C $work rev-parse HEAD)[0] }
function Clean { return @(G -C $work status --porcelain).Count -eq 0 }
function Write-File([string]$rel, [string]$text) { [IO.File]::WriteAllText((Join-Path $work $rel), $text, $utf8) }
function Read-File([string]$rel) { return [IO.File]::ReadAllText((Join-Path $work $rel), $utf8) }
function Set-Header([string]$rel, [string]$header) {
  $t = Read-File $rel
  Write-File $rel ($header + $t.Substring($t.IndexOf("`n")))
}
function Commit([string]$msg) { G -C $work add -A | Out-Null; G -C $work commit -q -m $msg | Out-Null }
# version and size the remote's release manifest lists for a path
function Released([string]$path) {
  $m = (Try-G -C $remote show "release:manifest.lua") -join "`n"
  $re = 'path\s*=\s*"' + [regex]::Escape($path) + '"\s*,\s*version\s*=\s*(\d+)\s*,\s*size\s*=\s*(\d+)'
  if ($m -match $re) { return "$($Matches[1])/$($Matches[2])" }
  return ''
}
function ReleasedConfig([string]$path) {
  $m = (Try-G -C $remote show "release:manifest.lua") -join "`n"
  if ($m -match ('path\s*=\s*"' + [regex]::Escape($path) + '"\s*,\s*size\s*=\s*(\d+)')) { return $Matches[1] }
  return ''
}
function Undo { G -C $work reset -q --hard HEAD~1 | Out-Null }  # drop the last commit (temp repo only)
function BlobSize([string]$ref, [string]$path) { return @(G -C $remote cat-file -s "${ref}:$path")[0] }

try {
  # --- a temp copy of the repo with a local bare remote ---------------------------------------
  New-Item -ItemType Directory -Force -Path $work | Out-Null
  $manifestText = [IO.File]::ReadAllText((Join-Path $root 'manifest.lua'), $utf8)
  $paths = @([regex]::Matches($manifestText, 'path\s*=\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
  # the release script runs the updater's tests and check_release.py from the repo it releases
  $tests = @('updater/tests/run.py', 'updater/tests/updater_test.lua', 'updater/tests/check_release.py',
    'updater/tests/sim/ccsim.lua', 'updater/tests/sim/check_release.lua')
  if (-not $env:RELEASE_PYTHON) { $env:RELEASE_PYTHON = Join-Path $root 'navhud\.venv\Scripts\python.exe' }
  $goodPython = $env:RELEASE_PYTHON
  foreach ($f in @('.gitattributes', 'manifest.lua', 'tools/release.ps1') + $paths + $tests) {
    $dst = Join-Path $work $f
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
    Copy-Item -LiteralPath (Join-Path $root $f) -Destination $dst
  }
  # the tests are written for a first release: every program file starts at
  # version 1 (the repo's own headers may be higher)
  foreach ($f in $paths) {
    $full = Join-Path $work $f
    $t = [IO.File]::ReadAllText($full, $utf8)
    if ($t -match '^--\s*version:\s*\d+') {
      [IO.File]::WriteAllText($full, ('-- version: 1' + $t.Substring($t.IndexOf("`n"))), $utf8)
    }
  }
  G init -q --bare -b main $remote | Out-Null
  G init -q -b main $work | Out-Null
  G -C $work config user.name 'Release Test' | Out-Null
  G -C $work config user.email 'release-test@example.invalid' | Out-Null
  Commit 'init'
  G -C $work remote add origin $remote | Out-Null
  G -C $work push -q origin main | Out-Null
  $notify = 'libs/notify.lua'; $hublib = 'status_hub/hublib.lua'

  # --- first release ---------------------------------------------------------------------------------
  $h0 = Head
  $r = Release -Dry
  Check "dry run (first release): succeeds and lists the files" ($r.code -eq 0 -and $r.out -match 'First release:' -and
    $r.out -match "new +$([regex]::Escape($notify)) +v1" -and $r.out -match 'dry run: nothing was changed') $r.out
  Check "dry run: nothing changed (no commit, no release branch, tree clean)" ((Head) -eq $h0 -and (RemoteRef 'release') -eq '' -and
    (Clean) -and (Read-File 'manifest.lua') -eq $manifestText)
  $r = Release
  Check "first release (no release branch yet) works" ($r.code -eq 0 -and $r.out -match 'Released') $r.out
  Check "first release: main and release on the remote are the new commit" ((RemoteRef 'main') -eq (Head) -and (RemoteRef 'release') -eq (Head) -and (Head) -ne $h0)
  Check "first release: the updater (new) was tested and the release checked" ($r.out -match 'The updater changed: running its tests' -and
    $r.out -match 'Checking the release on simulated computers') $r.out
  Check "first release: config sizes in the manifest (B3)" ((ReleasedConfig 'wool_farm/wool.cfg') -eq (BlobSize 'release' 'wool_farm/wool.cfg'))
  Check "first release: commits only manifest.lua" ((@(G -C $work diff --name-only "$h0..HEAD") -join ',') -eq 'manifest.lua')
  Check "first release: manifest has each file's version and byte size" ((Released $notify) -eq "1/$(BlobSize 'release' $notify)" -and
    (Released 'navhud/src/navhud.lua') -eq "1/$(BlobSize 'release' 'navhud/src/navhud.lua')" -and
    (Released 'updater/startup.lua') -eq "1/$(BlobSize 'release' 'updater/startup.lua')") "$(Released $notify)"
  $after = Read-File 'manifest.lua'
  $strip = { param($t) $t -replace 'version\s*=\s*\d+', 'version = #' -replace 'size\s*=\s*\d+', 'size = #' }
  Check "first release: only the numbers in manifest.lua changed, LF kept" ((& $strip $after) -eq (& $strip $manifestText) -and
    $after -notmatch "`r")
  Check "first release: local release branch follows" (@(Try-G -C $work rev-parse release)[0] -eq (Head))
  Check "first release: tree clean afterwards" (Clean)

  $r = Release
  Check "nothing new: says so, no commit" ($r.code -eq 0 -and $r.out -match 'Nothing to release' -and (RemoteRef 'main') -eq (Head)) $r.out

  # --- refusals ----------------------------------------------------------------------------------------------
  Write-File $notify ((Read-File $notify) + "`n-- a change`n")
  $t = Read-File $hublib; Write-File $hublib ($t.Substring($t.IndexOf("`n") + 1) + "`n-- also changed`n")
  Commit 'change two files, bump neither'
  $h1 = Head; $rel1 = RemoteRef 'release'; $main1 = RemoteRef 'main'
  $r = Release
  Check "unbumped change: refused, naming the file" ($r.code -ne 0 -and $r.out -match 'Refusing to release' -and
    $r.out -match "$([regex]::Escape($notify)): changed since the last release but its version is 1 \(release has 1\)") $r.out
  Check "file without header: refused, naming it" ($r.out -match "$([regex]::Escape($hublib)): no '-- version: N' first line") $r.out
  Check "refused: nothing released or committed" ((Head) -eq $h1 -and (RemoteRef 'release') -eq $rel1 -and (RemoteRef 'main') -eq $main1 -and
    (Clean) -and $r.out -match 'Nothing was released')
  $r = Release -Dry
  Check "dry run refuses the same way" ($r.code -ne 0 -and $r.out -match 'Refusing to release' -and (Head) -eq $h1) $r.out

  Set-Header $notify '-- version: 0'
  Set-Header $hublib "-- version: 1`n--" # header back, but still version 1 with a change
  Commit 'lower notify, hublib header 1'
  $r = Release
  Check "lower or equal version with a change: refused, both named" ($r.code -ne 0 -and $r.out -match "$([regex]::Escape($notify)): .*version is 0 \(release has 1\)" -and
    $r.out -match "$([regex]::Escape($hublib)): .*version is 1 \(release has 1\)") $r.out

  Write-File $notify ((Read-File $notify) + "-- uncommitted`n")
  $r = Release
  Check "uncommitted change: refused" ($r.code -ne 0 -and $r.out -match 'Commit or stash these first' -and $r.out -match 'notify.lua') $r.out
  G -C $work checkout -- $notify | Out-Null
  G -C $work checkout -q -b feature | Out-Null
  $r = Release
  Check "not on main: refused" ($r.code -ne 0 -and $r.out -match 'Run this on main \(now on: feature\)') $r.out
  G -C $work checkout -q main | Out-Null

  # --- once bumped: succeeds --------------------------------------------------------------------------------------
  Set-Header $notify '-- version: 2'
  Set-Header $hublib '-- version: 2'
  Commit 'bump notify and hublib'
  $r = Release -Dry
  Check "dry run after bumping: shows the bumps, changes nothing" ($r.code -eq 0 -and
    $r.out -match "updated +$([regex]::Escape($notify)) +v1 -> v2" -and $r.out -match "updated +$([regex]::Escape($hublib)) +v1 -> v2" -and
    (RemoteRef 'release') -eq $rel1 -and (Clean)) $r.out
  $r = Release
  Check "bumped: released" ($r.code -eq 0 -and (RemoteRef 'release') -eq (Head) -and (RemoteRef 'main') -eq (Head)) $r.out
  Check "bumped: manifest has the new versions" ((Released $notify) -eq "2/$(BlobSize 'release' $notify)" -and (Released $hublib) -match '^2/') "$(Released $notify)"
  Check "bumped: unchanged files keep version 1" ((Released 'libs/ButtonManager.lua') -match '^1/')
  Check "bumped: release fast-forwarded (old release is an ancestor)" ((& git -C $remote merge-base --is-ancestor $rel1 release) -or $LASTEXITCODE -eq 0)

  # a config (no version) may change freely
  Write-File 'wool_farm/wool.cfg' ((Read-File 'wool_farm/wool.cfg') + "-- note`n")
  Commit 'config tweak'
  $r = Release
  Check "changed config file: released without a version" ($r.code -eq 0 -and (RemoteRef 'release') -eq (Head)) $r.out
  Check "B14 changed config: says existing computers keep theirs" ($r.out -match 'config +wool_farm/wool.cfg changed: only computers without it get it') $r.out
  Check "B3 changed config: its new size is released" ((ReleasedConfig 'wool_farm/wool.cfg') -eq (BlobSize 'release' 'wool_farm/wool.cfg'))

  # --- remote problems: nothing half-released ------------------------------------------------------------------------
  Set-Header $notify '-- version: 3'
  Commit 'bump notify 3'
  $h2 = Head; $rel2 = RemoteRef 'release'; $main2 = RemoteRef 'main'; $m2 = Read-File 'manifest.lua'
  # the remote accepts main but rejects release: without --atomic, main alone would move
  $hook = Join-Path $remote 'hooks\update'
  [IO.File]::WriteAllText($hook, "#!/bin/sh`nif [ `"`$1`" = refs/heads/release ]; then echo 'release locked'; exit 1; fi`nexit 0`n", $utf8)
  $r = Release
  Check "push rejected for release: fails" ($r.code -ne 0 -and $r.out -match 'Release failed' -and $r.out -match 'Nothing was released') $r.out
  Check "push rejected: neither main nor release moved on the remote" ((RemoteRef 'main') -eq $main2 -and (RemoteRef 'release') -eq $rel2)
  Check "push rejected: local commit undone, manifest restored, tree clean" ((Head) -eq $h2 -and (Read-File 'manifest.lua') -eq $m2 -and (Clean))
  Remove-Item -LiteralPath $hook

  # someone else pushed to main
  $other = Join-Path $tmp 'other'
  G clone -q $remote $other | Out-Null
  G -C $other config user.name 'Other' | Out-Null; G -C $other config user.email 'other@example.invalid' | Out-Null
  [IO.File]::WriteAllText((Join-Path $other 'README.txt'), "x`n", $utf8)
  G -C $other add -A | Out-Null; G -C $other commit -q -m other | Out-Null; G -C $other push -q origin main | Out-Null
  $mainOther = RemoteRef 'main'
  $r = Release
  Check "remote main ahead: refused (pull first)" ($r.code -ne 0 -and $r.out -match 'pull first' -and (RemoteRef 'main') -eq $mainOther -and
    (RemoteRef 'release') -eq $rel2 -and (Head) -eq $h2) $r.out
  G -C $work pull -q --no-rebase --no-edit origin main | Out-Null

  # release moved by hand to a commit main does not have
  G -C $other checkout -q -b side $rel2 | Out-Null
  [IO.File]::WriteAllText((Join-Path $other 'side.txt'), "x`n", $utf8)
  G -C $other add -A | Out-Null; G -C $other commit -q -m side | Out-Null
  G -C $other push -q -f origin side:release | Out-Null
  $relSide = RemoteRef 'release'
  $r = Release
  Check "release not part of main: refused (fast-forward only)" ($r.code -ne 0 -and $r.out -match 'cannot fast-forward' -and
    (RemoteRef 'release') -eq $relSide) $r.out
  G -C $other push -q -f origin "${rel2}:refs/heads/release" | Out-Null

  # remote unreachable
  G -C $work remote set-url origin (Join-Path $tmp 'missing.git') | Out-Null
  $hb = Head
  $r = Release
  Check "remote unreachable: refused, nothing changed" ($r.code -ne 0 -and $r.out -match 'Cannot fetch origin' -and (Head) -eq $hb -and (Clean)) $r.out
  G -C $work remote set-url origin $remote | Out-Null

  $r = Release
  Check "after fixing the remote: released" ($r.code -eq 0 -and (RemoteRef 'release') -eq (Head) -and (Released $notify) -match '^3/') $r.out

  # --- a new file listed in the manifest --------------------------------------------------------------------------------
  Write-File 'libs/extra.lua' "return {}`n"
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' ($mt -replace '(\["notify.lua"\][^\n]*\n)', "`$1        [`"extra.lua`"]         = { path = `"libs/extra.lua`", version = 1, size = 0 },`n")
  Commit 'add extra.lua without header'
  $r = Release
  Check "new file without header: refused" ($r.code -ne 0 -and $r.out -match "libs/extra.lua: no '-- version: N' first line") $r.out
  Write-File 'libs/extra.lua' "-- version: 1`nreturn {}`n"
  Commit 'header for extra.lua'
  $r = Release
  Check "new file with header: released as new" ($r.code -eq 0 -and $r.out -match 'new +libs/extra.lua +v1' -and (Released 'libs/extra.lua') -eq "1/$(BlobSize 'release' 'libs/extra.lua')") $r.out

  # a manifest entry split over lines cannot be updated safely
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' ($mt -replace '(\["extra.lua"\]\s*=\s*\{ path = "libs/extra.lua"),', "`$1,`n          ")
  Commit 'split entry'
  $r = Release
  Check "manifest entry split over two lines: refused" ($r.code -ne 0 -and $r.out -match 'keep each entry on one line') $r.out
  Undo

  # --- playtest round 1 ---------------------------------------------------------------------------------------
  # B1: a byte order mark (PowerShell 5.1's Set-Content -Encoding utf8 adds one)
  $c = @(Get-Content -LiteralPath (Join-Path $work $notify)); $c[0] = '-- version: 9'
  $c | Set-Content -LiteralPath (Join-Path $work $notify) -Encoding utf8
  Commit 'notify with BOM'
  $hb = Head; $relb = RemoteRef 'release'
  $r = Release -Dry
  Check "B1 BOM: dry run refuses, naming the file" ($r.code -ne 0 -and $r.out -match "$([regex]::Escape($notify)): starts with a UTF-8 byte order mark") $r.out
  $r = Release
  Check "B1 BOM: refused, nothing released" ($r.code -ne 0 -and $r.out -match 'byte order mark' -and (RemoteRef 'release') -eq $relb -and (Head) -eq $hb) $r.out
  Undo

  # B2: whatever the updater would reject is refused
  $mt = Read-File 'manifest.lua'
  $b2 = @(
    @('program with a hyphen', ($mt -replace '(\n\s*player_info\s*=)', "`n        [`"ar-demo`"] = { files = { `"notify.lua`" } },`$1"), 'bad program ar-demo'),
    @('missing comma', ($mt -replace '(\["notify.lua"\][^\n]*\}),', '$1'), 'not valid Lua'),
    @('program lists an unknown file', ($mt -replace '"player_info.lua" \}', '"player_info.lua", "helper.lua" }'), 'player_info: unknown file helper.lua'),
    # N5: a misspelt fill must not silently drop the "fill it in" notice
    @('fill = ture', ($mt -replace 'fill = true', 'fill = ture'), 'unknown name ture'),
    @('fil = true', ($mt -replace 'fill = true', 'fil = true'), 'manifest.lua: configs wool.cfg: unknown field fil'),
    @('fil = true without size', ($mt -replace '"wool_farm/wool.cfg", size = \d+, fill = true', '"wool_farm/wool.cfg", fil = true'),
      'manifest.lua: configs wool.cfg: unknown field fil')
  )
  foreach ($case in $b2) {
    Write-File 'manifest.lua' $case[1]
    Commit "manifest: $($case[0])"
    $r = Release
    Check "B2 $($case[0]): refused with the updater's reason" ($r.code -ne 0 -and $r.out -match 'computers would reject it' -and
      $r.out -match [regex]::Escape($case[2]) -and (RemoteRef 'release') -eq $relb) $r.out
    Undo
  }
  Set-Header $hublib '-- version: 7'
  Write-File $hublib ((Read-File $hublib) + "`nlocal = 1`n")
  Commit 'hublib syntax error'
  $r = Release -Dry
  Check "B2 syntax error in a bumped file: dry run refuses" ($r.code -ne 0 -and $r.out -match "$([regex]::Escape($hublib)): not valid Lua") $r.out
  Undo

  # B6: an updater change that breaks it is refused (its tests run)
  $u = 'updater/startup.lua'
  $ut = Read-File $u
  Write-File $u ("-- version: 2`n" + $ut.Substring($ut.IndexOf("`n") + 1).Replace('recover()' + "`n" + 'local running', 'recover()' + "`n" + 'error("boom")' + "`n" + 'local running'))
  Commit 'broken updater'
  $r = Release -Dry
  Check "B6 updater changed and broken: its tests run and it is refused" ($r.code -ne 0 -and $r.out -match 'running its tests' -and
    $r.out -match 'the updater tests failed') $r.out
  Check "B6 broken updater: refused for its own error (boom), not for its version" ($r.out -match 'first updater error: \(error: [^)]*boom') $r.out
  Undo

  # B6: the checks cannot run: refused unless -SkipLuaChecks
  Set-Header $notify '-- version: 9'
  Commit 'bump notify 9'
  $env:RELEASE_PYTHON = Join-Path $tmp 'no-python\python.exe'
  $r = Release
  Check "checks cannot run: refused, names -SkipLuaChecks" ($r.code -ne 0 -and $r.out -match 'the Lua checks cannot run' -and
    $r.out -match '-SkipLuaChecks' -and (RemoteRef 'release') -eq $relb) $r.out
  $r = Release -Skip
  Check "-SkipLuaChecks: released, with a warning" ($r.code -eq 0 -and $r.out -match 'WARNING: -SkipLuaChecks' -and (RemoteRef 'release') -eq (Head)) $r.out
  $env:RELEASE_PYTHON = $goodPython

  # B10: a moved file is matched by its name on the computer
  New-Item -ItemType Directory -Force -Path (Join-Path $work 'common') | Out-Null
  G -C $work mv $notify 'common/notify.lua' | Out-Null
  Write-File 'common/notify.lua' ((Read-File 'common/notify.lua') + "-- moved and changed`n")
  Write-File 'manifest.lua' ((Read-File 'manifest.lua').Replace('"libs/notify.lua"', '"common/notify.lua"'))
  Commit 'move notify'
  $relm = RemoteRef 'release'
  $r = Release
  Check "B10 moved and changed, same version: refused, naming both paths" ($r.code -ne 0 -and
    $r.out -match 'libs/notify.lua -> common/notify.lua: changed since the last release but its version is 9' -and (RemoteRef 'release') -eq $relm) $r.out
  Set-Header 'common/notify.lua' '-- version: 10'
  Commit 'bump moved notify'
  $r = Release
  Check "B10 moved and bumped: released as an update" ($r.code -eq 0 -and $r.out -match 'updated +libs/notify.lua -> common/notify.lua +v9 -> v10') $r.out

  # B14: a file released before without a header, then added with one, shows as new
  Write-File 'libs/later.lua' "return {}`n"
  Commit 'later.lua, not in the manifest yet'
  $r = Release
  Write-File 'libs/later.lua' "-- version: 1`nreturn {}`n"
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' ($mt -replace '(\["extra.lua"\][^\n]*\n)', "`$1        [`"later.lua`"]         = { path = `"libs/later.lua`", version = 1, size = 0 },`n")
  Commit 'add later.lua to the manifest'
  $r = Release
  Check "B14 first header on a released file: shown as new v1, not 'v -> v1'" ($r.code -eq 0 -and $r.out -match 'new +libs/later.lua +v1' -and
    $r.out -notmatch ' v -> ') $r.out

  # --- playtest round 2 ---------------------------------------------------------------------------------------
  # R1: good updater changes release, whatever else was released before
  Set-Header 'navhud/src/navlib.lua' '-- version: 4'
  Set-Header $hublib '-- version: 8'
  Write-File 'wool_farm/wool.cfg' ((Read-File 'wool_farm/wool.cfg').Replace('minecraft:chest_38', 'minecraft:chest_99'))
  Write-File 'super_smelter/smelter.cfg' ((Read-File 'super_smelter/smelter.cfg').Replace('itemsPerFuel    = 8', 'itemsPerFuel    = 9'))
  New-Item -ItemType Directory -Force -Path (Join-Path $work 'newprog') | Out-Null
  Write-File 'newprog/newprog.lua' "-- version: 1`nprint('new program')`n"
  $mt = Read-File 'manifest.lua'
  $mt = $mt -replace '(\["later.lua"\][^\n]*\n)', "`$1        [`"newprog.lua`"]       = { path = `"newprog/newprog.lua`", version = 1, size = 0 },`n"
  $mt = $mt -replace '(\n\s*player_info\s*=)', "`n        newprog       = { files = { `"newprog.lua`" } },`$1"
  Write-File 'manifest.lua' $mt
  Commit 'bump files, change both configs, add a program'
  $r = Release
  Check "R1 setup: program bumps, config changes and a new program released" ($r.code -eq 0 -and (RemoteRef 'release') -eq (Head)) $r.out
  $u = 'updater/startup.lua'
  foreach ($v in @(2, 3, 7)) {
    $ut = Read-File $u
    Write-File $u ("-- version: $v`n" + $ut.Substring($ut.IndexOf("`n") + 1) + "-- harmless change for version $v`n")
    Commit "updater v$v"
    $r = Release
    Check "R1 harmless updater change at version ${v}: its tests run and pass, released" ($r.code -eq 0 -and
      $r.out -match 'The updater changed: running its tests' -and (RemoteRef 'release') -eq (Head) -and
      (Released $u) -match "^$v/") $r.out
  }
  # the same release with a program bumped in it too
  $ut = Read-File $u
  Write-File $u ("-- version: 8`n" + $ut.Substring($ut.IndexOf("`n") + 1) + "-- and again`n")
  Set-Header 'navhud/src/navlib.lua' '-- version: 5'
  Commit 'updater v8 and navlib v5 together'
  $r = Release
  Check "R1 updater and a program file in one release: released" ($r.code -eq 0 -and (Released $u) -match '^8/' -and
    (Released 'navhud/src/navlib.lua') -match '^5/') $r.out

  # R3: dropped from the manifest, then added back changed under the same version
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' (($mt -replace '\n\s*\["player_info.lua"\][^\n]*', '') -replace '\n\s*player_info\s*=[^\n]*', '')
  Commit 'drop player_info'
  $r = Release
  Check "R3 setup: player_info dropped and released" ($r.code -eq 0 -and (Released 'player_info/player_info.lua') -eq '') $r.out
  Write-File 'manifest.lua' $mt
  Write-File 'player_info/player_info.lua' ((Read-File 'player_info/player_info.lua') + "-- changed while it was out`n")
  Commit 're-add player_info, changed, same version'
  $relr = RemoteRef 'release'
  $r = Release
  Check "R3 re-added and changed under the same version: refused" ($r.code -ne 0 -and
    $r.out -match 'player_info/player_info.lua: changed since the last release but its version is 1 \(release has 1\)' -and
    (RemoteRef 'release') -eq $relr) $r.out
  Set-Header 'player_info/player_info.lua' '-- version: 2'
  Commit 'bump re-added player_info'
  $r = Release
  Check "R3 re-added and bumped: released as an update" ($r.code -eq 0 -and $r.out -match 'updated +player_info/player_info.lua +v1 -> v2') $r.out

  # R6: a config added as the README says, without a size: the size is added
  Write-File 'libs/extra.cfg' "return { x = 1 }`n"
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' ($mt -replace '(\["smelter.cfg"\][^\n]*\n)', "`$1        [`"extra.cfg`"]   = { path = `"libs/extra.cfg`" },`n")
  Commit 'add extra.cfg without size'
  $r = Release
  Check "R6 config line without size: accepted, size written" ($r.code -eq 0 -and (ReleasedConfig 'libs/extra.cfg') -eq (BlobSize 'release' 'libs/extra.cfg')) $r.out

  # F7: fill = true on a config, with and without size: accepted and kept
  Write-File 'libs/must.cfg' "return { name = `"`" }`n"
  $mt = Read-File 'manifest.lua'
  Write-File 'manifest.lua' ($mt -replace '(\["extra.cfg"\][^\n]*\n)', "`$1        [`"must.cfg`"]    = { path = `"libs/must.cfg`", fill = true },`n")
  Commit 'add must.cfg with fill, without size'
  $r = Release
  $rm = (Try-G -C $remote show "release:manifest.lua") -join "`n"
  Check "F7 config with fill = true and no size: accepted, size written, fill kept" ($r.code -eq 0 -and
    (ReleasedConfig 'libs/must.cfg') -eq (BlobSize 'release' 'libs/must.cfg') -and
    $rm -match '"libs/must.cfg", size = \d+, fill = true \}' -and $rm -match '"wool_farm/wool.cfg", size = \d+, fill = true \}') $r.out
}
finally {
  Remove-Item -Recurse -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
}
Write-Output "$pass passed, $fail failed"
if ($fail -eq 0) { Write-Output 'ALL TESTS PASSED' } else { exit 1 }
