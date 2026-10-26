import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';

void main() {
  late AppDatabase db;
  late EntryRepository repo;
  late int sen, dz;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = EntryRepository(db);
    final cats = await db.select(db.categories).get();
    sen = cats.firstWhere((c) => c.name == 'Sen').id;
    dz = cats.firstWhere((c) => c.name == 'Dziennik').id;
    Future<void> add(int? cat, DateTime at) => repo.save(EntriesCompanion.insert(
        title: const Value('t'), createdAt: at, categoryId: Value(cat))).then((_) {});
    await add(sen, DateTime(2026, 5, 1, 8));
    await add(sen, DateTime(2026, 5, 1, 9));
    await add(dz, DateTime(2026, 5, 3, 9));
    await add(null, DateTime(2026, 5, 4, 9));
  });
  tearDown(() => db.close());

  test('counts per category, entries without one left out', () async {
    expect(await repo.watchCategoryCounts().first, {sen: 2, dz: 1});
  });

  test('day query, paging and select-all follow the category', () async {
    expect((await repo.watchDay(DateTime(2026, 5, 1), categoryId: sen).first).length, 2);
    expect(await repo.watchDay(DateTime(2026, 5, 1), categoryId: dz).first, isEmpty);
    expect(await repo.previousDayWithEntries(DateTime(2026, 5, 10), categoryId: sen),
        DateTime(2026, 5, 1));
    expect(await repo.previousDayWithEntries(DateTime(2026, 5, 10), categoryId: dz),
        DateTime(2026, 5, 3));
    expect((await repo.idsOfDays([DateTime(2026, 5, 1), DateTime(2026, 5, 3)], categoryId: dz)).length, 1);
  });
}
