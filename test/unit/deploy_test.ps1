<#
.SYNOPSIS
  Unit tests for deploy-lib.ps1 (mods.txt editing, store file names), deploy.ps1 end to end against a fake game
  instance in a temp folder (never a real copy: no game, no UE4SS, only the files deploy.ps1 looks at), build.ps1's
  package, and the manifest's fields.
.EXAMPLE
  pwsh -NoProfile -File test/unit/deploy_test.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $repo 'deploy-lib.ps1')
$script:passed = 0; $script:failed = 0
function Ok([bool] $cond, [string] $name, $detail) {
    if ($cond) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name$(if ($null -ne $detail) { " -- $detail" })" }
}
function Eq($got, $want, [string] $name) { Ok ($got -eq $want) $name "got '$got', want '$want'" }
$N = 'VolumeMemory'; $Dr = 'VolumeMemoryDriver'

# ---------------------------------------------------------------- mods.txt editing and store names
$stock = @('CheatManagerEnablerMod : 1', 'ActorDumperMod : 0', 'BPModLoaderMod : 1', 'Keybinds : 1', '', '; comment')
$r = Edit-ModsTxt -Lines $stock -Add @($N)
Eq ($r -join '|') (@('CheatManagerEnablerMod : 1', 'ActorDumperMod : 0', 'BPModLoaderMod : 1', "$N : 1", 'Keybinds : 1', '', '; comment') -join '|') 'mods.txt: right above Keybinds'
$r = Edit-ModsTxt -Lines (@("$N : 0") + $stock + @("  ${N}:1")) -Add @($Dr, $N)
Eq ($r -join '|') (@('CheatManagerEnablerMod : 1', 'ActorDumperMod : 0', 'BPModLoaderMod : 1', "$Dr : 1", "$N : 1", 'Keybinds : 1', '', '; comment') -join '|') 'mods.txt: old lines replaced; driver above the mod'
$r = Edit-ModsTxt -Lines @("$N : 1", "${N}Extra : 1", 'Keybinds : 1') -Remove @($N)
Eq ($r -join '|') "${N}Extra : 1|Keybinds : 1" 'mods.txt: remove only this name (not a longer one)'
foreach ($fn in 'volumes.json', 'volumes.json.tmp', 'volumes.json.bak', 'volumes.bad-20261123-220000.json', 'volumes.bad-20261123-220000-2.json', 'volumes.pre-test-20261123-220000.json') {
    Ok (Test-StoreFileName $fn) "store name: $fn"
}
foreach ($fn in 'main.lua', 'mod.json', 'volumes.txt', 'xvolumes.json', 'volumes.json.old', 'volumes/x.json') { Ok (-not (Test-StoreFileName $fn)) "not a store name: $fn" }

# ---------------------------------------------------------------- deploy.ps1 against a fake instance
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("vm-deploy-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
function New-FakeInstance([string] $modsTxt = "CheatManagerEnablerMod : 1`r`nBPModLoaderMod : 1`r`nKeybinds : 1`r`n", [switch] $NoUE4SS) {
    $i = Join-Path $tmp ([guid]::NewGuid().ToString('N').Substring(0, 6))
    $w = Join-Path $i 'NuclearNightmare\Binaries\Win64'
    New-Item -ItemType Directory -Force (Join-Path $w 'ue4ss\Mods') | Out-Null
    Set-Content (Join-Path $w 'NuclearNightmare-Win64-Shipping.exe') 'fake'
    if (-not $NoUE4SS) { Set-Content (Join-Path $w 'ue4ss\UE4SS.dll') 'fake' }
    [IO.File]::WriteAllText((Join-Path $w 'ue4ss\Mods\mods.txt'), $modsTxt)
    $i
}
function Deploy([string] $inst, [string[]] $more = @()) {
    $out = & pwsh -NoProfile -NonInteractive -File (Join-Path $repo 'deploy.ps1') -Instance $inst -Staged @more 2>&1 | Out-String
    @{ Code = $LASTEXITCODE; Out = $out }
}
function Files([string] $dir) { @(Get-ChildItem $dir -Recurse -File | ForEach-Object { $_.FullName.Substring($dir.Length + 1) } | Sort-Object) -join ',' }
try {
    $i = New-FakeInstance
    $mods = Join-Path $i 'NuclearNightmare\Binaries\Win64\ue4ss\Mods'
    $dir = Join-Path $mods $N
    $orig = [IO.File]::ReadAllBytes((Join-Path $mods 'mods.txt'))
    $r = Deploy $i
    Eq $r.Code 0 'deploy: exit 0'
    Eq (Files $dir) 'mod.json,Scripts\json.lua,Scripts\main.lua,Scripts\memory.lua,Scripts\store.lua' 'deploy: exactly the five files (no tests, no docs, no asset)'
    Ok (-not (Test-Path (Join-Path $mods $Dr))) 'deploy: no driver without -Test'
    Eq ([IO.File]::ReadAllText((Join-Path $mods 'mods.txt'))) "CheatManagerEnablerMod : 1`r`nBPModLoaderMod : 1`r`n$N : 1`r`nKeybinds : 1`r`n" 'deploy: mods.txt line above Keybinds, CRLF kept'

    # The player's store survives a redeploy (and stray files don't).
    [IO.File]::WriteAllText((Join-Path $dir 'volumes.json'), '{"version":1,"players":{}}')
    Set-Content (Join-Path $dir 'volumes.bad-20261123-220000.json') 'bad'
    Set-Content (Join-Path $dir 'Scripts\stray.lua') 'x'
    $r = Deploy $i
    Eq ([IO.File]::ReadAllText((Join-Path $dir 'volumes.json'))) '{"version":1,"players":{}}' 'redeploy: volumes.json kept byte for byte'
    Ok (Test-Path (Join-Path $dir 'volumes.bad-20261123-220000.json')) 'redeploy: a moved-aside store kept'
    Ok (-not (Test-Path (Join-Path $dir 'Scripts\stray.lua'))) 'redeploy: a stray script removed'

    # -Test vm-a: the existing store moved aside, a malformed one seeded, the driver above the mod.
    New-Item -ItemType Directory -Force (Join-Path $mods "$Dr\Scripts") | Out-Null
    foreach ($s in 'request.txt', 'done.txt') { Set-Content (Join-Path $mods "$Dr\Scripts\$s") 'stale' }
    $r = Deploy $i @('-Test', '-Scenario', 'vm-a')
    Eq $r.Code 0 'deploy -Test vm-a: exit 0'
    Eq ([IO.File]::ReadAllText((Join-Path $mods "$Dr\Scripts\scenario.txt"))) 'vm-a' 'deploy -Test: scenario.txt'
    Eq (@(Get-ChildItem (Join-Path $mods "$Dr\Scripts") -File | ForEach-Object Name | Sort-Object) -join ',') 'main.lua,scenario.txt' 'deploy -Test: stale request/done files gone'
    $aside = @(Get-ChildItem $dir -Filter 'volumes.pre-test-*.json')
    Eq $aside.Count 1 'deploy -Test vm-a: the existing store moved aside'
    Eq ([IO.File]::ReadAllText($aside[0].FullName)) '{"version":1,"players":{}}' 'deploy -Test vm-a: ... unchanged'
    Ok ([IO.File]::ReadAllText((Join-Path $dir 'volumes.json')) -match 'this is not JSON') 'deploy -Test vm-a: a malformed volumes.json seeded'
    Eq ([IO.File]::ReadAllText((Join-Path $mods 'mods.txt'))) "CheatManagerEnablerMod : 1`r`nBPModLoaderMod : 1`r`n$Dr : 1`r`n$N : 1`r`nKeybinds : 1`r`n" 'deploy -Test: driver line right above the mod'

    # -Test vm-b -Seed: the seed copied; without -Seed, the store is left as it is (a real relaunch).
    $seed = Join-Path $tmp 'seed.json'
    [IO.File]::WriteAllText($seed, '{"version":1,"players":{"76561198000000042":{"v":0.3,"name":"Me","changed":1}}}')
    $r = Deploy $i @('-Test', '-Scenario', 'vm-b', '-Seed', $seed)
    Eq $r.Code 0 'deploy -Seed: exit 0'
    Eq ([IO.File]::ReadAllText((Join-Path $dir 'volumes.json'))) ([IO.File]::ReadAllText($seed)) 'deploy -Seed: volumes.json is the seed'
    Eq @(Get-ChildItem $dir -Filter 'volumes.pre-test-*.json').Count 2 'deploy -Seed: the malformed one moved aside too'
    $before = [IO.File]::ReadAllText((Join-Path $dir 'volumes.json'))
    $r = Deploy $i @('-Test', '-Scenario', 'vm-b')
    Eq ([IO.File]::ReadAllText((Join-Path $dir 'volumes.json'))) $before 'deploy -Test vm-b without -Seed: the store untouched'
    $r = Deploy $i @('-Test', '-Scenario', 'vm-a', '-Seed', $seed)
    Ok ($r.Code -ne 0) 'deploy: -Seed with vm-a refused' $r.Out
    $r = Deploy $i @('-Seed', $seed)
    Ok ($r.Code -ne 0) 'deploy: -Seed without -Test refused' $r.Out
    $big = Join-Path $tmp 'big.json'; [IO.File]::WriteAllText($big, ('x' * 262145))
    $r = Deploy $i @('-Test', '-Scenario', 'vm-b', '-Seed', $big)
    Ok ($r.Code -ne 0 -and $r.Out -match 'larger than') 'deploy: an oversized seed refused' $r.Out
    $r = Deploy $i @('-Test', '-Scenario', 'bogus')
    Ok ($r.Code -ne 0) 'deploy -Test -Scenario bogus: refused' $r.Out
    foreach ($sc in 'pair-record', 'pair-restore', 'pair-client') {
        $r = Deploy $i @('-Test', '-Scenario', $sc)
        Eq ([IO.File]::ReadAllText((Join-Path $mods "$Dr\Scripts\scenario.txt"))) $sc "deploy -Test -Scenario ${sc}: scenario.txt"
    }

    # Back to a plain deploy: the driver goes, the stores stay.
    $r = Deploy $i
    Ok (-not (Test-Path (Join-Path $mods $Dr))) 'deploy again without -Test: driver removed'
    Eq ([IO.File]::ReadAllText((Join-Path $mods 'mods.txt'))) "CheatManagerEnablerMod : 1`r`nBPModLoaderMod : 1`r`n$N : 1`r`nKeybinds : 1`r`n" 'deploy again: one line'

    # -Remove: the mod's files and lines go, the remembered volumes stay.
    $r = Deploy $i @('-Remove')
    Eq $r.Code 0 'remove: exit 0'
    Ok (-not (Test-Path (Join-Path $dir 'mod.json')) -and -not (Test-Path (Join-Path $dir 'Scripts'))) 'remove: the mod''s files gone'
    Ok (Test-Path (Join-Path $dir 'volumes.json')) 'remove: volumes.json kept'
    Ok ($r.Out -match 'kept the remembered volumes') 'remove: says it kept them' $r.Out
    Ok ([Linq.Enumerable]::SequenceEqual([byte[]]$orig, [IO.File]::ReadAllBytes((Join-Path $mods 'mods.txt')))) 'remove: mods.txt byte-identical to before'
    # With no store, -Remove leaves no folder.
    $i2 = New-FakeInstance
    $m2 = Join-Path $i2 'NuclearNightmare\Binaries\Win64\ue4ss\Mods'
    [void](Deploy $i2); [void](Deploy $i2 @('-Remove'))
    Ok (-not (Test-Path (Join-Path $m2 $N))) 'remove without a store: folder gone'

    $i = New-FakeInstance -NoUE4SS
    $r = Deploy $i
    Eq $r.Code 1 'refuse: no UE4SS -> exit 1'
    Ok ($r.Out -match 'UE4SS is not installed') 'refuse: says why' $r.Out
    $r = Deploy $tmp
    Eq $r.Code 1 'refuse: not a game instance -> exit 1'

    # build.ps1: the package holds mod.json and the four scripts.
    $out = & pwsh -NoProfile -NonInteractive -File (Join-Path $repo 'build.ps1') 2>&1 | Out-String
    Eq $LASTEXITCODE 0 'build: exit 0'
    $pkg = Join-Path $repo "build\package\Mods\$N"
    Eq (Files $pkg) 'mod.json,Scripts\json.lua,Scripts\main.lua,Scripts\memory.lua,Scripts\store.lua' 'build: the package'

    # The manifest: every field AGENTS.md requires, the SPEC's scope, no dependency, the naming convention.
    $m = Get-Content (Join-Path $repo 'mod.json') -Raw | ConvertFrom-Json
    foreach ($k in 'id', 'name', 'version', 'scope', 'game', 'ue4ss', 'dependsOn') { Ok ($null -ne $m.$k) "mod.json: has $k" }
    Eq $m.id 'nuclearnightmare-community.volume-memory' 'mod.json: id'
    Eq $m.name $N 'mod.json: name (capitalized)'
    Eq $m.displayName 'Volume Memory' 'mod.json: displayName'
    Eq (@($m.categories) -join ',') 'audio,qol' 'mod.json: categories'
    Ok ($m.version -cmatch '^\d+\.\d+\.\d+$') 'mod.json: version (semver)'
    Eq $m.scope 'client' 'mod.json: scope client'
    Eq @($m.dependsOn).Count 0 'mod.json: standalone (no dependsOn)'
    Ok ($m.game.version -cmatch '^V\d+(\.\d+)*$') 'mod.json: game version (V<n>.<n>...)'
    Ok ($m.game.build -cmatch '^\d+$') 'mod.json: game build (digits)'
    Eq $m.ue4ss 'v3.0.1-1181-g83330635' 'mod.json: the pinned UE4SS'
    Eq $m.license 'MIT' 'mod.json: MIT'
    $main = Get-Content (Join-Path $repo 'Scripts\main.lua') -Raw
    Ok ($main -match "local ME, VERSION = `"$([regex]::Escape($m.name))`", `"$([regex]::Escape($m.version))`"") 'main.lua: name and version match mod.json'
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $repo 'build') -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "deploy_test: $script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
