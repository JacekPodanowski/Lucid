# Migration check (T-47), 2026-10-17

Read-only. Source: copy of `app_flutter/lucid_v2.sqlite` (adb exec-out run-as) and a pull of `/sdcard/Music/Lucid` to the PC. Old data: the 4 zips in `Downloads\LucidBackups`. Nothing on the phone was changed or deleted.

## Result: OK for the entries, one open point for the audio format

| Check | Result |
|---|---|
| Entries in the phone DB | 59 (the two benchmark recordings are not there), 59 distinct audio names, no duplicates by audio name or by time |
| Entries missing from the old zips / in the zips but not in the app | 0 / 0 (59 matched, 0 mismatched fields) |
| Audio files in Music/Lucid | 59 (one per entry, none missing, `audio_missing` = 0 everywhere) |
| Length off | 3, same as the dry run: `xcom 2` (121 s stored, 122.08 s file), `Incepcja 7` (119 / 120.16), `hm` (53 / 54.08). The files are complete, the stored duration is about 1.1 s short. |
| Entries without peaks | 59 of 59 (`peaks` is NULL everywhere): the old entries have no waveform until peaks are computed (feeds the waveform task) |
| Transcript state | 66 = sum of states, all old entries carry their old text |

## Finding: the files are still WAV

All 59 files in Music/Lucid are named `lucid_<ms>.wav.m4a` but start with `RIFF....WAVE`: they are the original WAVs (same byte sizes as the old files), imported with `.m4a` appended to the display name, not converted to AAC. They play (the player sniffs the content). The WAV to m4a migration tile has not been run yet, or its output was not kept. `tools/verify_migration_core.dart` `audioStem` now strips every audio extension so `x.wav.m4a` matches the old `x.wav`; the audio probe still trusts the extension, so run it on a copy with `.wav` names for these files (this report did that). Once the migration converts the files, the names become real m4a and the probe works as is.

Verdict (with the audio copied as `.wav`): 56 ok, 3 length off, 0 missing, 0 damaged. Tolerance (`lengthToleranceMs` = 1000) is fine to widen to 1500 if the owner does not want to see these 3 again; the cause is the old recorder's stored duration, not a damaged file.
