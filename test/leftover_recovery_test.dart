import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/recorder/leftover_recovery.dart';
import 'package:lucid/features/recorder/recorder_service.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:record/record.dart';

class _NoPluginRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Recorder extends RecorderService {
  _Recorder(this.files) : super(recorder: _NoPluginRecorder());
  final List<File> files;
  @override
  Future<List<File>> findLeftovers() async => files.where((f) => f.existsSync()).toList();
}

class _Storage implements AudioStorage {
  _Storage({this.ok = true});
  final bool ok;
  final List<String> published = [];
  @override
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName) async {
    if (!ok) return const StorageResult.fail('boom');
    published.add(displayName);
    return StorageResult.ok(StoredAudio(fileName: displayName));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Entries extends EntryRepository {
  _Entries(super.db);
  final List<EntriesCompanion> saved = [];
  @override
  Future<int> save(EntriesCompanion entry) async {
    saved.add(entry);
    return 9;
  }
}

void main() {
  late Directory dir;
  late File leftover;
  late AppDatabase db;
  late _Entries entries;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('lo');
    leftover = File('${dir.path}/lucid_rec_1.m4a')..writeAsBytesSync(List.filled(32000, 1));
    db = AppDatabase(NativeDatabase.memory());
    entries = _Entries(db);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  test('recoverLeftover: entry saved, temp file removed only afterwards', () async {
    final storage = _Storage();
    final id = await recoverLeftover(
        file: leftover, title: 'Sen', storage: storage, entries: entries);
    expect(id, 9);
    expect(storage.published.single, endsWith('_sen.m4a'));
    expect(entries.saved.single.durationMs.value, 2000);
    expect(leftover.existsSync(), isFalse);
  });

  test('recoverLeftover: a failed publish keeps the file and creates no entry', () async {
    final id = await recoverLeftover(
        file: leftover, title: '', storage: _Storage(ok: false), entries: entries);
    expect(id, isNull);
    expect(leftover.existsSync(), isTrue);
    expect(entries.saved, isEmpty);
  });

  Future<void> open(WidgetTester tester, _Recorder rec, _Storage storage) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        recorderServiceProvider.overrideWithValue(rec),
        audioStorageProvider.overrideWithValue(storage),
        entryRepositoryV2Provider.overrideWithValue(entries),
        transcriptionServiceProvider.overrideWith((ref) => throw StateError('unused')),
      ],
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => offerLeftoverRecovery(context, ref),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
  }

  testWidgets('discard asks first, then deletes only that file', (tester) async {
    await open(tester, _Recorder([leftover]), _Storage());
    expect(find.text('Znaleziono niezapisane nagranie'), findsOneWidget);
    await tester.tap(find.text('ODRZUĆ'));
    await tester.pumpAndSettle();
    expect(find.text('Odrzucić nagranie?'), findsOneWidget);
    expect(leftover.existsSync(), isTrue);
    await tester.tap(find.text('ANULUJ'));
    await tester.pumpAndSettle();
    expect(leftover.existsSync(), isTrue); // cancelled: nothing deleted
  });

  testWidgets('later keeps the file', (tester) async {
    await open(tester, _Recorder([leftover]), _Storage());
    await tester.tap(find.text('PÓŹNIEJ'));
    await tester.pumpAndSettle();
    expect(leftover.existsSync(), isTrue);
  });
}
