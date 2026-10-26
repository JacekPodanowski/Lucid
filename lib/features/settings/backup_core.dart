import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';

/// Backup format 4: one JSON file with the metadata of everything.
/// Audio is not inside; it stays loose in Music/Lucid and is matched by file name.
const backupFormatName = 'lucid-backup';
const backupFormatVersion = 4;
const backupFileName = 'lucid-data.json';

/// Outcome of an import.
class ImportReport {
  const ImportReport({
    this.imported = 0,
    this.skipped = 0,
    this.failed = 0,
    this.audioMissing = 0,
    this.categories = 0,
    this.commands = 0,
  });

  final int imported;
  final int skipped;
  final int failed;

  /// Imported entries whose audio file was not found (card shows "Plik niedostępny").
  final int audioMissing;
  final int categories;
  final int commands;

  @override
  String toString() =>
      'imported $imported, skipped $skipped, failed $failed, audioMissing $audioMissing';
}

class BackupException implements Exception {
  BackupException(this.message);
  final String message;
  @override
  String toString() => 'BackupException: $message';
}

/// Reads the legacy (format 1-3) zip. Plugged in by the T-9 importer.
typedef LegacyZipImporter = Future<ImportReport> Function(File zip);

/// Writes and reads `lucid-data.json`. Export streams the database in pages
/// straight to disk; nothing near the whole library is held in memory.
class BackupCore {
  BackupCore(this._db, {this.pageSize = 200});

  final AppDatabase _db;
  final int pageSize;

  // ---- export ------------------------------------------------------------

  /// Writes the backup to [target] (overwrites it). Returns the number of entries.
  Future<int> exportToFile(File target, {DateTime? now}) async {
    await target.parent.create(recursive: true);
    final sink = target.openWrite(encoding: utf8);
    var count = 0;
    try {
      final cats = await _db.select(_db.categories).get();
      final catName = {for (final c in cats) c.id: c.name};
      final cmds = await _db.select(_db.commands).get();

      sink.write('{"format":${jsonEncode(backupFormatName)}');
      sink.write(',"version":$backupFormatVersion');
      sink.write(
          ',"createdAt":${(now ?? DateTime.now()).toUtc().millisecondsSinceEpoch}');
      sink.write(',"categories":${jsonEncode([
            for (final c in cats) {'name': c.name, 'colorHex': c.colorHex}
          ])}');
      sink.write(',"commands":${jsonEncode([
            for (final c in cmds)
              {
                'title': c.title,
                'inputs': c.inputs,
                'output': c.output,
                'isEnabled': c.isEnabled,
                'isCaseSensitive': c.isCaseSensitive,
              }
          ])}');

      sink.write(',"entries":[');
      var offset = 0;
      var first = true;
      while (true) {
        final q = _db.select(_db.entries)
          ..orderBy([
            (e) => OrderingTerm.asc(e.createdAt),
            (e) => OrderingTerm.asc(e.id),
          ])
          ..limit(pageSize, offset: offset);
        final page = await q.get();
        if (page.isEmpty) break;
        final b = StringBuffer();
        for (final e in page) {
          if (!first) b.write(',');
          first = false;
          b.write(jsonEncode(entryToJson(e, catName[e.categoryId])));
          count++;
        }
        sink.write(b.toString());
        offset += page.length;
        if (page.length < pageSize) break;
      }
      sink.write(']}');
      await sink.flush();
    } finally {
      await sink.close();
    }
    return count;
  }

  static Map<String, Object?> entryToJson(Entry e, String? category) => {
        'title': e.title,
        'text': e.body,
        'audioFileName': e.audioFileName,
        'durationMs': e.durationMs,
        'createdAt': e.createdAt.toUtc().millisecondsSinceEpoch,
        'category': category,
        'peaks': e.peaks == null ? null : base64Encode(e.peaks!),
        'transcriptState': e.transcriptState.name,
        'transcriptError': e.transcriptError,
        'isFavorite': e.isFavorite,
        'isEdited': e.isEdited,
        'audioMissing': e.audioMissing,
      };

  // ---- import ------------------------------------------------------------

  /// Restores [file] (`lucid-data.json`) into the database. Existing data is
  /// never touched: duplicates (same time + title) are skipped.
  ///
  /// [availableAudio] is the set of file names present in Music/Lucid (from
  /// `AudioStorage.list()`); when given, entries whose file is not in it get
  /// `audioMissing = true` (the file name is kept so it can be linked later).
  /// When null the stored flag is kept as it was in the backup.
  Future<ImportReport> importFromFile(
    File file, {
    Set<String>? availableAudio,
    LegacyZipImporter? legacyZip,
  }) async {
    if (await _isZip(file)) {
      if (legacyZip == null) {
        throw BackupException('legacy_zip_not_supported');
      }
      return legacyZip(file);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on FormatException {
      throw BackupException('not_json');
    }
    if (decoded is! Map ||
        decoded['format'] != backupFormatName ||
        decoded['entries'] is! List) {
      throw BackupException('not_a_lucid_backup');
    }
    final Map root = decoded;
    final version = (root['version'] as num?)?.toInt() ?? 0;
    if (version > backupFormatVersion) {
      throw BackupException('newer_version_$version');
    }

    var imported = 0, skipped = 0, failed = 0, missing = 0;
    var newCats = 0, newCmds = 0;

    await _db.transaction(() async {
      // Categories by name.
      final catId = <String, int>{};
      for (final c in await _db.select(_db.categories).get()) {
        catId[c.name] = c.id;
      }
      for (final raw in (root['categories'] as List? ?? const [])) {
        if (raw is! Map || raw['name'] is! String) continue;
        final name = raw['name'] as String;
        if (catId.containsKey(name)) continue;
        catId[name] = await _db.into(_db.categories).insert(
            CategoriesCompanion.insert(
                name: name,
                colorHex: Value(raw['colorHex'] as String? ?? '#8E2DE2')));
        newCats++;
      }

      // Commands: skip when the same title + output exists.
      final haveCmd = {
        for (final c in await _db.select(_db.commands).get())
          '${c.title}\u0000${c.output}'
      };
      for (final raw in (root['commands'] as List? ?? const [])) {
        if (raw is! Map || raw['title'] is! String) continue;
        final key = '${raw['title']}\u0000${raw['output'] ?? ''}';
        if (!haveCmd.add(key)) continue;
        await _db.into(_db.commands).insert(CommandsCompanion.insert(
              title: raw['title'] as String,
              inputs: Value(raw['inputs'] as String? ?? '[]'),
              output: Value(raw['output'] as String? ?? ''),
              isEnabled: Value(raw['isEnabled'] as bool? ?? true),
              isCaseSensitive: Value(raw['isCaseSensitive'] as bool? ?? false),
            ));
        newCmds++;
      }

      // Entries; known keys for duplicate detection.
      final existing = <String>{};
      final rows = await (_db.selectOnly(_db.entries)
            ..addColumns([_db.entries.createdAt, _db.entries.title]))
          .get();
      for (final r in rows) {
        existing.add(_key(r.read(_db.entries.createdAt)!, r.read(_db.entries.title)!));
      }

      for (final raw in (root['entries'] as List)) {
        try {
          if (raw is! Map) throw const FormatException('entry');
          final createdAt = DateTime.fromMillisecondsSinceEpoch(
              (raw['createdAt'] as num).toInt(),
              isUtc: true);
          final title = raw['title'] as String? ?? '';
          if (!existing.add(_key(createdAt, title))) {
            skipped++;
            continue;
          }
          final audio = raw['audioFileName'] as String?;
          var audioMissing = raw['audioMissing'] as bool? ?? false;
          if (audio != null && availableAudio != null) {
            audioMissing = !availableAudio.contains(audio);
          }
          if (audio != null && audioMissing) missing++;
          final peaks = raw['peaks'] as String?;
          await _db.into(_db.entries).insert(EntriesCompanion.insert(
                title: Value(title),
                body: Value(raw['text'] as String? ?? ''),
                audioFileName: Value(audio),
                durationMs: Value((raw['durationMs'] as num?)?.toInt() ?? 0),
                createdAt: createdAt,
                categoryId: Value(catId[raw['category']]),
                peaks: Value(peaks == null ? null : Uint8List.fromList(base64Decode(peaks))),
                transcriptState: Value(_state(raw['transcriptState'])),
                transcriptError: Value(raw['transcriptError'] as String?),
                isFavorite: Value(raw['isFavorite'] as bool? ?? false),
                isEdited: Value(raw['isEdited'] as bool? ?? false),
                audioMissing: Value(audioMissing),
              ));
          imported++;
        } catch (_) {
          failed++;
        }
      }
    });

    return ImportReport(
      imported: imported,
      skipped: skipped,
      failed: failed,
      audioMissing: missing,
      categories: newCats,
      commands: newCmds,
    );
  }

  static String _key(DateTime t, String title) =>
      '${t.toUtc().millisecondsSinceEpoch}\u0000$title';

  static TranscriptState _state(Object? name) {
    for (final s in TranscriptState.values) {
      if (s.name == name) return s;
    }
    return TranscriptState.none;
  }

  static Future<bool> _isZip(File f) async {
    final raf = await f.open();
    try {
      final head = await raf.read(2);
      return head.length == 2 && head[0] == 0x50 && head[1] == 0x4B; // "PK"
    } finally {
      await raf.close();
    }
  }
}
