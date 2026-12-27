# Changelog

All notable changes to VolumeMemory are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.3] - 2026-12-27

### Fixed

- Docs and comments name where the workspace keeps its planning files since 2026-12-22 (BMad v7 migration entry 13). No behaviour change.

## [0.3.2] - 2026-12-18

### Verified

- Re-verified on V8.3.8 (build 27470737, 2026-12-18; game update V8.3.8 story 4): vm-a and vm-b in the VM; Tower Island. `mod.json` `game` names V8.3.8 and 27470737. For players: none.

## [0.3.1] - 2026-12-17

### Verified

- Re-verified on V8.3.7 (build 27332074, 2026-12-13; game update V8.3.7 story 3): vm-a and vm-b in the VM; Tower Island. `mod.json` `game` names V8.3.7 and 27332074. For players: none.

## [0.3.0] - 2026-12-11

### Changed

- Tests: the load line, the source VERSION and the `mod.json` checks read the version from `mod.json` and check the game fields by shape, not pinned to one release or build (10 checks had gone stale). For players: none.

### Verified

- Re-verified on V8.3.6 (build 27286658, 2026-12-10; game update V8.3.6 story 3): vm-a and vm-b in the VM; Tower Island. `mod.json` `game` names V8.3.6 and 27286658. For players: none.

## [0.2.0] - 2026-12-10

Game: Nuclear Nightmare V8.3.5 (build 27253792). UE4SS: v3.0.1-1181-g83330635.

### Verified

- Re-verified on V8.3.5 (build 27253792, 2026-12-10; game-update V8.3.5 story 3): vm-a and vm-b in the VM; Tower Island. `mod.json` `game` names V8.3.5 and 27253792. For players: none.
- Re-verified on V8.3.4 (build 27195472, 2026-12-08; game-update V8.3.4 story 3): vm-a and vm-b in the VM; Tower Island. `mod.json` `game` names V8.3.4 and 27195472. For players: none.

- Re-verified on V8.3.3 (build 27145386, 2026-12-05; game-update spec story 3): the routine scenario passes on Tower Island (host). `mod.json` `game` names V8.3.3 and 27145386. For players: none.

### Changed

- `mod.json` `game.unverified` is `allow`: the mod keeps running on game builds it hasn't been verified on yet (V8.3.6, build 27286658, came out 2026-12-10) instead of being held back. For players: the mod keeps working right after a game update, before it has been re-checked.

## [0.1.0] - 2026-11-27

Game: Nuclear Nightmare V8.3 (build 26967657). UE4SS: v3.0.1-1181-g83330635. Standalone: doesn't need Nucleus.

### Added

- Remembers the voice volume you set for each player with the pause menu's per-player slider, keyed by Steam ID, in
  `Mods/VolumeMemory/volumes.json`, and puts it back every session and after every map change.
- Only your own slider changes are recorded; nothing is written while you don't move a slider.
- An unusable store file is moved aside to `volumes.bad-<date-time>.json` and the mod starts empty.
