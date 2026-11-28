<#
.SYNOPSIS
  Release main to the computers: write each file's version into manifest.lua,
  commit that to main, move the release branch to main and push both.
.DESCRIPTION
  Run in Windows PowerShell 5.1 from this repo, on main, with nothing
  uncommitted (untracked files are ignored: only committed files are released):
    powershell -ExecutionPolicy Bypass -File tools\release.ps1 [-DryRun]

  It refuses, naming each file, and changes nothing if:
  - a file listed with a version has no "-- version: N" first line;
  - a file differs from the release branch without a HIGHER version (files
    are matched by their name on the computer, so a moved file counts too);
  - a listed file starts with a UTF-8 byte order mark (CC cannot load it);
  - the computers would reject the release: every Lua file must compile, every
    config must return a table, and on simulated computers the released
    updater must install and start every program (updater/tests/check_release.py);
  - the updater itself changed and its tests fail (updater/tests/run.py).
  The Lua checks need Python with lupa (navhud/.venv). If they cannot run,
  it refuses; -SkipLuaChecks releases without them.

  Then it writes each file's version and size into manifest.lua, commits that
  to main (only if it changed), and pushes main and release together
  (git push --atomic: both or neither). release only ever fast-forwards to
  main. If anything fails, the local commit is undone: nothing half-released.
  The first release (no release branch yet) creates it.
.PARAMETER DryRun
  Check everything and show what would be released; change nothing (it still
  runs git fetch).
.PARAMETER Remote
  The remote to push to (default origin).
.PARAMETER SkipLuaChecks
  Release without the Lua checks and updater tests (only when they cannot run).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\release.ps1 -DryRun
#>
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string]$Remote = 'origin',
  [switch]$SkipLuaChecks
)
$ErrorActionPreference = 'Stop'
$MainBranch = 'main'
$ReleaseBranch = 'release'

# Runs git; returns @{ Code; Out } and never throws (git writes progress to stderr).
function Invoke-Git {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { $out = & git @args 2>&1 } finally { $ErrorActionPreference = $old }
  return [pscustomobject]@{ Code = $LASTEXITCODE; Out = @($out | ForEach-Object { "$_" }) }
}
# Runs git; throws with git's message if it fails.
function Invoke-GitChecked {
  $r = Invoke-Git @args
  if ($r.Code -ne 0) { throw "git $($args -join ' ') failed: $($r.Out -join ' ')" }
  return $r.Out
}
function Stop-Release([string[]]$lines) {
  foreach ($l in $lines) { Write-Host $l }
  Write-Host 'Nothing was released.'
  exit 1
}
# Writes a committed file (rev:path) to dest byte for byte.
function Save-Blob([string]$spec, [string]$dest) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
  $psi = New-Object Diagnostics.ProcessStartInfo 'git'
  $psi.Arguments = "cat-file blob `"$spec`""
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.WorkingDirectory = (Get-Location).Path
  $p = [Diagnostics.Process]::Start($psi)
  $fs = [IO.File]::Create($dest)
  try { $p.StandardOutput.BaseStream.CopyTo($fs) } finally { $fs.Close() }
  $p.WaitForExit()
  if ($p.ExitCode -ne 0) { throw "git cat-file blob $spec failed" }
}
# The "-- version: N" header of a committed file, or $null.
function Get-Version([string]$rev, [string]$path) {
  $r = Invoke-Git show "${rev}:$path"
  if ($r.Code -ne 0 -or $r.Out.Count -eq 0) { return $null }
  if ($r.Out[0] -match '^--\s*version:\s*(\d+)\s*$') { return [int]$Matches[1] }
  return $null
}
function Test-Rev([string]$rev) { return (Invoke-Git cat-file -e $rev).Code -eq 0 }  # a ref, or ref:path

# manifest.lua lines: versioned entries (name or "updater", path, version, size) and configs (path, size)
$entryRe = '^(?<pre>\s*(?:\[\s*"(?<name>[^"]+)"\s*\]|(?<key>[A-Za-z_]\w*))\s*=\s*\{\s*path\s*=\s*"(?<path>[^"]+)"\s*,\s*version\s*=\s*)(?<ver>\d+)(?<mid>\s*,\s*size\s*=\s*)(?<size>\d+)(?<post>.*)$'
$configRe = '^(?<pre>\s*\[\s*"(?<name>[^"]+)"\s*\]\s*=\s*\{\s*path\s*=\s*"(?<path>[^"]+)"\s*,\s*size\s*=\s*)(?<size>\d+)(?<post>.*)$'
# a config written without size (the script adds it)
$configNoSizeRe = '^(?<pre>\s*\[\s*"(?<name>[^"]+)"\s*\]\s*=\s*\{\s*path\s*=\s*"(?<path>[^"]+)")(?<post>\s*(?:,[^{}]*)?\}.*)$'  # other fields: checked by check_release
function Read-ManifestEntries([string[]]$lines) {
  $r = @{ Entries = @(); Configs = @(); Problems = @() }
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $l = $lines[$i]
    if ($l -match '^\s*--') { continue }
    $m = [regex]::Match($l, $entryRe, 'Singleline')
    if ($m.Success) {
      $name = if ($m.Groups['name'].Success) { $m.Groups['name'].Value } else { $m.Groups['key'].Value }
      $r.Entries += [pscustomobject]@{ Line = $i; Name = $name; Path = $m.Groups['path'].Value; Match = $m }; continue
    }
    $m = [regex]::Match($l, $configRe, 'Singleline')
    if ($m.Success) { $r.Configs += [pscustomobject]@{ Line = $i; Name = $m.Groups['name'].Value; Path = $m.Groups['path'].Value; Match = $m; NoSize = $false }; continue }
    $m = [regex]::Match($l, $configNoSizeRe, 'Singleline')
    if ($m.Success) { $r.Configs += [pscustomobject]@{ Line = $i; Name = $m.Groups['name'].Value; Path = $m.Groups['path'].Value; Match = $m; NoSize = $true }; continue }
    if ($l -match '\bpath\s*=' -or $l -match '\bversion\s*=' -or $l -match '\bsize\s*=') {
      $r.Problems += "  manifest.lua line $($i + 1): keep each entry on one line, as { path = ..., version = N, size = N } (configs: no version)"
    }
  }
  return $r
}
# The newest commit on the release branch whose manifest lists `name`: @{ Rev; Path }, or $null.
function Find-LastListed([string]$releaseRef, [string]$name) {
  foreach ($c in @((Invoke-Git log --format=%H $releaseRef -- manifest.lua).Out)) {
    $mm = Invoke-Git show "${c}:manifest.lua"
    if ($mm.Code -ne 0) { continue }
    $old = Read-ManifestEntries ([regex]::Split(($mm.Out -join "`n") + "`n", '(?<=\n)'))
    foreach ($e in $old.Entries) { if ($e.Name -eq $name) { return @{ Rev = $c; Path = $e.Path } } }
  }
  return $null
}
function Find-Python([string]$root) {
  if ($env:RELEASE_PYTHON) { return $env:RELEASE_PYTHON }
  $v = Join-Path $root 'navhud\.venv\Scripts\python.exe'
  if (Test-Path -LiteralPath $v) { return $v }
  $c = Get-Command python -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  return $null
}
# Runs python; returns @{ Code; Out }. Code 2 (or no python): cannot run.
function Invoke-Python([string]$py, [string[]]$pyArgs) {
  if (-not $py) { return [pscustomobject]@{ Code = 2; Out = @('python not found') } }
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = & $py @pyArgs 2>&1; $code = $LASTEXITCODE } catch { $out = @("$_"); $code = 2 } finally { $ErrorActionPreference = $old }
  return [pscustomobject]@{ Code = $code; Out = @($out | ForEach-Object { "$_" }) }
}

$repo = (Invoke-Git -C $PSScriptRoot rev-parse --show-toplevel)
if ($repo.Code -ne 0) { Stop-Release @("Not in a git repo: $PSScriptRoot") }
Push-Location -LiteralPath $repo.Out[0]
$tree = $null
try {
  # --- where we are -----------------------------------------------------------------------
  $branch = Invoke-Git symbolic-ref --short -q HEAD
  if ($branch.Code -ne 0 -or $branch.Out[0] -ne $MainBranch) {
    Stop-Release @("Run this on $MainBranch (now on: $(if ($branch.Code -eq 0) { $branch.Out[0] } else { 'no branch' })).")
  }
  $dirty = @(Invoke-GitChecked status --porcelain --untracked-files=no)
  if ($dirty.Count -gt 0) { Stop-Release (@('Commit or stash these first:') + ($dirty | ForEach-Object { "  $_" })) }

  Write-Host "Fetching $Remote ..."
  $f = Invoke-Git fetch $Remote
  if ($f.Code -ne 0) { Stop-Release @("Cannot fetch ${Remote}: $($f.Out -join ' ')") }
  $remoteMain = "refs/remotes/$Remote/$MainBranch"
  $remoteRel = "refs/remotes/$Remote/$ReleaseBranch"
  $head = @(Invoke-GitChecked rev-parse HEAD)[0]
  if ((Test-Rev $remoteMain) -and (Invoke-Git merge-base --is-ancestor $remoteMain HEAD).Code -ne 0) {
    Stop-Release @("$Remote/$MainBranch has commits this $MainBranch does not: pull first.")
  }
  $hasRelease = Test-Rev $remoteRel
  if ($hasRelease -and (Invoke-Git merge-base --is-ancestor $remoteRel HEAD).Code -ne 0) {
    Stop-Release @("$Remote/$ReleaseBranch is not part of $MainBranch, so it cannot fast-forward.",
      "Someone changed $ReleaseBranch by hand; sort that out first.")
  }

  # --- read manifest.lua (and the released one, to match files by name) ---------------------
  $manifestPath = Join-Path (Get-Location) 'manifest.lua'
  if (-not (Test-Path -LiteralPath $manifestPath)) { Stop-Release @('manifest.lua not found.') }
  $utf8 = New-Object Text.UTF8Encoding $false
  $text = [IO.File]::ReadAllText($manifestPath, $utf8)
  $lines = [regex]::Split($text, '(?<=\n)')
  $parsed = Read-ManifestEntries $lines
  $problems = @($parsed.Problems)
  if ($parsed.Entries.Count -eq 0) { $problems += '  manifest.lua lists no files with a version' }
  $relPaths = @{}; $relConfigs = @{}
  if ($hasRelease) {
    $rm = Invoke-Git show "${remoteRel}:manifest.lua"
    if ($rm.Code -eq 0) {
      $old = Read-ManifestEntries ([regex]::Split(($rm.Out -join "`n") + "`n", '(?<=\n)'))
      foreach ($e in $old.Entries) { $relPaths[$e.Name] = $e.Path }
      foreach ($e in $old.Configs) { $relConfigs[$e.Name] = $e.Path }
    }
  }

  # --- check every file (each is also saved, byte for byte, as the computers will get it) ---------
  $tree = Join-Path ([IO.Path]::GetTempPath()) ("release_tree_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
  function Test-Bom([string]$path) {
    Save-Blob "HEAD:$path" (Join-Path $tree $path)
    $b = [IO.File]::ReadAllBytes((Join-Path $tree $path))
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) {
      $script:problems += "  ${path}: starts with a UTF-8 byte order mark (BOM); save it as UTF-8 without BOM"
      return $true
    }
    return $false
  }
  $plan = @()
  foreach ($e in $parsed.Entries) {
    $p = $e.Path
    if ((Invoke-Git cat-file -e "HEAD:$p").Code -ne 0) { $problems += "  ${p}: not committed (or missing)"; continue }
    if (Test-Bom $p) { continue }
    $v = Get-Version 'HEAD' $p
    $relPath = $relPaths[$e.Name]; $relRev = $remoteRel
    if (-not $relPath -and $hasRelease) {
      # dropped from the manifest and added again: computers may still have it
      $past = Find-LastListed $remoteRel $e.Name
      if ($past) { $relPath = $past.Path; $relRev = $past.Rev }
    }
    $relV = $null; $changed = $true; $isNew = $true
    if ($relPath -and (Test-Rev "${relRev}:$relPath")) {
      $isNew = $false
      $changed = @(Invoke-GitChecked rev-parse "${relRev}:$relPath")[0] -ne @(Invoke-GitChecked rev-parse "HEAD:$p")[0]
      $relV = Get-Version $relRev $relPath
    }
    $shown = if ($relPath -and $relPath -ne $p) { "$relPath -> $p" } else { $p }
    if ($null -eq $v) { $problems += "  ${p}: no '-- version: N' first line"; continue }
    if (-not $isNew -and $changed -and $null -ne $relV -and $v -le $relV) {
      $problems += "  ${shown}: changed since the last release but its version is $v (release has $relV): raise it"
    }
    $size = [int64](@(Invoke-GitChecked cat-file -s "HEAD:$p")[0])
    $plan += [pscustomobject]@{ Entry = $e; Name = $e.Name; Path = $p; Shown = $shown; Version = $v; Size = $size
      RelVersion = $relV; Changed = $changed; New = $isNew }
  }
  $configPlan = @()
  foreach ($c in $parsed.Configs) {
    if ((Invoke-Git cat-file -e "HEAD:$($c.Path)").Code -ne 0) { $problems += "  $($c.Path): not committed (or missing)"; continue }
    if (Test-Bom $c.Path) { continue }
    $size = [int64](@(Invoke-GitChecked cat-file -s "HEAD:$($c.Path)")[0])
    $relPath = $relConfigs[$c.Name]
    $cChanged = -not ($relPath -and (Test-Rev "${remoteRel}:$relPath") -and
      @(Invoke-GitChecked rev-parse "${remoteRel}:$relPath")[0] -eq @(Invoke-GitChecked rev-parse "HEAD:$($c.Path)")[0])
    $configPlan += [pscustomobject]@{ Entry = $c; Path = $c.Path; Size = $size; Changed = $cChanged; New = -not $relPath }
  }
  $mb = [IO.File]::ReadAllBytes($manifestPath)
  if ($mb.Length -ge 3 -and $mb[0] -eq 0xEF -and $mb[1] -eq 0xBB -and $mb[2] -eq 0xBF) {
    $problems += '  manifest.lua: starts with a UTF-8 byte order mark (BOM); save it as UTF-8 without BOM'
  }
  if ($problems.Count -gt 0) { Stop-Release (@('Refusing to release:') + $problems) }

  # --- the new manifest -------------------------------------------------------------------------------
  foreach ($x in $plan) {
    $m = $x.Entry.Match
    $lines[$x.Entry.Line] = $m.Groups['pre'].Value + $x.Version + $m.Groups['mid'].Value + $x.Size + $m.Groups['post'].Value
  }
  foreach ($x in $configPlan) {
    $m = $x.Entry.Match
    if ($x.Entry.NoSize) {
      $post = $m.Groups['post'].Value -replace '^\s*,?\s*\}', ' }'
      $lines[$x.Entry.Line] = $m.Groups['pre'].Value + ', size = ' + $x.Size + $post
    } else {
      $lines[$x.Entry.Line] = $m.Groups['pre'].Value + $x.Size + $m.Groups['post'].Value
    }
  }
  $newText = -join $lines
  $manifestChanged = $newText -ne $text
  $relHead = if ($hasRelease) { @(Invoke-GitChecked rev-parse $remoteRel)[0] } else { $null }
  if (-not $manifestChanged -and $relHead -eq $head) {
    Write-Host "Nothing to release: $ReleaseBranch is already $MainBranch."
    exit 0
  }

  # --- the release as the computers will download it ---------------------------------------------------
  [IO.File]::WriteAllText((Join-Path $tree 'manifest.lua'), $newText, $utf8)

  $updaterPlan = @($plan | Where-Object { $_.Name -eq 'updater' })
  $updaterChanged = $updaterPlan.Count -gt 0 -and ($updaterPlan[0].New -or $updaterPlan[0].Changed)
  if ($SkipLuaChecks) {
    Write-Host 'WARNING: -SkipLuaChecks: the release is not checked the way computers load it.'
  } else {
    $py = Find-Python (Get-Location).Path
    $cannot = @()
    if ($updaterChanged) {
      Write-Host 'The updater changed: running its tests (a minute or two) ...'
      $t = Invoke-Python $py @('updater\tests\run.py', '--quick', 'updater')
      if ($t.Code -eq 2) { $cannot += "updater tests: $($t.Out -join ' ')" }
      elseif ($t.Code -ne 0) {
        $why = @($t.Out | Where-Object { $_ -match '\(error: ' } | Select-Object -First 1 | ForEach-Object {
          '  first updater error: ' + ([regex]::Match($_, '\(error: [^)]*\)').Value) })
        Stop-Release (@('Refusing to release: the updater tests failed:') + @($t.Out | Where-Object { $_ -match 'FAIL' } |
          Select-Object -First 15 | ForEach-Object { "  $_" }) + $why)
      }
    }
    if ($cannot.Count -eq 0) {
      Write-Host 'Checking the release on simulated computers ...'
      $c = Invoke-Python $py @('updater\tests\check_release.py', $tree)
      if ($c.Code -eq 2) { $cannot += "release check: $($c.Out -join ' ')" }
      elseif ($c.Code -ne 0) { Stop-Release (@('Refusing to release: the computers would reject it:') + $c.Out) }
    }
    if ($cannot.Count -gt 0) {
      Stop-Release (@('Refusing to release: the Lua checks cannot run:') + ($cannot | ForEach-Object { "  $_" }) +
        @('Fix that (python navhud\tests\run_all.py creates navhud\.venv), or use -SkipLuaChecks.'))
    }
  }

  Write-Host ''
  Write-Host $(if ($hasRelease) { "Changes since the last release:" } else { "First release:" })
  $shown = 0
  foreach ($x in $plan) {
    if ($x.New) { Write-Host ("  new      {0}  v{1}" -f $x.Shown, $x.Version); $shown++ }
    elseif ($x.Changed -or $x.Version -ne $x.RelVersion) {
      $from = if ($null -eq $x.RelVersion) { '(no header)' } else { "v$($x.RelVersion)" }
      Write-Host ("  updated  {0}  {1} -> v{2}" -f $x.Shown, $from, $x.Version); $shown++
    }
  }
  if ($shown -eq 0) { Write-Host '  (no program file changed)' }
  Write-Host ("  {0} file(s) unchanged" -f ($plan.Count - $shown))
  foreach ($x in $configPlan) {
    if ($hasRelease -and $x.Changed) {
      Write-Host ("  config   {0} changed: only computers without it get it" -f $x.Path)
    }
  }

  if ($DryRun) {
    Write-Host ''
    Write-Host $(if ($manifestChanged) { 'Would commit manifest.lua to main, then' } else { 'manifest.lua is already up to date; would' })
    Write-Host "push $MainBranch and $ReleaseBranch to $Remote together."
    Write-Host '(dry run: nothing was changed)'
    exit 0
  }

  # --- commit and push: all or nothing --------------------------------------------------------------------
  $committed = $false
  try {
    if ($manifestChanged) {
      [IO.File]::WriteAllText($manifestPath, $newText, $utf8)
      Invoke-GitChecked add -- manifest.lua | Out-Null
      $msg = 'Release: ' + ((@($plan | Where-Object { $_.New -or $_.Changed -or $_.Version -ne $_.RelVersion } |
        ForEach-Object { "$(Split-Path -Leaf $_.Path) v$($_.Version)" })) -join ', ')
      if ($msg -eq 'Release: ') { $msg = 'Release: update manifest' }
      Invoke-GitChecked commit -q -m $msg | Out-Null
      $committed = $true
    }
    $push = Invoke-Git push --atomic $Remote "HEAD:refs/heads/$MainBranch" "HEAD:refs/heads/$ReleaseBranch"
    if ($push.Code -ne 0) { throw "push failed: $($push.Out -join ' ')" }
  } catch {
    if ($committed) { Invoke-Git reset -q --keep $head | Out-Null }
    else { Invoke-Git checkout -- manifest.lua | Out-Null }
    Stop-Release @("Release failed: $($_.Exception.Message)", 'The local commit was undone.')
  }
  $new = @(Invoke-GitChecked rev-parse HEAD)[0]
  $b = Invoke-Git branch -f $ReleaseBranch $new   # keep a local release branch in step (best effort)
  if ($b.Code -ne 0) { Write-Host "(note: local $ReleaseBranch branch not moved: $($b.Out -join ' '))" }
  Write-Host ''
  Write-Host ("Released {0}: {1} and {2} on {3} are now {0}." -f $new.Substring(0, 8), $MainBranch, $ReleaseBranch, $Remote)
  Write-Host 'Computers update at their next boot (GitHub may take ~5 min to serve the new files).'
} finally {
  if ($tree) { Remove-Item -Recurse -Force -LiteralPath $tree -ErrorAction SilentlyContinue }
  Pop-Location
}
