import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/calendar_screen.dart';
import 'package:lucid/features/calendar/year_view.dart';

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  Future<AppDatabase> pump(
    WidgetTester tester, {
    double scale = 1.3,
    Size size = const Size(360, 740),
    bool reduceMotion = false,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    await EntryRepository(db).save(
      EntriesCompanion.insert(
        title: const Value('Sen dzisiaj'),
        createdAt: DateTime.now(),
      ),
    );
    addTearDown(() => tester.runAsync(db.close));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduceMotion,
            ),
            child: child!,
          ),
          home: const Scaffold(body: CalendarScreen()),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    return db;
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  testWidgets('grid fills the height, no legend, no overflow', (tester) async {
    await pump(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('INTENSYWNOŚĆ'), findsNothing);
    expect(find.text('PEŁNIA'), findsNothing);
    expect(find.byType(CategoryLegend), findsNothing);
    // The "1" cell of the month sits in the grid; the last row ends near the
    // bottom (screen minus the bottom-bar inset).
    final today = DateTime.now();
    final last = DateTime(today.year, today.month + 1, 0).day;
    final bottom = tester.getBottomLeft(find.text('$last').first).dy;
    expect(bottom, greaterThan(740 - 16 - 140));
    await unmount(tester);
  });

  testWidgets('tapping a coloured day lists its entries', (tester) async {
    await pump(tester, scale: 1.0);
    await tester.tap(find.text('${DateTime.now().day}').first);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Sen dzisiaj'), findsWidgets);
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(find.byType(CalendarScreen))).pop();
    await tester.pump(const Duration(milliseconds: 500));
    await unmount(tester);
  });

  for (final size in const [Size(360, 740), Size(411, 890)]) {
    for (final scale in const [1.0, 1.3]) {
      testWidgets('equal gaps top, under header and bottom at $size x$scale', (
        tester,
      ) async {
        await pump(tester, scale: scale, size: size);
        expect(tester.takeException(), isNull);
        final body = tester.getRect(find.byType(CalendarScreen));
        final header = tester.getRect(find.byKey(kMonthHeaderKey));
        final grid = tester.getRect(find.byKey(kMonthGridKey));
        final weekdays = tester.getRect(find.text('PN'));
        final top = header.top - body.top;
        final underHeader = weekdays.top - header.bottom;
        final bottom = body.bottom - grid.bottom;
        expect(top, closeTo(kMonthGap, 1));
        expect(bottom, closeTo(top, 1));
        expect(underHeader, closeTo(kMonthGap, 1));
        await unmount(tester);
      });
    }
  }

  for (final size in const [Size(360, 740), Size(411, 890)]) {
    for (final scale in const [1.0, 1.3]) {
      testWidgets('year view: equal gaps and full tiles at $size x$scale', (
        tester,
      ) async {
        await pump(tester, scale: scale, size: size);
        final monthTitle = DateFormat('LLLL yyyy', 'pl_PL')
            .format(DateTime(DateTime.now().year, DateTime.now().month))
            .toUpperCase();
        await tester.tap(find.text(monthTitle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.text('PN'), findsNothing); // month grid is gone

        final body = tester.getRect(find.byType(CalendarScreen));
        final header = tester.getRect(find.byKey(kYearHeaderKey));
        expect(header.top - body.top, closeTo(kMonthGap, 1));

        final tiles = [
          for (final name in kMonthNamesPl)
            tester.getRect(
              find
                  .ancestor(
                    of: find.text(name),
                    matching: find.byType(DecoratedBox),
                  )
                  .first,
            ),
        ];
        final top = tiles.map((r) => r.top).reduce(math.min);
        final bottom = tiles.map((r) => r.bottom).reduce(math.max);
        expect(top - header.bottom, closeTo(kMonthGap, 1));
        expect(body.bottom - bottom, closeTo(kMonthGap, 1));
        expect(tiles.first.left - body.left, closeTo(kYearGridPadding, 1));
        expect(body.right - tiles[3].right, closeTo(kYearGridPadding, 1));
        // 4 x 3 tiles share the area evenly (same size, same gaps).
        for (final r in tiles) {
          expect(r.width, closeTo(tiles.first.width, 1));
          expect(r.height, closeTo(tiles.first.height, 1));
        }
        // Tiles sit where the month grid shrinks to (animation end rect).
        for (var m = 1; m <= 12; m++) {
          final want = yearTileRect(Size(body.width, body.height), m);
          expect(tiles[m - 1].left, closeTo(want.left, 1));
          expect(tiles[m - 1].top - body.top, closeTo(want.top, 1));
          expect(tiles[m - 1].height, closeTo(want.height, 1));
        }
        await unmount(tester);
      });
    }
  }

  String monthTitle(DateTime m) =>
      DateFormat('LLLL yyyy', 'pl_PL').format(m).toUpperCase();

  testWidgets('month arrow slides to the next month and settles', (
    tester,
  ) async {
    await pump(tester, scale: 1.0);
    final now = DateTime.now();
    final next = DateTime(now.year, now.month + 1);
    await tester.tap(find.byTooltip('Następny miesiąc'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // mid-transition: both titles are in the tree and a page is dragged in
    expect(find.text(monthTitle(now)), findsOneWidget);
    expect(find.text(monthTitle(next)), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text(monthTitle(now)), findsNothing);
    expect(find.text(monthTitle(next)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  testWidgets('swiping the grid changes the month', (tester) async {
    await pump(tester, scale: 1.0);
    final now = DateTime.now();
    await tester.drag(find.byKey(kMonthGridKey), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(
      find.text(monthTitle(DateTime(now.year, now.month - 1))),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });

  testWidgets('reduced motion: the month changes at once', (tester) async {
    await pump(tester, scale: 1.0, reduceMotion: true);
    final now = DateTime.now();
    await tester.tap(find.byTooltip('Następny miesiąc'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text(monthTitle(DateTime(now.year, now.month + 1))),
      findsOneWidget,
    );
    expect(find.text(monthTitle(now)), findsNothing);
    await unmount(tester);
  });

  testWidgets('year arrow and swipe change the year', (tester) async {
    await pump(tester, scale: 1.0);
    final now = DateTime.now();
    await tester.tap(find.text(monthTitle(DateTime(now.year, now.month))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('Następny rok'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('${now.year + 1}'), findsWidgets);
    await tester.pumpAndSettle();
    expect(find.text('${now.year}'), findsNothing);
    expect(find.text('${now.year + 1}'), findsOneWidget);
    await tester.drag(find.byKey(kYearGridKey), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(find.text('${now.year}'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await unmount(tester);
  });
}
