# Changelog

All notable changes to VolumeMemory are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [0.1.0] - Unreleased

Game: Nuclear Nightmare V8.2.3 (build 26601774). UE4SS: v3.0.1-1181-g83330635. Standalone: doesn't need Nucleus.

### Added

- Remembers the voice volume you set for each player with the pause menu's per-player slider, keyed by Steam ID, in
  `Mods/VolumeMemory/volumes.json`, and puts it back every session and after every map change.
- Only your own slider changes are recorded; nothing is written while you don't move a slider.
- An unusable store file is moved aside to `volumes.bad-<date-time>.json` and the mod starts empty.
