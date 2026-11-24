<#
.SYNOPSIS
  Installs VolumeMemory into a dev copy of Nuclear Nightmare, or removes it.
.DESCRIPTION
  Installs ue4ss/Mods/VolumeMemory/{mod.json, Scripts/main.lua, memory.lua, store.lua, json.lua} and writes
  "VolumeMemory : 1" into mods.txt right above "Keybinds : 1" (moving it there if it was elsewhere). Standalone: needs
  UE4SS only, no other mod, and ships no asset. Never writes outside Mods/VolumeMemory, Mods/VolumeMemoryDriver and
  their mods.txt lines.
  The player's remembered volumes (Mods/VolumeMemory/volumes.json and its .tmp/.bak/moved-aside copies) are kept by
  every deploy and by -Remove; nothing here deletes them.
  -Test also installs the test driver (test/VolumeMemoryDriver as Mods/VolumeMemoryDriver, its line right above the
  mod's) and writes the scenario to its Scripts/scenario.txt. A test deploy changes the store only as the scenario
  needs, after moving an existing volumes.json aside to volumes.pre-test-<yyyyMMdd-HHmmss>.json:
    vm-a    writes a malformed volumes.json (the mod must move it aside at load).
    -Seed <file> (vm-b, pair-restore): copies that file (at most 256 KiB) to volumes.json: a store a previous run wrote.
  -Remove deletes Mods/VolumeMemoryDriver and Mods/VolumeMemory's files except the store files (the folder stays only
  when it still holds some), and their mods.txt lines; nothing else changes (mods.txt keeps its bytes when it had no
  such line).
  -Staged: $Instance is a host-side staging folder (a fake copy), not a game copy; only the running-game check is
  skipped.
  Pass the main checkout's instance path when running from a worktree.
.EXAMPLE
  ./deploy.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774
  ./deploy.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Test -Scenario vm-a
  ./deploy.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Remove
#>
param(
    [Parameter(Mandatory)] [string] $Instance,
    [switch] $Test,
    [ValidateSet('vm-a', 'vm-b', 'pair-record', 'pair-restore', 'pair-client')] [string] $Scenario = 'vm-a',
    [string] $Seed,
    [switch] $Remove,
    [switch] $Staged
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'deploy-lib.ps1')

$here     = $PSScriptRoot
$manifest = Get-Content (Join-Path $here 'mod.json') -Raw | ConvertFrom-Json
$name     = $manifest.name
$driver   = "${name}Driver"
$inst     = (Resolve-Path $Instance).Path
$win64    = Join-Path $inst 'NuclearNightmare\Binaries\Win64'
$ue4ss    = Join-Path $win64 'ue4ss'
$modsDir  = Join-Path $ue4ss 'Mods'
$modsTxt  = Join-Path $modsDir 'mods.txt'
$dir      = Join-Path $modsDir $name
$store    = Join-Path $dir 'volumes.json'
$maxSeed  = 262144

function Stop-Deploy([string] $why) { Write-Host "$name not deployed: $why"; exit 1 }

if (-not (Test-Path (Join-Path $win64 'NuclearNightmare-Win64-Shipping.exe'))) { Stop-Deploy "not a game instance: $inst" }
if (-not (Test-Path (Join-Path $ue4ss 'UE4SS.dll'))) { Stop-Deploy "UE4SS is not installed in $win64" }
if (-not (Test-Path $modsTxt)) { Stop-Deploy "no mods.txt in $modsDir" }
if (-not $Staged -and (Get-Process -Name 'NuclearNightmare*' -ErrorAction SilentlyContinue)) { Stop-Deploy 'Nuclear Nightmare is running; close it first.' }
if ($Seed -and -not $Test) { Stop-Deploy '-Seed needs -Test.' }
if ($Seed -and $Scenario -eq 'vm-a') { Stop-Deploy '-Seed does not go with vm-a (vm-a seeds a malformed store itself).' }
if ($Seed) {
    if (-not (Test-Path -LiteralPath $Seed -PathType Leaf)) { Stop-Deploy "no seed file at $Seed" }
    if ((Get-Item -LiteralPath $Seed).Length -gt $maxSeed) { Stop-Deploy "the seed file is larger than $maxSeed bytes" }
}

# Everything of the mod's folder except the store files; the driver's folder entirely.
function Clear-ModFiles {
    Remove-Item (Join-Path $modsDir $driver) -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path $dir)) { return }
    Get-ChildItem -LiteralPath $dir -Force | Where-Object { $_.PSIsContainer -or -not (Test-StoreFileName $_.Name) } | Remove-Item -Recurse -Force
}
# A test that changes the store moves the existing one aside first.
function Move-StoreAside {
    if (-not (Test-Path -LiteralPath $store)) { return }
    $to = Join-Path $dir ("volumes.pre-test-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $k = 2
    while (Test-Path -LiteralPath $to) { $to = Join-Path $dir ("volumes.pre-test-{0}-{1}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $k); $k++ }
    Move-Item -LiteralPath $store $to
    Write-Host "  moved the existing volumes.json aside to $(Split-Path $to -Leaf)"
}

$file  = Read-ModsTxt $modsTxt
$mine  = @($name, $driver)
$clean = Edit-ModsTxt -Lines $file.Lines -Remove $mine

if ($Remove) {
    Clear-ModFiles
    $kept = @(if (Test-Path $dir) { Get-ChildItem -LiteralPath $dir -Force })
    if ((Test-Path $dir) -and -not $kept) { Remove-Item $dir -Force }
    if ($clean.Count -ne $file.Lines.Count) { Write-ModsTxt $modsTxt $file $clean }
    Write-Host "$name removed (and $driver, if it was installed)$(if ($kept) { "; kept the remembered volumes in Mods/$name ($($kept.Name -join ', '))" })."
    return
}

Clear-ModFiles
New-Item -ItemType Directory -Force (Join-Path $dir 'Scripts') | Out-Null
Copy-Item (Join-Path $here 'mod.json') $dir -Force
foreach ($f in $ModScripts) { Copy-Item (Join-Path $here "Scripts\$f") (Join-Path $dir 'Scripts') -Force }

$add = @($name)
if ($Test) {
    $ds = Join-Path $modsDir "$driver\Scripts"
    New-Item -ItemType Directory -Force $ds | Out-Null
    Copy-Item (Join-Path $here "test\$driver\Scripts\main.lua") $ds -Force
    [IO.File]::WriteAllText((Join-Path $ds 'scenario.txt'), $Scenario)
    if ($Scenario -eq 'vm-a') {
        Move-StoreAside
        [IO.File]::WriteAllText($store, '{"version":1,"players": this is not JSON')
        Write-Host '  seeded a malformed volumes.json (vm-a: the mod must move it aside)'
    } elseif ($Seed) {
        Move-StoreAside
        [IO.File]::WriteAllBytes($store, [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Seed).Path))
        Write-Host "  seeded volumes.json from $Seed"
    }
    $add = @($driver, $name)
}
$lines = Edit-ModsTxt -Lines $clean -Add $add
Write-ModsTxt $modsTxt $file $lines

Write-Host "$name $($manifest.version) deployed$(if ($Test) { " with $driver (scenario $Scenario)" }):"
foreach ($d in $mine) {
    $p = Join-Path $modsDir $d
    if (Test-Path $p) { Get-ChildItem $p -Recurse -File | ForEach-Object { Write-Host "  Mods/$d/$($_.FullName.Substring($p.Length + 1)) ($($_.Length) bytes)" } }
}
Write-Host "mods.txt: $(($lines | Where-Object { $_ -match '^\s*[\w-]+\s*:\s*1' }) -join ', ')"
