<#
.SYNOPSIS
  Unit tests for test/pair/volume-scenarios.ps1 without the VM or a game: the file loads on its own and into a
  $PairScenarios table in pair.ps1's shape, the stages hold exactly what deploy.ps1 -Test installs (the rejoin's seeded
  with the first session's store), the store taken from the host driver's STOREHEX line, the end wait (pair.ps1's
  helpers stubbed), and the verdict over synthetic host and VM logs.
.EXAMPLE
  pwsh -NoProfile -File test/unit/pair_test.ps1
#>
# The test stubs Start-Sleep so the end wait doesn't wait.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'test stub')]
param()
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot)
$V = (Get-Content (Join-Path $repo 'mod.json') -Raw | ConvertFrom-Json).version # the load line's version, never pinned
$script:passed = 0; $script:failed = 0
function Ok([bool] $cond, [string] $name, $detail) {
    if ($cond) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name$(if ($null -ne $detail) { " -- $detail" })" }
}
function Eq($got, $want, [string] $name) { Ok ($got -eq $want) $name "got '$got', want '$want'" }

$errs = $null
[void][Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'test\pair\volume-scenarios.ps1'), [ref]$null, [ref]$errs)
Eq @($errs).Count 0 'parse: no syntax errors'
$script:PairScenarios = @{ 'b5' = @{ Summary = 'built-in' } }
. (Join-Path $repo 'test\pair\volume-scenarios.ps1')
foreach ($n in 'vm-pair', 'vm-pair-rejoin') { Ok ($PairScenarios.ContainsKey($n)) "load: adds $n" }
Eq $PairScenarios['b5'].Summary 'built-in' 'load: leaves built-ins alone'
Ok (@($PairScenarios.Keys | Where-Object { $_ -ne 'b5' -and $_ -cnotmatch '^[a-z0-9-]+$' }).Count -eq 0) 'load: names pass pair.ps1''s name rule'
foreach ($n in 'vm-pair', 'vm-pair-rejoin') {
    $sc = $PairScenarios[$n]
    foreach ($k in 'Summary', 'Prereq', 'HostModPaths', 'VMSetup', 'VMRestore', 'AfterJoin', 'Check') { Ok ($null -ne $sc[$k]) "$n shape: has $k" }
    foreach ($k in 'Prereq', 'HostModPaths', 'VMSetup', 'VMRestore', 'AfterJoin', 'Check') { Ok ($sc[$k] -is [scriptblock]) "$n shape: $k is a scriptblock" }
    Ok ($sc.LobbyOnly -and $sc.LobbyMinutes -ge 6) "$n shape: a lobby long enough ($($sc.LobbyMinutes) min)"
    Ok ($sc.VMSetup.ToString() -match 'pair-client' -and $sc.VMSetup.ToString() -match '\$s\.Driver' -and $sc.VMSetup.ToString() -notmatch '\$s\.Mod') "$n shape: B gets the driver alone, never VolumeMemory"
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("vm-pair-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $tmp | Out-Null
try {
    # The stages: what deploy.ps1 -Test installs, nothing more; the rejoin's store is the seed.
    $s = Get-VmStage 'pair-record'
    Eq (Split-Path $s.Mod -Leaf) 'VolumeMemory' 'stage: the mod folder'
    Eq (@(Get-ChildItem $s.Mod -Recurse -File | ForEach-Object { $_.FullName.Substring($s.Mod.Length + 1) } | Sort-Object) -join ',') 'mod.json,Scripts\json.lua,Scripts\main.lua,Scripts\memory.lua,Scripts\store.lua' 'stage: the mod''s files, no store'
    Eq ([IO.File]::ReadAllText((Join-Path $s.Driver 'Scripts\scenario.txt'))) 'pair-record' 'stage: scenario pair-record'
    $seed = Join-Path $tmp 'vm-pair.store.json'
    [IO.File]::WriteAllText($seed, '{"version":1,"players":{"76561198000000043":{"v":0.3,"name":"B","changed":1}}}')
    $s = Get-VmStage 'pair-restore' $seed
    Eq ([IO.File]::ReadAllText((Join-Path $s.Mod 'volumes.json'))) ([IO.File]::ReadAllText($seed)) 'stage: the rejoin is seeded with the first session''s store'
    $outDir = $tmp; $modsDir = Join-Path $tmp 'Mods'; $inst = $tmp
    $hm = @(& $PairScenarios['vm-pair-rejoin'].HostModPaths)
    Eq (@($hm | ForEach-Object { Split-Path $_ -Leaf }) -join ',') 'VolumeMemoryDriver,VolumeMemory' 'stage: HostModPaths returns the driver, then the mod'
    Remove-Item $seed
    $threw = $false; try { & $PairScenarios['vm-pair-rejoin'].Prereq } catch { $threw = "$_" -match 'run -Scenario vm-pair first' }
    Ok $threw 'prereq: the rejoin needs the first session''s store'
    New-Item -ItemType Directory -Force (Join-Path $modsDir 'VolumeMemory') | Out-Null
    $threw = $false; try { & $PairScenarios['vm-pair'].Prereq } catch { $threw = "$_" -match 'already has VolumeMemory' }
    Ok $threw 'prereq: refuses a host copy that already has VolumeMemory'

    # The store from the host driver's lines.
    $hex = -join ([Text.Encoding]::UTF8.GetBytes('{"version":1}') | ForEach-Object { '{0:x2}' -f $_ })
    $b = Get-VmStoreFromLines @('[x] [Lua] [VolumeMemoryDriver] STOREHEX pair 7b7d', "[x] [Lua] [VolumeMemoryDriver] STOREHEX pair $hex")
    Eq ([Text.Encoding]::UTF8.GetString($b)) '{"version":1}' 'store: the last STOREHEX pair line'
    Ok ($null -eq (Get-VmStoreFromLines @('[x] [Lua] [VolumeMemoryDriver] STOREHEX record 7b7d'))) 'store: only the pair lines'
    Ok ($null -eq (Get-VmStoreFromLines @('[x] [Lua] [VolumeMemoryDriver] STOREHEX pair 7b7'))) 'store: an odd hex is refused'
    Ok ($null -eq (Get-VmStoreFromLines @('[x] [Lua] [Other] STOREHEX pair 7b7d'))) 'store: only the driver''s lines'

    # The end wait, with pair.ps1's helpers stubbed.
    $script:flagChecks = 0; $script:polls = 0
    function Get-HostCopyProcess { [pscustomobject]@{ ProcessId = 1 } }
    function Assert-FriendsOnly { $script:flagChecks++ }
    function Find-HostLine([string] $pattern) { $script:polls++; if ($script:polls -ge 2) { [pscustomobject]@{ Line = '[VolumeMemoryDriver] END result=PASS' } } }
    function Start-Sleep { }
    Eq (Wait-VmDriverEnd -TimeoutSec 30) '[VolumeMemoryDriver] END result=PASS' 'wait: returns the END line'
    Ok ($script:flagChecks -ge 1) 'wait: checks the friends-only flags'
    function Get-HostCopyProcess { $null }
    $script:polls = -100
    $threw = $false; try { [void](Wait-VmDriverEnd -TimeoutSec 5) } catch { $threw = "$_" -match 'host game exited' }
    Ok $threw 'wait: stops when the host game is gone'

    # The verdict over synthetic logs.
    function L([string] $tag, [string] $msg) { "[2026-11-23 01:00:00.0000001] [Lua] [$tag] $msg" }
    $hostLog = Join-Path $tmp 'host.log'; $vmLog = Join-Path $tmp 'vm.log'
    Set-Content $hostLog @((L 'VolumeMemoryDriver' 'SCENARIO pair-restore'),
        (L 'VolumeMemory' "loaded $V (remembers each player's voice volume by Steam ID in Mods/VolumeMemory/volumes.json; 1 remembered, store ok)"),
        (L 'VolumeMemory' 'ID source=SteamID64'), (L 'VolumeMemory' 'RESTORED player=...0043 from=1.00 to=0.30'),
        (L 'VolumeMemoryDriver' 'OK RESTORE pair VolumeOfPlayer=0.30 for ...0043 0.8 s after its ID was valid (no input)'),
        (L 'VolumeMemoryDriver' 'OK STILL pair the other player''s VolumeOfPlayer=0.30 20 s later'),
        (L 'VolumeMemoryDriver' 'END result=PASS checks=2 failures=0'))
    $samples = @(1..3 | ForEach-Object { L 'VolumeMemoryDriver' 'VOLUMES n=2 1.00,1.00' })
    Set-Content $vmLog (@((L 'VolumeMemoryDriver' 'SCENARIO pair-client')) + $samples + @(L 'VolumeMemoryDriver' 'END result=PASS checks=30 failures=0'))
    $r = Get-VmVerdict 'pair-restore' $hostLog $vmLog
    Eq $r.Verdict 'PASS' "verdict: good host and VM logs -> PASS ($($r.Failures -join ' | '))"
    # pair.ps1 closes the VM game when the host's session ends, usually before the VM driver's END.
    Set-Content $vmLog (@((L 'VolumeMemoryDriver' 'SCENARIO pair-client')) + $samples)
    $r = Get-VmVerdict 'pair-restore' $hostLog $vmLog
    Eq $r.Verdict 'PASS' "verdict: a VM log cut off before END -> PASS ($($r.Failures -join ' | '))"
    Ok (@($r.IdSources | Where-Object { $_ -match 'keyed players by: SteamID64' }).Count -eq 1) 'verdict: reports the ID source'
    Eq (Get-VmVerdict 'pair-restore' $hostLog (Join-Path $tmp 'none.log')).Verdict 'FAIL' 'verdict: no VM log -> FAIL'
    Add-Content $vmLog (L 'VolumeMemoryDriver' 'VOLUMES n=2 1.00,0.30')
    $r = Get-VmVerdict 'pair-restore' $hostLog $vmLog
    Ok ($r.Verdict -eq 'FAIL' -and $r.VM -eq 'FAIL' -and $r.Host -eq 'PASS') 'verdict: a volume changed on the VM -> FAIL'
    Eq (Get-VmVerdict 'pair-restore' (Join-Path $tmp 'none.log') $vmLog).Verdict 'FAIL' 'verdict: no host log -> FAIL'
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($sc in 'pair-record', 'pair-restore', 'pair-client') { Remove-Item (Join-Path ([IO.Path]::GetTempPath()) "nn-volume-stage-$sc") -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "pair_test: $script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
