# VolumeMemory

A client mod for Nuclear Nightmare (V8.3, build 26967657; UE4SS `v3.0.1-1181-g83330635`): it remembers the voice
volume you set for each player with the game's own per-player slider and puts it back every session and after every
map change. Keyed by Steam ID only, never by name. Standalone (no Nucleus), ships no asset, and sends nothing to other
players. Spec: `_bmad-output/initiative-nuclear-nightmare/tickets/epic-volume-memory/` in the workspace (story 1, CAP-1 to CAP-4).

**Status: offline tests pass; single-player in-game runs (`vm-a`, `vm-b`) and the two-player runs (`vm-pair-20261123-233808`, `vm-pair-rejoin-20261123-234118`) passed on V8.2.3 with the VM (2026-11-23); `vm-a` and `vm-b` passed on V8.3 in the VM (2026-11-27, game update V8.3 story 3).**
License: MIT (`LICENSE`); changes: `CHANGELOG.md`; `build.ps1` stages the release package for the workspace's
`tools/release/release.ps1`.

## How it works

The game's per-player volume is `VolumeOfPlayer` on each player's `BP_NNFirstPersonPlayerState_C` (default 1, slider
range 0 to 5). It lives only on the player state, and player states are rebuilt on every map load, so the game forgets
it every session and every map. The slider is `MatchListHost_C.Slider_103`, one row per player in the **Escape pause
menu** (lobby and match); it is the only place in the game that sets a player's volume (V8.2.3 decompile).

- **Record.** When you move a player's slider, the row's bound event
  (`BndEvt__MatchListHost_Slider_103_..._OnFloatValueChangedEvent`) fires on every drag step; the mod hooks it and
  remembers the value (clamped to 0..5) under that player's Steam ID. It never records from `SetPlayerVolume`, which
  the game's own 1 s heartbeat also calls. The file is written 2 s after the last change (a drag is one write), and at
  once on a map change.
- **Restore.** Once a second, on the game thread, the mod looks at every live player state; for one with a valid Steam
  ID and a remembered volume whose `VolumeOfPlayer` differs, it calls the game's own `SetPlayerVolume`. The slider is
  bound to `VolumeOfPlayer`, so it shows the restored value. A player whose ID isn't there yet is tried again next
  second.
- **Steam ID.** Tried in this order, each accepted only as 17 digits starting `7656119`: the player state's native
  `SteamID64` (a uint64), its `BlueprintSteamID64`, then the pawn's `UniqueNetIDSpecfic`. A name is never a key.
- **Store.** `Mods/VolumeMemory/volumes.json`:
  `{"version":1,"players":{"7656119...":{"v":0.3,"name":"Friend","changed":1795400000}}}`. The name is for reference
  only (cut to 64 bytes, control characters and broken UTF-8 replaced). At most 1,000 players; past that the oldest
  change is dropped. Read with a 256 KiB cap and a strict JSON reader; a malformed, oversized or wrong-shape file is
  renamed to `volumes.bad-<yyyyMMdd-HHmmss>.json` with one WARN and the mod starts empty. Written atomically
  (`.tmp`, the old file to `.bak`, the `.tmp` into place); a missing file with a `.bak` beside it is restored from it.
  Nothing is written without a slider change.

It keeps no game object between ticks (player states are found again every second and checked with Unreal's
`KismetSystemLibrary:IsValid`), registers its hook from the loop (after `AssetRegistryHelpers:GetAsset` returns the
row class, keyed by the event's address so a reloaded class is hooked again), and wraps every hook body and tick in
`pcall`, logging each fault once.

Log lines (`[VolumeMemory]` in `UE4SS.log`):

- `loaded 0.1.0 (...; N remembered, store ok|missing|bad)` once at start.
- `HOOKED the volume slider (...)` once the mod has loaded the row's class (`GetAsset`) and hooked its event, and again
  after the class reloads (checked on the first tick after each map load).
- `ID source=<SteamID64|BlueprintSteamID64|UniqueNetIDSpecfic>` once per source the mod used.
- `RESTORED player=...1234 from=1.00 to=0.30` once per player per map (only the last four digits of an ID).
- `SAVED players=N bytes=B (debounced | map change)` per write.
- `WARN ...`: a problem (an unusable store file, a failed write, a hook or game call that threw), each once.

## Install

```powershell
./deploy.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774           # install
./deploy.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Remove   # uninstall
```

`deploy.ps1` puts `Mods/VolumeMemory/{mod.json, Scripts/main.lua, memory.lua, store.lua, json.lua}` in the copy and
the line `VolumeMemory : 1` right above `Keybinds : 1` in `mods.txt`. Every deploy, and `-Remove`, keeps the
remembered volumes (`volumes*.json`); `-Remove` leaves the folder only when it holds some. From a worktree, pass the
main checkout's instance path. `Scripts/json.lua` is vendored from Nucleus (`lua/pkg/json.lua`, MIT, same author).

## Tests

Offline (no game): `./test.ps1`, or `./check.ps1 -Scenario unit`. It covers `store.lua` over a fake fs (IDs, clamp,
names, the cap, load/move-aside/`.bak`, the debounce, the atomic write order), `memory.lua` against a fake game (every
row of the story's I/O matrix: record, drag, restore, idle, ID not ready, bad ID, out of range, malformed file, full,
long name; the ID source order; faults), `main.lua` against fake UE4SS globals (the hook from the loop keyed by
address, the restore through `SetPlayerVolume`, the IsValid UFunction, the LoadMap flush, the file names), the driver
(every scenario loads; fake runs of `vm-a` and `vm-b` pass, and fail without the mod), `deploy.ps1` and `build.ps1`
against a fake copy, `check.ps1` against synthetic logs, the pair scenario file, and `run.ps1`'s run guard.
Counts at the first commit: Lua 142 + 72 + 51 + 97, PowerShell 72 + 26 + 54 + 13.

### In game (single player)

Two launches, in order, Tower Island (the routine map). In the VM (NNB), so the host's game stays free; take the
workspace's `dumps\vm.lock` around it:

```powershell
./run.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Scenario vm-a -Target vm
./run.ps1 -Instance C:\...\nuclear-nightmare\game-instances\v8.2.3-build26601774 -Scenario vm-b -Target vm
```

(Without `-Target vm` the same runs on the host copy.) The driver `VolumeMemoryDriver` stands in for the user's drag
with a **driven row**: it creates a `MatchListHost_C` (never shown), sets its `PlayerStateHardRef` and calls the
slider's bound event with a value, which is exactly what the game runs when the user moves that slider.

- `vm-a`: `deploy.ps1 -Test` seeds a malformed `volumes.json` (moving an existing one aside to
  `volumes.pre-test-<stamp>.json`). On the menu the file must be gone (moved aside; `check.ps1` reads the one WARN).
  In a `SmallMap?listen` match: `PROBE local` lines for every ID source of the local player state; 30 s without input
  and the file still absent; a driven row for the local player at 0.3, after which `VolumeOfPlayer` is 0.3 and within
  4 s the store holds the local ID at 0.3 (written once); 5 s more and its bytes are unchanged.
- `vm-b`: the relaunch. The local `VolumeOfPlayer` must read 0.3 within 3 s of the player state having a valid ID,
  with no input, in a `SmallMap?listen` match and again after Tower Island is opened a second time (a full map load:
  new player states with the volume back to 1), and the store's bytes must not change. On the host it uses the store
  `vm-a` left (a real relaunch). The VM copy is put back after every run, store included, so in the VM `run.ps1`
  seeds `vm-b` with the bytes `vm-a`'s driver logged (`STOREHEX`, kept as `dumps\<copy>\volume-memory\vm-a.store.json`).

Logs: `dumps\<copy>\volume-memory\<scenario>[.vm].log`; `check.ps1 -Log <it> -Scenario vm-a|vm-b` judges them again.
Afterwards `./deploy.ps1 -Instance <copy>` (without `-Test`) takes the driver out (on the host).

### Two players (`vm-pair`, `vm-pair-rejoin`)

`test/pair/volume-scenarios.ps1` adds two scenarios to the workspace's `tools/vm/pair.ps1`, run in this order (only
when the host game is free; no VolumeMemory in the host copy; the VM lock taken):

```powershell
./tools/vm/pair.ps1 -Scenario vm-pair -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1
./tools/vm/pair.ps1 -Scenario vm-pair-rejoin -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1
./tools/vm/pair.ps1 -Stop -Scenario vm-pair -ScenarioFile mods/volume-memory/test/pair/volume-scenarios.ps1   # after an aborted run
```

- `vm-pair`: A (host) has VolumeMemory and the driver `pair-record`; B (VM) has only the driver `pair-client` (no
  VolumeMemory). In the friends-only lobby A's driver logs every ID source of B's player state as A sees it (`PROBE
  remote`, `REMOTEID`: whether a client's ID reaches the host; it does, see Results), drives B's row to 0.3 and checks the
  store. The store's bytes are kept as `dumps\<copy>\pair\vm-pair.store.json`.
- `vm-pair-rejoin`: A relaunched with that store (pair.ps1 installs the host's mods per run, so the store is carried
  over by `deploy.ps1 -Seed`); B rejoins; A's `VolumeOfPlayer` for B must read 0.3 within 3 s of a valid ID and still
  20 s later, with no input.
- In both, B's driver logs every `VolumeOfPlayer` on the VM every 10 s; `check.ps1 -Scenario pair-client` expects
  at least 3 two-player samples and 1.00 everywhere (A's mod changes nothing on B). B's driver samples for up to 5
  minutes, longer than the session, so pair.ps1 usually closes B's game before its `END` line; the check judges the
  samples (the sample checks above still apply) and, of the `END` line, fails only on one other than PASS. The
  verdict needs both logs to pass.
- Not covered in a pair run: a map travel with B present (lobby and match are one map; the game's only travel with
  players is the replay, which rebuilds the session). `vm-b` covers the restore after a map load.

A hand check: drag a friend's slider in the Escape menu once while playing, then look for that friend's Steam ID in
`Mods/VolumeMemory/volumes.json`, and `./check.ps1 -Instance <copy> -Scenario hand` (loaded once, hooked, at least one `SAVED`, no WARN).

### Results

**2026-11-23, V8.2.3 (build 26601774), VM NNB (copy `v8.2.3-build26601774`): `vm-a` PASS, `vm-b` PASS.** Logs:
`dumps\v8.2.3-build26601774\volume-memory\vm-a.vm.log`, `vm-b.vm.log`.

- `vm-a` (116 s): the malformed store was moved to `volumes.bad-<stamp>.json` with one WARN; nothing was written in 30
  s without input; the driven row set `VolumeOfPlayer` 0.30 and the store held the local ID at 0.30 after one write
  (`SAVED players=1 bytes=96 (debounced)`), unchanged 5 s later. `END result=PASS checks=8 failures=0`.
- `vm-b` (73 s, seeded with `vm-a`'s store): `RESTORE match1 VolumeOfPlayer=0.30 ... 0.3 s after its ID was valid`
  and the same after Tower Island was opened again; no write. `END result=PASS checks=4 failures=0`.
- The probe: for the local player, `SteamID64`, `BlueprintSteamID64` and the pawn's `UniqueNetIDSpecfic` all hold the
  same valid SteamID64, and `SteamID64` is valid already on the main menu (the mod restored there too). `HOOKED` is
  logged again after each map load: the row class reloads with a new function address and is hooked again.
- One `RESTORED ... from=1.00 to=0.30` per map load (the mod logs it once per player per map; only the LoadMap
  post-hook resets that): four loads, four lines, with a `HOOKED` line between each. The menu and the two Tower Island
  loads the driver made account for three; the fourth came from a further LoadMap during the second match (the log
  shows no driver travel there). Each new player state starts at 1 and is set back once.
- One map is enough: the pause-menu row and the player states don't depend on the map, and the mod has no per-map
  behaviour.

**2026-11-23, V8.2.3 (build 26601774), host + VM NNB, friends-only lobby: `vm-pair` PASS
(`vm-pair-20261123-233808`), `vm-pair-rejoin` PASS (`vm-pair-rejoin-20261123-234118`), host and VM sides both PASS.**
Reports: `dumps\v8.2.3-build26601774\pair\<label>.json` (`ScenarioVerdict`), host logs next to them as
`<label>.host.UE4SS.log`, VM logs in `dumps\v8.2.3-build26601774\vm\<label>.UE4SS.log`.

- `vm-pair`: B joined after 59 s. On the host, B's player state showed a valid `SteamID64` (`REMOTEID
  source=SteamID64`, `...9433`): a client's Steam ID does reach the host. The driven row set `VolumeOfPlayer` 0.30
  and the store held B's ID at 0.30 after one write (`SAVED players=1 bytes=96 (debounced)`). `END result=PASS
  checks=4 failures=0`.
- `vm-pair-rejoin`: B rejoined after 38 s; `RESTORED player=...9433 from=1.00 to=0.30`, `RESTORE pair
  VolumeOfPlayer=0.30 ... 0.8 s after its ID was valid (no input)` and still 0.30 20 s later. `END result=PASS
  checks=2 failures=0`.
- The VM: 6 and 5 two-player `VOLUMES` samples, all `1.00,1.00`, no VolumeMemory; its driver's `END` was cut off
  when the session ended, as expected (above). An earlier pair of reruns with the same check (`vm-pair-20261123-231652`,
  `vm-pair-rejoin-20261123-231940`) also passed on both sides. The first runs (`vm-pair-20261123-230341`,
  `vm-pair-rejoin-20261123-230800`) passed on the host but read FAIL on the VM only because `check.ps1` then required
  that `END`. The new check passes on their VM logs too: for both labels,
  `./check.ps1 -Log dumps\v8.2.3-build26601774\vm\<label>.UE4SS.log -Scenario pair-client` prints `All checks passed`.

## Files

- `mod.json`: the manifest (`scope: client`, no `dependsOn`).
- `Scripts/main.lua`: the UE4SS glue: game and file adapters, the 1 s loop, the LoadMap post-hook.
- `Scripts/memory.lua`: record, restore and flush logic. `Scripts/store.lua`: the store and its file.
  `Scripts/json.lua`: the strict JSON reader and writer (vendored).
- `deploy.ps1`, `deploy-lib.ps1`: install and remove, edit `mods.txt`, keep the store.
- `run.ps1`, `check.ps1`: the in-game runs and their verdicts.
- `test/VolumeMemoryDriver/`: the test driver (never shipped). `test/pair/volume-scenarios.ps1`: the two-player
  scenarios. `test/unit/`: the offline tests. `test.ps1` runs them.

Game symbols this mod and its driver rely on are listed in the workspace's `tools/diff-dumps.watch.json`
(`NuclearNightmarePlayerState`: `SteamID64`, `BlueprintSteamID64`, `UserName`; `BP_NNFirstPersonPlayerState_C`:
`VolumeOfPlayer`, `SetPlayerVolume`; `MatchListHost_C`: `PlayerStateHardRef`, the slider's bound event;
`BP_FirstPersonCharacter_C.UniqueNetIDSpecfic`).
