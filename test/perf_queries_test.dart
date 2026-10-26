import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';

/// Micro benchmarks on 5000 entries in an in-memory database. The limits are
/// generous (a slow CI PC must pass); they catch a lost index or a full scan
/// that loads everything, not small drifts. Real timings print to the log.
void main() {
  late AppDatabase db;
  late EntryRepository repo;
  const n = 5000;

  setUpAll(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = EntryRepository(db);
    final first = DateTime(2020, 1, 1, 6);
    await db.batch((b) {
      b.insertAll(db.entries, [
        for (var i = 0; i < n; i++)
          EntriesCompanion.insert(
            title: Value('Sen $i'),
            body: Value('Latałem nad miastem numer $i i widziałem żółtą łódź'),
            createdAt: first.add(Duration(hours: i * 7)),
            isFavorite: Value(i % 10 == 0),
          ),
      ]);
    });
  });
  tearDownAll(() => db.close());

  Future<Duration> time(Future<void> Function() f) async {
    final w = Stopwatch()..start();
    await f();
    return w.elapsed;
  }

  test('one day, previous day, month and year queries stay fast', () async {
    final last = (await db.select(db.entries).get()).last.createdAt;
    final day = await time(() async {
      for (var i = 0; i < 20; i++) {
        await repo.watchDay(last.subtract(Duration(days: i))).first;
      }
    });
    final prev = await time(() async {
      var d = DateTime(last.year, last.month, last.day + 1);
      for (var i = 0; i < 20; i++) {
        d = (await repo.previousDayWithEntries(d))!;
      }
    });
    final month = await time(() => repo.watchDayMarks(last).first);
    final year = await time(() => repo.watchColorCountsByMonth(last.year).first);
    // ignore: avoid_print
    print('20x watchDay ${day.inMilliseconds} ms, 20x previousDay '
        '${prev.inMilliseconds} ms, month ${month.inMilliseconds} ms, '
        'year ${year.inMilliseconds} ms');
    expect(day.inMilliseconds, lessThan(1500));
    expect(prev.inMilliseconds, lessThan(1500));
    expect(month.inMilliseconds, lessThan(500));
    expect(year.inMilliseconds, lessThan(1000));
  });

  test('full-text search returns at most the limit, fast', () async {
    late List<Entry> hits;
    final t = await time(() async => hits = await repo.search('latal zolt'));
    // ignore: avoid_print
    print('search ${t.inMilliseconds} ms, ${hits.length} hits');
    expect(hits, hasLength(100));
    expect(t.inMilliseconds, lessThan(1000));
  });
}
