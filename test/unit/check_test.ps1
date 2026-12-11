<#
.SYNOPSIS
  Unit tests for check.ps1: synthetic UE4SS.log files (in the format the pinned UE4SS writes) for each scenario, each
  passing as written and failing after one targeted change. Proves the patterns, not the game.
.EXAMPLE
  pwsh -NoProfile -File test/unit/check_test.ps1
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path (Split-Path $PSScriptRoot)
$check = Join-Path $repo 'check.ps1'
$script:passed = 0; $script:failed = 0
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("vm-check-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $tmp | Out-Null

$script:t = 0
function L([string] $tag, [string] $msg) { $script:t++; "[2026-11-23 01:00:{0:D2}.{1:D7}] [Lua] [$tag] $msg" -f [int]($script:t / 1000 % 60), $script:t }
function U([string] $msg) { $script:t++; "[2026-11-23 01:00:00.{0:D7}] $msg" -f $script:t }
$M = 'VolumeMemory'; $D = 'VolumeMemoryDriver'

function Run([string[]] $log, [string] $scenario) {
    $p = Join-Path $tmp "$scenario-$([guid]::NewGuid().ToString('N').Substring(0, 6)).log"
    Set-Content $p $log
    $out = & pwsh -NoProfile -NonInteractive -File $check -Log $p -Scenario $scenario 2>&1 | Out-String
    @{ Code = $LASTEXITCODE; Out = $out }
}
function Expect([string] $name, [string[]] $log, [string] $scenario, [int] $code, [string] $mustSay) {
    $r = Run $log $scenario
    $good = $r.Code -eq $code -and (-not $mustSay -or $r.Out -match $mustSay)
    if ($good) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name (exit $($r.Code), want $code$(if ($mustSay) { ", output must match '$mustSay'" }))`n$($r.Out)" }
}

$V = (Get-Content (Join-Path $repo 'mod.json') -Raw | ConvertFrom-Json).version # the load line's version, never pinned
$loaded = { param($n, $how) L $M "loaded $V (remembers each player's voice volume by Steam ID in Mods/VolumeMemory/volumes.json; $n remembered, store $how)" }
$vmA = @(
    (U 'UE4SS started'),
    (L $D 'SCENARIO vm-a'),
    (L $M 'WARN store: volumes.json is unusable (1:24 unexpected character); moved it to volumes.bad-20261123-220000.json and started with no remembered volumes'),
    (& $loaded 0 'bad'),
    (L $D 'LOADED 20 steps'),
    (L $M 'HOOKED the volume slider (MatchListHost_C Slider_103''s change event)'),
    (L $D 'OK BADSTORE volumes.json is gone (the mod moved the malformed one aside at load)'),
    (L $D 'PROBE local source=SteamID64 valid=true shape=steamid64 tail=...0042'),
    (L $D 'PROBE local source=BlueprintSteamID64 valid=false shape=empty tail=-'),
    (L $D 'OK PROBED the local player state'),
    (L $D 'OK IDLE volumes.json still absent after 30 s without input'),
    (L $M 'ID source=SteamID64'),
    (L $D 'OK ROWID record the player state has a valid ID (...0042)'),
    (L $D 'OK ROW record slider event called with 0.30'),
    (L $D 'OK GAMEVOL record the game set VolumeOfPlayer=0.30'),
    (L $M 'SAVED players=1 bytes=90 (debounced)'),
    (L $D 'OK STORED record volumes.json holds ...0042 at 0.30'),
    (L $D 'STOREHEX record 7b7d'),
    (L $D 'OK QUIET volumes.json unchanged 5 s after the change, without input'),
    (L $D 'END result=PASS checks=9 failures=0')
)
Expect 'vm-a: a good log passes' $vmA 'vm-a' 0 'All checks passed'
Expect 'vm-a: the store file written twice fails' ($vmA + @(L $M 'SAVED players=1 bytes=90 (map change)')) 'vm-a' 1 'SAVED'
Expect 'vm-a: no bad-store WARN fails' @($vmA | Where-Object { $_ -notmatch 'unusable' }) 'vm-a' 1 'unusable'
Expect 'vm-a: a second WARN fails' ($vmA + @(L $M 'WARN SetPlayerVolume failed: x')) 'vm-a' 1 'WARN'
Expect 'vm-a: a driver FAIL fails' ($vmA + @(L $D 'FAIL IDLE volumes.json still absent')) 'vm-a' 1 'FAIL '
Expect 'vm-a: a script error fails' ($vmA + @(U '[Lua] Error executing script')) 'vm-a' 1 'Error executing'
Expect 'vm-a: no hook fails' @($vmA | Where-Object { $_ -notmatch 'HOOKED' }) 'vm-a' 1 'HOOKED'
Expect 'vm-a: END FAIL fails' (@($vmA | Where-Object { $_ -notmatch 'END result' }) + @(L $D 'END result=FAIL checks=9 failures=1')) 'vm-a' 1 'END result=PASS'
Expect 'vm-a: the wrong scenario line fails' @($vmA | ForEach-Object { $_ -replace 'SCENARIO vm-a', 'SCENARIO vm-b' }) 'vm-a' 1 'SCENARIO'
$r = Run $vmA 'vm-a'
if ($r.Out -match 'keyed players by: SteamID64' -and $r.Out -notmatch 'STOREHEX') { $script:passed++ } else { $script:failed++; Write-Host "FAIL vm-a: prints the ID source, not the store bytes`n$($r.Out)" }

$vmB = @(
    (L $D 'SCENARIO vm-b'),
    (& $loaded 1 'ok'),
    (L $D 'OK SEEDED volumes.json holds 1 player(s) from vm-a'),
    (L $M 'ID source=SteamID64'),
    (L $M 'RESTORED player=...0042 from=1.00 to=0.30'),
    (L $D 'OK RESTORE match1 VolumeOfPlayer=0.30 for ...0042 0.4 s after its ID was valid (no input)'),
    (L $M 'RESTORED player=...0042 from=1.00 to=0.30'),
    (L $D 'OK RESTORE match2 VolumeOfPlayer=0.30 for ...0042 0.6 s after its ID was valid (no input)'),
    (L $D 'OK NOWRITE volumes.json unchanged through vm-b (no slider input)'),
    (L $D 'END result=PASS checks=4 failures=0')
)
Expect 'vm-b: a good log passes' $vmB 'vm-b' 0 'All checks passed'
Expect 'vm-b: a write fails' ($vmB + @(L $M 'SAVED players=1 bytes=90 (map change)')) 'vm-b' 1 'SAVED'
Expect 'vm-b: no restore after the travel fails' @($vmB | Where-Object { $_ -notmatch 'RESTORE match2' }) 'vm-b' 1 'match2'
Expect 'vm-b: an empty store fails' @($vmB | ForEach-Object { $_ -replace '1 remembered, store ok', '0 remembered, store missing' }) 'vm-b' 1 'remembered'

$pairRec = @(
    (L $D 'SCENARIO pair-record'), (& $loaded 0 'missing'),
    (L $D 'PROBE remote-first source=SteamID64 valid=false shape=other len=1 tail=-'),
    (L $D 'PROBE remote source=SteamID64 valid=true shape=steamid64 tail=...0043'),
    (L $D 'REMOTEID source=SteamID64'),
    (L $D 'OK ROW pair slider event called with 0.30'),
    (L $M 'SAVED players=1 bytes=90 (debounced)'),
    (L $D 'OK STORED pair volumes.json holds ...0043 at 0.30'),
    (L $D 'END result=PASS checks=4 failures=0')
)
Expect 'pair-record: a good log passes' $pairRec 'pair-record' 0 'All checks passed'
Expect 'pair-record: no remote ID source fails' @($pairRec | Where-Object { $_ -notmatch 'REMOTEID' }) 'pair-record' 1 'REMOTEID'
$pairRes = @(
    (L $D 'SCENARIO pair-restore'), (& $loaded 1 'ok'),
    (L $M 'RESTORED player=...0043 from=1.00 to=0.30'),
    (L $D 'OK RESTORE pair VolumeOfPlayer=0.30 for ...0043 0.8 s after its ID was valid (no input)'),
    (L $D 'OK STILL pair the other player''s VolumeOfPlayer=0.30 20 s later'),
    (L $D 'END result=PASS checks=2 failures=0')
)
Expect 'pair-restore: a good log passes' $pairRes 'pair-restore' 0 'All checks passed'
Expect 'pair-restore: no restore fails' @($pairRes | Where-Object { $_ -notmatch 'RESTORE' -or $_ -match 'END' }) 'pair-restore' 1 'RESTORE'
$client = @(
    (L $D 'SCENARIO pair-client'),
    (L $D 'VOLUMES n=1 1.00'),
    (L $D 'VOLUMES n=2 1.00,1.00'),
    (L $D 'VOLUMES n=2 1.00,1.00'),
    (L $D 'VOLUMES n=2 1.00,1.00'),
    (L $D 'END result=PASS checks=30 failures=0')
)
Expect 'pair-client: a good log passes' $client 'pair-client' 0 'All checks passed'
# pair.ps1 closes the VM game when the host's session ends, usually before the driver's END.
$clientCut = @($client | Where-Object { $_ -notmatch 'END result' })
Expect 'pair-client: a good log cut off before END passes' $clientCut 'pair-client' 0 'All checks passed'
Expect 'pair-client: only 2 two-player samples fails' @($clientCut | Select-Object -SkipLast 1) 'pair-client' 1 '\+3\|.*VOLUMES n=2 .*\(found 2\)'
Expect 'pair-client: END result=FAIL fails' ($clientCut + @(L $D 'END result=FAIL checks=30 failures=1')) 'pair-client' 1 'FAIL: !.*END result'
Expect 'pair-client: a driver FAIL fails' ($clientCut + @(L $D 'FAIL VOLUMES x')) 'pair-client' 1 'FAIL: !.*FAIL '
Expect 'pair-client: more than 3 two-player samples, cut off, passes' ($clientCut + @(1..3 | ForEach-Object { L $D 'VOLUMES n=2 1.00,1.00' })) 'pair-client' 0 'All checks passed'
Expect 'pair-client: a step that threw fails' ($clientCut + @(L $D "STEP 'client: sample 4' threw: x")) 'pair-client' 1 'FAIL: !.*threw'
Expect 'pair-client: a complete log with only 2 two-player samples fails' @($client[0..3] + $client[5]) 'pair-client' 1 '\+3\|.*VOLUMES n=2 .*\(found 2\)'
Expect 'pair-client: no SCENARIO line fails' @($clientCut | Where-Object { $_ -notmatch 'SCENARIO' }) 'pair-client' 1 'FAIL: .*SCENARIO'
Expect 'pair-client: a changed volume on the VM fails' ($client + @(L $D 'VOLUMES n=2 1.00,0.30')) 'pair-client' 1 'VOLUMES'
Expect 'pair-client: VolumeMemory on the VM fails' ($client + @(& $loaded 0 'missing')) 'pair-client' 1 'VolumeMemory'
Expect 'pair-client: an unreadable volume on the VM fails' ($client + @(L $D 'VOLUMES n=2 1.00,none')) 'pair-client' 1 'none'
Expect 'pair-client: never two players fails' @($client | Where-Object { $_ -notmatch 'n=2' }) 'pair-client' 1 'n=2'

$hand = @((& $loaded 2 'ok'), (L $M 'HOOKED the volume slider (x)'), (L $M 'SAVED players=3 bytes=200 (debounced)'))
Expect 'hand: a good log passes' $hand 'hand' 0 'All checks passed'
Expect 'hand: no SAVED (no drag recorded) fails' @($hand | Where-Object { $_ -notmatch 'SAVED' }) 'hand' 1 'SAVED'
Expect 'hand: a WARN fails' ($hand + @(L $M 'WARN hook: x')) 'hand' 1 'WARN'
Expect 'hand: loaded twice fails' ($hand + @(& $loaded 2 'ok')) 'hand' 1 'loaded'

$r = & pwsh -NoProfile -NonInteractive -File $check -Log (Join-Path $tmp 'missing.log') -Scenario vm-a 2>&1 | Out-String
if ($LASTEXITCODE -eq 1 -and $r -match 'no log') { $script:passed++ } else { $script:failed++; Write-Host "FAIL a missing log fails: $r" }

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "check_test: $script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
