<#
.SYNOPSIS
  Copy one base program (status hub, smelter, wool farm, player info or the
  hubsend test sender) into a ComputerCraft computer folder.
.DESCRIPTION
  Copies to a LOCAL computer folder only (single player or a server you run on
  this PC). It cannot reach a remote server's computers: there, copy the files
  in game (pastebin, a disk, or drag and drop onto the computer).

  All files land in the computer's root, entry point last, so a reboot during
  the copy never runs it without its modules. -WhatIf lists what would be copied or updated.
    hub          notify.lua, ButtonManager.lua, hublib.lua, startup.lua, status_hub.lua
    smelter      notify.lua, hubsend.lua, smelter.cfg (only if missing), startup.lua, super_smelter.lua
    wool         notify.lua, ButtonManager.lua, hubsend.lua, startup.lua, wool_farm.lua
    player_info  notify.lua, hubsend.lua, startup.lua, player_info.lua
    hubsend      notify.lua, hubsend.lua

  Identical files are skipped. Changed files are first backed up to
  install-backups\<timestamp>-<program>-<computer folder>\ in this folder (a new folder for every run). Data files are never
  written (hub_state*, ui_state.dat, smelter.cfg if present, smelter_*,
  smelter.log*, chest_wool_data*, activity_log.dat*, player_data.txt,
  marks.txt, basehub.cfg*, nav.db*, radar.db*, hud.cfg*, visits.db*); they are
  hashed before and after and the install fails loudly if any changed.
  basehub.cfg is never created: write it yourself (see status_hub\README.md).

  startup.lua is copied if missing or empty. A different, non-empty one is kept
  (with a warning) unless -ReplaceStartup is given; then it is backed up and
  replaced. If a file or folder named "startup" exists, startup.lua is never
  installed.
.PARAMETER Program
  hub, smelter, wool, player_info or hubsend.
.PARAMETER ComputerDir
  The computer's folder, e.g.
  ...\saves\<world>\computercraft\computer\<id>. Required; it must exist.
  There is no default.
.PARAMETER ReplaceStartup
  Back up and replace an existing, different startup.lua.
.EXAMPLE
  .\install.ps1 -Program hub -ComputerDir "$env:APPDATA\...\computercraft\computer\3" -WhatIf
.EXAMPLE
  .\install.ps1 -Program hubsend -ComputerDir "D:\mc\saves\Base\computercraft\computer\7"
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet('hub', 'smelter', 'wool', 'player_info', 'hubsend')]
  [string]$Program,
  [Parameter(Mandatory = $true)]
  [string]$ComputerDir,
  [switch]$ReplaceStartup
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $MyInvocation.MyCommand.Path

if (-not (Test-Path -LiteralPath $ComputerDir -PathType Container)) {
  throw "Computer folder not found: $ComputerDir (it must already exist)"
}
$ComputerDir = (Resolve-Path -LiteralPath $ComputerDir).Path

# Files per program, in copy order (entry point last).
$notifyLib = @{ Src = 'libs\notify.lua' }
$bmLib = @{ Src = 'libs\ButtonManager.lua' }
$hubsend = @{ Src = 'status_hub\hubsend.lua' }
$plans = @{
  hub         = @($notifyLib, $bmLib, @{ Src = 'status_hub\hublib.lua' },
                  @{ Src = 'status_hub\startup.lua'; Kind = 'startup' }, @{ Src = 'status_hub\status_hub.lua'; Kind = 'entry' })
  smelter     = @($notifyLib, $hubsend, @{ Src = 'super_smelter\smelter.cfg'; Kind = 'cfg' },
                  @{ Src = 'super_smelter\startup.lua'; Kind = 'startup' }, @{ Src = 'super_smelter\super_smelter.lua'; Kind = 'entry' })
  wool        = @($notifyLib, $bmLib, $hubsend,
                  @{ Src = 'wool_farm\startup.lua'; Kind = 'startup' }, @{ Src = 'wool_farm\wool_farm.lua'; Kind = 'entry' })
  player_info = @($notifyLib, $hubsend,
                  @{ Src = 'player_info\startup.lua'; Kind = 'startup' }, @{ Src = 'player_info\player_info.lua'; Kind = 'entry' })
  hubsend     = @($notifyLib, @{ Src = 'status_hub\hubsend.lua'; Kind = 'entry' })
}

# Data files of every program (never written; checked before and after).
$dataNames = @('hub_state', 'hub_state.tmp', 'hub_state.bad', 'ui_state.dat',
  'smelter.cfg', 'smelter_setup', 'smelter_stats', 'smelter_state', 'smelter.log', 'smelter.log.old',
  'chest_wool_data', 'chest_wool_data.tmp', 'activity_log.dat', 'activity_log.dat.tmp',
  'player_data.txt', 'marks.txt')
$dataPatterns = @('basehub.cfg*', 'nav.db*', 'radar.db*', 'hud.cfg*', 'visits.db*')

function Test-DataFile([string]$name) {
  if ($dataNames -contains $name) { return $true }
  foreach ($p in $dataPatterns) { if ($name -like $p) { return $true } }
  return $false
}

function Get-DataHashes {
  $h = @{}
  Get-ChildItem -LiteralPath $ComputerDir -Force | Where-Object { Test-DataFile $_.Name } | ForEach-Object {
    if ($_.PSIsContainer) { $h[$_.Name] = 'folder' }
    else { $h[$_.Name] = Get-Hash $_.FullName }
  }
  return $h
}

# .NET directly: Get-FileHash returns nothing while -WhatIf is in effect (PowerShell 5.1).
function Get-Hash([string]$path) {
  $s = [IO.File]::OpenRead($path)
  try { return [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($s)) } finally { $s.Close() }
}

# Check every source before copying anything.
$items = @()
$missing = @()
foreach ($p in $plans[$Program]) {
  $src = Join-Path $repo $p.Src
  $kind = if ($p.Kind) { $p.Kind } else { 'file' }
  $name = Split-Path -Leaf $src
  $exists = Test-Path -LiteralPath $src -PathType Leaf
  if (-not $exists -and $kind -ne 'startup') { $missing += $p.Src }
  if ($kind -ne 'cfg' -and (Test-DataFile $name)) { throw "Refusing to install a data file: $name" }
  $items += [pscustomobject]@{ Src = $src; Rel = $p.Src; Name = $name; Kind = $kind; Exists = $exists }
}
if ($missing.Count -gt 0) { throw "Source files missing, nothing copied: $($missing -join ', ')" }
foreach ($it in $items) {
  if (Test-Path -LiteralPath (Join-Path $ComputerDir $it.Name) -PathType Container) {
    throw "A folder named $($it.Name) is in the way in the computer; nothing copied"
  }
}

$before = Get-DataHashes
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
# One backup folder per run, named after the program and the computer folder,
# never shared with another run (even in the same second).
$leaf = (Split-Path -Leaf $ComputerDir) -replace '[^\w.-]', '_'
$backupDir = $null; $backupRel = $null
$copied = 0; $skipped = 0; $backedUp = 0; $createdCfg = $null

function Backup-File([string]$dest, [string]$name) {
  if (-not $script:backupDir) {
    $base = "install-backups\$stamp-$Program-$leaf"; $rel = $base; $i = 1
    while (Test-Path -LiteralPath (Join-Path $repo $rel)) { $i++; $rel = "$base-$i" }
    $script:backupRel = $rel
    $script:backupDir = Join-Path $repo $rel
    New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
  }
  Copy-Item -LiteralPath $dest -Destination (Join-Path $script:backupDir $name)
  $script:backedUp++
}

foreach ($it in $items) {
  $dest = Join-Path $ComputerDir $it.Name

  if ($it.Kind -eq 'startup') {
    $plain = Join-Path $ComputerDir 'startup'
    if (Test-Path -LiteralPath $plain) {
      $w = "skipped  startup.lua: a file or folder named 'startup' exists in the computer; it was left alone"
      Write-Warning $w; continue
    }
    if (-not $it.Exists) { Write-Host "skipped  startup.lua: not in this build ($($it.Rel))"; continue }
  }

  if ($it.Kind -eq 'cfg' -and (Test-Path -LiteralPath $dest)) {
    Write-Host "kept     $($it.Name) (your settings are never overwritten)"; $skipped++; continue
  }

  if (Test-Path -LiteralPath $dest -PathType Leaf) {
    if ((Get-Hash $dest) -eq (Get-Hash $it.Src)) { Write-Host "same     $($it.Name)"; $skipped++; continue }
    if ($it.Kind -eq 'startup') {
      $text = Get-Content -LiteralPath $dest -Raw
      if (-not [string]::IsNullOrWhiteSpace($text) -and -not $ReplaceStartup) {
        $w = "kept     startup.lua: yours differs; run again with -ReplaceStartup to back it up and replace it"
        Write-Warning $w; continue
      }
    }
    if ($PSCmdlet.ShouldProcess($dest, "Back up to install-backups and overwrite with $($it.Src)")) {
      Backup-File $dest $it.Name
      Copy-Item -LiteralPath $it.Src -Destination $dest -Force
      Write-Host "updated  $($it.Name)  (old copy in $backupRel)"
      $copied++
    } else { Write-Host "would update $($it.Name) (old copy backed up first)" }
  } elseif (Test-Path -LiteralPath $dest) {
    throw "A folder is in the way: $dest"
  } else {
    if ($PSCmdlet.ShouldProcess($dest, "Copy new file $($it.Src)")) {
      Copy-Item -LiteralPath $it.Src -Destination $dest
      Write-Host "new      $($it.Name)"
      $copied++
      if ($it.Kind -eq 'cfg') { $createdCfg = $it.Name }
    } else { Write-Host "would copy $($it.Name)" }
  }
}

$after = Get-DataHashes
$changed = @()
foreach ($k in $before.Keys) { if ($after[$k] -ne $before[$k]) { $changed += $k } }
foreach ($k in $after.Keys) { if (-not $before.ContainsKey($k) -and $k -ne $createdCfg) { $changed += $k } }
if ($changed.Count -gt 0) { throw "DATA FILES CHANGED during install: $($changed -join ', ')" }

$entry = $items | Where-Object { $_.Kind -eq 'entry' }
Write-Host ""
Write-Host "Program: $Program   Target: $ComputerDir"
Write-Host ("{0} copied, {1} unchanged, {2} backed up. Data files untouched: {3}" -f $copied, $skipped, $backedUp, (($before.Keys | Sort-Object) -join ', '))
if (-not (Select-String -LiteralPath $entry.Src -Pattern 'notify' -SimpleMatch -Quiet)) {
  Write-Host "Note: this version of $($entry.Name) sends no notifications yet."
}
if (-not (Test-Path -LiteralPath (Join-Path $ComputerDir 'basehub.cfg'))) {
  Write-Host "Reminder: create basehub.cfg in the computer folder, the same on every computer:"
  Write-Host '  { channel = 4210, key = "change-me" }'
}
if ($WhatIfPreference) { Write-Host "(dry run: nothing was changed)" }
