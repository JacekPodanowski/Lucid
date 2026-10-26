import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/journal/entry_detail_screen.dart';
import 'package:lucid/features/journal/entry_text_actions.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';

/// Storage fake: records calls; [resolvable] is what `resolve` returns.
class FakeStorage implements AudioStorage {
  String? resolvable = 'content://media/audio/1';
  final List<String> calls = [];

  @override
  Future<StorageResult<StoredAudio>> publish(
    String tempPath,
    String displayName,
  ) async => const StorageResult.fail('not used');

  @override
  Future<String?> resolve(String fileName) async {
    calls.add('resolve:$fileName');
    return resolvable;
  }

  @override
  Future<StorageResult<bool>> delete(String fileName) async {
    calls.add('delete:$fileName');
    return const StorageResult.ok(true);
  }

  @override
  Future<StorageResult<List<StoredAudio>>> list() async =>
      const StorageResult.ok([]);

  @override
  Future<StorageResult<void>> openExternal(String fileName) async {
    calls.add('open:$fileName');
    return const StorageResult.ok(null);
  }

  @override
  Future<StorageResult<void>> share(String fileName) async {
    calls.add('share:$fileName');
    return const StorageResult.ok(null);
  }

  @override
  Future<StorageResult<StoredAudio?>> pickAndLink() async =>
      const StorageResult.ok(null);
}

/// Player fake: records calls; [broken] makes every source fail to load.
class FakePlayerBackend implements PlayerBackend {
  final List<String> calls = [];
  bool broken = false;

  @override
  Future<void> setSource(String uriOrPath) async {
    calls.add('load:$uriOrPath');
    if (broken) throw StateError('uszkodzony plik');
  }

  @override
  void play() => calls.add('play');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> dispose() async {}

  @override
  Future<void> setSpeed(double speed) async {}

  @override
  Duration? get duration => const Duration(seconds: 12);

  @override
  Stream<bool> get playingStream => const Stream.empty();

  @override
  Stream<bool> get completedStream => const Stream.empty();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Object> get errorStream => const Stream.empty();
}

Entry _entry({
  String? audio = 'lucid_2026-10-16_0842.m4a',
  bool audioMissing = false,
  String body = 'Latałem nad miastem. Potem spadałem.',
}) {
  return Entry(
    id: 1,
    title: 'Lot',
    body: body,
    audioFileName: audio,
    durationMs: audio == null ? 0 : 12000,
    createdAt: DateTime(2026, 10, 16, 8, 42),
    categoryId: null,
    peaks: Uint8List.fromList(List.generate(100, (i) => (i * 37) % 256)),
    transcriptState: TranscriptState.none,
    transcriptError: null,
    isFavorite: false,
    isEdited: false,
    audioMissing: audioMissing,
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required Entry entry,
  required FakeStorage storage,
  required FakePlayerBackend backend,
  AppDatabase? db,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (db != null) appDatabaseProvider.overrideWithValue(db),
        entryDetailProvider.overrideWith((ref, id) => Stream.value(entry)),
        journalCategoriesProvider.overrideWith(
          (ref) => Stream.value(const <Category>[]),
        ),
        audioStorageProvider.overrideWithValue(storage),
        playerBackendFactoryProvider.overrideWithValue(() => backend),
      ],
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: const EntryDetailScreen(entryId: 1),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  // The screen formats dates with pl_PL, as main.dart does at start.
  setUpAll(() => initializeDateFormatting('pl_PL'));

  testWidgets('opening the screen does not open or decode the audio', (
    tester,
  ) async {
    final storage = FakeStorage();
    final backend = FakePlayerBackend();
    await _pump(tester, entry: _entry(), storage: storage, backend: backend);

    expect(find.text('Latałem nad miastem. Potem spadałem.'), findsOneWidget);
    expect(find.text('Plik niedostępny'), findsNothing);
    expect(storage.calls, isEmpty);
    expect(backend.calls, isEmpty);
  });

  testWidgets('missing file: state shown, text kept, link is the main action', (
    tester,
  ) async {
    final storage = FakeStorage();
    final backend = FakePlayerBackend();
    await _pump(
      tester,
      entry: _entry(audio: null, audioMissing: true),
      storage: storage,
      backend: backend,
    );

    expect(find.text('Plik niedostępny'), findsOneWidget);
    expect(find.text('Latałem nad miastem. Potem spadałem.'), findsOneWidget);

    // The music-note button asks what to do; with no file name only
    // "Wskaż plik" can run and there is nothing to share.
    expect(find.byTooltip('Udostępnij nagranie'), findsNothing);
    await tester.tap(find.byTooltip('Plik nagrania'));
    await tester.pumpAndSettle();
    expect(find.text('Wskaż plik'), findsOneWidget);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Otwórz plik')).enabled,
      isFalse,
    );
    expect(storage.calls, isEmpty);
    expect(backend.calls, isEmpty);
  });

  testWidgets(
    'play with a file that cannot be resolved shows Plik niedostępny',
    (tester) async {
      final storage = FakeStorage()..resolvable = null;
      final backend = FakePlayerBackend();
      await _pump(tester, entry: _entry(), storage: storage, backend: backend);

      await tester.tap(find.byTooltip('Odtwórz'));
      await tester.pumpAndSettle();

      expect(find.text('Plik niedostępny'), findsOneWidget);
      expect(find.byTooltip('Plik nagrania'), findsOneWidget);
      expect(backend.calls.where((c) => c.startsWith('load:')), isEmpty);
    },
  );

  testWidgets(
    'a file that fails to play: error text, file actions stay reachable',
    (tester) async {
      final storage = FakeStorage();
      final backend = FakePlayerBackend()..broken = true;
      await _pump(tester, entry: _entry(), storage: storage, backend: backend);

      await tester.tap(find.byTooltip('Odtwórz'));
      await tester.pumpAndSettle();

      expect(find.text(playbackErrorText), findsOneWidget);
      expect(find.byTooltip('Plik nagrania'), findsOneWidget);
      expect(find.text('Latałem nad miastem. Potem spadałem.'), findsOneWidget);
    },
  );

  testWidgets('skip buttons and speed chip exist; enabled once playing', (
    tester,
  ) async {
    final storage = FakeStorage();
    final backend = FakePlayerBackend();
    await _pump(tester, entry: _entry(), storage: storage, backend: backend);

    expect(find.text('-10 s'), findsOneWidget);
    expect(find.text('+10 s'), findsOneWidget);
    expect(find.text('1x'), findsOneWidget);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, '+10 s')).onPressed,
      isNull,
    );

    await tester.tap(find.byTooltip('Odtwórz'));
    await tester.pump();
    await tester.pump();
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, '+10 s')).onPressed,
      isNotNull,
    );
    await tester.tap(find.byType(ActionChip));
    await tester.pump();
    expect(find.text('1.25x'), findsOneWidget);
  });

  testWidgets('text actions show with a body, copy puts it on the clipboard', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pump(
      tester,
      entry: _entry(),
      storage: FakeStorage(),
      backend: FakePlayerBackend(),
    );
    expect(find.byTooltip('Udostępnij tekst'), findsOneWidget);
    await tester.tap(find.byTooltip('Kopiuj tekst'));
    await tester.pump();
    expect(clipboard, 'Latałem nad miastem. Potem spadałem.');
    expect(find.text('Skopiowano'), findsOneWidget);
  });

  testWidgets('text actions are hidden when the body is empty', (tester) async {
    await _pump(
      tester,
      entry: _entry(body: '  '),
      storage: FakeStorage(),
      backend: FakePlayerBackend(),
    );
    expect(find.byTooltip('Kopiuj tekst'), findsNothing);
    expect(find.byTooltip('Udostępnij tekst'), findsNothing);
  });

  test('share text is title, date and body', () {
    expect(
      entryShareText(_entry()),
      'Lot\n16 października 2026, 08:42\n\nLatałem nad miastem. Potem spadałem.',
    );
  });

  testWidgets('Otwórz plik hands the file name to the storage', (tester) async {
    final storage = FakeStorage();
    final backend = FakePlayerBackend();
    await _pump(tester, entry: _entry(), storage: storage, backend: backend);

    await tester.tap(find.byTooltip('Plik nagrania'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Otwórz plik'));
    await tester.pumpAndSettle();

    expect(storage.calls, ['open:lucid_2026-10-16_0842.m4a']);
  });

  testWidgets('deleting the entry always deletes the file, no checkbox', (
    tester,
  ) async {
    final storage = FakeStorage();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    await _pump(
      tester,
      entry: _entry(),
      storage: storage,
      backend: FakePlayerBackend(),
      db: db,
    );
    await tester.tap(find.byTooltip('Usuń'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.textContaining('zostanie usunięty z Music/Lucid'), findsOneWidget);

    await tester.tap(find.text('USUŃ'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    expect(storage.calls, contains('delete:lucid_2026-10-16_0842.m4a'));
  });

  testWidgets('share sits in the top bar next to the heart', (tester) async {
    final storage = FakeStorage();
    await _pump(
      tester,
      entry: _entry(),
      storage: storage,
      backend: FakePlayerBackend(),
    );
    expect(find.byTooltip('Dodaj do ulubionych'), findsOneWidget);
    await tester.tap(find.byTooltip('Udostępnij nagranie'));
    await tester.pumpAndSettle();
    expect(storage.calls, ['share:lucid_2026-10-16_0842.m4a']);
  });

  testWidgets('editing the title keeps isEdited false; editing the text sets it',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final id = (await tester.runAsync(
      () => db.into(db.entries).insert(
            EntriesCompanion.insert(
              title: const Value('Lot'),
              body: const Value('Stary tekst'),
              createdAt: DateTime(2026, 10, 16, 8, 42),
            ),
          ),
    ))!;

    final initial = (await tester.runAsync(
      () => (db.select(db.entries)..where((e) => e.id.equals(id))).getSingle(),
    ))!;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          entryDetailProvider.overrideWith((ref, _) => Stream.value(initial)),
          journalCategoriesProvider.overrideWith(
            (ref) => Stream.value(const <Category>[]),
          ),
          audioStorageProvider.overrideWithValue(FakeStorage()),
          playerBackendFactoryProvider.overrideWithValue(
            () => FakePlayerBackend(),
          ),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: EntryDetailScreen(entryId: id),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 100),
        ));
    await tester.pump();

    Future<Entry> row() async => (await tester.runAsync(
          () => (db.select(db.entries)..where((e) => e.id.equals(id)))
              .getSingle(),
        ))!;

    await tester.tap(find.text('Lot'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Nowy tytuł');
    await tester.tap(find.text('ZAPISZ'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 100),
        ));
    var saved = await row();
    expect(saved.title, 'Nowy tytuł');
    expect(saved.isEdited, isFalse);

    await tester.pump();
    await tester.tap(find.text('Edytuj'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Nowy tekst');
    await tester.tap(find.text('ZAPISZ'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 100),
        ));
    saved = await row();
    expect(saved.body, 'Nowy tekst');
    expect(saved.isEdited, isTrue);
    await tester.runAsync(db.close);
  });
}
