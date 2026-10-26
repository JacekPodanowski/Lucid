# Delete safety (T-50, reviewed 2026-10-17)

Every code path that deletes an entry, a category, a command, audio, a backup, a model or data.
Rule: nothing is deleted on a swipe or a single tap; every user-initiated delete asks in Polish and says what goes.

| Path | Where | Confirmation | What is deleted |
|---|---|---|---|
| Delete entry (trash icon in detail) | `entry_detail_screen.dart` `_confirmDelete` | Dialog "Usunąć nagranie?" / "Usunąć wpis?", ANULUJ / USUŃ, says the file leaves Music/Lucid and it cannot be undone. Tap outside = cancel. | DB row, then the audio file, **unless another entry still uses the same file** (T-50 fix, `EntryRepository.audioInUse`). A failed file delete shows a snackbar. |
| Card menu / swipe on the list | `journal_screen.dart`, `entry_card.dart` | No delete there (no swipe; the "..." menu was removed in T-57). | Nothing. |
| Bulk delete in the journal selection mode (T-57) | `journal_selection.dart` `deleteSelected`, `EntryRepository.deleteMany` | Long press selects, then the trash icon opens "Usunąć N wpisów?" stating that the audio files go too; ANULUJ or tap outside deletes nothing and keeps the selection. | All selected DB rows in **one transaction** (all or nothing), then only the audio files that no remaining entry uses (`audioInUse`), each once; a failed file delete is counted in the snackbar. Bulk category change and share never delete anything. |
| Delete category | `settings_screen.dart` `_CategoryDialog._confirmDelete` | Dialog "Usunąć kategorię X?", says entries stay uncategorised and recordings are kept. | Category row only; entries get `categoryId = null` (`CategoryRepository.delete`). |
| Delete text command | `text_commands_screen.dart` `_delete` | Dialog "Usunąć komendę?". | Command row. |
| Discard a recording (recorder) | `recorder_screen.dart` `_discard`, `_LeaveDialog` | Dialog "Odrzucić nagranie?" (after stopping), or "Zapisać nagranie?" when leaving while recording (save / discard / cancel). | The cache copy of the unsaved recording; nothing in the library. |
| Delete a speech model | `transcription_settings_screen.dart` `_confirmDelete`; `asr_benchmark_screen.dart` `_delete` | Dialog "Usunąć model?" (the benchmark screen had none; added in T-50). | Model files in app storage; can be downloaded again. |
| Restore / import backup | `backup_core.dart`, `legacy_importer.dart` | Not needed: import only adds, never wipes or overwrites; duplicates are skipped (tested in `backup_roundtrip_test.dart`). | Nothing. |
| Auto-backup rotation | `auto_backup.dart` | Automatic by design: keeps the newest 10 internal copies; a smaller entry count never replaces a larger one unless the owner deleted on purpose (`markDeletionOnPurpose`). Copies in the user's chosen folder are never deleted. | Old internal `lucid-data_*.json` copies. |
| WAV to m4a migration | `wav_migration.dart` | Original WAV is moved (`archiveOriginal`), never deleted, and only after the m4a is verified and linked. Temp files only are deleted. | Temp files. |
| Failed publish to Music/Lucid | `audio_storage.dart` publish | Automatic: removes the just-published copy only when its size differs from the source. | The bad copy. |
| Transcription temp WAVs and checkpoints | `transcription_runner.dart` | Automatic, temp data only. | Decoded temp WAV, checkpoint. |
| Category merge on start | `app_database.dart` (legacy category names) | Automatic, entries are re-pointed first. | Renamed legacy category rows. |
| "Delete all data" | none | There is no such action in the app. | - |

## Gaps found and fixed
1. Deleting an entry removed its audio file even when another entry pointed at the same file. Now the file is kept in that case.
2. "Usuń model" in the benchmark screen deleted without asking. Now it asks.

## Tests
`test/journal_selection_test.dart`: repository bulk methods (shared files kept, rollback, chunking) and the journal widget flow (cancel keeps everything, confirm deletes once).
`test/delete_safety_test.dart`: cancel and tap-outside keep entry and file; delete with a shared file keeps the file; `audioInUse`; deleting a category keeps entries and their audio. `test/entry_detail_test.dart` covers the delete with a file.
