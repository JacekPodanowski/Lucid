import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/category_repository.dart';
import 'package:lucid/data/v2/entry_repository.dart';

void main() {
  late AppDatabase db;
  late EntryRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = EntryRepository(db);
  });
  tearDown(() => db.close());

  Future<int> add(String title, String text, DateTime at) => repo.save(
      EntriesCompanion.insert(
          title: Value(title), body: Value(text), createdAt: at));

  test('seeds the category set and command Nowa linia', () async {
    final cats = await db.select(db.categories).get();
    final cmds = await db.select(db.commands).get();
    expect(cats.map((c) => c.name).toSet(),
        {'Sen', 'Złote Myśli', 'Mistyczne', 'Dziennik', 'Wdzięczność'});
    expect(cmds.map((c) => c.title), ['Nowa linia']);
  });

  test('insert, read, update and delete', () async {
    final id = await add('Lot', 'Latałem nad miastem', DateTime(2026, 3, 1, 8));
    final e = (await repo.getEntry(id))!;
    expect(e.transcriptState, TranscriptState.none);
    expect(e.isFavorite, false);
    await repo.save(EntriesCompanion(
        id: Value(id),
        body: const Value('Zmieniony'),
        createdAt: Value(e.createdAt)));
    expect((await repo.getEntry(id))!.body, 'Zmieniony');
    await repo.delete(id);
    expect(await repo.getEntry(id), isNull);
  });

  test('search ignores diacritics and case, prefix match, follows edits',
      () async {
    final id = await add(
        'Żaba w ogrodzie', 'Śniła mi się żółta łódź', DateTime(2026, 3, 1));
    await add('Inny', 'Nic o tym', DateTime(2026, 3, 2));

    expect((await repo.search('żaba')).map((e) => e.id), [id]);
    expect((await repo.search('ZABA')).map((e) => e.id), [id]);
    expect((await repo.search('SNIŁA')).map((e) => e.id), [id]);
    expect((await repo.search('ogro')).map((e) => e.id), [id]);
    expect(await repo.search('kot'), isEmpty);
    expect(await repo.search('  "*( '), isEmpty);

    final e = (await repo.getEntry(id))!;
    await repo.save(EntriesCompanion(
        id: Value(id),
        body: const Value('Pies'),
        createdAt: Value(e.createdAt)));
    expect(await repo.search('sniła'), isEmpty);
    expect((await repo.search('pies')).map((e) => e.id), [id]);

    await repo.delete(id);
    expect(await repo.search('pies'), isEmpty);
  });

  test('watchDay returns only that day, newest first', () async {
    await add('a', '', DateTime(2026, 5, 10, 7));
    await add('b', '', DateTime(2026, 5, 10, 23, 59));
    await add('c', '', DateTime(2026, 5, 11, 0, 0));
    await add('d', '', DateTime(2026, 5, 9, 12));
    final day = await repo.watchDay(DateTime(2026, 5, 10, 15)).first;
    expect(day.map((e) => e.title), ['b', 'a']);
  });

  test('previousDayWithEntries pages back day by day', () async {
    await add('a', '', DateTime(2026, 5, 1, 7));
    await add('b', '', DateTime(2026, 5, 10, 7));
    var d = await repo.previousDayWithEntries(DateTime(2026, 5, 20));
    expect(d, DateTime(2026, 5, 10));
    d = await repo.previousDayWithEntries(d!);
    expect(d, DateTime(2026, 5, 1));
    expect(await repo.previousDayWithEntries(d!), isNull);
  });

  test('countsByDay groups a month', () async {
    await add('a', '', DateTime(2026, 5, 1, 7));
    await add('b', '', DateTime(2026, 5, 1, 9));
    await add('c', '', DateTime(2026, 5, 31, 23, 30));
    await add('x', '', DateTime(2026, 6, 1, 0, 0));
    await add('y', '', DateTime(2026, 4, 30, 23, 59));
    final counts = await repo.countsByDay(DateTime(2026, 5, 15));
    expect(counts, {DateTime(2026, 5, 1): 2, DateTime(2026, 5, 31): 1});
  });

  test('deleting a category uncategorises its entries', () async {
    final cats = CategoryRepository(db);
    final cid = await cats.save(CategoriesCompanion.insert(name: 'Koszmar'));
    final id = await repo.save(EntriesCompanion.insert(
        createdAt: DateTime(2026, 1, 1), categoryId: Value(cid)));
    await cats.delete(cid);
    expect((await repo.getEntry(id))!.categoryId, isNull);
  });
}
