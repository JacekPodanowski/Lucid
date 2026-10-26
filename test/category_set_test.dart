import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Map<String, String>> colors() async => {
        for (final c in await db.select(db.categories).get()) c.name: c.colorHex,
      };

  test('fresh install seeds the whole set', () async {
    final got = await colors();
    expect(got.keys.toSet(), {for (final d in kCategorySet) d.name});
    expect(got['Sen'], '#8E2DE2');
    expect(got['Złote Myśli'], '#FFC83D');
    expect(got['Mistyczne'], '#FFFFFF');
    expect(got['Dziennik'], '#E8D9A8');
    expect(got['Wdzięczność'], '#36A547');
  });

  Future<int> addEntry(int? cat, String title) => db.into(db.entries).insert(
      EntriesCompanion.insert(
          title: Value(title), createdAt: DateTime(2026, 5, 1), categoryId: Value(cat)));

  test('old rows are renamed and recoloured, entries keep their category', () async {
    // Simulate a v2 database: only Sen, Zapisy (blue) and Wdzięczność (old colour).
    await db.delete(db.categories).go();
    final sen = await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Sen', colorHex: const Value('#8E2DE2')));
    final zap = await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Zapisy', colorHex: const Value('#2196F3')));
    final wdz = await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Wdzięczność', colorHex: const Value('#00FF00')));
    for (var i = 0; i < 3; i++) {
      await addEntry(sen, 's$i');
      await addEntry(zap, 'z$i');
    }
    await addEntry(wdz, 'w');
    await addEntry(null, 'none');
    final before = (await db.select(db.entries).get()).length;

    await db.applyCategorySet();

    final cats = await db.select(db.categories).get();
    expect(cats.map((c) => c.name).toSet(), {for (final d in kCategorySet) d.name});
    final dz = cats.firstWhere((c) => c.name == 'Dziennik');
    expect(dz.id, zap); // renamed in place
    expect(dz.colorHex, '#E8D9A8');
    expect(cats.firstWhere((c) => c.name == 'Wdzięczność').id, wdz);
    expect(cats.firstWhere((c) => c.name == 'Wdzięczność').colorHex, '#36A547');
    expect(cats.firstWhere((c) => c.name == 'Sen').id, sen);

    final entries = await db.select(db.entries).get();
    expect(entries.length, before);
    expect(entries.where((e) => e.categoryId == zap).length, 3);
    expect(entries.where((e) => e.categoryId == sen).length, 3);

    // Running again changes nothing.
    await db.applyCategorySet();
    expect((await db.select(db.categories).get()).length, kCategorySet.length);
  });

  test('Zapisy next to an existing Dziennik is merged, no entry is lost', () async {
    final dz = (await db.select(db.categories).get())
        .firstWhere((c) => c.name == 'Dziennik')
        .id;
    final zap = await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Zapiski', colorHex: const Value('#2196F3')));
    await addEntry(zap, 'a');
    await addEntry(dz, 'b');

    await db.applyCategorySet();

    final cats = await db.select(db.categories).get();
    expect(cats.any((c) => c.name == 'Zapiski'), isFalse);
    final entries = await db.select(db.entries).get();
    expect(entries.length, 2);
    expect(entries.every((e) => e.categoryId == dz), isTrue);
  });

  test('custom categories are left alone; legacy names map', () async {
    await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Koszmar', colorHex: const Value('#AA0000')));
    await db.applyCategorySet();
    expect((await colors())['Koszmar'], '#AA0000');
    expect(canonicalCategoryName('zapisy'), 'Dziennik');
    expect(canonicalCategoryName('Zapiski'), 'Dziennik');
    expect(canonicalCategoryName('Koszmar'), 'Koszmar');
  });
}
