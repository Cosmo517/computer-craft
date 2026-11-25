<#
.SYNOPSIS
  Copy NavHUD into a ComputerCraft computer folder.
.DESCRIPTION
  Copies src\*.lua, docs\NAVHUD.md and the in-game tests (tests\*test.lua) into
  the computer folder. Never touches data files (nav.db*, radar.db*, hud.cfg*,
  visits.db*). Every file it overwrites is first backed up to
  install-backups\<timestamp>\ inside this repo. Identical files are skipped.
  Data files are hashed before and after and the install fails loudly if any changed.
.EXAMPLE
  .\install.ps1 -WhatIf                     # dry run against the default computer
  .\install.ps1                             # install to the default computer
  .\install.ps1 -ComputerDir C:\temp\comp   # install somewhere else
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
  [string]$ComputerDir = "$env:APPDATA\PrismLauncher\instances\dlg9\minecraft\saves\CC_Testing\computercraft\computer\1"
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $MyInvocation.MyCommand.Path

if (-not (Test-Path -LiteralPath $ComputerDir -PathType Container)) {
  throw "Computer folder not found: $ComputerDir"
}
$ComputerDir = (Resolve-Path -LiteralPath $ComputerDir).Path

function Test-DataFile([string]$name) {
  return ($name -like 'nav.db*') -or ($name -like 'radar.db*') -or ($name -like 'hud.cfg*') -or ($name -like 'visits.db*')
}

function Get-DataHashes {
  $h = @{}
  Get-ChildItem -LiteralPath $ComputerDir -File | Where-Object { Test-DataFile $_.Name } | ForEach-Object {
    $h[$_.Name] = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
  }
  return $h
}

$files = @()
$files += Get-ChildItem -LiteralPath (Join-Path $repo 'src') -Filter '*.lua' -File
$files += Get-Item -LiteralPath (Join-Path $repo 'docs\NAVHUD.md')
$files += Get-ChildItem -LiteralPath (Join-Path $repo 'tests') -Filter '*test.lua' -File
# the entry point last, so a restart during the copy never loads it without its modules
$files = @($files | Where-Object { $_.Name -ne 'navhud.lua' }) + @($files | Where-Object { $_.Name -eq 'navhud.lua' })

$before = Get-DataHashes
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupDir = Join-Path $repo "install-backups\$stamp"
$copied = 0; $skipped = 0; $backedUp = 0

foreach ($f in $files) {
  if (Test-DataFile $f.Name) { throw "Refusing to install a data file: $($f.Name)" }
  $dest = Join-Path $ComputerDir $f.Name
  if (Test-Path -LiteralPath $dest) {
    $same = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
    if ($same) { Write-Host "same     $($f.Name)"; $skipped++; continue }
    if ($PSCmdlet.ShouldProcess($dest, "Back up to $backupDir and overwrite with $($f.FullName)")) {
      if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir | Out-Null }
      Copy-Item -LiteralPath $dest -Destination (Join-Path $backupDir $f.Name)
      Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
      Write-Host "updated  $($f.Name)  (old copy in install-backups\$stamp)"
      $copied++; $backedUp++
    }
  } else {
    if ($PSCmdlet.ShouldProcess($dest, "Copy new file $($f.FullName)")) {
      Copy-Item -LiteralPath $f.FullName -Destination $dest
      Write-Host "new      $($f.Name)"
      $copied++
    }
  }
}

$after = Get-DataHashes
$changed = @()
foreach ($k in $before.Keys) { if ($after[$k] -ne $before[$k]) { $changed += $k } }
foreach ($k in $after.Keys) { if (-not $before.ContainsKey($k)) { $changed += $k } }
if ($changed.Count -gt 0) { throw "DATA FILES CHANGED during install: $($changed -join ', ')" }

Write-Host ""
Write-Host "Target: $ComputerDir"
Write-Host ("{0} copied, {1} unchanged, {2} backed up. Data files untouched: {3}" -f $copied, $skipped, $backedUp, (($before.Keys | Sort-Object) -join ', '))
if ($WhatIfPreference) { Write-Host "(dry run: nothing was changed)" }
