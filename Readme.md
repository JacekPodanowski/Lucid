<p align="center"><img src="https://raw.githubusercontent.com/JacekPodanowski/Public_Assets/main/github/social/lucid_hero_10.png" alt="Lucid" width="640"></p>

# Lucid

A private dream and thought journal that works fully offline. Speak, and a local speech model (Sherpa ONNX) writes it
down on the phone itself: no account, no cloud. Black, violet, minimal.

**Site and download:** https://lucid.realsites.pl

## Features
- Voice entries with a waveform, transcribed on-device
- Categories, full-text search (SQLite FTS5), calendar heatmap with moon phases
- Automatic local backup; everything stays on your phone

## Install
Android: download the APK from the [site](https://lucid.realsites.pl) or the
[latest release](https://github.com/JacekPodanowski/Lucid/releases/latest), allow "install unknown apps", open it.
Speech models download once, on demand.

## Build
```
flutter pub get
flutter run --release
dart run build_runner build   # Drift only; never with --delete-conflicting-outputs
```
Flutter, Riverpod, Drift, `sherpa_onnx`. Details: [docs/SPEC.md](docs/SPEC.md), [CLAUDE.md](CLAUDE.md).

MIT licence.
