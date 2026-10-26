import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/calendar/calendar_screen.dart';
import 'package:lucid/features/calendar/moon_icon.dart';
import 'package:lucid/features/journal/entry_card.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/utils/moon_phase.dart';

/// Decorations of the original app restored in the new journal and calendar.

const _purple = Color(0xFF8E2DE2);

Entry _entry({bool favorite = false, bool edited = false, String? audio = 'a.m4a'}) =>
    Entry(
      id: 1,
      title: 'Lot',
      body: 'Latałem nad miastem.',
      audioFileName: audio,
      durationMs: audio == null ? 0 : 83000,
      createdAt: DateTime(2026, 10, 16, 8, 42),
      categoryId: null,
      peaks: Uint8List.fromList(List.filled(100, 120)),
      transcriptState: TranscriptState.none,
      transcriptError: null,
      isFavorite: favorite,
      isEdited: edited,
      audioMissing: false,
    );

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData.dark(),
  home: Scaffold(
    body: Padding(padding: const EdgeInsets.all(16), child: child),
  ),
);

/// First day of October 2026 with [event], or with no moon event.
DateTime _dayWith(MoonEvent event) {
  for (var d = 1; d <= 31; d++) {
    final day = DateTime(2026, 10, d);
    if (MoonPhase.getEvent(day) == event) return day;
  }
  throw StateError('no $event in October 2026');
}

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  group('card', () {
    testWidgets('time row under the waveform: 0:00 and the length', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(), categoryColor: _purple)),
      );
      expect(find.text('0:00'), findsOneWidget);
      expect(find.text('1:23'), findsOneWidget);
    });

    testWidgets('the playing card shows its live position', (tester) async {
      final position = ValueNotifier(const Duration(seconds: 7));
      addTearDown(position.dispose);
      await tester.pumpWidget(
        _wrap(
          EntryCard(
            entry: _entry(),
            categoryColor: _purple,
            playback: CardPlayback.playing,
            position: position,
          ),
        ),
      );
      expect(find.text('0:07'), findsOneWidget);
      position.value = const Duration(seconds: 65);
      await tester.pump();
      expect(find.text('1:05'), findsOneWidget);
    });

    testWidgets('EDYTOWANO tag only for an edited entry', (tester) async {
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(), categoryColor: _purple)),
      );
      expect(find.text('EDYTOWANO'), findsNothing);
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(edited: true), categoryColor: _purple)),
      );
      expect(find.text('EDYTOWANO'), findsOneWidget);
    });

    testWidgets('play button is tinted with the category colour', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(), categoryColor: _purple, onPlay: () {})),
      );
      final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      );
      final bg = button.style?.backgroundColor?.resolve({});
      expect(bg, _purple.withValues(alpha: 0.2));
      expect(button.style?.foregroundColor?.resolve({}), _purple);
    });

    testWidgets('hairline border around the card', (tester) async {
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(), categoryColor: _purple)),
      );
      final material = tester.widget<Material>(
        find
            .descendant(of: find.byType(EntryCard), matching: find.byType(Material))
            .first,
      );
      final shape = material.shape! as RoundedRectangleBorder;
      expect(shape.side.color, Colors.white.withValues(alpha: 0.05));
    });

    testWidgets('heart: outline, filled in the category colour, tap toggles', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        _wrap(
          EntryCard(
            entry: _entry(),
            categoryColor: _purple,
            onFavorite: () => taps++,
          ),
        ),
      );
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      await tester.tap(find.byTooltip('Dodaj do ulubionych'));
      expect(taps, 1);

      await tester.pumpWidget(
        _wrap(
          EntryCard(
            entry: _entry(favorite: true),
            categoryColor: _purple,
            onFavorite: () {},
          ),
        ),
      );
      final icon = tester.widget<Icon>(find.byIcon(Icons.favorite_rounded));
      expect(icon.color, _purple);
    });

    testWidgets('text-only card has no waveform and no time row', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(EntryCard(entry: _entry(audio: null), categoryColor: _purple)),
      );
      expect(find.byType(EntryWaveform), findsNothing);
      expect(find.text('0:00'), findsNothing);
    });
  });

  group('day header', () {
    final now = DateTime(2026, 10, 16, 21);

    test('Dzisiaj, Wczoraj, weekday and date, year when not this year', () {
      expect(DayHeader.label(DateTime(2026, 10, 16), now), 'DZISIAJ');
      expect(DayHeader.label(DateTime(2026, 10, 15, 23), now), 'WCZORAJ');
      expect(
        DayHeader.label(DateTime(2026, 10, 12), now),
        'PONIEDZIAŁEK, 12 PAŹDZIERNIKA',
      );
      expect(
        DayHeader.label(DateTime(2025, 3, 1), now),
        'SOBOTA, 1 MARCA 2025',
      );
    });

    testWidgets('moon mark on a full moon day, nothing on a plain day', (
      tester,
    ) async {
      final full = _dayWith(MoonEvent.fullMoon);
      await tester.pumpWidget(_wrap(DayHeader(day: full, now: now)));
      expect(
        find.descendant(
          of: find.byType(MoonIcon),
          matching: find.byType(CustomPaint),
        ),
        findsOneWidget,
      );
      expect(find.byType(Divider), findsOneWidget);

      await tester.pumpWidget(
        _wrap(DayHeader(day: _dayWith(MoonEvent.none), now: now)),
      );
      expect(
        find.descendant(
          of: find.byType(MoonIcon),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
    });
  });

  group('calendar day cell', () {
    const red = Color(0xFFFF0000);
    const blue = Color(0xFF0000FF);

    test('an empty day is the plain surface', () {
      final look = dayCellLook(const [], 1000);
      expect(look.gradient, isNull);
      expect(look.glow, isNull);
      expect(look.color, isNotNull);
    });

    test('one entry: its category colour, darker on a short day', () {
      final short = dayCellLook(const [(color: red, durationMs: 100)], 1000);
      final longest = dayCellLook(const [(color: red, durationMs: 1000)], 1000);
      expect(short.gradient, isNull);
      expect(
        HSLColor.fromColor(short.color!).hue,
        closeTo(HSLColor.fromColor(red).hue, 0.5),
      );
      expect(
        HSLColor.fromColor(short.color!).lightness,
        lessThan(HSLColor.fromColor(longest.color!).lightness),
      );
      expect(HSLColor.fromColor(longest.color!).lightness, closeTo(0.5, 0.01));
    });

    test('several entries: bands top to bottom sized by length', () {
      final look = dayCellLook(
        const [(color: red, durationMs: 300), (color: blue, durationMs: 100)],
        1000,
      );
      final g = look.gradient! as LinearGradient;
      expect(g.colors, hasLength(2));
      expect(g.stops!.first, closeTo(0.1 + 0.75 * 0.8, 1e-9));
      expect(g.stops!.last, 1.0);
      expect(g.begin, Alignment.topCenter);
    });

    test('glow only on the longest days (over 85 %)', () {
      expect(dayCellLook(const [(color: red, durationMs: 800)], 1000).glow, isNull);
      final glow = dayCellLook(const [(color: red, durationMs: 1000)], 1000).glow;
      expect(glow, hasLength(1));
      final multi = dayCellLook(
        const [(color: red, durationMs: 500), (color: blue, durationMs: 500)],
        1000,
      ).glow;
      expect(multi, hasLength(2));
    });

    test('text-only month (no recordings): no glow on every day', () {
      expect(dayCellLook(const [(color: red, durationMs: 0)], 0).glow, isNull);
    });

    testWidgets('category legend lists the categories', (tester) async {
      await tester.pumpWidget(
        _wrap(
          CategoryLegend(
            categories: [
              Category(id: 1, name: 'Sen', colorHex: '#8E2DE2'),
              Category(id: 2, name: 'Myśl', colorHex: '#00FF00'),
            ],
          ),
        ),
      );
      expect(find.text('SEN'), findsOneWidget);
      expect(find.text('MYŚL'), findsOneWidget);
    });
  });

  group('watchDayMarks', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('per day, oldest first, with category colour and length', () async {
      final repo = EntryRepository(db);
      final cat = await db
          .into(db.categories)
          .insert(
            CategoriesCompanion.insert(
              name: 'Test',
              colorHex: const Value('#112233'),
            ),
          );
      Future<void> add(DateTime at, int ms, {int? category}) => db
          .into(db.entries)
          .insert(
            EntriesCompanion.insert(
              createdAt: at,
              durationMs: Value(ms),
              categoryId: Value(category),
            ),
          );
      await add(DateTime(2026, 10, 3, 22), 500);
      await add(DateTime(2026, 10, 3, 7), 2000, category: cat);
      await add(DateTime(2026, 10, 5, 7), 100);
      await add(DateTime(2026, 11, 1, 7), 100); // next month

      final marks = await repo.watchDayMarks(DateTime(2026, 10)).first;
      expect(marks.keys, unorderedEquals([DateTime(2026, 10, 3), DateTime(2026, 10, 5)]));
      expect(marks[DateTime(2026, 10, 3)], [
        (hex: '#112233', durationMs: 2000),
        (hex: '#8E2DE2', durationMs: 500),
      ]);
    });
  });
}
