# CLAUDE.md — Lucid (agent map)

Lucid is a private, offline-first **dream/thought journal** (Flutter, Android only). The user speaks a dream, the app records it, transcribes it **on-device in Polish**, and shows it in a dated list, calendar heatmap and search. UI strings are **Polish**; code and docs are English.

> **Status: reworked (v2).** The old Isar/Riverpod-codegen/audio_waveforms app was replaced on 2026-10-16/17 per [docs/REWORK_PLAN.md](docs/REWORK_PLAN.md) (done). Old code is deleted; only the legacy importer reads old backups.

[Readme.md](Readme.md) is the product spec (design system, screens). Its tech stack and folder sections were updated for v2.

## Commands

```
flutter pub get
dart run build_runner build   # only Drift (drift_dev); NEVER with --delete-conflicting-outputs
flutter analyze
flutter test                 # unit and widget tests in test/
flutter run --release        # always profile perf in release/profile, never debug
flutter run --profile --route=/smooth   # the list smoothness check (not in release builds)
flutter build apk --release --split-per-abi   # signed with the key from android/key.properties
```

Gotchas:
- `lib/data/db/app_database.g.dart` is the only generated file (Drift, tracked). Don't hand-edit it.
- Riverpod is written by hand, without codegen. No Isar anywhere.
- **Release signing:** the keystore and `key.properties` live outside the repo in `C:\Users\Jacek\LucidKeys\`; `android/key.properties` (git-ignored) is a copy of it. Never commit keys or passwords. Without `key.properties` the release build falls back to the debug key. R8 keep rules (own Kotlin, `lucid_native`, WorkManager, sherpa/ONNX) are in `android/app/proguard-rules.pro`.
- Rescue old audio from the backup zips (T-2): `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\rescue_audio.ps1` reads `C:\Users\Jacek\Downloads\LucidBackups\lucid*.zip` (never writes them) and writes `C:\Users\Jacek\LucidRescue`.
- Crash log (for AI tools, no UI): the app writes `lucid_crash.log` (errors with stacks plus the Android exit reason of the previous run) next to `lucid.log`. Read it with `adb exec-out run-as com.lucid.lucid cat app_flutter/lucid_crash.log` (and `.1`). See [docs/PERF.md](docs/PERF.md).
- A profile/release APK that is rebuilt incrementally can carry hundreds of MB of dead space in the zip (a 416 MB profile APK held 174 MB of content). If an APK looks huge, delete `build/app/outputs/flutter-apk/*.apk` and `build/app/intermediates/` APK outputs and rebuild.
- iOS (prepared, never run on a Mac): see [docs/IOS.md](docs/IOS.md). Build + download the IPA on GitHub Actions (the script still targets the old agents' repo and must be repointed first; ask the owner before any Actions run): `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\ios_build.ps1` (rules in `~/.claude/CLAUDE.md`). Result: `build\ios-ipa\Lucid-unsigned.ipa`.
- New version: after `flutter build apk --release --split-per-abi` run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\publish_release.ps1`; the web deployment is served from `releases/` (see [releases/README.md](releases/README.md)); the iOS IPA lands there via `tools\ios_build.ps1`.
- **The website's Android button** serves the newest GitHub Release of this repo: after `flutter build apk --release --target-platform android-arm64` run `tools\upload_github_release.ps1`, then set version and size in the site's `downloads.js` (RealSites). Never delete the `Lucid-releases` repo: its `pwa` and `models` branches feed lucid-app.realsites.pl.
- Soak test checklist for the phone: [docs/SOAK_TEST.md](docs/SOAK_TEST.md).

## Environment (verified 2026-10-16 on the dev PC)

| Tool | State |
|---|---|
| Flutter SDK | Flutter 3.47.7 stable, Dart 3.13.5 at `C:\Users\Jacek\flutter`; `bin` is on the user PATH (or call `C:\Users\Jacek\flutter\bin\flutter.bat`). |
| Java | JDK 25 is the system JDK, too new for Gradle/AGP. Gradle uses the Android Studio JBR (JDK 21) at `C:\Program Files\Android\Android Studio\jbr` through `org.gradle.java.home` in `android/gradle.properties`. Gradle 8.14, AGP 8.11.1, Kotlin 2.2.20, `minSdk` 24. `flutter build` re-adds the migrator flags `android.builtInKotlin` / `android.newDsl`; check `android/gradle.properties` after a build. |
| Android SDK | `C:\Users\Jacek\AppData\Local\Android\sdk` (adb in `platform-tools`, not on PATH; build-tools 36.1.0/37.0.0 with `apksigner`). NDK pinned to 27.0.12077973. |
| Windows desktop | Irrelevant (Android only). |

## Code map (`lib/`)

| Area | Files | What lives there |
|---|---|---|
| Entry | [lib/main.dart](lib/main.dart) | `main()` in `runZonedGuarded`, `AppLog`, Outfit from assets, home = `AppShell`; debug/profile routes `/smooth`, `/journal`, `/recorder`, `/asr-benchmark`. |
| Core | `lib/core/` `log.dart`, `exit_info.dart`, `theme.dart` (re-exports `lib/theme/app_theme.dart`), `keyboard.dart`, `audio_storage.dart`, `background_jobs.dart` | `AppLog` (`lucid.log`, `lucid_crash.log`, previous exit reason), keyboard dismisser/back handler, MediaStore audio storage in `Music/Lucid` (relative file names), `lucidBackgroundDispatcher` for every WorkManager job. |
| Data | `lib/data/db/` (`app_database.dart` Drift, `tables.dart`, `search_fold.dart`), `lib/data/v2/` (`entry_repository`, `category_repository`, `command_repository`, `legacy_*` importer of old backup zips) | Drift/SQLite `lucid_v2.sqlite` with an FTS index folded for Polish letters; paged day queries, counts per day/month. |
| Shell | `lib/features/shell/app_shell.dart` | 4 tabs, record button, back handling, quiet auto-backup on pause. |
| Journal | `lib/features/journal/` | list grouped by day, `EntryCard`/`EntryTile`, detail screen, one shared `player_service` (lazy, timeout, never throws), text copy/share, `/smooth` check. |
| Recorder | `lib/features/recorder/` | `record` only, AAC-LC m4a, temp file in cache, 100 peaks, leftovers. |
| Calendar, search, stats | `lib/features/calendar/` (month heatmap, year view, moon), `search/`, `stats/` | |
| Settings | `lib/features/settings/` | settings screen, categories, text commands, backup (`backup_service`, `backup_core`, metadata-only `lucid-data.json`), auto-backup WorkManager job, ASR model store, benchmark screen. |
| Migration | `lib/features/migration/` | WAV to m4a conversion of old recordings. |
| Transcription | `lib/features/transcription/`, `packages/lucid_native/` | Two tiers, **fast only for now** (`kQualityModelId = null`, an empty slot). `TranscriptionService` (fast, foreground; background through the one-off `FastJob` in `fast_job.dart`; never while recording), `QualityJob` (WorkManager, charging only, per-segment checkpoints), `TranscriptionRunner`, `TranscriptionStore`, pure `applyTextCommands`. `lucid_native` is a local Kotlin plugin (m4a decoder, battery, progress notification). Models are downloaded, never bundled. |
| Android | `android/app/` | `com.lucid.lucid`, minSdk 24, release minify + shrink, signed with the release key, Kotlin channels (`StorageChannel`, `BackupChannel`, `ConvertChannel`, `ExitInfoChannel`). |
| Assets | `assets/` | `google_fonts/` (Outfit), `images/` (logo, wave header), `icons/`. No models. |
| Tools, tests | `tools/`, `test/` | rescue and verification scripts for old data; unit and widget tests. |

Release sizes (2026-10-17, `--split-per-abi`): arm64-v8a about 49-52 MB, armeabi-v7a about 39-41 MB, x86_64 about 54-57 MB. The big parts are `libonnxruntime.so` (22 MB arm64), `libflutter.so`, `libapp.so` and `libsherpa-onnx-c-api.so`.

## Known risks (what to watch)

1. **Recordings must stay reachable:** lists never open audio; the player opens a file only on tap; every entry has "Otwórz plik" / "Udostępnij" / "Wskaż plik"; the DB stores relative names only.
2. **Transcription cost:** only the fast model runs (foreground, or the background `FastJob` after a save; never during a recording); the quality tier (charging only) is an empty slot. The m4a decoder (Kotlin) has had little device time; watch `lucid.log` for `decode_failed`.
3. **Backups** must stay streaming/metadata-only; never load audio fully into RAM.
4. **Toolchain:** Flutter will soon require Gradle 9.1, AGP 9.0.1, Kotlin 2.3.20, and the `jni` plugin wants NDK 28.2 (builds fine with 27).
5. Old user data (Isar file, old WAVs on the phone, backup zips) is never deleted without the owner's confirmed migration.

## Conventions

- Riverpod written by hand, without codegen. Keep providers in the same file as the service/repository they expose.
- Match the design system in [Readme.md](Readme.md) section 3 (pure black, `#121212` surface, purple gradient `#4A00E0` -> `#8E2DE2`, Outfit/Manrope).
- UI text is Polish. Keep new strings Polish.
- The keyboard is handled in `lib/core/keyboard.dart` (dismisser, route observer, back handler, `showKeyboardFor`); no per-screen unfocus code, and `autofocus: true` only where the user's own tap opened the field.
- Do not hold large files in memory (stream them). Do not do I/O or ML on the UI isolate.
- Never delete a user's audio or DB as part of a migration without an explicit confirmed backup.

## TODO.md and the todo skills
TODO.md holds every open task, in slots named by model (Haiku 1, Sonnet 1, Opus 1 …); its rules are at its top: follow them whenever you add, take or finish a task.
- The `todo-*` skills are retired. Run `ordynator-setup` to move this project onto `TODO/` and Ordynator (skills `ordynator-new-idea`, `ordynator-prepare`, `ordynator`).
A session started by hand: `You are <slot>: do every task assigned to you in TODO.md, following CLAUDE.md.`

## Owner's decisions (2026-10-16)
Android only (Xiaomi Mi Note 10 Lite); audio as m4a; two transcription tiers (fast now, quality later while charging) with a tier icon on each recording tile. Details in [docs/REWORK_PLAN.md](docs/REWORK_PLAN.md).

Development currently happens on the PC without the phone connected: use analyze, tests and the emulator, and leave phone-only checks as owner steps in TODO.md.

## Commits
The owner allows every session and agent to commit (2026-10-16): after a task passes its tests, commit the files you changed (by name), with a short message. Uncommitted work was lost once to a bad script edit. Never commit audio, backups, keystores or passwords.

## iPhone = PWA (2026-10-26)
The owner replaced the sideloaded IPA with a React PWA in `pwa/`, served at `https://lucid-app.realsites.pl/` (its own host, so scope and start_url stay `/`; the showcase page is `lucid.realsites.pl`). Everything must run on the phone, never on vps1. Plan and rules: [docs/PWA_PLAN.md](docs/PWA_PLAN.md). Android stays Flutter. Ship: run `tools/ship_pwa.ps1` (builds, pushes `pwa/dist` to branch `pwa` of Lucid-releases; vps1 syncs it every 2 min to `/opt/lucid-pwa`, no RealSites deploy needed; only on the owner's word).

## Rules for every session, including cloud ones (2026-10-26)
- Never read, print or commit `.env` files or any secret.
- No GitHub Actions: no new workflow, no trigger, no push that runs one, without the owner's yes in that conversation.
- Push to `origin` and deploy YES (`bash VPS/ship.sh --tests`) only on the owner's word. Never push history (old model files): the repo is a history-free snapshot.
- A cloud session cannot reach the PC, Docker or vps1: leave those steps as owner steps in TODO.md.
