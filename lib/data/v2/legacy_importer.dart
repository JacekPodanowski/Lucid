import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/audio_storage.dart';
import '../../features/settings/backup_core.dart';
import '../../features/waveform/peaks.dart';
import '../db/app_database.dart';
import 'legacy_format.dart';
import 'legacy_zip.dart';

/// Transcript state given to old entries with `isTranscribed` (33 of 59 in the
/// rescue). Owner's decision pending: `quality` keeps the text as it is
/// (sparkle icon) and the quality queue does not pick it up.
const legacyTranscribedState = TranscriptState.quality;

/// Old entries without `isTranscribed` (26 of 59 in the rescue) all have text
/// already. `none` keeps the text, shows no tier and queues nothing, so the
/// quality run does not re-transcribe them. Owner's decision pending.
const legacyUntranscribedState = TranscriptState.none;

final legacyImporterProvider = Provider<LegacyImporter>((ref) => LegacyImporter(
      db: ref.watch(appDatabaseProvider),
      audio: ref.watch(audioStorageProvider),
    ));

/// Fetches the audio of one old entry into [dest]; false when the source has no such file.
typedef _AudioSource = Future<bool> Function(String name, File dest);

/// Imports the old format 1-3 backup (zip or extracted folder) into the new
/// database. Audio is streamed out of the zip into a temp file, checked, then
/// published to Music/Lucid through [AudioStorage] (WAV kept as it is).
/// Existing entries are never changed: duplicates are skipped, not merged.
class LegacyImporter {
  LegacyImporter({
    required AppDatabase db,
    required AudioStorage audio,
    Future<Directory> Function()? tempDir,
    this.invalidAudio = const {},
  })  : _db = db,
        _audio = audio,
        _tempDir = tempDir ?? getTemporaryDirectory;

  final AppDatabase _db;
  final AudioStorage _audio;
  final Future<Directory> Function() _tempDir;

  /// Peaks of files published in this run, by stored file name.
  final Map<String, Uint8List> _peaksOf = {};

  /// Audio names known to be damaged (from the rescue `report.csv`); they are
  /// imported with `audioMissing`, their file is not copied.
  final Set<String> invalidAudio;

  /// Imports a legacy `lucid_backup*.zip` picked by the user.
  Future<ImportReport> importZip(File zip) async {
    final reader = await LegacyZipReader.open(zip);
    try {
      if (!reader.contains('data.json')) throw BackupException('legacy_no_data_json');
      final backup = _parse(await reader.readText('data.json'));
      return await _run(backup, (name, dest) async {
        final inZip = reader.findByBaseName(name);
        return inZip != null && await reader.extract(inZip, dest);
      });
    } finally {
      await reader.close();
    }
  }

  /// Imports an extracted backup folder (`data.json` next to the audio files).
  Future<ImportReport> importFolder(Directory dir) async {
    final json = File(p.join(dir.path, 'data.json'));
    if (!await json.exists()) throw BackupException('legacy_no_data_json');
    final backup = _parse(await json.readAsString());
    return _run(backup, (name, dest) async {
      final src = File(p.join(dir.path, name));
      if (!await src.exists()) return false;
      final sink = dest.openWrite();
      try {
        await sink.addStream(src.openRead());
      } finally {
        await sink.close();
      }
      return true;
    });
  }

  static LegacyBackup _parse(String text) {
    try {
      return parseLegacyBackup(jsonDecode(text));
    } on FormatException {
      throw BackupException('not_a_legacy_backup');
    }
  }

  Future<ImportReport> _run(LegacyBackup backup, _AudioSource fetch) async {
    var imported = 0, skipped = 0, failed = backup.badEntries, missing = 0;
    var newCats = 0, newCmds = 0;

    // Categories by name (the old app's category name is the key).
    final catId = <String, int>{
      for (final c in await _db.select(_db.categories).get()) c.name: c.id,
    };
    for (final c in backup.categories) {
      // Old names map to the current set ("Zapisy" -> "Dziennik", T-44).
      final name = canonicalCategoryName(c.name);
      if (catId.containsKey(name)) continue;
      catId[name] = await _db.into(_db.categories).insert(CategoriesCompanion.insert(
          name: name,
          colorHex: Value(canonicalCategoryColor(name) ?? c.color ?? '#8E2DE2')));
      newCats++;
    }

    // Commands: skipped when the same title + output exists.
    final haveCmd = {
      for (final c in await _db.select(_db.commands).get()) '${c.title}\u0000${c.output}',
    };
    for (final c in backup.commands) {
      final title = c['title'] as String;
      final output = c['output'] as String? ?? '';
      if (!haveCmd.add('$title\u0000$output')) continue;
      final inputs = c['inputs'];
      await _db.into(_db.commands).insert(CommandsCompanion.insert(
            title: title,
            inputs: Value(inputs is String ? inputs : jsonEncode(inputs ?? const [])),
            output: Value(output),
            isEnabled: Value(c['isEnabled'] as bool? ?? true),
            isCaseSensitive: Value(c['isCaseSensitive'] as bool? ?? false),
          ));
      newCmds++;
    }

    // Keys of what is already in the database. Database times are whole seconds.
    final existingAudio = <String>{};
    final existingKeys = <String>{};
    final rows = await (_db.selectOnly(_db.entries)
          ..addColumns([_db.entries.audioFileName, _db.entries.createdAt, _db.entries.title]))
        .get();
    for (final r in rows) {
      final name = r.read(_db.entries.audioFileName);
      if (name != null) {
        existingAudio.add(name);
        // A converted recording (T-15) is the same entry as the old `.wav` in a backup.
        if (name.toLowerCase().endsWith('.m4a')) {
          existingAudio.add('${name.substring(0, name.length - 4)}.wav');
        }
      } else {
        final at = r.read(_db.entries.createdAt)!;
        existingKeys.add('t\u0000${at.millisecondsSinceEpoch ~/ 1000}\u0000${r.read(_db.entries.title)}');
      }
    }

    final listed = await _audio.list();
    final inMusic = listed.isOk ? {for (final a in listed.value!) a.fileName} : null;

    final tmpDir = await _tempDir();
    await tmpDir.create(recursive: true);

    for (final e in backup.entries) {
      try {
        final name = e.audioName;
        final duplicate = name != null
            ? existingAudio.contains(name)
            : existingKeys.contains(e.dedupeKey);
        if (duplicate) {
          skipped++;
          continue;
        }

        var storedName = name;
        var audioMissing = false;
        if (name != null) {
          final stored = await _ensureAudio(name, inMusic, fetch, tmpDir);
          if (stored == null) {
            audioMissing = true;
            missing++;
          } else {
            storedName = stored;
            inMusic?.add(stored);
          }
          existingAudio.add(name);
        } else {
          existingKeys.add(e.dedupeKey);
        }

        final category = canonicalCategoryName(e.category ?? 'Sen');
        var categoryId = catId[category];
        if (categoryId == null) {
          categoryId = await _db.into(_db.categories).insert(CategoriesCompanion.insert(
              name: category,
              colorHex: Value(canonicalCategoryColor(category) ?? e.color ?? '#8E2DE2')));
          catId[category] = categoryId;
          newCats++;
        }

        await _db.into(_db.entries).insert(EntriesCompanion.insert(
              title: Value(e.title),
              body: Value(e.text),
              audioFileName: Value(storedName),
              peaks: Value(storedName == null ? null : _peaksOf.remove(storedName)),
              durationMs: Value(e.durationMs),
              createdAt: e.createdAt,
              categoryId: Value(categoryId),
              transcriptState: Value(e.isTranscribed
                  ? legacyTranscribedState
                  : legacyUntranscribedState),
              isFavorite: Value(e.favorite),
              isEdited: Value(e.isEdited),
              audioMissing: Value(audioMissing),
            ));
        imported++;
      } catch (_) {
        failed++;
      }
    }

    return ImportReport(
      imported: imported,
      skipped: skipped,
      failed: failed,
      audioMissing: missing,
      categories: newCats,
      commands: newCmds,
    );
  }

  /// Makes sure [name] is in Music/Lucid. Returns the stored file name, or null
  /// when there is no usable audio (the entry is then kept with `audioMissing`).
  Future<String?> _ensureAudio(
    String name,
    Set<String>? inMusic,
    _AudioSource fetch,
    Directory tmpDir,
  ) async {
    if (invalidAudio.contains(name)) return null;
    if (inMusic != null && inMusic.contains(name)) return name;
    final tmp = File(p.join(tmpDir.path,
        'legacy_${DateTime.now().microsecondsSinceEpoch}_$name'));
    try {
      if (!await fetch(name, tmp)) return null;
      if (!await _looksLikeWav(tmp)) return null;
      // Waveform from the staged copy, before it is published (null if unreadable;
      // the background backfill tries again later).
      final peaks = await peaksOfWav(tmp);
      final r = await _audio.publish(tmp.path, name);
      if (!r.isOk) return null;
      if (peaks != null) _peaksOf[r.value!.fileName] = Uint8List.fromList(peaks);
      return r.value!.fileName;
    } catch (_) {
      return null;
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  /// RIFF/WAVE header and more than 1 KB, the same minimum as the rescue check.
  static Future<bool> _looksLikeWav(File f) async {
    if (await f.length() <= 1024) return false;
    final raf = await f.open();
    try {
      final head = await raf.read(12);
      if (head.length < 12) return false;
      final text = String.fromCharCodes(head);
      return text.startsWith('RIFF') && text.substring(8) == 'WAVE';
    } finally {
      await raf.close();
    }
  }
}
