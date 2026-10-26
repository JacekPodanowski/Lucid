import 'package:drift/drift.dart' show OrderingTerm, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/journal_selection.dart';
import 'package:lucid/features/journal/player_service.dart';

import 'entry_detail_test.dart' show FakePlayerBackend, FakeStorage;

class _FakeShare implements BulkShare {
  final List<List<String>> calls = [];
  @override
  Future<bool> shareFiles(List<String> fileNames) async {
    calls.add(fileNames);
    return true;
  }
}

/// Test host: the journal inside a Scaffold and a back handler like the shell's.
class _Host extends ConsumerWidget {
  const _Host();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) closeJournalSelection(ref);
      },
      child: const Scaffold(body: JournalScreen()),
    );
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() => initializeDateFormatting('pl_PL'));

  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day, 9);
  final yesterday = today.subtract(const Duration(days: 1));

  Future<int> add(AppDatabase db, String title, DateTime at,
          {String? audio, int? cat}) =>
      db.into(db.entries).insert(EntriesCompanion.insert(
            title: Value(title),
            audioFileName: Value(audio),
            createdAt: at,
            categoryId: Value(cat),
          ));

  group('repository', () {
    late AppDatabase db;
    late EntryRepository repo;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = EntryRepository(db);
    });
    tearDown(() => db.close());

    test('setCategoryMany changes only the given entries', () async {
      final c = await db
          .into(db.categories)
          .insert(CategoriesCompanion.insert(name: 'Testowa'));
      final a = await add(db, 'A', today);
      final b = await add(db, 'B', today);
      final other = await add(db, 'C', yesterday);
      expect(await repo.setCategoryMany([a, b], c), 2);
      final rows = await db.select(db.entries).get();
      expect({for (final e in rows) e.id: e.categoryId},
          {a: c, b: c, other: null});
      await repo.setCategoryMany([a], null);
      expect((await repo.getEntry(a))!.categoryId, isNull);
      expect((await repo.getEntry(b))!.categoryId, c);
    });

    test('deleteMany removes the rows and returns only unshared files', () async {
      final a = await add(db, 'A', today, audio: 'own.m4a');
      final b = await add(db, 'B', today, audio: 'both.m4a');
      final c = await add(db, 'C', yesterday, audio: 'both.m4a');
      final keep = await add(db, 'D', yesterday, audio: 'kept.m4a');
      final d = await add(db, 'E', yesterday, audio: 'both2.m4a');
      final e2 = await add(db, 'F', yesterday, audio: 'both2.m4a');
      final text = await add(db, 'G', yesterday);

      // b and c share a file, both deleted: the file is free. d is deleted
      // but e2 keeps 'both2.m4a'.
      final files = await repo.deleteMany([a, b, c, d, text]);
      expect(files.toSet(), {'own.m4a', 'both.m4a'});
      final left = (await db.select(db.entries).get()).map((e) => e.id).toSet();
      expect(left, {keep, e2});
    });

    test('deleteMany is all or nothing', () async {
      final a = await add(db, 'A', today, audio: 'a.m4a');
      final b = await add(db, 'B', today);
      // A failing trigger on the second row aborts the whole transaction.
      await db.customStatement(
        'CREATE TRIGGER boom BEFORE DELETE ON entries WHEN old.id = $b '
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      await expectLater(repo.deleteMany([a, b]), throwsA(anything));
      expect(await db.select(db.entries).get(), hasLength(2));
    });

    test('idsOfDays returns ids of the given days only', () async {
      final a = await add(db, 'A', today);
      final b = await add(db, 'B', yesterday);
      await add(db, 'C', yesterday.subtract(const Duration(days: 3)));
      final ids = await repo.idsOfDays([today, yesterday]);
      expect(ids.toSet(), {a, b});
    });

    test('works above the SQLite variable limit (chunked)', () async {
      final ids = <int>[];
      for (var i = 0; i < 1200; i++) {
        ids.add(await add(db, 'E$i', today));
      }
      expect(await repo.setCategoryMany(ids, null), 1200);
      await repo.deleteMany(ids);
      expect(await db.select(db.entries).get(), isEmpty);
    });
  });

  test('entriesCountText is Polish plural-safe', () {
    expect(entriesCountText(1), '1 wpis');
    expect(entriesCountText(2), '2 wpisy');
    expect(entriesCountText(5), '5 wpisów');
    expect(entriesCountText(12), '12 wpisów');
    expect(entriesCountText(22), '22 wpisy');
    expect(entriesCountText(25), '25 wpisów');
  });

  group('journal screen', () {
    late AppDatabase db;
    late FakeStorage storage;
    late _FakeShare share;
    late int catA;
    late int catB;
    late String catBName;
    late List<int> ids; // [Dziś 1, Dziś 2, Wczoraj 1]

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
      }
      await tester.pumpAndSettle();
    }

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(400, 900),
      double scale = 1.0,
    }) async {
      db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      storage = FakeStorage();
      share = _FakeShare();
      await tester.runAsync(() async {
        final cats = await (db.select(db.categories)
              ..orderBy([(c) => OrderingTerm.asc(c.id)]))
            .get();
        catA = cats[0].id;
        catB = cats[1].id;
        catBName = cats[1].name;
        ids = [
          await add(db, 'Dziś 1', today, audio: 'a.m4a', cat: catA),
          await add(db, 'Dziś 2', today.subtract(const Duration(hours: 1)), cat: catA),
          await add(db, 'Wczoraj 1', yesterday, audio: 'b.m4a', cat: catA),
        ];
      });
      tester.view.physicalSize = size * 1.0;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioStorageProvider.overrideWithValue(storage),
          bulkShareProvider.overrideWithValue(share),
          playerBackendFactoryProvider.overrideWithValue(() => FakePlayerBackend()),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const _Host(),
        ),
      ));
      await settle(tester);
    }

    void jtest(String name, Future<void> Function(WidgetTester) body) {
      testWidgets(name, (tester) async {
        await body(tester);
        // Unmount so drift's stream timers are gone before the test ends.
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      });
    }

    Set<int> selected(WidgetTester tester) => ProviderScope.containerOf(
          tester.element(find.byType(JournalScreen)),
        ).read(journalSelectionProvider);

    Future<int> count(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.entries).get()))!.length;

    jtest('long press selects, tap toggles, last deselect leaves the mode',
        (tester) async {
      await open(tester);
      expect(find.byTooltip('Usuń zaznaczone'), findsNothing);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      expect(selected(tester), {ids[0]});
      expect(find.text('Zaznaczono: 1'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      expect(selected(tester), {ids[0], ids[2]});
      expect(find.text('Zaznaczono: 2'), findsOneWidget);
      // The detail did not open.
      expect(find.byTooltip('Usuń'), findsNothing);

      await tester.tap(find.text('Dziś 1'));
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      expect(selected(tester), isEmpty);
      expect(find.textContaining('Zaznaczono'), findsNothing);
    });

    jtest('play and heart are inert in the mode', (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 2'));
      await tester.pump();
      expect(find.byTooltip('Dodaj do ulubionych'), findsNothing);
      await tester.tap(find.byTooltip('Odtwórz').first, warnIfMissed: false);
      await settle(tester);
      expect(storage.calls.where((c) => c.startsWith('resolve:')), isEmpty);
    });

    jtest('back closes the mode first, X too', (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(selected(tester), isEmpty);
      expect(find.byType(JournalScreen), findsOneWidget);

      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Zakończ zaznaczanie'));
      await tester.pump();
      expect(selected(tester), isEmpty);
    });

    jtest('select all spans several days', (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Zaznacz wszystko'));
      await settle(tester);
      expect(selected(tester), ids.toSet());
      expect(find.text('Zaznaczono: 3'), findsOneWidget);
    });

    jtest('bulk category change applies to all selected', (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Zmień kategorię'));
      await tester.pumpAndSettle();
      expect(find.text(catBName), findsOneWidget);
      expect(find.text('Bez kategorii'), findsOneWidget);
      await tester.tap(find.text(catBName));
      await settle(tester);

      final rows = (await tester.runAsync(() => db.select(db.entries).get()))!;
      final cats = {for (final e in rows) e.id: e.categoryId};
      expect(cats, {ids[0]: catB, ids[1]: catA, ids[2]: catB});
      expect(find.text('Zmieniono kategorię (2)'), findsOneWidget);
      expect(selected(tester), isEmpty);
    });

    jtest('delete: ANULUJ and tapping outside keep everything',
        (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Usuń zaznaczone'));
      await tester.pumpAndSettle();
      expect(find.text('Usunąć 2 wpisy?'), findsOneWidget);
      expect(find.textContaining('Pliki nagrań'), findsOneWidget);
      await tester.tap(find.text('ANULUJ'));
      await settle(tester);
      expect(await count(tester), 3);
      expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
      expect(selected(tester), {ids[0], ids[2]});

      await tester.tap(find.byTooltip('Usuń zaznaczone'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(2, 2));
      await settle(tester);
      expect(await count(tester), 3);
      expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
    });

    jtest('delete: USUŃ removes entries and each file once', (tester) async {
      await open(tester);
      // Two selected entries share a file; a third entry keeps another one.
      await tester.runAsync(() async {
        await (db.update(db.entries)..where((e) => e.id.equals(ids[2])))
            .write(const EntriesCompanion(audioFileName: Value('a.m4a')));
        await add(db, 'Zostaje', today.subtract(const Duration(hours: 2)),
            audio: 'keep.m4a');
      });
      await settle(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Usuń zaznaczone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('USUŃ'));
      await settle(tester);

      final rows = (await tester.runAsync(() => db.select(db.entries).get()))!;
      expect(rows.map((e) => e.title).toSet(), {'Dziś 2', 'Zostaje'});
      expect(storage.calls.where((c) => c.startsWith('delete:')), ['delete:a.m4a']);
      expect(find.text('Usunięto: 2 wpisy'), findsOneWidget);
      expect(selected(tester), isEmpty);
      expect(find.text('Dziś 1'), findsNothing);
      expect(find.text('Dziś 2'), findsOneWidget);
    });

    jtest('share: files of all selected shared once, entries without file skipped',
        (tester) async {
      await open(tester);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.text('Dziś 2')); // text only, no file
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Udostępnij'));
      await settle(tester);
      expect(share.calls, hasLength(1));
      expect(share.calls.single.toSet(), {'a.m4a', 'b.m4a'});
      expect(find.textContaining('Udostępniono pliki: 2, pominięto: 1'),
          findsOneWidget);
      expect(await count(tester), 3);
      expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
    });

    jtest('share: a missing file is skipped and counted', (tester) async {
      await open(tester);
      storage.resolvable = null; // every file is gone
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Udostępnij'));
      await settle(tester);
      expect(share.calls, isEmpty);
      expect(find.textContaining('Brak plików do udostępnienia (pominięto: 1)'),
          findsOneWidget);
      expect(await count(tester), 3);
    });

    jtest('360 dp wide at text scale 1.3: no overflow', (tester) async {
      await open(tester, size: const Size(360, 800), scale: 1.3);
      await tester.longPress(find.text('Dziś 1'));
      await tester.pump();
      await tester.tap(find.text('Wczoraj 1'));
      await tester.pump();
      expect(find.text('Zaznaczono: 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Usuń zaznaczone'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('ANULUJ'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Zmień kategorię'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
