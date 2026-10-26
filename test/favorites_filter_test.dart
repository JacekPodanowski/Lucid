import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/journal/journal_screen.dart';
import 'package:lucid/features/journal/player_service.dart';

/// Repository stand-in: [previousDayWithEntries] answers from a fixed list,
/// honouring the favourites flag. Everything else is not used by the screen.
class _FakeRepo implements EntryRepository {
  _FakeRepo(this.days);

  /// Days (newest first) with a flag: has a favourite entry.
  final List<({DateTime day, bool favorite})> days;

  @override
  Future<DateTime?> previousDayWithEntries(
    DateTime before, {
    bool onlyFavorites = false,
    int? categoryId,
  }) async {
    for (final d in days) {
      if (d.day.isBefore(before) && (!onlyFavorites || d.favorite)) {
        return d.day;
      }
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SilentBackend implements PlayerBackend {
  @override
  Future<void> setSource(String uriOrPath) async {}
  @override
  void play() {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Duration? get duration => null;
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<bool> get completedStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Object> get errorStream => const Stream.empty();
}

Entry _entry(int id, DateTime at, {bool favorite = false}) => Entry(
  id: id,
  title: 'Sen $id',
  body: 'Treść snu $id',
  audioFileName: null,
  durationMs: 0,
  createdAt: at,
  categoryId: null,
  peaks: Uint8List(0),
  transcriptState: TranscriptState.none,
  transcriptError: null,
  isFavorite: favorite,
  isEdited: false,
  audioMissing: false,
);

void main() {
  setUpAll(() => initializeDateFormatting('pl_PL'));

  group('repository', () {
    late AppDatabase db;
    late EntryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = EntryRepository(db);
    });
    tearDown(() => db.close());

    Future<int> add(String title, DateTime at, {bool favorite = false}) =>
        repo.save(
          EntriesCompanion.insert(
            title: Value(title),
            createdAt: at,
            isFavorite: Value(favorite),
          ),
        );

    test('watchDay narrows to favourites', () async {
      await add('a', DateTime(2026, 5, 10, 7), favorite: true);
      await add('b', DateTime(2026, 5, 10, 9));
      await add('c', DateTime(2026, 5, 10, 12), favorite: true);
      final day = DateTime(2026, 5, 10);

      expect((await repo.watchDay(day).first).map((e) => e.title), [
        'c',
        'b',
        'a',
      ]);
      expect(
        (await repo.watchDay(day, onlyFavorites: true).first).map(
          (e) => e.title,
        ),
        ['c', 'a'],
      );
    });

    test('previousDayWithEntries skips days without a favourite', () async {
      await add('old fav', DateTime(2026, 5, 1, 7), favorite: true);
      await add('plain', DateTime(2026, 5, 10, 7));
      final before = DateTime(2026, 5, 20);

      expect(await repo.previousDayWithEntries(before), DateTime(2026, 5, 10));
      expect(
        await repo.previousDayWithEntries(before, onlyFavorites: true),
        DateTime(2026, 5, 1),
      );
      expect(
        await repo.previousDayWithEntries(
          DateTime(2026, 5, 1),
          onlyFavorites: true,
        ),
        isNull,
      );
    });
  });

  group('journal screen', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    Future<void> pump(
      WidgetTester tester, {
      required List<({DateTime day, bool favorite})> days,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            entryRepositoryV2Provider.overrideWithValue(_FakeRepo(days)),
            playerBackendFactoryProvider.overrideWithValue(
              () => _SilentBackend(),
            ),
            journalCategoriesProvider.overrideWith(
              (ref) => Stream.value(const <Category>[]),
            ),
            journalDayEntriesProvider.overrideWith((ref, day) {
              final only = ref.watch(journalOnlyFavoritesProvider);
              final entries = [
                for (final d in days)
                  if (d.day == day && (!only || d.favorite))
                    _entry(
                      d.day.millisecondsSinceEpoch ~/ 1000,
                      d.day.add(const Duration(hours: 8)),
                      favorite: d.favorite,
                    ),
              ];
              return Stream.value(entries);
            }),
          ],
          child: const MaterialApp(home: Scaffold(body: JournalScreen())),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('days far below the viewport are not built', (tester) async {
      await pump(
        tester,
        days: [
          for (var i = 0; i < 40; i++)
            (day: today.subtract(Duration(days: i)), favorite: false),
        ],
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      // 14 days per page are loaded, but only the visible ones are built.
      final built = find.textContaining('Treść snu').evaluate().length;
      expect(built, greaterThan(0));
      expect(built, lessThan(14));
    });

    testWidgets('the star filters the list and restores it', (tester) async {
      await pump(
        tester,
        days: [
          (day: today, favorite: false),
          (day: yesterday, favorite: true),
        ],
      );
      expect(find.textContaining('Treść snu'), findsNWidgets(2));

      await tester.tap(find.byTooltip('Tylko ulubione'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Treść snu'), findsOneWidget);
      expect(find.byTooltip('Pokaż wszystkie'), findsOneWidget);

      await tester.tap(find.byTooltip('Pokaż wszystkie'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Treść snu'), findsNWidgets(2));
    });

    testWidgets('no favourites shows Brak ulubionych, the star turns it off', (
      tester,
    ) async {
      await pump(
        tester,
        days: [
          (day: today, favorite: false),
          (day: yesterday, favorite: false),
        ],
      );
      expect(find.textContaining('Treść snu'), findsNWidgets(2));

      await tester.tap(find.byTooltip('Tylko ulubione'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('Brak ulubionych'), findsOneWidget);
      expect(find.textContaining('Treść snu'), findsNothing);

      await tester.tap(find.byTooltip('Pokaż wszystkie'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('Brak ulubionych'), findsNothing);
      expect(find.textContaining('Treść snu'), findsNWidgets(2));
    });
  });
}
