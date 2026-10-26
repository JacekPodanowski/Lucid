import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/year_view.dart';

void main() {
  const a = Color(0xFFAA0000);
  const b = Color(0xFF00AA00);
  const c = Color(0xFF0000AA);
  const d = Color(0xFFAAAA00);

  group('monthGradientColors', () {
    test('empty month has no colours', () {
      expect(monthGradientColors(const {}), isEmpty);
    });
    test('one colour stays one colour', () {
      expect(monthGradientColors({a: 4}), [a]);
    });
    test('top three by count, most used first', () {
      expect(monthGradientColors({a: 1, b: 5, c: 3, d: 2}), [b, c, d]);
    });
    test('ties are ordered stably', () {
      expect(monthGradientColors({a: 2, c: 2}), [c, a]);
    });
  });

  testWidgets('year buttons change the year', (tester) async {
    final years = <int>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [
        yearColorCountsProvider
            .overrideWith((ref, year) => Stream.value(const {})),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: YearView(
            year: 2026,
            currentMonth: DateTime(2026, 10),
            progress: const AlwaysStoppedAnimation(1.0),
            onYearChanged: years.add,
            onMonthTap: (_) {},
            onBack: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('2026'), findsOneWidget);
    expect(find.text('Styczeń'), findsOneWidget);
    // The arrows slide a page; the year is reported when the slide ends.
    await tester.tap(find.byTooltip('Następny rok'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Poprzedni rok'));
    await tester.pumpAndSettle();
    expect(years, [2027, 2025]);
  });

  test('watchColorCountsByMonth groups by month and category colour', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = EntryRepository(db);
    final cat = await db
        .into(db.categories)
        .insert(CategoriesCompanion.insert(name: 'Test', colorHex: const Value('#112233')));
    Future<void> add(DateTime at, {int? category}) => repo.save(
        EntriesCompanion.insert(createdAt: at, categoryId: Value(category)));
    await add(DateTime(2026, 3, 1), category: cat);
    await add(DateTime(2026, 3, 2), category: cat);
    await add(DateTime(2026, 3, 3));
    await add(DateTime(2025, 3, 3));
    final r = await repo.watchColorCountsByMonth(2026).first;
    expect(r.keys, [3]);
    expect(r[3], {'#112233': 2, '#8E2DE2': 1});
  });
}
