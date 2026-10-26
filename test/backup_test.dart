import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/auto_backup.dart';
import 'package:lucid/features/settings/backup_core.dart';
import 'package:lucid/features/settings/backup_service.dart';
import 'package:lucid/features/settings/lucid_backup_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeFolder implements BackupFolder {
  final copied = <String, String>{}; // display name -> content
  File? toPick;
  @override
  Future<String?> pickFolder() async => 'content://tree/x';
  @override
  Future<bool> copyToFolder(String treeUri, String sourcePath, String displayName,
      {String mimeType = 'application/json'}) async {
    copied[displayName] = await File(sourcePath).readAsString();
    return true;
  }

  @override
  Future<File?> pickFile() async => toPick;
}

class FakeAudio implements AudioStorage {
  FakeAudio(this.names);
  final List<String> names;
  @override
  Future<StorageResult<List<StoredAudio>>> list() async =>
      StorageResult.ok([for (final n in names) StoredAudio(fileName: n)]);
  @override
  noSuchMethod(Invocation i) => throw UnimplementedError();
}

Future<AppDatabase> newDb() async => AppDatabase(NativeDatabase.memory());

class FakeLucid extends LucidBackupStore {
  final files = <String, String>{};
  @override
  Future<bool> save(String sourcePath, String displayName) async {
    files[displayName] = await File(sourcePath).readAsString();
    return true;
  }

  @override
  Future<List<BackupFileInfo>> list() async => [
        for (final n in files.keys)
          BackupFileInfo(uri: n, name: n, size: files[n]!.length, modified: DateTime(2026, 10, 16)),
      ];

  @override
  Future<File?> fetch(BackupFileInfo info) async {
    final f = File('${Directory.systemTemp.path}/fl_${info.name}');
    await f.writeAsString(files[info.name]!);
    return f;
  }
}


void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true; // two in-memory DBs
  late Directory tmp;
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('lucid_backup_test');
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<void> seed(AppDatabase db, int n, {int catId = 1}) async {
    await db.batch((b) {
      b.insertAll(db.entries, [
        for (var i = 0; i < n; i++)
          EntriesCompanion.insert(
            title: Value('Sen $i'),
            body: Value('Tekst snu numer $i ' * 20),
            audioFileName: Value(i.isEven ? 'a_$i.m4a' : null),
            durationMs: Value(i * 10),
            createdAt: DateTime(2026, 1, 1).add(Duration(minutes: i)),
            categoryId: Value(catId),
            peaks: Value(Uint8List.fromList(List.generate(100, (k) => (k + i) % 256))),
            transcriptState: Value(TranscriptState.values[i % 5]),
            isFavorite: Value(i % 7 == 0),
            isEdited: Value(i % 3 == 0),
          ),
      ]);
    });
  }

  test('export then import into an empty database reproduces everything', () async {
    final a = await newDb();
    await seed(a, 50);
    await a.into(a.categories).insert(
        CategoriesCompanion.insert(name: 'Koszmar', colorHex: const Value('#FF0000')));
    final file = File('${tmp.path}/$backupFileName');
    expect(await BackupCore(a, pageSize: 7).exportToFile(file), 50);

    final b = await newDb();
    final report = await BackupCore(b).importFromFile(file);
    expect(report.imported, 50);
    expect(report.failed, 0);
    expect(report.categories, 1);

    final ea = await (a.select(a.entries)..orderBy([(e) => OrderingTerm.asc(e.createdAt)])).get();
    final eb = await (b.select(b.entries)..orderBy([(e) => OrderingTerm.asc(e.createdAt)])).get();
    expect(eb.length, ea.length);
    for (var i = 0; i < ea.length; i++) {
      expect(eb[i].title, ea[i].title);
      expect(eb[i].body, ea[i].body);
      expect(eb[i].audioFileName, ea[i].audioFileName);
      expect(eb[i].durationMs, ea[i].durationMs);
      expect(eb[i].createdAt.toUtc(), ea[i].createdAt.toUtc());
      expect(eb[i].peaks, ea[i].peaks);
      expect(eb[i].transcriptState, ea[i].transcriptState);
      expect(eb[i].isFavorite, ea[i].isFavorite);
      expect(eb[i].isEdited, ea[i].isEdited);
    }
    // Category link survived by name.
    final cats = {for (final c in await b.select(b.categories).get()) c.id: c.name};
    expect(cats[eb.first.categoryId], 'Sen');
    expect(cats.values, containsAll(['Sen', 'Koszmar']));
    // Search index is filled by the triggers.
    final hits = await b.customSelect(
        "SELECT rowid FROM entries_fts WHERE entries_fts MATCH 'snu'").get();
    expect(hits.length, 50);
    await a.close();
    await b.close();
  });

  test('importing twice skips duplicates, keeps seeded category/command', () async {
    final a = await newDb();
    await seed(a, 10);
    final file = File('${tmp.path}/$backupFileName');
    await BackupCore(a).exportToFile(file);
    final b = await newDb();
    await BackupCore(b).importFromFile(file);
    final second = await BackupCore(b).importFromFile(file);
    expect(second.imported, 0);
    expect(second.skipped, 10);
    expect(await b.select(b.categories).get(), hasLength(kCategorySet.length));
    expect(await b.select(b.commands).get(), hasLength(1));
    await a.close();
    await b.close();
  });

  test('audio missing is flagged against the files in Music/Lucid', () async {
    final a = await newDb();
    await seed(a, 4); // entries 0 and 2 have audio a_0, a_2
    final file = File('${tmp.path}/$backupFileName');
    await BackupCore(a).exportToFile(file);
    final b = await newDb();
    final r = await BackupCore(b).importFromFile(file, availableAudio: {'a_0.m4a'});
    expect(r.audioMissing, 1);
    final rows = await b.select(b.entries).get();
    final byName = {for (final e in rows) e.audioFileName: e.audioMissing};
    expect(byName['a_0.m4a'], false);
    expect(byName['a_2.m4a'], true);
    expect(byName[null], false);
    await a.close();
    await b.close();
  });

  test('bad input is rejected, one bad entry does not stop the rest', () async {
    final b = await newDb();
    final core = BackupCore(b);
    final junk = File('${tmp.path}/junk.json')..writeAsStringSync('not json');
    expect(() => core.importFromFile(junk), throwsA(isA<BackupException>()));
    final other = File('${tmp.path}/o.json')..writeAsStringSync('{"a":1}');
    expect(() => core.importFromFile(other), throwsA(isA<BackupException>()));
    final zip = File('${tmp.path}/legacy.zip')..writeAsBytesSync([0x50, 0x4B, 3, 4]);
    expect(() => core.importFromFile(zip), throwsA(isA<BackupException>()));
    final viaLegacy = await core.importFromFile(zip,
        legacyZip: (f) async => const ImportReport(imported: 3));
    expect(viaLegacy.imported, 3);

    final mixed = File('${tmp.path}/m.json')
      ..writeAsStringSync(jsonEncode({
        'format': backupFormatName,
        'version': 4,
        'entries': [
          {'title': 'ok', 'createdAt': 1000},
          {'title': 'broken'}, // no createdAt
          'garbage',
        ],
      }));
    final r = await core.importFromFile(mixed);
    expect(r.imported, 1);
    expect(r.failed, 2);
    await b.close();
  });

  test('1000 fake entries: export and import stay far below 100 MB extra RSS', () async {
    final a = await newDb();
    await seed(a, 1000);
    final file = File('${tmp.path}/$backupFileName');
    final before = ProcessInfo.currentRss;
    var peak = before;
    final core = BackupCore(a);
    await core.exportToFile(file);
    peak = ProcessInfo.currentRss > peak ? ProcessInfo.currentRss : peak;
    final b = await newDb();
    final r = await BackupCore(b).importFromFile(file);
    peak = ProcessInfo.currentRss > peak ? ProcessInfo.currentRss : peak;
    expect(r.imported, 1000);
    expect(peak - before, lessThan(100 * 1024 * 1024));
    // ignore: avoid_print
    print('backup size ${file.lengthSync()} bytes, RSS growth ${(peak - before) >> 20} MB');
    await a.close();
    await b.close();
  });

  test('service: export to folder, import from picked, import', () async {
    final a = await newDb();
    await seed(a, 5);
    final folder = FakeFolder();
    final svc = BackupService(
      core: BackupCore(a),
      folder: folder,
      audio: FakeAudio(['a_0.m4a']),
      tempDir: () async => tmp,
      docsDir: () async => tmp,
    );
    final now = DateTime(2026, 10, 16, 14, 32);
    expect(await svc.exportToFolder(now: now), 5);
    expect(folder.copied.keys.single, 'lucid-data_2026-10-16_1432.json');
    expect(File('${tmp.path}/lucid-data_2026-10-16_1432.json').existsSync(), false);

    final b = await newDb();
    final svcB = BackupService(
        core: BackupCore(b), folder: folder, audio: FakeAudio(['a_0.m4a']),
        tempDir: () async => tmp, docsDir: () async => tmp);
    folder.toPick = File('${tmp.path}/picked.json')
      ..writeAsStringSync(folder.copied.values.single);
    final r = (await svcB.importFromPicked())!;
    expect(r.imported, 5);
    expect(r.audioMissing, 2); // a_2, a_4 not in Music/Lucid
    expect(folder.toPick!.existsSync(), false);

    await a.close();
    await b.close();
  });

  group('auto-backup', () {
    BackupService svcFor(AppDatabase db, FakeScheduler sch, {FakeFolder? folder}) =>
        BackupService(
          core: BackupCore(db),
          folder: folder ?? FakeFolder(),
          audio: FakeAudio([]),
          tempDir: () async => tmp,
          docsDir: () async => tmp,
          scheduler: sch,
        );
    Directory dirOf() => Directory('${tmp.path}/auto_backup');

    test('on by default: a change queues the job, nothing is written yet', () async {
      final db = await newDb();
      final sch = FakeScheduler();
      await svcFor(db, sch).scheduleAutoBackup();
      expect(sch.calls, 1);
      expect(dirOf().existsSync(), false);
      await db.close();
    });

    test('3 triggers queue the same unique job 3 times (REPLACE keeps 1 pending), no file yet',
        () async {
      final db = await newDb();
      final sch = FakeScheduler();
      final svc = svcFor(db, sch);
      await svc.setAutoEnabled(true);
      for (var i = 0; i < 3; i++) {
        await svc.scheduleAutoBackup();
      }
      expect(sch.calls, 3);
      expect(dirOf().existsSync(), false);
      expect(kAutoBackupUniqueName, 'lucid_auto_backup');
      expect(kAutoBackupDelay, const Duration(minutes: 5));
      await db.close();
    });

    test('when the job cannot be queued the backup is written directly', () async {
      final db = await newDb();
      await seed(db, 2);
      final svc = svcFor(db, FakeScheduler(ok: false));
      await svc.setAutoEnabled(true);
      await svc.scheduleAutoBackup(now: DateTime(2026, 10, 16, 10, 0));
      expect(dirOf().listSync().length, 1);
      await db.close();
    });

    test('job body opens its own db and writes exactly one file, no leftovers', () async {
      final db = await newDb();
      await seed(db, 3);
      await svcFor(db, FakeScheduler()).setAutoEnabled(true);
      expect(await runAutoBackupJob(db: db, backupDir: dirOf()), true);
      final files = dirOf().listSync();
      expect(files.length, 1);
      expect(files.single.path.endsWith('.json'), true);
    });

    test('job does nothing when auto-backup was turned off explicitly', () async {
      final db = await newDb();
      SharedPreferences.setMockInitialValues({'backup_auto_enabled': false});
      expect(await runAutoBackupJob(db: db, backupDir: dirOf()), true);
      expect(dirOf().existsSync(), false);
    });

    test('rotation keeps the newest 10 and copies to the chosen folder', () async {
      final db = await newDb();
      await seed(db, 2);
      SharedPreferences.setMockInitialValues({'backup_folder_uri': 'content://tree/x'});
      final folder = FakeFolder();
      final svc = svcFor(db, FakeScheduler(), folder: folder);
      final t0 = DateTime(2026, 10, 16, 8, 0);
      for (var i = 0; i < 13; i++) {
        expect(await svc.runAutoBackupNow(now: t0.add(Duration(minutes: i))), true);
      }
      final names = dirOf().listSync().map((f) => f.uri.pathSegments.last).toList()..sort();
      expect(names.length, 10);
      expect(names.first, 'lucid-data_2026-10-16_0803.json'); // oldest 3 gone
      expect(folder.copied.length, 13);
      await db.close();
    });

    test('atomic write: a failure leaves the old file and no temp file', () async {
      final db = await newDb();
      await seed(db, 2);
      final svc = svcFor(db, FakeScheduler());
      expect(await svc.runAutoBackupNow(now: DateTime(2026, 10, 16, 9, 0)), true);
      final old = File('${dirOf().path}/lucid-data_2026-10-16_0900.json');
      final before = old.readAsStringSync();
      await db.close(); // exporting from a closed db fails
      expect(await svc.runAutoBackupNow(now: DateTime(2026, 10, 16, 9, 0)), false);
      expect(old.readAsStringSync(), before);
      expect(dirOf().listSync().map((f) => f.path).where((x) => x.endsWith('.tmp')), isEmpty);
    });

    test('count guard: fewer entries keeps the older file unless deleted on purpose',
        () async {
      final db = await newDb();
      await seed(db, 3);
      final svc = svcFor(db, FakeScheduler());
      expect(await svc.runAutoBackupNow(now: DateTime(2026, 10, 16, 9, 0)), true);
      await db.delete(db.entries).go();
      await seed(db, 1);
      expect(await svc.runAutoBackupNow(now: DateTime(2026, 10, 16, 9, 5)), false);
      expect(dirOf().listSync().length, 1);
      await svc.markDeletionOnPurpose();
      expect(await svc.runAutoBackupNow(now: DateTime(2026, 10, 16, 9, 10)), true);
      expect(dirOf().listSync().length, 2);
      await db.close();
    });
  });

  test('lucid folder: export without picker, list with counts, import', () async {
    final a = await newDb();
    await seed(a, 4);
    final store = FakeLucid();
    final svc = BackupService(
      core: BackupCore(a),
      folder: FakeFolder(),
      audio: FakeAudio(['a_0.m4a']),
      lucid: store,
      tempDir: () async => Directory.systemTemp,
      docsDir: () async => Directory.systemTemp,
    );
    expect(await svc.exportToLucid(now: DateTime(2026, 10, 16, 14, 32)), 4);
    final list = await svc.listBackups();
    expect(list.single.entries, 4);
    final b = await newDb();
    final svcB = BackupService(
      core: BackupCore(b),
      folder: FakeFolder(),
      audio: FakeAudio(['a_0.m4a']),
      lucid: store,
    );
    expect((await svcB.importBackup(list.single.info))!.imported, 4);
  });
}

class FakeScheduler implements AutoBackupScheduler {
  FakeScheduler({this.ok = true});
  final bool ok;
  int calls = 0;
  @override
  Future<bool> schedule() async {
    calls++;
    return ok;
  }
}
