# Soak test (owner, on the phone)

Install the signed release build: `flutter build apk --release --split-per-abi`, then install
`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` (Mi Note 10 Lite is arm64-v8a).
Never uninstall the old app; if `adb install` reports a signature mismatch, stop. After the run send
`lucid.log` and `lucid_crash.log` (`adb exec-out run-as com.lucid.lucid cat app_flutter/lucid_crash.log`).

Tick each line. Anything that fails: write the step number and what you saw.

## Volume
1. Record 100 short clips in a row (5-10 s each). The list stays smooth, no "Skipped N frames" over 30 in `adb logcat` during a 60 s scroll.
2. Every clip appears at the top, plays, shows a waveform, and gets text (fast model downloaded first).
3. Restart the app: all 100 are still there, cold start feels as fast as before.

## Interruptions while recording
4. Rotate the screen during a recording: it continues, the file plays.
5. Send the app to the background for 10 s during a recording, return: it continues.
6. Lock the screen for 30 s during a recording, unlock: it continues.
7. Kill the app (swipe away) during a recording: on the next start the leftover is offered or kept (`lucid_rec_*.m4a` in cache), no crash.
8. Incoming call or other app grabbing the microphone during a recording: the app does not crash; the recorded part is kept or a clear message appears.

## Low resources
9. Fill the phone storage to under 100 MB and record: a clear error, no crash, nothing lost.
10. Turn on battery saver and repeat steps 4-5.

## Transcription
11. Record a 3-5 min dream and switch apps in the middle of the transcription: it pauses and resumes on return.
12. Plug the charger in and out several times: nothing extra starts (the quality tier is off), no notification appears.
13. Leave the phone unplugged for an hour: Settings, Battery shows no Lucid background use.

## Backup and data
14. Export a backup, import it again: everything is skipped as duplicates, nothing is lost.
15. Turn on auto-backup, record twice within 5 minutes: exactly one new `lucid-data_*.json` appears.

## Release specifics
16. The app starts with no permission dialog; the microphone is asked once, at the first record.
17. `adb logcat` after a cold start shows no `FATAL EXCEPTION` and no R8/`ClassNotFoundException`/`NoSuchMethodError` lines (release minify is on; the Kotlin channels, `lucid_native` and WorkManager are kept in `android/app/proguard-rules.pro`).
18. Rotate, scroll and open the calendar year view for 60 s: no frame stalls over 30 skipped frames.
