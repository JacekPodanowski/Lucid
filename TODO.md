# Lucid: what's left

## Rules for this file

Next id: T-60

**What goes where.** Order: Rules · Owner's findings · For you · Current · Later · History. Only real tasks; no tables.
- **Owner's findings**: what the owner noticed (a bug, an odd result, a question), one bullet each, any words. Top priority: the next session takes them first, then deletes the bullet and writes a History line.
- **For you**: the owner's part, in two kinds: **Decisions** (`### Question?`, the options and a recommendation; deleted once answered) and **Your steps** (`### Title`, what to do; deleted once done).
- **Current**: every task that can be done now, in slots. **Later**: only blocked tasks, each with **Blocked by:**. A task that can be done now never waits in Later.
- **History**: one line per finished task, newest first, the 10 newest kept: `date · Title (T-nn) · S|M|L · DONE|DROPPED · what came out, in a few words` (one line, no paragraph).

**Slots.** Current is split into slots named by the model that runs them: `### Haiku 1`, `### Sonnet 1`, `### Opus 1`, then `Sonnet 2` and so on, one per session, so several sessions run at once. Every session starts with: `You are <slot>: do every task assigned to you in TODO.md, following CLAUDE.md.`
- **Haiku**: runs, checks, reads and reports, well-specified small fixes. **Sonnet**: well-specified work on existing code. **Opus**: design, statistics, core or shared code, anything where the answer isn't known yet. A task sits in the slot of its own model.
- **Equal packages:** a slot holds at most 3 tasks and never two big ones (S ≈ 1 h, M ≈ a few hours, L ≈ a whole session). A new task goes to the free slot of its model with the least work; slots full → open the next slot of that model.

**A task.** Ids are never reused: a new task takes `Next id` and raises it by one.
```
#### <What it does, plain words, ≤ 8 words> (T-nn) · S|M|L
<Model>. [**Blocked by:** <title (T-nn)> / <date> / <owner's step>.] [Plan: <design note>.]
<What to do: numbered steps when there are several.>
Passing: <what proves it done>.
Then: <the follow-up task it writes, if any>.
**Files:** <what it writes>. **Docs:** <the doc it updates>. ⚠ **Careful:** <what other tasks share>.
```
- **Named by what it does:** the title comes first everywhere (headings, History, status lines, reports); the id is only a tag after it, never alone.
- **Stands alone:** a session that never saw the conversation behind it can do it from its text.
- **A plan of several tasks** gets one `### <Plan>` heading in Later for its blocked tasks; its tasks in Current say `Plan:` with the same name.

**Working.**
- **Status:** a session renames its slot `### <Slot> · WORKING` and keeps one `Status: <what it does now>` line under it. A WORKING slot is locked: nobody else adds, moves or changes its tasks.
- **Editing another session's file:** allowed rather than waiting; leave `NOTE <slot>: changed X for Y` at the change and `Touched <file>: <what>` under your Status.
- **Update after each task, not at the end:** done → deleted, plus its History line; the Status line moves on.
- **Finish completely, never hang:** a check that can only happen later (a run's results, a deploy, days of use) becomes a new small task (Current if doable now, else Later with **Blocked by:**), and the session goes on.
- **Stopped alone:** a task that can't be done gets `· STOPPED` on its heading and a `Stopped: <why, what's left>` line; the session goes on with its other tasks. A stopped task is retried only when the owner or `/todo-run` says so.
- **The full test suite runs once, by the last slot still working;** the others run the tests of what they changed and say the full suite was skipped.
- **When you finish:** remove `· WORKING`, the Status and Touched lines; done tasks are gone, stopped ones stay with their reason.

**The todo skills.** `/todo-assign` turns a plan from the conversation into tasks here; `/todo-run` runs the slots as parallel agents; `/todo-setup` rewrites these rules from the template.

### This project

- **Read first, every session:** `CLAUDE.md` (map of the code and known problems) and `docs/REWORK_PLAN.md` (decisions D1-D9, owner's answers). The old code is legacy: replace it, don't polish it.
- **Platform:** Windows, PowerShell. Flutter SDK is `C:\Users\Jacek\flutter` (on the user PATH; call `C:\Users\Jacek\flutter\bin\flutter.bat` if the shell can't see it); Android SDK is `C:\Users\Jacek\AppData\Local\Android\sdk`; Gradle runs on the Android Studio JBR (JDK 21.0.10) through `org.gradle.java.home` in `android/gradle.properties`, not JDK 17 and not the system JDK 25. Target phone: Xiaomi Mi Note 10 Lite, **Android only, no iOS work**.
- **Development happens on the PC; the phone (Xiaomi Mi Note 10 Lite, serial 2602d622) is connected for checks when the owner keeps it unlocked.** Use `flutter analyze`, tests and `adb`; never bypass the PIN keyguard (if it shows, stop and leave an owner step). Install builds with `adb install -r` only. Emulator timings are not trusted for model speed or smoothness.
- **Haiku-friendly tasks:** they name exact files, packages and commands. If a Haiku task turns out to need a design choice, stop it (`· STOPPED`, say what the question is) instead of guessing.
- **Done means:** `flutter analyze` has no errors in the files you touched, and the task's "Passing" line holds. Anything that needs the physical phone becomes an owner step under **For you**, never a hang.
- **Never destroy user audio or data:** no deleting or overwriting recordings, backups or the old database; verify a copy first, then move.
- **UI text is Polish**, code and docs are English. Follow the design system in `Readme.md` section 3.
- **Transcription has two tiers:** *fast* (text right after recording) and *quality* (best model, runs later while charging, replaces the fast text). Every recording tile shows which tier made its text: bolt icon = fast, sparkle icon = quality, hourglass = waiting for quality.
- **Battery rule (strict, never relax):** the *quality* model runs **only while the phone is charging**. It starts only when charging, checks the charging state before every audio segment, and stops within seconds of unplugging (progress saved per segment, resumes next charge). No foreground service, wake lock or battery-optimisation exemption outside a charging run. The *fast* model runs in the foreground and, since 2026-10-17 (owner), also in the background right after a recording is saved, as a plain one-off WorkManager job (`fast_job.dart`, no foreground service, no notification, no wake lock); **it never runs while a recording is in progress** (checked before load, before every segment, and a starting recording aborts the segment). Recording itself may use the microphone foreground service. Any background work must be a WorkManager job with the `requiresCharging` constraint. **Only exception (owner, 2026-10-16):** the tiny metadata auto-backup job (T-25), a unique one-time WorkManager job with a 5-minute delay and only `requiresBatteryNotLow`.
- **Notifications rule:** the only transcription notification is for the *quality* run: shown while it works (while charging), with a real progress bar (finished segments / total, recording title, percent), updated at most once per second, silent (no sound or vibration), removed when the run finishes, pauses or is cancelled by unplugging. The *fast* model never shows any notification. The old text-bar notification in `ai_service.dart` is dropped. The daily reminder stays a separate, opt-in notification.
- **Recordings must always be reachable (top priority):** (1) old recordings are recovered from the backup zips before anything else (T-2, T-9, T-15); (2) loading is lazy and light: the list never opens audio, decodes or reads files; a card only reads its stored peaks and metadata; the player opens a file only when play is tapped, with a timeout, and failures never throw or block the UI; (3) every recording has an **"Otwórz plik"** action (card menu, detail screen, and shown prominently when playback fails) that opens the file in another app (Android `ACTION_VIEW` with the `content://` URI) and a "Udostępnij" (share) action; (4) a recording with a missing or damaged file still shows as a normal tile (its text and date are kept) with a clear "Plik niedostępny" state and the "Otwórz plik" / "Wskaż plik" (pick a file to link) actions.
- **Audio** is AAC `.m4a`, saved to a public folder via MediaStore (`Music/Lucid`); the database stores a relative file name, never an absolute path.
- **Never run `build_runner` with `--delete-conflicting-outputs`:** it deleted the tracked old `*.g.dart` files (restored from git 2026-10-16) because their generators were removed. Run plain `dart run build_runner build` for drift only; if old `*.g.dart` show as deleted in `git status`, restore them with `git checkout -- <file>`.
- **Phone safety (never relax):** never uninstall the app, clear its data or delete files on the phone (`Download/LucidBackups`, `Music/Lucid`, `/sdcard/Lucid/benchmark`) unless the owner says so in that session; the owner allowed one final uninstall for the release-key swap on 2026-10-17 but the permission system blocked it for agents, so it is an owner step. Original zips in `C:/Users/Jacek/Downloads/LucidBackups` are never modified. If `adb install` fails on a signature mismatch, stop and report.
- **Commits:** owner allowed (2026-10-16): the session that finishes a task commits its own files right after the task passes its tests (small commits, files by name, never the keystore, backups or recorded audio, never `--no-verify`). Commit early: uncommitted work was lost once.

## Owner's findings

<!-- Jacek: write anything you noticed here, one bullet each. The next session takes these first. -->

## For you

### Decisions

### Your steps

### Final phone check and release-key swap (T-51, T-36 part 2)
Done on the profile build (2026-10-17): cold start 777 ms median, 204 MB after start, no skipped frames in the journal, calendar and year view, playback stops at the end, waveforms for old recordings, new categories, original LUCID header (details in `docs/PERF.md`). Still open: fast-model speed on a real new recording and the frame timeline (a phone agent is on it). The release-key swap stays yours (the signed release APK cannot replace the debug-signed app without an uninstall, which the permission system blocks for agents): `adb -s 2602d622 exec-out run-as com.lucid.lucid cat app_flutter/lucid_v2.sqlite > backup.sqlite`, then `adb -s 2602d622 uninstall com.lucid.lucid`, then `adb -s 2602d622 install build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`. WARNING: the phone database is newer than `lucid_backup_2026_10_16_137.zip`, so a plain zip import would lose later changes (favourites, edits, hidden benchmark entries); the database copy is in the Claude scratchpad `bk\app_flutter\` and the app's own backups are in `app_flutter/auto_backup` (import the newest `lucid-data_*.json` too). Needs your explicit go; skipping it costs nothing today.

### Keep the release key and run the soak test (T-18)
The release keystore is `C:\Users\Jacek\LucidKeys\lucid-release.jks`; its passwords (store and key password are the same, alias `lucid`) are only in `C:\Users\Jacek\LucidKeys\key.properties` (a copy in the git-ignored `android/key.properties`). Back the folder up somewhere safe: without the key you cannot update an installed release build. NOTE: a phone that has the debug-signed build installed will refuse the release-signed APK (signature mismatch); do not uninstall the old app, tell a session instead. Then run the checklist in `docs/SOAK_TEST.md` on the phone.

### Check recording in the background and the background fast model on the phone (T-39, T-46)
Install the new build (never uninstall). 1. Start a recording, press Home, wait a minute, come back, stop: the recording must contain the whole minute (a silent "Nagrywanie..." notification shows while recording; this is the microphone foreground service that was missing from the manifest). 2. Record, save, immediately press Home: after a short while the text appears without opening the app (Xiaomi may delay or kill background jobs: if not, Settings > Apps > Lucid > Autostart on and Battery saver "No restrictions"). 3. While a recording runs, `lucid.log` must show no `FASTJOB`/transcription activity.

### Optional: run the WAV to m4a conversion (T-47 finding)
All 59 files in Music/Lucid are still WAV content named `lucid_<ms>.wav.m4a` (see `docs/MIGRATION_CHECK.md`). They play, but are not compressed. Run Ustawienia, the WAV to m4a tile, when you want the space back.

### Check transcription on the phone (T-11)
Fast tier only (your decision 2026-10-16: no quality model). After the benchmark is finished (do not install while it runs). Build and install: `flutter run --release` (or `--profile`). Then:
1. Record a dream before downloading the model: after a moment its tile shows no hourglass and no text (it waits quietly for the model).
2. Settings → Modele rozpoznawania mowy: only the SZYBKI card is there (no quality card, no charging switch). Tap POBIERZ (Wi-Fi, about 107 MB; a stopped download resumes on the next tap). After the download the recording from step 1 gets its text and the bolt icon.
3. Record a new dream: within seconds the hourglass turns into the bolt icon and the text. No notification appears and no notification permission is asked.
4. Record a long one (3-5 min) and switch to another app in the middle of the transcription: it pauses; come back: it continues and finishes.
5. Plug in the charger: nothing extra happens (no notification, no background job). Leave the phone unplugged for an hour: Settings → Battery shows no Lucid background use.
6. Check that "nowa linia" in your speech becomes a new line.
7. If anything fails, send `lucid.log` (app documents) and the steps. The m4a decoder (Kotlin) has never run on a device; a decoder error shows as "Nieudane" in the model screen (with PONÓW).

### Check waveform seeking and the restored decorations on the phone (T-37)
Needs a build. In the journal: tap a card's waveform at about a quarter: it starts playing from there (time under the waveform jumps to ~25 % of the length); drag along a playing card's waveform from left to right: the white playhead and a small time follow your finger and the sound jumps to the right second; scroll the list with a finger starting on a waveform: it scrolls normally; tap the card outside the waveform: the detail opens. Do the same on the detail page. Also look at the restored look: heart at the top right of each card (tap toggles favourite), coloured round play button, "0:00 … 1:23" under the waveform with "EDYTOWANO" on edited texts, day headers "DZISIAJ / WCZORAJ / PIĄTEK, 16 PAŹDZIERNIKA" with a moon on phase days and a line, calendar days in category colours (brighter = longer recordings, glow on the longest) with the category legend. Say what you want different (e.g. the old grey unplayed waveform instead of the dimmed category colour).

### Try the keyboard on the phone (T-22)
Open every screen with a text field (search, the title dialog in the recorder, the title and text dialogs in the entry detail) and confirm the keyboard opens only when you tap a field (search opens it on its tab by design) and always closes: tap on empty space, scroll a list, press back once (closes the keyboard, the second press leaves the screen), switch tabs, close a dialog, return to the app from the background.

### Check the year view in the calendar on the phone (T-28)
Open the calendar, tap the month name (the month grid should shrink into its tile and the other tiles fade in), change years with `<` `>` and by swiping, tap a month tile to zoom back, and check there is no jank in a release/profile build. Tile gradients should follow each month's most used category colours.

### Check the entry detail on the phone (T-26)
Tap the body of a card in the journal: the detail shows title, date, tier icon, text and the audio row. Edit the title, the text and the category, favourite it with the heart (the tile on the journal then glows), press play. At the top: heart, share, the music-note button ("Otwórz plik" / "Wskaż plik") and trash. Deleting always deletes the audio file too (the dialog says so). In the recorder, stop a recording: the title dialog has "ODRZUĆ" (asks once more).

### Check the rescued recordings on the PC (T-2)
Open `C:\Users\Jacek\LucidRescue`. There is one folder per zip (235 audio files in total, all pass the header and length check, see `report.csv` in that folder). In `lucid_backup_2026_10_16_137` (the newest zip) open `recordings.csv` (separated by `;`, opens in Excel) to find recordings by title and date, and play a few `.wav` files in VLC or any player to check they match what you said. Note: the newest zip holds the same 59 recordings as `lucid_autobackup` (its data.json is identical), so it has no new recordings. The times in `lucid_backup_2026_4_9_847` and `lucid_backup_2026_3_13_1451` are 5-6 h later than in the newer zips; the newer times match the time in the file name, so the newer zips are right.

### Check speed, skip, text sharing and favourites on the phone (T-29, T-30, T-31)
Needs a build (the new `share_plus` plugin is not compiled yet; a build error there goes back to Sonnet 2). In an entry detail: play, tap the speed chip (1x, 1.25x, 1.5x, 2x, 0.75x) and "-10 s" / "+10 s". Next to "TEKST" tap the copy icon (snackbar "Skopiowano", paste elsewhere) and the share icon (system share sheet with title, date and text); the same two actions are in the multi-select bar in the journal. In the journal tap the star at the top right: only favourite entries stay, "Brak ulubionych" shows when there are none; tap again to see all.

### Check the permissions on the phone (T-17)
Start the app fresh: no permission dialog may appear at startup. Tap record: the microphone dialog appears once, and after "Allow" the recording starts. (The daily reminder was removed on 2026-10-16.)

### Test the recorder on the phone (T-5)
The recorder screen exists (T-13): `flutter run --profile --route=/recorder`. Record 10 s, switch the app to the background for a few seconds while recording, stop, and check the file plays. Also check that a recording started and then killed leaves a `lucid_rec_*.m4a` in the cache dir that `findLeftovers()` returns.

### Check the auto-backup on the phone (T-25)
Needs a build first (the `workmanager` plugin's Android side is not compiled yet). Turn on "Automatyczna kopia po każdym nagraniu" in Settings, record an entry, close the app, and about 5 minutes later check that a new `lucid-data_*.json` appears in the app's `auto_backup` folder (adb: `run-as com.lucid.lucid ls files/../app_flutter/auto_backup`, or in your chosen backup folder if the copy works from the background). Record twice within 5 minutes: only one new file should appear.

### Check backup export and import on the phone (T-16)
Needs a build (Kotlin `BackupChannel.kt` is not compiled yet; the next `flutter build apk` verifies it). Once a Settings screen calls `BackupService` (T-14), tap export, choose a folder (for example Download/LucidBackups), check `lucid-data_*.json` appears there; then import it on a fresh install and check entries come back and recordings whose files are still in Music/Lucid play.

### Confirm the migration before old data is deleted
After T-24 produced `migration_report.csv` (all entries matched, no audio missing) and you checked a few recordings on the phone, tell a session "migration confirmed". Until then nothing old is deleted: not the old Isar file, the old WAV files in the app folder, nor the old backup zips (keep the zips on the PC anyway, they are small).
**How to run it (PC, read only):** `dart run tools/verify_migration.dart "C:\Users\Jacek\Downloads\LucidBackups" <lucid-data.json> --audio <copy of Music/Lucid> --report <folder>\migration_report.csv`. The export comes from the new app (Settings > Backup > export, after the migration); copy `Music/Lucid` from the phone to the PC (a copy, the phone is not changed). The last line starts with `OK:`, `PROBLEMS:` or `INCOMPLETE:` (no `--audio` folder given).
**Known from a dry run** (the old data as its own export, so only the audio check is real): 56 of 59 WAV files are fine; 3 (`xcom 2`, `Incepcja 7`, `hm`) are about 1.1 s longer than their stored duration and are flagged `length off`. The files are complete. Check those 3 on the phone and say whether they play right; also say whether the 1 s tolerance (`lengthToleranceMs` in `tools/verify_migration_core.dart`) should be wider.

## Current

No open tasks.

## Later

No blocked tasks.

## History

2026-10-17 · Phone check by the owner on the release build · M · DONE · model download and unpack, banner gone, transcription in Polish, category counts, tap-to-filter chip with X, empty category text, category colours, stats month names, long-press multi-select, smooth screen changes all work (ANULUJ not checked, owner does not need it)
2026-10-17 · Native tar.bz2 model unpacking (commons-compress) and unpack progress in banner and settings · M · DONE · fixes the unpack that never finished (ready marker order)
2026-10-17 · Settings: category tap filters the journal, entry count per category · S · DONE · journalCategoryFilterProvider, watchCategoryCounts
2026-10-17 · Fast model writes Polish only (T-56) · M · DONE · joiner bias of 720 non-Latin tokens lowered (post-download copy joiner_pl.int8.onnx, fallback to original); benchmark audio Cyrillic 46 -> 0 chars, RTF 0.058 -> 0.059; test/polish_joiner_test.dart
2026-10-17 · Year view with the month view's layout (T-59) · S · DONE · same 16 dp gaps and 48 dp header, 100 dp inset removed, 4x3 tiles fill the area; tests at 360/411 dp x 1.0/1.3
2026-10-17 · Even spacing of the month view (T-58) · S · DONE · one 16 dp gap above the header, under it and below the grid (old double bottom inset removed); 6 tests at 360 and 411 dp, text 1.0 and 1.3
2026-10-17 · Wdzięczność green more vivid (#36A547) · S · DONE · schema v4 reapplies the category set
2026-10-17 · Original hero header (T-55) and rest of transitions (T-54) · M · DONE · logo2.jpeg cover + LUCID title as in the old app; showLucidDialog/showLucidSheet for all dialogs; calendar and settings state fades
2026-10-17 · Final run: analyze, 344 tests, signed release APKs, profile install, phone measurements, tag rework-v2 (T-51, T-36 part 2) · M · DONE · cold start 777 ms, 204 MB, no skipped frames; frame timeline and fast-model speed left to the phone agent; release-key swap is an owner step
2026-10-17 · Model download banner and detail action (T-53) · M · DONE · journal banner (dismissible), Pobierz model in empty detail, Polish download errors, Wi-Fi/size note
