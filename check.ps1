<#
.SYNOPSIS
  Judges one run of VolumeMemory from UE4SS.log.
.DESCRIPTION
  Prints the mod's, the driver's and UE4SS's relevant lines, then checks the patterns the scenario needs. A pattern
  must match somewhere; "!pattern" must match nowhere; "#N|pattern" must match exactly N lines; "+N|pattern" must
  match at least N lines; "?pattern" is a soft check (reported as "warn:", never failing).
  Scenarios:
    vm-a          run.ps1's first launch: the malformed store moved aside (one WARN), the probe, nothing written while
                  idle, the driven slider change remembered at 0.3 and written once.
    vm-b          run.ps1's relaunch: the local VolumeOfPlayer restored to 0.3 on two map loads with no input, no write.
    pair-record   the HOST's log of tools/vm/pair.ps1's vm-pair (test/pair/volume-scenarios.ps1): the other player's
                  ID sources probed and their driven slider change remembered at 0.3.
    pair-restore  the HOST's log of vm-pair-rejoin: the other player's VolumeOfPlayer restored to 0.3 with no input.
    pair-client   the VM's log of either: at least 3 two-player samples, every VolumeOfPlayer sample there reads 1.00
                  (nothing changed on the VM), no VolumeMemory. pair.ps1 closes the VM game when the host's session
                  ends, usually before the driver's 30 samples finish, so END may be missing; an END other than
                  PASS still fails.
    hand          a log from a hand session (README): loaded once, hooked, at least one SAVED (the drag was
                  written), no WARN and no script error.
    unit          needs no log: runs test.ps1.
  Also prints which ID source the mod used ("ID source=" lines) and the driver's PROBE lines.
  Exit code 1 when any check fails; otherwise prints "All checks passed."
.EXAMPLE
  ./check.ps1 -Log C:\...\nuclear-nightmare\dumps\v8.2.3-build26601774\volume-memory\vm-a.vm.log -Scenario vm-a
  ./check.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Scenario hand
#>
param(
    [string] $Instance,
    [string] $Log,
    [ValidateSet('vm-a', 'vm-b', 'pair-record', 'pair-restore', 'pair-client', 'hand', 'unit')] [string] $Scenario = 'vm-a'
)
if ($Scenario -eq 'unit') { & pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'test.ps1'); exit $LASTEXITCODE }
$manifest = Get-Content (Join-Path $PSScriptRoot 'mod.json') -Raw | ConvertFrom-Json
$name = $manifest.name
$C = [regex]::Escape($name); $D = [regex]::Escape("${name}Driver"); $V = [regex]::Escape($manifest.version)
if (-not $Log) {
    if (-not $Instance) { Write-Host 'FAIL: pass -Log <file> or -Instance <copy>'; exit 1 }
    $Log = Join-Path (Resolve-Path $Instance) 'NuclearNightmare\Binaries\Win64\ue4ss\UE4SS.log'
}
if (-not (Test-Path $Log)) { Write-Host "FAIL: no log at $Log"; exit 1 }

$lines = @(Get-Content $Log)
Write-Host "--- $name lines ($Scenario) ---"
$lines | Where-Object {
    ($_ -match "\[$C\]|\[$D\]" -and $_ -notmatch "\[$D\] STOREHEX ") -or $_ -match 'Error executing script|threw an exception|removing hook|Unhandled Exception|stack traceback|\[script_hook\]'
} | ForEach-Object { $_ -replace '^\[[^\]]+\]\s*', '' -replace '^\[Lua\]\s*', '' }

$always = @(
    '!Unhandled Exception'
    '!Error executing script'
    '!removing hook'
    '!stack traceback'
    '!\[script_hook\]'
    '!A function requiring userdata as param #1 was called without userdata'
)
$modLoaded = @(
    "#1|\[$C\] loaded $V "
)
$driverDone = @(
    "\[$D\] SCENARIO $([regex]::Escape($Scenario))\s*$"
    "\[$D\] END result=PASS"
    "!\[$D\] FAIL "
    "!\[$D\] .*STEP '.*' threw"
)
# pair-client: the VM's driver samples longer than the session lasts, so its END is usually cut off; judge the samples.
$clientDriver = @(
    "\[$D\] SCENARIO pair-client\s*$"
    "!\[$D\] END result=(?!PASS)"
    "!\[$D\] FAIL "
    "!\[$D\] .*STEP '.*' threw"
    "+3|\[$D\] VOLUMES n=2 "
)
$expect = @{
    'vm-a' = $modLoaded + $driverDone + @(
        # The malformed store: one WARN, the file moved to volumes.bad-<stamp>.json; no other WARN.
        "#1|\[$C\] WARN store: volumes\.json is unusable \(.*\); moved it to volumes\.bad-\d{8}-\d{6}(-\d)?\.json "
        "#1|\[$C\] WARN "
        "\[$C\] loaded $V .*0 remembered, store bad\)"
        "\[$C\] HOOKED the volume slider"
        "\[$D\] OK BADSTORE "
        "\[$D\] PROBE local source=SteamID64 "
        "\[$D\] OK IDLE "
        "\[$D\] OK ROW record "
        "\[$D\] OK GAMEVOL record "
        "\[$D\] OK STORED record "
        "\[$D\] OK QUIET "
        "\[$C\] ID source=\S+"
        "#1|\[$C\] SAVED players=1 "
    )
    'vm-b' = $modLoaded + $driverDone + @(
        "!\[$C\] WARN "
        "\[$C\] loaded $V .*1 remembered, store ok\)"
        "\[$D\] OK SEEDED "
        "\[$D\] OK RESTORE match1 VolumeOfPlayer=0\.30 "
        "\[$D\] OK RESTORE match2 VolumeOfPlayer=0\.30 "
        "\[$D\] OK NOWRITE "
        "\[$C\] RESTORED player=\.\.\.\d{4} from=1\.00 to=0\.30"
        "!\[$C\] SAVED "
    )
    'pair-record' = $modLoaded + $driverDone + @(
        "!\[$C\] WARN "
        "\[$D\] PROBE remote source=SteamID64 "
        "\[$D\] REMOTEID source=\S+"
        "\[$D\] OK ROW pair "
        "\[$D\] OK STORED pair "
        "#1|\[$C\] SAVED players=1 "
    )
    'pair-restore' = $modLoaded + $driverDone + @(
        "!\[$C\] WARN "
        "\[$D\] OK RESTORE pair VolumeOfPlayer=0\.30 "
        "\[$D\] OK STILL pair "
        "\[$C\] RESTORED player=\.\.\.\d{4} from=1\.00 to=0\.30"
        "!\[$C\] SAVED "
    )
    'pair-client' = $clientDriver + @(
        "!\[$D\] VOLUMES n=\d+ .*(?<![\d])(?!1\.00)\d\.\d\d"
        "!\[$D\] VOLUMES n=\d+ .*none"
        "!\[$C\] "
    )
    'hand' = $modLoaded + @(
        "\[$C\] HOOKED the volume slider"
        "\[$C\] SAVED players="
        "!\[$C\] WARN "
    )
}

$failed = 0
$warned = 0
function Fail([string] $label) { Write-Host "FAIL: $label"; $script:failed++ }
function Pass([string] $label) { Write-Host "ok:   $label" }
Write-Host "--- checks ($Scenario) ---"
foreach ($pattern in ($always + $expect[$Scenario])) {
    if ($pattern.StartsWith('#')) {
        $count, $p = $pattern.Substring(1) -split '\|', 2
        $hits = @($lines | Where-Object { $_ -match $p }).Count
        if ($hits -eq [int]$count) { Pass "$pattern (found $hits)" } else { Fail "$pattern (found $hits)" }
    } elseif ($pattern.StartsWith('+')) {
        $count, $p = $pattern.Substring(1) -split '\|', 2
        $hits = @($lines | Where-Object { $_ -match $p }).Count
        if ($hits -ge [int]$count) { Pass "$pattern (found $hits)" } else { Fail "$pattern (found $hits)" }
    } elseif ($pattern.StartsWith('?')) {
        if ($lines | Where-Object { $_ -match $pattern.Substring(1) }) { Pass $pattern } else { Write-Host "warn: $pattern"; $warned++ }
    } elseif ($pattern.StartsWith('!')) {
        if ($lines | Where-Object { $_ -match $pattern.Substring(1) }) { Fail $pattern } else { Pass $pattern }
    } else {
        if ($lines | Where-Object { $_ -match $pattern }) { Pass $pattern } else { Fail $pattern }
    }
}

# What the run says about the ID source (informational; docs/game-internals.md records it).
Write-Host '--- ID sources (this run) ---'
$src = @($lines | Where-Object { $_ -match "\[$C\] ID source=(\S+)" } | ForEach-Object { [void]($_ -match 'ID source=(\S+)'); $Matches[1] } | Select-Object -Unique)
Write-Host ("The mod keyed players by: {0}" -f $(if ($src) { $src -join ', ' } else { 'no valid ID seen' }))
$lines | Where-Object { $_ -match "\[$D\] (PROBE|REMOTEID) " } | ForEach-Object { Write-Host ($_ -replace "^.*\[$D\] ", '') }

if ($failed) { Write-Host "$failed check(s) failed."; exit 1 }
Write-Host ("All checks passed{0}." -f $(if ($warned) { " ($warned soft check(s) not met)" } else { '' }))
