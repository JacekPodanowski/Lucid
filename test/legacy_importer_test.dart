import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/legacy_format.dart';
import 'package:lucid/data/v2/legacy_importer.dart';
import 'package:lucid/features/settings/backup_core.dart';
import 'package:path/path.dart' as p;

/// Publishes into a map instead of Music/Lucid.
class FakeAudio implements AudioStorage {
  final published = <String, Uint8List>{};
  final inMusic = <String>{};
  int publishCalls = 0;

  @override
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName) async {
    publishCalls++;
    final bytes = await File(tempPath).readAsBytes();
    published[displayName] = bytes;
    inMusic.add(displayName);
    return StorageResult.ok(StoredAudio(fileName: displayName, size: bytes.length));
  }

  @override
  Future<StorageResult<List<StoredAudio>>> list() async =>
      StorageResult.ok([for (final n in inMusic) StoredAudio(fileName: n)]);

  @override
  noSuchMethod(Invocation i) => throw UnimplementedError();
}

/// 12-byte RIFF/WAVE header plus random body (random so deflate cannot shrink it much).
Uint8List fakeWav(int bodyLen, int seed) {
  final r = Random(seed);
  final b = Uint8List(12 + bodyLen);
  b.setRange(0, 4, 'RIFF'.codeUnits);
  b.setRange(8, 12, 'WAVE'.codeUnits);
  for (var i = 12; i < b.length; i++) {
    b[i] = r.nextInt(256);
  }
  return b;
}

/// Writes a zip with the given entries. [level] 0 stores, otherwise deflates.
Future<File> writeZip(Directory dir, String name, Map<String, List<int>> files,
    {int level = 6}) async {
  final archive = Archive();
  files.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  final bytes = ZipEncoder().encode(archive, level: level)!;
  final f = File(p.join(dir.path, name));
  await f.writeAsBytes(bytes);
  return f;
}

Map<String, Object?> oldEntry({
  required String title,
  required String timestamp,
  String content = 'Tekst snu',
  String? audio,
  String? category = 'Zapisy',
  String color = '#2196F3',
  bool transcribed = true,
  int seconds = 8,
}) =>
    {
      'title': title,
      'content': content,
      'timestamp': timestamp,
      'category': category,
      'color': color,
      'favorite': false,
      'durationSeconds': seconds,
      'audioPath': audio == null ? null : 'audio/$audio',
      'isTranscribed': transcribed,
      'isEdited': false,
    };

String legacyJson(List<Map<String, Object?>> entries,
        {List<Map<String, Object?>> categories = const []}) =>
    jsonEncode({'version': 3, 'entries': entries, 'categories': categories, 'commands': []});

Future<void> main() async {
  // Two real epochs from the rescue (the file name time is the truth).
  const a = 'lucid_1767463086731.wav'; // 2026-01-03 17:58:06 UTC
  const b = 'lucid_1767502948954.wav';
  const c = 'lucid_1775699012542.wav';

  group('legacy format', () {
    test('epoch in the audio file name', () {
      expect(epochFromAudioName(a), DateTime.utc(2026, 1, 3, 17, 58, 6, 731));
      expect(epochFromAudioName('sen.m4a'), isNull);
      expect(baseNameOf(r'audio\lucid_1.wav'), 'lucid_1.wav');
    });

    test('v1 is a bare list; local times without zone; junk counted as bad', () {
      final backup = parseLegacyBackup([
        oldEntry(title: 'Sen', timestamp: '2026-01-03T18:58:18.627316', audio: null, seconds: 35),
        'nie mapa',
      ]);
      expect(backup.version, 1);
      expect(backup.entries, hasLength(1));
      expect(backup.badEntries, 1);
      final e = backup.entries.single;
      expect(e.createdAt, DateTime.parse('2026-01-03T18:58:18.627316').toUtc());
      expect(e.durationMs, 35000);
      expect(e.timeFromAudioName, isFalse);
      expect(backup.categories, isEmpty);
    });

    test('v3 time comes from the epoch in the file name, not from the JSON', () {
      final backup = parseLegacyBackup({
        'version': 3,
        'entries': [
          // JSON says 6 h later than the file name (old zip).
          oldEntry(title: 'Lucid', timestamp: '2026-01-04T00:58:18.627316', audio: a),
        ],
        'categories': [
          {'name': 'Zapisy', 'color': '#2196F3'},
        ],
        'commands': <Object?>[],
      });
      final e = backup.entries.single;
      expect(e.audioName, a);
      expect(e.createdAt, DateTime.utc(2026, 1, 3, 17, 58, 6, 731));
      expect(e.timeFromAudioName, isTrue);
      expect(backup.categories.single.name, 'Zapisy');
    });

    test('new lucid-backup format is not a legacy backup', () {
      expect(
        () => parseLegacyBackup({'format': 'lucid-backup', 'version': 4, 'entries': []}),
        throwsFormatException,
      );
    });

    test('dedupe key: audio name first, else time in seconds + title', () {
      final withAudio = parseLegacyBackup({'version': 3, 'entries': [
        oldEntry(title: 'x', timestamp: '2026-01-03T18:58:18', audio: a),
      ]}).entries.single;
      expect(withAudio.dedupeKey, 'a\u0000$a');
      final noAudio = parseLegacyBackup([
        oldEntry(title: 'x', timestamp: '2026-01-03T18:58:18.999', audio: null),
      ]).entries.single;
      expect(noAudio.dedupeKey, startsWith('t\u0000'));
    });
  });

  group('LegacyImporter', () {
    late AppDatabase db;
    late FakeAudio audio;
    late Directory tmp;
    late LegacyImporter importer;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      audio = FakeAudio();
      tmp = await Directory.systemTemp.createTemp('lucid_legacy_test');
      importer = LegacyImporter(
        db: db,
        audio: audio,
        tempDir: () async => Directory(p.join(tmp.path, 'tmp')),
      );
    });

    tearDown(() async {
      await db.close();
      await tmp.delete(recursive: true);
    });

    test('zip: streams deflated and stored audio, keeps broken ones with audioMissing', () async {
      final big = fakeWav(300 * 1024, 1); // several 64 KB chunks
      final small = fakeWav(2048, 2);
      final zip = await writeZip(tmp, 'old.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'Duży', timestamp: '2026-01-03T18:58:18', audio: a, transcribed: true),
          oldEntry(title: 'Mały', timestamp: '2026-01-04T06:03:07', audio: b, transcribed: false),
          oldEntry(title: 'Brak pliku', timestamp: '2026-04-09T03:44:00', audio: c),
          oldEntry(title: 'Zepsuty', timestamp: '2026-04-09T03:50:00', audio: 'lucid_1775700000000.wav'),
        ], categories: [
          {'name': 'Zapisy', 'color': '#2196F3'},
        ])),
        'audio/$a': big,
        'audio/$b': small,
        'audio/lucid_1775700000000.wav': utf8.encode('to nie jest WAV ' * 200),
      }, level: 6);
      // A stored (not deflated) entry is copied as well.
      const d = 'lucid_1767600000000.wav';
      final storedWav = fakeWav(70000, 8);
      final stored = await writeZip(tmp, 'stored.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'Stored', timestamp: '2026-01-04T10:00:00', audio: d),
        ])),
        'audio/$d': storedWav,
      }, level: 0);

      final report = await importer.importZip(zip);

      expect(report.imported, 4);
      expect(report.skipped, 0);
      expect(report.failed, 0);
      expect(report.audioMissing, 2);
      expect(report.categories, 0); // Zapisy maps to the seeded Dziennik

      // The big file arrives byte for byte.
      expect(audio.published[a], big);
      expect(audio.published[b], small);
      expect(audio.published.containsKey(c), isFalse);

      final storedReport = await importer.importZip(stored);
      expect(storedReport.imported, 1);
      expect(audio.published[d], storedWav);

      final rows = await (db.select(db.entries)..orderBy([(e) => OrderingTerm.asc(e.id)])).get();
      expect(rows.map((r) => r.title), ['Duży', 'Mały', 'Brak pliku', 'Zepsuty', 'Stored']);
      expect(rows[0].audioFileName, a);
      expect(rows[0].audioMissing, isFalse);
      expect(rows[0].createdAt.millisecondsSinceEpoch ~/ 1000,
          DateTime.utc(2026, 1, 3, 17, 58, 6, 731).millisecondsSinceEpoch ~/ 1000);
      expect(rows[0].durationMs, 8000);
      expect(rows[0].transcriptState, TranscriptState.quality);
      expect(rows[1].transcriptState, TranscriptState.none);
      // A missing file keeps its name so it can be linked later.
      expect(rows[2].audioFileName, c);
      expect(rows[2].audioMissing, isTrue);
      expect(rows[3].audioMissing, isTrue);
      final cat = await (db.select(db.categories)..where((x) => x.name.equals('Dziennik'))).getSingle();
      expect(cat.colorHex, '#E8D9A8');
      expect(rows[0].categoryId, cat.id);
    });

    test('second zip with the same recordings skips them by audio name', () async {
      final wav = fakeWav(4000, 3);
      final first = await writeZip(tmp, 'new.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'X', timestamp: '2026-01-03T18:58:18', audio: a),
          oldEntry(title: 'Bez dźwięku', timestamp: '2026-01-03T20:00:00', audio: null),
        ])),
        'audio/$a': wav,
      });
      final r1 = await importer.importZip(first);
      expect(r1.imported, 2);

      // Old zip: same recording, time 6 h later in JSON; also a new recording.
      final second = await writeZip(tmp, 'old.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'X', timestamp: '2026-01-04T00:58:18', audio: a),
          oldEntry(title: 'Bez dźwięku', timestamp: '2026-01-03T20:00:00', audio: null),
          oldEntry(title: 'Nowy', timestamp: '2026-01-05T10:00:00', audio: b),
        ])),
        'audio/$a': wav,
        'audio/$b': fakeWav(4000, 4),
      });
      final r2 = await importer.importZip(second);
      expect(r2.imported, 1);
      expect(r2.skipped, 2);
      expect(audio.publishCalls, 2); // a once, b once: the duplicate was not copied again

      final count = await db.select(db.entries).get();
      expect(count, hasLength(3));
    });

    test('audio already in Music/Lucid is linked, not copied again', () async {
      audio.inMusic.add(a);
      final zip = await writeZip(tmp, 'x.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'X', timestamp: '2026-01-03T18:58:18', audio: a),
        ])),
        'audio/$a': fakeWav(2000, 5),
      });
      final r = await importer.importZip(zip);
      expect(r.imported, 1);
      expect(audio.publishCalls, 0);
      final row = await db.select(db.entries).getSingle();
      expect(row.audioFileName, a);
      expect(row.audioMissing, isFalse);
    });

    test('file reported invalid by the rescue is not copied and is flagged', () async {
      final bad = LegacyImporter(
        db: db,
        audio: audio,
        tempDir: () async => Directory(p.join(tmp.path, 'tmp')),
        invalidAudio: {a},
      );
      final zip = await writeZip(tmp, 'x.zip', {
        'data.json': utf8.encode(legacyJson([
          oldEntry(title: 'X', timestamp: '2026-01-03T18:58:18', audio: a),
        ])),
        'audio/$a': fakeWav(2000, 6),
      });
      final r = await bad.importZip(zip);
      expect(r.imported, 1);
      expect(r.audioMissing, 1);
      expect(audio.publishCalls, 0);
    });

    test('bad entries count as failed; zip without data.json is refused', () async {
      final zip = await writeZip(tmp, 'x.zip', {
        'data.json': utf8.encode(jsonEncode({'version': 3, 'entries': ['zle', oldEntry(title: 'Ok', timestamp: '2026-02-01T08:00:00')]})),
      });
      final r = await importer.importZip(zip);
      expect(r.imported, 1);
      expect(r.failed, 1);

      final noJson = await writeZip(tmp, 'nojson.zip', {'other.txt': utf8.encode('x')});
      await expectLater(importer.importZip(noJson), throwsA(isA<BackupException>()));
    });

    test('extracted folder import works like the zip', () async {
      final dir = await Directory(p.join(tmp.path, 'folder')).create();
      await File(p.join(dir.path, 'data.json')).writeAsString(legacyJson([
        oldEntry(title: 'Folder', timestamp: '2026-01-03T18:58:18', audio: a),
      ]));
      await File(p.join(dir.path, a)).writeAsBytes(fakeWav(3000, 7));
      final r = await importer.importFolder(dir);
      expect(r.imported, 1);
      expect(r.audioMissing, 0);
      expect(audio.published.containsKey(a), isTrue);
    });
  });
}
