# Lucid performance and crash notes (T-36)

Status 2026-10-16: step 0 (code assessment) and its safe fixes are done. The phone measurements (steps 1 and 3) are NOT done yet: the quality benchmark was running on the phone, so nothing was installed or measured. The "Before" table is therefore empty and is listed as an owner/next-session step in TODO.md.

## Suspected costs, ranked by expected gain

| # | Cost | Where | Gain | State |
|---|---|---|---|---|
| 1 | 357 MB of Whisper model assets still bundled (`small-encoder/decoder.int8.onnx`, `base-tokens.txt`). Only the old `ai_service.dart` reads them and nothing new imports it. APK ~342 MB (last release build) and every install/update copies it. | `pubspec.yaml` assets | APK about -330 MB, faster install and first start | FIXED: lines removed |
| 2 | `google_fonts` fetches Outfit over the network on first use (and falls back to a system font offline, so the first frames change font). 13 call sites plus the app theme. | `lib/theme/app_theme.dart`, `lib/features/**` | no network work or font swap at start | FIXED: 7 static Outfit weights (392 KB) in `assets/google_fonts/`, `GoogleFonts.config.allowRuntimeFetching = false` in `main()` |
| 3 | Shared player created an `AudioPlayer` (native ExoPlayer) when the first journal card was built, although nothing plays. The old app's ANR was caused by this class of work. | `lib/features/journal/player_service.dart` (`JustAudioBackend`) | one ExoPlayer less at start, less main-thread work during the first journal frame | FIXED: the player is created on the first `setSource` (play tap) |
| 4 | No index on `entries.created_at`. Journal paging (`previousDayWithEntries`, ordered by `created_at`, 14 sequential queries per page), `watchDay` per visible day, calendar month, year view and stats all scanned the table. | `lib/data/db/app_database.dart`, `lib/data/v2/entry_repository.dart` | grows with the library; query plan now uses the index (test) | FIXED: `CREATE INDEX IF NOT EXISTS idx_entries_created_at` in `beforeOpen` |
| 5 | `AppLog.init()` and `initializeDateFormatting` ran one after the other before `runApp`. | `lib/main.dart` | a few ms | FIXED: `Future.wait` |
| 6 | Release build had minify but no resource shrinking. | `android/app/build.gradle.kts` | small | FIXED: `isShrinkResources = true` |
| 7 | Release APK holds all four ABIs of sherpa_onnx, isar, sqlite. | build command | about -60 % native size | USE `flutter build apk --release --split-per-abi` (arm64-v8a is the phone's) |
| 8 | Every loaded day in the journal is a live drift stream (`journalDayEntriesProvider` per day, never disposed while the screen lives): a write re-runs one query per loaded day. Paged by 14 days so bounded, but it grows while scrolling. | `lib/features/journal/journal_screen.dart` | medium on large libraries | FIXED: day providers are `autoDispose`; a day that scrolls out of the list closes its stream and the screen keeps its last entries, so heights stay stable (test: days far below the viewport are not built) |
| 9 | All sections of the journal are sliver children built eagerly as `_DaySection` widgets (lists inside them are lazy). Many days = many ConsumerWidgets in the tree. | `journal_screen.dart` | medium | FIXED: `SliverList.builder`, one lazy row per day; each entry tile sits in a `RepaintBoundary` |
| 10 | Old code and its plugins (isar, audio_waveforms, archive, shimmer, flutter_svg, scroll_to_index, permission_handler, flutter_local_notifications for the old reminder) are still in `pubspec.yaml`. Dart code that nothing imports is tree-shaken, but native libs (isar_flutter_libs) and plugin registration stay. | `pubspec.yaml` | APK size and plugin start-up | T-19 removes them |
| 11 | `watchStats` re-runs five aggregate queries on every entries write while the screen is open. | `entry_repository.dart` | low (autoDispose, only on that screen) | OK |
| 12 | Favourite glow `BoxShadow` (blur 14) per favourite card is a saveLayer-free but blurred shadow; the list cards already have `RepaintBoundary` around waveforms. | `entry_card.dart:145` | low | watch in the profile |

Checked and left alone (no phone number says otherwise): `monthCountsProvider` / `yearColorCountsProvider` stay cached per visited month (autoDispose would flash an empty calendar on revisit); search already has `LIMIT 100` and FTS; calendar and stats queries now use the `created_at` index; WorkManager and backup scheduling are already lazy (first scheduled backup), nothing runs before the first frame except log and date init; the shell tabs are `const`. Still needs the phone: items 12 (favourite glow cost), real frame times for the lazy journal, and the whole before/after table.

Checked and fine: tabs other than the journal are built on first open (`AppShell._built`); WorkManager is initialised only when a backup is scheduled; the database opens lazily and on a background isolate (`drift_flutter`); cards watch the player with `select`, so only the playing card rebuilds; the position is a `ValueNotifier` (100 ms), not a state copy.

## Code-level pass (2026-10-16, no phone)

- Year view query (`watchColorCountsByMonth`) loaded whole entry rows (text, peaks) joined with categories; it now reads two columns (`created_at`, `color_hex`) like the month heatmap. Item 8 and 9 were already fixed (see table); verified again.
- Start-up path re-read: before `runApp` only `AppLog.init` and date data load (parallel); crash-log exit reasons run after the first frame; WorkManager, reminders, backups and model checks are lazy. Nothing more to defer.
- Search is debounced (250 ms), generation-guarded, FTS with `LIMIT 100`. Journal days are lazy `SliverList.builder` rows with autoDispose streams.
- Micro benchmarks (`test/perf_queries_test.dart`, 5000 entries, in-memory drift, PC): 20x `watchDay` 69 ms, 20x `previousDayWithEntries` 17 ms, month marks 30 ms, year colours 109 ms (before the two-column change), FTS search 33 ms. The test limits (0.5 to 1.5 s) only catch a lost index or a full load; numbers print to the test log.
- Not done (needs the phone or touches other owners' files): `--analyze-size` build, real frame times, shader warm-up, `RepaintBoundary` tuning of the favourite glow (item 12).

## Measurements

Method (to run when the phone is free; profile build): `flutter build apk --profile --split-per-abi --analyze-size`; `adb shell am force-stop` then `adb shell am start -W -n com.lucid.lucid/.MainActivity` (cold start, 5 runs, median); `adb shell dumpsys meminfo com.lucid.lucid` after 10 s on the journal; `adb logcat | grep -i "Skipped .* frames"` during a 60 s scroll of the journal, the calendar and the year view; DevTools timeline for frames over 16 ms.

| Metric | Before | After |
|---|---|---|
| APK size (release, universal) | 342 MB (build of 2026-01-15, with models; the old app) | `--split-per-abi` (Opus 1, 2026-10-16): arm64-v8a 52.3 MB (the phone), armeabi-v7a 41.8 MB, x86_64 57.6 MB; the sherpa_onnx native libraries dominate. About 85 % below the old 342 MB. |
| Cold start (`am start -W` TotalTime) | not measured (old app: ANR at start, 2026-10-16 log) | profile build on the Mi Note 10 Lite, 2026-10-17, 5 runs: 2060 (first after install), 1267, 777, 749, 728 ms; median 777 ms |
| Time to first journal frame | not measured | journal with 59 entries, waveforms and header drawn in the first screenshot 3 s after start; not timed to the frame |
| Memory after start (PSS) | old app: rss 414 MB at the last run before a kill | 204 MB PSS (288 MB RSS), Java 12.5 MB, native 24.7 MB, 5 s after start on the journal |
| Jank, journal / calendar / year view | old app: 69 and 126 skipped frames at start, tap ANR | 12 swipes up and down in the journal, 12 in the calendar month, 3 round trips in the year view: logcat has 0 `Skipped N frames` lines and no FATAL/ANR. `dumpsys gfxinfo` reports 0 frames for Flutter, so no per-frame ms: a DevTools timeline is still an owner step. |
| Behaviour checks (profile build, phone, 2026-10-17) | | Playback tapped near the end of a 0:38 entry ends, shows the play icon and stays stopped 13 s later. Waveforms show for all old recordings (`PEAKS: backfilled 40 waveforms` in lucid.log). Category colours (purple, green, cream) shown on cards, calendar year tiles. Original LUCID header (wave cover image) shown. Model banner not shown because the model `nemo-fastconformer-transducer-multi-int8` is already downloaded. Fast transcription RTF not measured (would need a new recording; none made). `lucid_crash.log`: only `SwipeUpClean` exits plus the 2026-10-16 `decode_failed ... pcm/2.wav` line of the removed entry 2; no crash, ANR or kill this session. |

## Crash log

Besides `lucid.log` (1 MB, rolls to `lucid.log.1`) the app writes `lucid_crash.log` (1 MB, rolls to `lucid_crash.log.1`) in the app documents directory. It is for AI tools and bug reports only: no screen, no share button. It holds every `ERROR` line with its stack (Flutter framework, platform, zone, player, journal ...) and, once after each start, the exit reason of the previous run from Android's `ApplicationExitInfo` (Kotlin `ExitInfoChannel`, `lib/core/exit_info.dart`): `CRASH`, `CRASH_NATIVE`, `ANR`, `LOW_MEMORY`, `SIGNALED`, ... go to the crash log; normal exits (`USER_REQUESTED`, `EXIT_SELF`) only to `lucid.log`. Each exit is written once (`lucid_exit_seen` keeps the newest timestamp). This catches what Dart cannot log: native crashes, ANRs and the system killing the process.

Read it from the PC:

```
adb exec-out run-as com.lucid.lucid cat app_flutter/lucid_crash.log
adb exec-out run-as com.lucid.lucid cat app_flutter/lucid_crash.log.1
```

(Reading is allowed while a benchmark runs; it changes nothing.) The Kotlin channel needs a build to compile; `ApplicationExitInfo` needs Android 11 or newer (the Mi Note 10 Lite has it); on older versions the list is empty.

## Crash risks in the new code and the fix for each

| Risk | Where | Fix |
|---|---|---|
| Native player created or used while the activity is gone, or two loads racing | `player_service.dart` | Already guarded by `_generation`, a 5 s load timeout and `_try` wrappers; the player is now created lazily and closed with its provider. Keep every new player call behind `_try`. |
| `setState`/provider writes after dispose in async paging | `journal_screen.dart` `_loadMore` | Already checks `mounted` and a generation counter. New async code must do the same. |
| Unhandled async errors (fire-and-forget futures) | 22 `unawaited(...)`/`.then` sites in `lib/features` | The zone handler and `PlatformDispatcher.onError` write them to both logs and keep the app alive; fix real causes by reading `lucid_crash.log`. |
| Database locked when a background job (auto-backup, quality transcription) writes while the app is open | `app_database.dart` | `busy_timeout` is set (T-11); keep transactions short. |
| Foreign-key failure when a category is deleted while entries use it | `category_repository.dart` `delete` | Runs in one transaction and clears the references first (test exists); keep `PRAGMA foreign_keys = ON`. |
| Out of memory on large files | recorder, backup, import | Backup and import stream (never load whole files); the recorder keeps 100 peaks only. Do not add `readAsBytes` on audio. |
| ANR from I/O or ML on the UI isolate | transcription, WAV conversion | Only in isolates / Kotlin threads (T-11, T-15). Rule in CLAUDE.md. |
| Release-only crash from R8 stripping reflection types (old `flutter_local_notifications` Gson crash) | `proguard-rules.pro` | Keep rules exist for the plugin; T-18 proves the reminder in a release build. Always test a release build after adding a plugin. |
| Missing permission at the moment of use (microphone, notifications) | recorder, reminder | Asked on first use, a refusal shows a message and never throws (T-17). |
| Missing asset or font at runtime (now that fonts are bundled and runtime fetching is off) | `assets/google_fonts/` | A font weight that has no file throws in google_fonts. Only weights 200, 400, 500, 600, 700, 800, 900 exist: `test/perf_test.dart` checks the files; add a file before using another weight (e.g. w300). |
| Process killed in the background (memory) | whole app | Visible as `LOW_MEMORY`/`SIGNALED` in the crash log; recordings are saved to disk before transcription, so nothing is lost. |

## Frame timeline on the phone (T-51, profile build, Mi Note 10 Lite, 2026-10-17)

Tool: `integration_test/perf_app.dart` (the real app with the Flutter Driver extension) and `integration_test/perf_driver.dart` (scrolls and taps, `traceAction`, TimelineSummary). Not shipped. Run: `flutter drive --profile -d 2602d622 --driver=integration_test/perf_driver.dart --target=integration_test/perf_app.dart` (add `--use-application-binary=build/app/outputs/flutter-apk/app-profile.apk` to skip the build). Read only, real 60 entries. Budget is 16.7 ms per frame. Numbers are ms; runs differ a lot, so ranges over 3 to 5 runs.

| Scenario | frames | build avg / worst | raster avg | raster p90 | raster worst | frames over budget (raster) |
|---|---|---|---|---|---|---|
| Journal scroll (6 flings down, 6 up) | about 290 | 0.9 / 2 to 8 | 3.2 to 4.8 | 4 to 6 | 10 to 23 | 0 to 5 |
| Calendar month switch (4 back, 4 forward) | about 299 | 1.1 / 9 to 10 | 6.0 to 8.1 | 7 to 16 | 23 to 39 | 3 to 35 |
| Year view (open, 3x year back/forward, close) | about 190 | 1.6 / 10 to 14 | 9.8 to 10.8 | 17 to 23 | 31 to 38 | 26 to 40 |

Calendar idle: 0 frames rendered (no endless animation). Build time is never the problem (worst 14 ms); the cost is on the raster thread.

Reading: the journal list is fine (about 1 % of frames over budget). The calendar month switch and above all the year view morph (full-screen opacity layers, 12 gradient tiles, blurred moon glows and glow shadows of the day cells) miss the budget on 10 to 20 % of their animation frames, worst about 38 ms. I tried `RepaintBoundary` around the month grid, the day cells and the moon icon: no clear gain inside the run to run noise, so I reverted it (no unproven code kept). Open: find the real raster cost with a DevTools raster-cache/`saveLayer` view (suspects: `Opacity` over the whole month grid in `_shrinkIntoTile`, `MaskFilter.blur` in `moon_icon.dart`, `boxShadow` glows in `dayCellLook`).

Entry "test1" (id 65, 71 s, recorded by the owner): its fast text was `Минутовый на грани рекординг.` (Cyrillic, 4 words for 71 s): poor, wrong script. It was written before the lucid.log had a timing line, so no RTF exists for it. I added an `ASR:` log line per finished entry (audio ms, took ms, RTF, segments, chars) in `transcription_runner.dart`; it was committed together with T-56 (Cyrillic block in the joiner). The next recording will give RTF and the timestamps to check that the model does not run while recording.
