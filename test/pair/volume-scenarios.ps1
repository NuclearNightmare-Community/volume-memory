<#
.SYNOPSIS
  VolumeMemory's two-player scenarios for tools/vm/pair.ps1 (the workspace's pair tooling): the HOST remembers the
  VM player's volume and restores it after a relaunch and rejoin.
.DESCRIPTION
  A -ScenarioFile for pair.ps1: dot-sourced after its own pair-scenarios.ps1, in the same shape, and adds two
  scenarios to its $PairScenarios (the last lines of this file). pair.ps1 runs one session per call and installs the
  host's mods for that run only, so the relaunch is two calls, in this order:
    vm-pair         A (host, this PC) = VolumeMemory + VolumeMemoryDriver "pair-record" (HostModPaths, staged by this
                    repo's deploy.ps1 -Test -Staged). B (VM) = VolumeMemoryDriver "pair-client" alone (no VolumeMemory;
                    UE4SS on). In the lobby the host driver probes every ID source of B's player state as the host
                    sees it (PROBE remote, REMOTEID), drives B's slider row at 0.3 and checks the store holds B's ID at
                    0.3. AfterJoin keeps the store's bytes (the driver's STOREHEX line) as
                    dumps\<copy>\pair\vm-pair.store.json for the second call.
    vm-pair-rejoin  A = VolumeMemory seeded with that store (deploy.ps1 -Seed: the file the first session wrote,
                    standing in for the host's own folder across the relaunch) + the driver "pair-restore"; B rejoins
                    with "pair-client" again. The host's VolumeOfPlayer for B must read 0.3 within 3 s of B's state
                    having a valid ID, with no input, and still 20 s later.
  In both, B's driver logs every player state's VolumeOfPlayer on the VM every 10 s; check.ps1 -Scenario pair-client
  expects at least 3 two-player samples and 1.00 everywhere (the host's mod changes nothing on B). B's driver samples
  for up to 5 minutes, longer than the session, so pair.ps1 usually closes B's game before its END line: the check
  judges the samples (all the sample checks still apply) and, of the END line, fails only on one other than PASS.
  Judging (ScenarioReport.Verdict): check.ps1 on the host log (pair-record / pair-restore) and on the VM log
  (pair-client): PASS only when both pass.
  Not covered here: a map travel with B present. Lobby -> match stays on one map, and the game's only travel with
  players is the replay, which tears the session down (docs/networking.md); vm-b covers the restore after a map load.
  Friends-only lobbies only (AGENTS.md "Networking"): pair.ps1's PairDriver creates them and stops the run if the
  flags ever say otherwise; AfterJoin checks the flags again while it waits. Nothing is sent to anyone.
.EXAMPLE
  # from the workspace's main checkout (no game running on the host; no VolumeMemory in the host copy; VM lock taken):
  ./tools/vm/pair.ps1 -Scenario vm-pair -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1
  ./tools/vm/pair.ps1 -Scenario vm-pair-rejoin -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1
  # after an aborted run: both games closed, host and VM copies put back
  ./tools/vm/pair.ps1 -Stop -Scenario vm-pair -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1
#>

$script:VmRepo = Split-Path (Split-Path $PSScriptRoot)
$script:VmName = 'VolumeMemory'
$script:VmDriver = 'VolumeMemoryDriver'

# VolumeMemory and its driver for one scenario, staged by this repo's deploy.ps1 -Staged into a fake copy: exactly
# what a host test deploy installs. Returns @{ Mod; Driver }.
function Get-VmStage([string] $Scenario, [string] $Seed) {
    $stage = Join-Path ([IO.Path]::GetTempPath()) "nn-volume-stage-$Scenario"
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
    $win64 = Join-Path $stage 'NuclearNightmare\Binaries\Win64'
    $mods = Join-Path $win64 'ue4ss\Mods'
    New-Item -ItemType Directory -Force $mods | Out-Null
    Set-Content (Join-Path $win64 'NuclearNightmare-Win64-Shipping.exe') 'stage'
    Set-Content (Join-Path $win64 'ue4ss\UE4SS.dll') 'stage'
    [IO.File]::WriteAllText((Join-Path $mods 'mods.txt'), "Keybinds : 1`r`n")
    $a = @('-Test', '-Scenario', $Scenario, '-Staged')
    if ($Seed) { $a += @('-Seed', $Seed) }
    $out = & pwsh -NoProfile -NonInteractive -File (Join-Path $VmRepo 'deploy.ps1') -Instance $stage @a 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "VolumeMemory's deploy.ps1 failed in the stage: $out" }
    @{ Mod = Join-Path $mods $VmName; Driver = Join-Path $mods $VmDriver }
}

# The store the host driver logged (STOREHEX pair <hex>) -> bytes, or $null.
function Get-VmStoreFromLines([string[]] $Lines = @()) {
    $hex = $null
    foreach ($l in $Lines) { if ($l -match "\[$VmDriver\] STOREHEX pair (?<h>[0-9a-f]+)\s*$") { $hex = $Matches.h } }
    if (-not $hex -or $hex.Length % 2 -or $hex.Length -gt 524288) { return $null }
    [byte[]]$b = for ($i = 0; $i -lt $hex.Length; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) }
    , $b
}

# Waits for the host driver's END (or -TimeoutSec), checking the friends-only flags every 2 s.
function Wait-VmDriverEnd([int] $TimeoutSec = 900) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $e = Find-HostLine "\[$VmDriver\] END result="
        if ($e) { return $e.Line }
        if (-not (Get-HostCopyProcess)) { throw 'The host game exited.' }
        Assert-FriendsOnly
        Start-Sleep -Seconds 2
    }
    $null
}

# check.ps1's verdicts for the host log and the VM log -> PASS / FAIL, with the failing lines.
function Get-VmVerdict([string] $HostScenario, [string] $HostLog, [string] $VmLog) {
    $report = [ordered]@{ Verdict = 'FAIL'; Host = $null; VM = $null; Failures = @(); IdSources = @() }
    if (-not (Test-Path -LiteralPath $HostLog)) { $report.Failures = @("no host log ($HostLog)"); return $report }
    $h = & pwsh -NoProfile -NonInteractive -File (Join-Path $VmRepo 'check.ps1') -Log $HostLog -Scenario $HostScenario 2>&1 | Out-String
    $report.Host = $(if ($LASTEXITCODE -eq 0) { 'PASS' } else { 'FAIL' })
    $report.IdSources = @($h -split "`r?`n" | Where-Object { $_ -match '^(PROBE|REMOTEID) |keyed players by' })
    $fails = @($h -split "`r?`n" | Where-Object { $_ -match '^FAIL' } | ForEach-Object { "host: $_" })
    if ($VmLog -and (Test-Path -LiteralPath $VmLog)) {
        $v = & pwsh -NoProfile -NonInteractive -File (Join-Path $VmRepo 'check.ps1') -Log $VmLog -Scenario pair-client 2>&1 | Out-String
        $report.VM = $(if ($LASTEXITCODE -eq 0) { 'PASS' } else { 'FAIL' })
        $fails += @($v -split "`r?`n" | Where-Object { $_ -match '^FAIL' } | ForEach-Object { "vm: $_" })
    } else { $report.VM = 'FAIL'; $fails += 'vm: no VM log' }
    $report.Failures = $fails
    if ($report.Host -eq 'PASS' -and $report.VM -eq 'PASS') { $report.Verdict = 'PASS' }
    $report
}

$script:VmStoreName = 'vm-pair.store.json'
$script:VmClientSetup = {
    Restore-VMBaseline
    $s = Get-VmStage 'pair-client'
    Invoke-VMDeploy -Path $s.Driver
    Invoke-VMDeploy -UE4SS On
}
$script:VmClientRestore = {
    $s = Get-VmStage 'pair-client'
    Invoke-VMDeploy -Remove -Path $s.Driver
    Restore-VMBaseline
}
$script:VmPrereq = {
    $own = @($VmName, $VmDriver | Where-Object { Test-Path (Join-Path $modsDir $_) })
    if ($own.Count) { throw "This scenario installs VolumeMemory itself; the host copy already has $($own -join ', '). Remove it first: mods/volume-memory/deploy.ps1 -Instance $inst -Remove (it keeps the remembered volumes; move volumes.json aside if you want the folder gone)" }
}

$script:VmPairScenarios = @{
    'vm-pair' = @{
        Summary = 'VolumeMemory: A (host) drives B''s volume slider row to 0.3 in the lobby and remembers it by B''s Steam ID; the ID sources A sees for B are probed; B (VM, no VolumeMemory) logs its own volumes'
        Prereq = $VmPrereq
        HostModPaths = { $s = Get-VmStage 'pair-record'; @($s.Driver, $s.Mod) }
        VMSetup = $VmClientSetup
        VMRestore = $VmClientRestore
        AfterJoin = {
            $script:VmEnd = Wait-VmDriverEnd
            $script:LastAction = @{ Name = 'host driver END'; Time = Get-Date }
            $bytes = Get-VmStoreFromLines (Get-HostLogLines)
            if ($bytes) { [IO.File]::WriteAllBytes((Join-Path $outDir $VmStoreName), $bytes) }
            Wait-Sec 60   # B's driver keeps sampling its volumes after the host's change
        }
        LobbyOnly = $true; LobbyMinutes = 8
        Check = {
            if ($result -and -not $result.Joined) { return [ordered]@{ Verdict = 'FAIL'; Note = "not judged: B never joined (pair outcome: $($result.Outcome))" } }
            $r = Get-VmVerdict 'pair-record' (Join-Path $outDir "$Label.host.UE4SS.log") $vmLogPath
            $r.Store = $(if (Test-Path (Join-Path $outDir $VmStoreName)) { Join-Path $outDir $VmStoreName } else { 'none (no STOREHEX line)' })
            $r
        }
    }
    'vm-pair-rejoin' = @{
        Summary = 'VolumeMemory: A relaunched with the store vm-pair wrote; B rejoins; A''s VolumeOfPlayer for B reads 0.3 with no input; B (VM, no VolumeMemory) logs its own volumes'
        Prereq = {
            & $VmPrereq
            if (-not (Test-Path (Join-Path $outDir $VmStoreName))) { throw "No $VmStoreName in $outDir; run -Scenario vm-pair first." }
        }
        HostModPaths = { $s = Get-VmStage 'pair-restore' (Join-Path $outDir $VmStoreName); @($s.Driver, $s.Mod) }
        VMSetup = $VmClientSetup
        VMRestore = $VmClientRestore
        AfterJoin = {
            $script:VmEnd = Wait-VmDriverEnd
            $script:LastAction = @{ Name = 'host driver END'; Time = Get-Date }
            Wait-Sec 30
        }
        LobbyOnly = $true; LobbyMinutes = 8
        Check = {
            if ($result -and -not $result.Joined) { return [ordered]@{ Verdict = 'FAIL'; Note = "not judged: B never joined (pair outcome: $($result.Outcome))" } }
            Get-VmVerdict 'pair-restore' (Join-Path $outDir "$Label.host.UE4SS.log") $vmLogPath
        }
    }
}

# Into pair.ps1's table (it checks that no built-in scenario is replaced); a test may dot-source this file without it.
if ($script:PairScenarios -is [hashtable]) { foreach ($k in $VmPairScenarios.Keys) { $script:PairScenarios[$k] = $VmPairScenarios[$k] } }
