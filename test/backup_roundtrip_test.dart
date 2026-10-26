import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/legacy_importer.dart';
import 'package:lucid/features/settings/backup_core.dart';
import 'package:path/path.dart' as p;

import 'legacy_importer_test.dart' show FakeAudio, fakeWav, legacyJson, oldEntry, writeZip;

/// Everything a user can see about an entry, with the category by NAME and colour
/// (ids differ between databases), so two databases can be compared.
Future<List<Map<String, Object?>>> snapshot(AppDatabase db) async {
  final cats = {for (final c in await db.select(db.categories).get()) c.id: c};
  final rows = await (db.select(db.entries)
        ..orderBy([(e) => OrderingTerm.asc(e.createdAt), (e) => OrderingTerm.asc(e.id)]))
      .get();
  return [
    for (final e in rows)
      {
        'title': e.title,
        'body': e.body,
        'audio': e.audioFileName,
        'durationMs': e.durationMs,
        'createdAt': e.createdAt.toUtc().millisecondsSinceEpoch,
        'category': cats[e.categoryId]?.name,
        'color': cats[e.categoryId]?.colorHex,
        'peaks': e.peaks?.toList(),
        'state': e.transcriptState.name,
        'error': e.transcriptError,
        'fav': e.isFavorite,
        'edited': e.isEdited,
        'missing': e.audioMissing,
      }
  ];
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('lucid_roundtrip'));
  tearDown(() => tmp.delete(recursive: true));

  group('lucid-data.json round trip', () {
    test('every field, category colour and command survives; importing again adds nothing',
        () async {
      final a = AppDatabase(NativeDatabase.memory());
      final catKoszmar = await a.into(a.categories).insert(
          CategoriesCompanion.insert(name: 'Koszmar', colorHex: const Value('#FF0000')));
      final catLucid = await a.into(a.categories).insert(
          CategoriesCompanion.insert(name: 'Świadomy', colorHex: const Value('#00FF88')));
      await a.into(a.commands).insert(CommandsCompanion.insert(
            title: 'Przecinek',
            inputs: const Value('["przecinek","comma"]'),
            output: const Value(','),
            isEnabled: const Value(false),
            isCaseSensitive: const Value(true),
          ));
      final t0 = DateTime.utc(2026, 3, 1, 4, 30, 15);
      Future<void> add(int i, {int? cat, String? audio, bool fav = false, bool edited = false,
          TranscriptState st = TranscriptState.none, String? err, bool missing = false,
          Uint8List? peaks, String title = ''}) =>
          a.into(a.entries).insert(EntriesCompanion.insert(
                title: Value(title.isEmpty ? 'Sen $i' : title),
                body: Value('Zażółć gęślą jaźń $i\nnowa linia "cudzysłów"'),
                audioFileName: Value(audio),
                durationMs: Value(1000 * i),
                createdAt: t0.add(Duration(hours: i)),
                categoryId: Value(cat),
                peaks: Value(peaks),
                transcriptState: Value(st),
                transcriptError: Value(err),
                isFavorite: Value(fav),
                isEdited: Value(edited),
                audioMissing: Value(missing),
              ));
      await add(0, cat: 1, audio: 'a0.m4a', fav: true, st: TranscriptState.fast,
          peaks: Uint8List.fromList(List.generate(100, (i) => i * 2)));
      await add(1, cat: catKoszmar, audio: 'a1.m4a', edited: true, st: TranscriptState.quality);
      await add(2, cat: catLucid, st: TranscriptState.failed, err: 'boom');
      await add(3, cat: null, audio: 'gone.m4a', missing: true); // no category, file missing
      await add(4, cat: catKoszmar, fav: true, edited: true, st: TranscriptState.values.last);

      final file = File(p.join(tmp.path, backupFileName));
      expect(await BackupCore(a, pageSize: 2).exportToFile(file), 5);

      final b = AppDatabase(NativeDatabase.memory());
      final r1 = await BackupCore(b).importFromFile(file);
      expect(r1.imported, 5);
      expect(r1.failed, 0);
      expect(await snapshot(b), await snapshot(a));

      final catsB = {for (final c in await b.select(b.categories).get()) c.name: c.colorHex};
      expect(catsB['Koszmar'], '#FF0000');
      expect(catsB['Świadomy'], '#00FF88');
      final cmdB = await b.select(b.commands).get();
      final cmd = cmdB.firstWhere((c) => c.title == 'Przecinek');
      expect(cmd.inputs, '["przecinek","comma"]');
      expect(cmd.output, ',');
      expect(cmd.isEnabled, false);
      expect(cmd.isCaseSensitive, true);

      // Second and third import: nothing new, nothing changed.
      final before = await snapshot(b);
      final catCount = (await b.select(b.categories).get()).length;
      final cmdCount = cmdB.length;
      for (var i = 0; i < 2; i++) {
        final r = await BackupCore(b).importFromFile(file);
        expect(r.imported, 0);
        expect(r.skipped, 5);
        expect(r.categories, 0);
        expect(r.commands, 0);
      }
      expect(await snapshot(b), before);
      expect((await b.select(b.categories).get()).length, catCount);
      expect((await b.select(b.commands).get()).length, cmdCount);

      // Export of the restored database equals the original export (apart from createdAt).
      final file2 = File(p.join(tmp.path, 'again.json'));
      await BackupCore(b).exportToFile(file2);
      expect(await snapshot(b), await snapshot(a));
      await a.close();
      await b.close();
    });

    test('import into a database that already has entries merges, never overwrites',
        () async {
      final a = AppDatabase(NativeDatabase.memory());
      await a.into(a.entries).insert(EntriesCompanion.insert(
          title: const Value('Wspólny'),
          body: const Value('z kopii'),
          createdAt: DateTime.utc(2026, 5, 1, 10)));
      await a.into(a.entries).insert(EntriesCompanion.insert(
          title: const Value('Tylko w kopii'), createdAt: DateTime.utc(2026, 5, 2, 10)));
      final file = File(p.join(tmp.path, backupFileName));
      await BackupCore(a).exportToFile(file);

      final b = AppDatabase(NativeDatabase.memory());
      await b.into(b.entries).insert(EntriesCompanion.insert(
          title: const Value('Wspólny'),
          body: const Value('edytowane w aplikacji'),
          createdAt: DateTime.utc(2026, 5, 1, 10)));
      final r = await BackupCore(b).importFromFile(file);
      expect(r.imported, 1);
      expect(r.skipped, 1);
      final rows = await b.select(b.entries).get();
      expect(rows.length, 2);
      expect(rows.firstWhere((e) => e.title == 'Wspólny').body, 'edytowane w aplikacji');
      await a.close();
      await b.close();
    });

    test('a failed import changes nothing (transaction)', () async {
      final b = AppDatabase(NativeDatabase.memory());
      final bad = File(p.join(tmp.path, 'bad.json'))..writeAsStringSync('{"format":"lucid-backup"');
      await expectLater(BackupCore(b).importFromFile(bad), throwsA(isA<BackupException>()));
      expect(await b.select(b.entries).get(), isEmpty);
      await b.close();
    });
  });

  group('legacy zip round trip', () {
    test('zip import twice is idempotent, and the result survives export and import',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      final audio = FakeAudio();
      final importer = LegacyImporter(
        db: db,
        audio: audio,
        tempDir: () async => Directory(p.join(tmp.path, 'tmp')),
      );
      const w1 = 'lucid_1767463086731.wav';
      const w2 = 'lucid_1767502948954.wav';
      final zip = await writeZip(tmp, 'old.zip', {
        'data.json': legacyJsonBytes([
          oldEntry(title: 'Pierwszy', timestamp: '2026-01-03T18:58:18', audio: w1,
              category: 'Zapisy', color: '#2196F3'), // old name maps to Dziennik (T-44)
          oldEntry(title: 'Drugi', timestamp: '2026-01-04T06:03:07', audio: w2,
              category: 'Koszmar', color: '#AA0000', transcribed: false),
          oldEntry(title: 'Bez dźwięku', timestamp: '2026-01-05T08:00:00', audio: null),
        ]),
        'audio/$w1': fakeWav(4000, 1),
        // w2 is not in the zip: kept with audioMissing.
      });

      final r1 = await importer.importZip(zip);
      expect(r1.imported, 3);
      expect(r1.audioMissing, 1);
      final r2 = await importer.importZip(zip);
      expect(r2.imported, 0);
      expect(r2.skipped, 3);
      expect(audio.publishCalls, 1);
      expect(await db.select(db.entries).get(), hasLength(3));

      final file = File(p.join(tmp.path, backupFileName));
      await BackupCore(db).exportToFile(file);
      final fresh = AppDatabase(NativeDatabase.memory());
      // The audio of w1 is in Music/Lucid on this phone; w2 never was.
      final r3 = await BackupCore(fresh)
          .importFromFile(file, availableAudio: {w1});
      expect(r3.imported, 3);
      expect(await snapshot(fresh), await snapshot(db));
      final colors = {for (final c in await fresh.select(fresh.categories).get()) c.name: c.colorHex};
      expect(colors['Dziennik'], '#E8D9A8');
      expect(colors['Koszmar'], '#AA0000');
      await db.close();
      await fresh.close();
    });
  });
}

List<int> legacyJsonBytes(List<Map<String, Object?>> entries) =>
    utf8.encode(legacyJson(entries));
