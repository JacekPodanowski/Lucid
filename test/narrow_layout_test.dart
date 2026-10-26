import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/core/theme.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/calendar_screen.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/search/search_screen.dart';
import 'package:lucid/features/settings/settings_screen.dart';
import 'package:lucid/features/stats/stats_screen.dart';

/// Every main screen on a 360 dp wide phone with the system font at 130 %:
/// nothing may overflow, and the small buttons keep 48 dp touch targets.
void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  Future<void> pumpScreen(
    WidgetTester tester,
    AppDatabase db,
    Widget screen,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: Scaffold(body: screen),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Drops the tree so the drift stream timers fire before the test ends.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 10));
  }

  Future<AppDatabase> seeded() async {
    final db = AppDatabase(NativeDatabase.memory());
    final repo = EntryRepository(db);
    final now = DateTime.now();
    await repo.save(
      EntriesCompanion.insert(
        title: const Value(
          'Bardzo długi tytuł snu o lataniu nad miastem pełnym zegarów',
        ),
        body: const Value(
          'Latałem nad miastem. Potem spadałem i znowu leciałem bez końca.',
        ),
        createdAt: now,
        isFavorite: const Value(true),
      ),
    );
    await repo.save(
      EntriesCompanion.insert(
        title: const Value('Drugi'),
        createdAt: now.subtract(const Duration(days: 1)),
      ),
    );
    return db;
  }

  for (final entry in <String, Widget>{
    'journal': const JournalScreen(),
    'calendar': const CalendarScreen(),
    'search': const SearchScreen(),
    'settings': const SettingsScreen(),
    'stats': const StatsScreen(),
  }.entries) {
    testWidgets('${entry.key} fits 360 dp at text scale 1.3', (tester) async {
      final db = await seeded();
      addTearDown(() => tester.runAsync(db.close));
      await pumpScreen(tester, db, entry.value);
      expect(tester.takeException(), isNull);
      await unmount(tester);
    });
  }

  testWidgets('journal: card buttons are at least 48 dp', (tester) async {
    final db = await seeded();
    addTearDown(() => tester.runAsync(db.close));
    await pumpScreen(tester, db, const JournalScreen());
    expect(find.byType(EntryCard), findsWidgets);
    for (final tip in ['Usuń z ulubionych', 'Dodaj do ulubionych']) {
      for (final e in find.byTooltip(tip).evaluate()) {
        final size = tester.getSize(find.byWidget(e.widget));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      }
    }
    await unmount(tester);
  });

  testWidgets('journal header shows the title and the wave picture', (
    tester,
  ) async {
    final db = await seeded();
    addTearDown(() => tester.runAsync(db.close));
    await pumpScreen(tester, db, const JournalScreen());
    expect(find.text('LUCID'), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image).first);
    final provider = image.image;
    expect(
      ((provider is ResizeImage ? provider.imageProvider : provider)
              as AssetImage)
          .assetName,
      'assets/images/logo2.jpeg',
    );
    await unmount(tester);
  });

  testWidgets('waveform: played part in the category colour, rest grey', (
    tester,
  ) async {
    const cat = Color(0xFF00AA55);
    final position = ValueNotifier(const Duration(seconds: 5));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 200,
            height: 40,
            child: EntryWaveform(
              peaks: Uint8List.fromList(List.filled(10, 200)),
              color: cat,
              duration: const Duration(seconds: 10),
              position: position,
            ),
          ),
        ),
      ),
    );
    final box = tester.renderObject(
      find.descendant(
        of: find.byType(EntryWaveform),
        matching: find.byType(CustomPaint),
      ).first,
    );
    expect(
      box,
      paints
        ..rrect(color: cat)
        ..rrect(color: cat)
        ..rrect(color: cat)
        ..rrect(color: cat)
        ..rrect(color: cat)
        ..rrect(color: kUnplayedWave),
    );
  });
}
