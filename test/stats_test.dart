import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/stats/stats_screen.dart';

void main() {
  late AppDatabase db;
  late EntryRepository repo;
  final now = DateTime(2026, 10, 16, 12);

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = EntryRepository(db);
  });
  tearDown(() => db.close());

  Future<void> add(DateTime at, String text, int ms, {int? cat}) =>
      repo.save(EntriesCompanion(
        title: const Value('t'),
        body: Value(text),
        durationMs: Value(ms),
        createdAt: Value(at),
        categoryId: Value(cat),
      ));

  test('empty database gives zeros', () async {
    final s = await repo.watchStats(now: now).first;
    expect(s.total, 0);
    expect(s.thisMonth, 0);
    expect(s.totalDuration, Duration.zero);
    expect(s.averageDuration, Duration.zero);
    expect(s.averageWords, 0);
    expect(s.perMonth.length, 12);
    expect(s.perMonth.every((m) => m.count == 0), isTrue);
    expect(s.topCategories, isEmpty);
    expect(s.busiestWeekday, isNull);
  });

  test('aggregates', () async {
    final catId = await db.into(db.categories).insert(
        CategoriesCompanion.insert(name: 'Koszmar'));
    // 2026-10-16 is a Friday.
    await add(DateTime(2026, 10, 16, 8), 'jeden dwa trzy', 10000, cat: catId);
    await add(DateTime(2026, 10, 9, 8), 'cztery\npięć', 20000, cat: catId);
    await add(DateTime(2026, 3, 2, 8), '', 30000);
    await add(DateTime(2025, 10, 20, 8), 'sześć', 0); // outside the 12 months
    await add(DateTime(2025, 11, 20, 8), '  ', 0); // inside, blank text
    final s = await repo.watchStats(now: now).first;
    expect(s.total, 5);
    expect(s.thisMonth, 2);
    expect(s.thisYear, 3);
    expect(s.totalDuration, const Duration(seconds: 60));
    expect(s.averageDuration, const Duration(seconds: 12));
    expect(s.withText, 3);
    expect(s.withoutText, 2);
    expect(s.totalWords, 6);
    expect(s.averageWords, 1);
    expect(s.perMonth.first.month, DateTime(2025, 11));
    expect(s.perMonth.last.month, DateTime(2026, 10));
    expect(s.perMonth.first.count, 1);
    expect(s.perMonth.last.count, 2);
    expect(s.perMonth[4].count, 1); // 2026-03
    expect(s.perMonth.fold<int>(0, (a, m) => a + m.count), 4);
    expect(s.topCategories.single.name, 'Koszmar');
    expect(s.topCategories.single.count, 2);
    expect(s.busiestWeekday, isNotNull);
  });

  testWidgets('screen renders with data and empty', (tester) async {
    Widget wrap(StatsData d) => MaterialApp(home: Scaffold(body: StatsView(stats: d)));
    await tester.pumpWidget(wrap(StatsData(
      total: 3,
      thisMonth: 2,
      thisYear: 3,
      totalDuration: const Duration(minutes: 5),
      withText: 2,
      totalWords: 30,
      perMonth: [for (var i = 0; i < 12; i++) MonthCount(DateTime(2026, i + 1), i)],
      topCategories: const [CategoryCount('Sen', '#8E2DE2', 3)],
      busiestWeekday: DateTime.friday,
    )));
    expect(find.text('WPISY'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pump();
    expect(find.text('piątek'), findsOneWidget);

    await tester.pumpWidget(wrap(const StatsData(
      total: 0,
      thisMonth: 0,
      thisYear: 0,
      totalDuration: Duration.zero,
      withText: 0,
      totalWords: 0,
      perMonth: [],
      topCategories: [],
      busiestWeekday: null,
    )));
    expect(find.text('Brak wpisów do podsumowania'), findsOneWidget);
  });
}
