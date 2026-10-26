import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/category_repository.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/entry_detail_screen.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';

import 'entry_detail_test.dart' show FakePlayerBackend, FakeStorage;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() => initializeDateFormatting('pl_PL'));

  Future<int> addEntry(AppDatabase db, String title, String? audio, {int? cat}) =>
      db.into(db.entries).insert(EntriesCompanion.insert(
            title: Value(title),
            audioFileName: Value(audio),
            createdAt: DateTime(2026, 10, 16, 8, 42),
            categoryId: Value(cat),
          ));

  Future<void> pump(WidgetTester tester, AppDatabase db, FakeStorage storage, int id) async {
    final entry = await tester.runAsync(() => (db.select(db.entries)
          ..where((e) => e.id.equals(id)))
        .getSingle());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        entryDetailProvider.overrideWith((ref, i) => Stream.value(entry!)),
        journalCategoriesProvider.overrideWith((ref) => Stream.value(const <Category>[])),
        audioStorageProvider.overrideWithValue(storage),
        playerBackendFactoryProvider.overrideWithValue(() => FakePlayerBackend()),
      ],
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: EntryDetailScreen(entryId: id),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> settleAsync(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
  }

  testWidgets('ANULUJ in the delete dialog keeps the entry and its file', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final storage = FakeStorage();
    final id = (await tester.runAsync(() => addEntry(db, 'Lot', 'a.m4a')))!;
    await pump(tester, db, storage, id);

    await tester.tap(find.byTooltip('Usuń'));
    await tester.pumpAndSettle();
    expect(find.text('Usunąć nagranie?'), findsOneWidget);
    expect(find.textContaining('Plik nagrania zostanie usunięty'), findsOneWidget);
    await tester.tap(find.text('ANULUJ'));
    await settleAsync(tester);

    expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
    expect(await tester.runAsync(() => db.select(db.entries).get()), hasLength(1));
    expect(find.byType(EntryDetailScreen), findsOneWidget);
  });

  testWidgets('dismissing the dialog by tapping outside keeps everything', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final storage = FakeStorage();
    final id = (await tester.runAsync(() => addEntry(db, 'Lot', 'a.m4a')))!;
    await pump(tester, db, storage, id);

    await tester.tap(find.byTooltip('Usuń'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(2, 2)); // barrier
    await settleAsync(tester);

    expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
    expect(await tester.runAsync(() => db.select(db.entries).get()), hasLength(1));
  });

  testWidgets('USUŃ deletes the entry but not a file another entry still uses',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final storage = FakeStorage();
    final ids = (await tester.runAsync(() async =>
        [await addEntry(db, 'Jeden', 'shared.m4a'), await addEntry(db, 'Dwa', 'shared.m4a')]))!;
    await pump(tester, db, storage, ids.first);

    await tester.tap(find.byTooltip('Usuń'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USUŃ'));
    await settleAsync(tester);

    final left = (await tester.runAsync(() => db.select(db.entries).get()))!;
    expect(left.map((e) => e.title), ['Dwa']);
    expect(storage.calls.where((c) => c.startsWith('delete:')), isEmpty);
  });

  test('audioInUse ignores the entry itself', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = EntryRepository(db);
    final a = await addEntry(db, 'A', 'x.m4a');
    expect(await repo.audioInUse('x.m4a', exceptId: a), isFalse);
    final b = await addEntry(db, 'B', 'x.m4a');
    expect(await repo.audioInUse('x.m4a', exceptId: a), isTrue);
    expect(await repo.audioInUse('y.m4a', exceptId: b), isFalse);
    await db.close();
  });

  test('deleting a category keeps its entries (uncategorised) and their audio rows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final cat = await db
        .into(db.categories)
        .insert(CategoriesCompanion.insert(name: 'Tymczasowa'));
    final id = await addEntry(db, 'Sen', 'k.m4a', cat: cat);
    await CategoryRepository(db).delete(cat);
    final e = await (db.select(db.entries)..where((x) => x.id.equals(id))).getSingle();
    expect(e.categoryId, isNull);
    expect(e.audioFileName, 'k.m4a');
    await db.close();
  });
}
