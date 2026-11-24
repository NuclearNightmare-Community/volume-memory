<#
.SYNOPSIS
  Runs one of VolumeMemory's in-game scenarios end to end: deploy (with the test driver), launch, serve key requests,
  wait, close, check.
.DESCRIPTION
  -Scenario vm-a: the first launch (bad store moved aside, ID probe, 30 s idle without a write, a driven slider change
  remembered at 0.3). -Scenario vm-b: the relaunch after vm-a (the local VolumeOfPlayer restored to 0.3 on two map
  loads, no write). Both run in a Tower Island ?listen match the driver hosts itself (no Steam session, nobody can
  join). Run vm-a, then vm-b.
  Launches only through the workspace's tools/launch.ps1 (which passes -userdir). Stops when the driver logs its END
  line, the game exits (crash), or -TimeoutSec runs out (hang); then closes the game, force-killing it (and any crash
  reporter) after 15 s. Only ever stops the Shipping exe under this instance, never the real install or another copy.
  The driver writes "<seq> key ENTER" to its Scripts/request.txt for touchdown; this script posts the key to the
  game window's message queue (PostMessage WM_KEYDOWN/WM_KEYUP: no foreground change, no global input), then writes
  <seq> to done.txt.
  On the host, vm-b uses the store vm-a left in the copy (deploy.ps1 keeps it): a real relaunch. vm-a moves an
  existing volumes.json aside first (volumes.pre-test-<stamp>.json).
  Keeps the log as <workspace>/dumps/<copy>/volume-memory/<scenario>.log (ignored by git) and runs check.ps1 on it.
  Refuses to start while another runner's test or driver mod is enabled in the copy (the workspace's tools/run-guard:
  the refusal names each and the command that clears it); -AllowOtherDrivers runs anyway.
  Steam must be running. Don't type into the game while it runs.
  -Target vm runs the scenario in the Hyper-V VM NNB instead (the workspace's tools/vm/vm-sp.ps1): VolumeMemory and its
  driver (deploy.ps1 -Test -Staged) go into the VM's copy of the same build, ENTER goes through vm-key.ps1, and the
  VM copy is put back as it was afterwards, store included. So vm-b in the VM is seeded with the store vm-a wrote
  there (the driver logs its bytes as STOREHEX; this script takes them from dumps\...\volume-memory\vm-a.vm.log),
  or with -Seed <file>. The log is kept as <scenario>.vm.log. Take the workspace's dumps\vm.lock around it
  (tools/vm/README.md).
.EXAMPLE
  ./run.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Scenario vm-a -Target vm
  ./run.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Scenario vm-b -Target vm
#>
param(
    [Parameter(Mandatory)] [string] $Instance,
    [ValidateSet('vm-a', 'vm-b')] [string] $Scenario = 'vm-a',
    [int] $TimeoutSec = 0, # 0: 480 on the host, 720 in the VM (vm-sp's x1.5)
    [ValidateSet('host', 'vm')] [string] $Target = 'host',
    [string] $Seed, # vm-b: the store to start from (default in the VM: vm-a's STOREHEX)
    [switch] $AllowOtherDrivers # run even when another runner's test mod is enabled in the copy (tools/run-guard)
)
$ErrorActionPreference = 'Stop'
$here     = $PSScriptRoot
$manifest = Get-Content (Join-Path $here 'mod.json') -Raw | ConvertFrom-Json
$name     = $manifest.name
$driver   = "${name}Driver"
$inst     = (Resolve-Path $Instance).Path
$root     = Split-Path (Split-Path $inst)
. (Join-Path $root 'tools\run-guard\run-guard.ps1')
# The id's mod part (the repo folder): the run-guard group in tools/run-guard/test-mods.json and the dumps folder.
$modPart  = $manifest.id.Substring($manifest.id.LastIndexOf('.') + 1)
$outDir   = Join-Path $root "dumps\$(Split-Path $inst -Leaf)\$modPart"
$ue4ss    = Join-Path $inst 'NuclearNightmare\Binaries\Win64\ue4ss'
$log      = Join-Path $ue4ss 'UE4SS.log'
$scripts  = Join-Path $ue4ss "Mods\$driver\Scripts"
$exeName  = 'NuclearNightmare-Win64-Shipping'
$hostTimeout = 480

# The store vm-a's driver logged (STOREHEX record <hex>) -> bytes, or $null.
function Get-StoreFromLog([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $m = Select-String -LiteralPath $Path -Pattern "\[$driver\] STOREHEX record ([0-9a-f]+)\s*$" | Select-Object -Last 1
    if (-not $m) { return $null }
    $h = $m.Matches[0].Groups[1].Value
    if ($h.Length % 2 -or $h.Length -gt 524288) { return $null }
    [byte[]]$b = for ($i = 0; $i -lt $h.Length; $i += 2) { [Convert]::ToByte($h.Substring($i, 2), 16) }
    , $b
}

$a = @('-Test', '-Scenario', $Scenario)
if ($Seed) {
    if ($Scenario -ne 'vm-b') { Write-Host '-Seed goes with vm-b only.'; exit 1 }
    $a += @('-Seed', (Resolve-Path -LiteralPath $Seed).Path)
}

if ($Target -eq 'vm') {
    . (Join-Path $root 'tools\vm\vm-sp.ps1')
    Assert-NNBSpScenario -Scenario $Scenario -HostOnly @()
    if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }
    if ($Scenario -eq 'vm-b' -and -not $Seed) {
        $bytes = Get-StoreFromLog (Join-Path $outDir 'vm-a.vm.log')
        if (-not $bytes) { Write-Host 'No store from vm-a: run -Scenario vm-a -Target vm first (or pass -Seed <file>).'; exit 1 }
        $seedFile = Join-Path $outDir 'vm-a.store.json'
        [IO.File]::WriteAllBytes($seedFile, $bytes)
        Write-Host "vm-b seeded with vm-a's store ($($bytes.Length) bytes, $seedFile)"
        $a += @('-Seed', $seedFile)
    }
    $kept = Join-Path $outDir "$Scenario.vm.log"
    Remove-Item $kept -ErrorAction SilentlyContinue
    $a += '-Staged'
    try {
        $run = Invoke-NNBSpRun -Instance $inst -TestMod $driver -Mods $driver, $name `
            -EndPattern "\[$driver\] END result=" -TimeoutSec (Get-NNBSpTimeout $hostTimeout $TimeoutSec) -LogOut $kept -Prepare {
                param($stage)
                $refusal = Get-RunGuardRefusal -Workspace $root -Instance $stage -Owner $modPart -Bypass:$AllowOtherDrivers -Vm
                if ($refusal) { throw $refusal }
                $o = & pwsh -NoProfile -NonInteractive -File (Join-Path $here 'deploy.ps1') -Instance $stage @a 2>&1 | Out-String
                Write-Host $o.Trim()
                if ($LASTEXITCODE -ne 0) { throw "deploy.ps1 failed in the stage (exit $LASTEXITCODE)" }
            }
    } catch { if ("$($_.Exception.Message)".StartsWith('refused: ')) { Write-Host $_.Exception.Message; exit 1 }; throw }
    Write-Host "VM run: $($run.Result)"
    if (-not $run.Log) { Write-Host 'No UE4SS.log from the VM.'; exit 1 }
    & pwsh -NoProfile -NonInteractive -File (Join-Path $here 'check.ps1') -Log $kept -Scenario $Scenario
    exit $LASTEXITCODE
}
if ($TimeoutSec -le 0) { $TimeoutSec = $hostTimeout }

# A test mod another runner left enabled would fail this run in confusing ways.
$refusal = Get-RunGuardRefusal -Workspace $root -Instance $inst -Owner $modPart -Bypass:$AllowOtherDrivers
if ($refusal) { Write-Host $refusal; exit 1 }
if (Get-Process -Name 'NuclearNightmare*' -ErrorAction SilentlyContinue) { throw 'Nuclear Nightmare is already running (a dev copy or the real game); not launching.' }

New-Item -ItemType Directory -Force $outDir | Out-Null
Add-Type -Namespace VolumeMemoryRun -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessage(System.IntPtr h, uint msg, System.IntPtr w, System.IntPtr l);
'@

function Get-OurGame { Get-Process -Name $exeName -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($inst, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1 }
function Stop-Game {
    $p = Get-OurGame
    if ($p) { [void]$p.CloseMainWindow(); if (-not $p.WaitForExit(15000)) { Stop-Process -Id $p.Id -Force } }
    Get-Process -Name 'CrashReportClient*' -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($inst, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-OurGame) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
}
function Invoke-Request([string] $cmd) {
    if ($cmd -eq 'key ENTER') {
        $p = Get-OurGame
        $h = if ($p) { $p.MainWindowHandle } else { [IntPtr]::Zero }
        if ($h -eq [IntPtr]::Zero) { Write-Host '  key skipped: no game window'; return }
        $down = [VolumeMemoryRun.Win]::PostMessage($h, 0x0100, [IntPtr]0x0D, [IntPtr]0x001C0001)            # WM_KEYDOWN, VK_RETURN, scan 0x1C
        Start-Sleep -Milliseconds 80
        $up = [VolumeMemoryRun.Win]::PostMessage($h, 0x0101, [IntPtr]0x0D, [IntPtr]([int64]0xC01C0001))   # WM_KEYUP
        Write-Host ("  posted ENTER to the game window (down={0} up={1})" -f $down, $up)
    } else { Write-Host "  unknown request: $cmd" }
}

$sw = [Diagnostics.Stopwatch]::StartNew()
$result = 'not started'
try {
    # deploy.ps1 ends with exit 1 when it refuses, so it runs in its own pwsh.
    $out = & pwsh -NoProfile -NonInteractive -File (Join-Path $here 'deploy.ps1') -Instance $inst @a 2>&1 | Out-String
    Write-Host $out.Trim()
    if ($LASTEXITCODE -ne 0) { throw "deploy.ps1 failed (exit $LASTEXITCODE)" }

    Remove-Item $log -ErrorAction SilentlyContinue
    & (Join-Path $root 'tools\launch.ps1') -Instance $inst
    $req = Join-Path $scripts 'request.txt'
    $done = Join-Path $scripts 'done.txt'
    $lastSeq = 0
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $result = 'timeout (hang?)'
    Start-Sleep -Seconds 5
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-OurGame)) { $result = 'game exited (crash?)'; break }
        if (Test-Path $req) {
            $text = Get-Content $req -Raw -ErrorAction SilentlyContinue
            if ($text -match '^(\d+) (.+)$' -and [int]$Matches[1] -gt $lastSeq) {
                $lastSeq = [int]$Matches[1]
                Write-Host ("[{0,5:N1}s] request {1}: {2}" -f $sw.Elapsed.TotalSeconds, $lastSeq, $Matches[2])
                Invoke-Request $Matches[2]
                Set-Content $done $lastSeq -NoNewline
            }
        }
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern "\[$driver\] END result=" -Quiet)) { $result = 'finished'; break }
        Start-Sleep -Milliseconds 250
    }
} finally {
    Write-Host ("Run {0} after {1:N0} s." -f $result, $sw.Elapsed.TotalSeconds)
    Start-Sleep -Seconds 2
    Stop-Game
}

$kept = Join-Path $outDir "$Scenario.log"
if (Test-Path $log) { Copy-Item $log $kept -Force } else { Write-Host "No UE4SS.log at $log" }
& pwsh -NoProfile -NonInteractive -File (Join-Path $here 'check.ps1') -Log $kept -Scenario $Scenario
exit $LASTEXITCODE
