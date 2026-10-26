import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/recorder/recorder_screen.dart';
import 'package:lucid/features/recorder/recorder_service.dart';
import 'package:record/record.dart';

/// Stands in for the `record` plugin; creating a real AudioRecorder needs
/// the platform channel, which tests do not have.
class _NoPluginRecorder implements AudioRecorder {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Recorder that never touches the microphone.
class _FakeRecorder extends RecorderService {
  _FakeRecorder({this.startOk = true, this.result})
      : super(recorder: _NoPluginRecorder());

  final bool startOk;
  RecordingResult? result;
  final StreamController<int> levelCtrl = StreamController<int>.broadcast();
  int cancelled = 0;

  @override
  Stream<int> get levels => levelCtrl.stream;

  @override
  Future<bool> start() async => startOk;

  @override
  Future<RecordingResult> stop() async => result!;

  @override
  Future<void> cancel() async => cancelled++;
}

/// Storage that records what was published; other calls are not used here.
class _FakeStorage implements AudioStorage {
  final List<String> published = [];

  @override
  Future<StorageResult<StoredAudio>> publish(
      String tempPath, String displayName) async {
    published.add(displayName);
    return StorageResult.ok(StoredAudio(fileName: displayName));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Entry repository that keeps the companions instead of writing to a database.
class _FakeEntries extends EntryRepository {
  _FakeEntries(super.db);

  final List<EntriesCompanion> saved = [];

  @override
  Future<int> save(EntriesCompanion entry) async {
    saved.add(entry);
    return 7;
  }
}

void main() {
  late _FakeRecorder recorder;
  late _FakeStorage storage;
  late AppDatabase db;
  late _FakeEntries entries;
  Object? popped;

  setUp(() {
    recorder = _FakeRecorder(
      result: RecordingResult.ok(
        path: '/cache/lucid_rec_1.m4a',
        duration: const Duration(seconds: 5),
        peaks: List<int>.filled(kPeakCount, 40),
      ),
    );
    storage = _FakeStorage();
    db = AppDatabase(NativeDatabase.memory());
    entries = _FakeEntries(db);
    popped = null;
  });

  tearDown(() async {
    await recorder.levelCtrl.close();
    await db.close();
  });

  /// Opens the recorder from a host page, the way the app pushes it.
  Future<void> openRecorder(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          recorderServiceProvider.overrideWithValue(recorder),
          audioStorageProvider.overrideWithValue(storage),
          entryRepositoryV2Provider.overrideWithValue(entries),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  popped = await Navigator.of(context).push<Object?>(
                    MaterialPageRoute(builder: (_) => const RecorderScreen()),
                  );
                },
                child: const Text('otwórz'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('otwórz'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('records, asks for a title, saves and goes back', (tester) async {
    await openRecorder(tester);
    expect(find.text('GOTOWY'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);
    expect(find.text('SŁUCHAM...'), findsOneWidget);
    recorder.levelCtrl.add(200);
    await tester.pump();

    await tester.tap(find.byIcon(Icons.stop_rounded));
    await settle(tester);
    expect(find.text('NADAJ TYTUŁ'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '  Lot nad miastem ');
    await tester.tap(find.text('ZAPISZ'));
    await settle(tester);

    expect(storage.published, hasLength(1));
    expect(storage.published.single, endsWith('lot-nad-miastem.m4a'));
    final saved = entries.saved.single;
    expect(saved.title.value, 'Lot nad miastem');
    expect(saved.audioFileName.value, storage.published.single);
    expect(saved.durationMs.value, 5000);
    expect(saved.transcriptState.value, TranscriptState.queuedQuality);
    expect(saved.peaks.value, isNotNull);
    expect(saved.peaks.value!.length, kPeakCount);
    expect(popped, 7);
    await tester.pumpAndSettle();
    expect(find.byType(RecorderScreen), findsNothing);
  });

  testWidgets('an empty title is saved as Bez Tytułu', (tester) async {
    await openRecorder(tester);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await settle(tester);
    await tester.tap(find.text('ZAPISZ'));
    await settle(tester);

    expect(entries.saved.single.title.value, 'Bez Tytułu');
  });

  testWidgets('leaving while recording asks, and discard drops it explicitly',
      (tester) async {
    await openRecorder(tester);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
    await settle(tester);
    expect(find.text('Zapisać nagranie?'), findsOneWidget);

    await tester.tap(find.text('ODRZUĆ'));
    await settle(tester);
    expect(recorder.cancelled, 1);
    expect(entries.saved, isEmpty);
    await tester.pumpAndSettle();
    expect(find.byType(RecorderScreen), findsNothing);
  });

  testWidgets('ANULUJ on the leave question keeps recording', (tester) async {
    await openRecorder(tester);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
    await settle(tester);
    await tester.tap(find.text('ANULUJ'));
    await settle(tester);

    expect(find.byType(RecorderScreen), findsOneWidget);
    expect(find.text('SŁUCHAM...'), findsOneWidget);
    expect(recorder.cancelled, 0);
  });

  testWidgets('a failed start shows a message and stays ready', (tester) async {
    recorder = _FakeRecorder(startOk: false);
    await openRecorder(tester);

    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);

    expect(find.textContaining('Nie udało się rozpocząć'), findsOneWidget);
    expect(find.text('GOTOWY'), findsOneWidget);
  });

  testWidgets('the title dialog can discard after a confirmation', (tester) async {
    await openRecorder(tester);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);
    recorder.levelCtrl.add(200);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await settle(tester);
    expect(find.text('NADAJ TYTUŁ'), findsOneWidget);

    await tester.tap(find.text('ODRZUĆ'));
    await settle(tester);
    expect(find.text('Odrzucić nagranie?'), findsOneWidget);
    // Cancelling the confirmation keeps the title dialog.
    await tester.tap(find.text('ANULUJ'));
    await settle(tester);
    expect(find.text('NADAJ TYTUŁ'), findsOneWidget);

    await tester.tap(find.text('ODRZUĆ'));
    await settle(tester);
    await tester.tap(find.text('ODRZUĆ').last);
    await settle(tester);
    expect(find.text('NADAJ TYTUŁ'), findsNothing);
    expect(find.text('Nagranie odrzucone'), findsOneWidget);
    expect(entries.saved, isEmpty);
    expect(storage.published, isEmpty);
  });

  testWidgets('a too short recording is rejected without a title dialog',
      (tester) async {
    recorder.result = const RecordingResult.failure(RecordingError.tooSmall);
    await openRecorder(tester);
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await settle(tester);

    await tester.tap(find.byIcon(Icons.stop_rounded));
    await settle(tester);

    expect(find.text('NADAJ TYTUŁ'), findsNothing);
    expect(find.text('Nagranie jest za krótkie'), findsOneWidget);
    expect(entries.saved, isEmpty);
    expect(storage.published, isEmpty);
  });
}
