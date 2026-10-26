import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../db/search_fold.dart';

/// Journal entries in the new database. Named V2 because the old Isar
/// `entryRepositoryProvider` still exists until T-19.
final entryRepositoryV2Provider = Provider<EntryRepository>(
  (ref) => EntryRepository(ref.watch(appDatabaseProvider)),
);

/// Access to journal entries (new drift database; old Isar code stays until T-14).
class EntryRepository {
  EntryRepository(this._db);

  final AppDatabase _db;

  /// Entries of one calendar day (local time), newest first. With
  /// [onlyFavorites] only starred entries.
  Stream<List<Entry>> watchDay(
    DateTime day, {
    bool onlyFavorites = false,
    int? categoryId,
  }) {
    final start = DateTime(day.year, day.month, day.day);
    final end = DateTime(day.year, day.month, day.day + 1);
    final q = _db.select(_db.entries)
      ..where((e) => e.createdAt.isBiggerOrEqualValue(start))
      ..where((e) => e.createdAt.isSmallerThanValue(end))
      ..where((e) => onlyFavorites ? e.isFavorite.equals(true) : const Constant(true))
      ..where((e) => categoryId == null ? const Constant(true) : e.categoryId.equals(categoryId))
      ..orderBy([(e) => OrderingTerm.desc(e.createdAt)]);
    return q.watch();
  }

  /// Latest day strictly before [before] that has entries (null if none).
  /// Lets the list page by day: ask for the next older day when scrolling.
  /// With [onlyFavorites] only days that have a starred entry count.
  Future<DateTime?> previousDayWithEntries(
    DateTime before, {
    bool onlyFavorites = false,
    int? categoryId,
  }) async {
    final start = DateTime(before.year, before.month, before.day);
    final q = _db.select(_db.entries)
      ..where((e) => e.createdAt.isSmallerThanValue(start))
      ..where((e) => onlyFavorites ? e.isFavorite.equals(true) : const Constant(true))
      ..where((e) => categoryId == null ? const Constant(true) : e.categoryId.equals(categoryId))
      ..orderBy([(e) => OrderingTerm.desc(e.createdAt)])
      ..limit(1);
    final row = await q.getSingleOrNull();
    if (row == null) return null;
    final d = row.createdAt;
    return DateTime(d.year, d.month, d.day);
  }

  Stream<Entry?> watchEntry(int id) =>
      (_db.select(_db.entries)..where((e) => e.id.equals(id)))
          .watchSingleOrNull();

  Future<Entry?> getEntry(int id) =>
      (_db.select(_db.entries)..where((e) => e.id.equals(id)))
          .getSingleOrNull();

  /// Full-text search over title and text (accent- and case-insensitive,
  /// every word is a prefix match, all words must match). Best match first.
  Future<List<Entry>> search(String query, {int limit = 100}) async {
    final match = buildMatchQuery(query);
    if (match == null) return const [];
    final rows = await _db.customSelect(
      'SELECT e.* FROM entries e '
      'JOIN entries_fts ON entries_fts.rowid = e.id '
      'WHERE entries_fts MATCH ?1 '
      'ORDER BY rank, e.created_at DESC LIMIT ?2',
      variables: [Variable<String>(match), Variable<int>(limit)],
      readsFrom: {_db.entries},
    ).get();
    return rows.map((r) => _db.entries.map(r.data)).toList();
  }

  /// Number of entries per day in the month of [month], keyed by the day
  /// at midnight (local). Days without entries are absent.
  Future<Map<DateTime, int>> countsByDay(DateTime month) =>
      watchCountsByDay(month).first;

  /// The same counts, live: emits again when entries change (calendar heatmap).
  Stream<Map<DateTime, int>> watchCountsByDay(DateTime month) {
    final start = DateTime(month.year, month.month);
    final end = DateTime(month.year, month.month + 1);
    final q = _db.selectOnly(_db.entries)
      ..addColumns([_db.entries.createdAt])
      ..where(_db.entries.createdAt.isBiggerOrEqualValue(start))
      ..where(_db.entries.createdAt.isSmallerThanValue(end));
    return q.watch().map((rows) {
      final counts = <DateTime, int>{};
      for (final r in rows) {
        final d = r.read(_db.entries.createdAt)!;
        final key = DateTime(d.year, d.month, d.day);
        counts[key] = (counts[key] ?? 0) + 1;
      }
      return counts;
    });
  }

  /// Month heatmap, live: day (local midnight) -> its entries, oldest first,
  /// as (category colour hex, recording length in ms). Entries without a
  /// category use the default purple. Reads three columns, never peaks or text.
  Stream<Map<DateTime, List<({String hex, int durationMs})>>> watchDayMarks(
    DateTime month,
  ) {
    final start = DateTime(month.year, month.month);
    final end = DateTime(month.year, month.month + 1);
    final q = _db.selectOnly(_db.entries).join([
      leftOuterJoin(_db.categories,
          _db.categories.id.equalsExp(_db.entries.categoryId)),
    ])
      ..addColumns([
        _db.entries.createdAt,
        _db.entries.durationMs,
        _db.categories.colorHex,
      ])
      ..where(_db.entries.createdAt.isBiggerOrEqualValue(start))
      ..where(_db.entries.createdAt.isSmallerThanValue(end))
      ..orderBy([OrderingTerm.asc(_db.entries.createdAt)]);
    return q.watch().map((rows) {
      final out = <DateTime, List<({String hex, int durationMs})>>{};
      for (final r in rows) {
        final d = r.read(_db.entries.createdAt)!;
        final key = DateTime(d.year, d.month, d.day);
        out.putIfAbsent(key, () => []).add((
          hex: r.read(_db.categories.colorHex) ?? '#8E2DE2',
          durationMs: r.read(_db.entries.durationMs) ?? 0,
        ));
      }
      return out;
    });
  }

  /// Year overview, live: month (1..12) -> category colour (hex) -> number of
  /// entries. Entries without a category count under the default purple.
  Stream<Map<int, Map<String, int>>> watchColorCountsByMonth(int year) {
    final start = DateTime(year);
    final end = DateTime(year + 1);
    // Only two columns: never load text or peaks for the year overview.
    final q = _db.selectOnly(_db.entries).join([
      leftOuterJoin(_db.categories,
          _db.categories.id.equalsExp(_db.entries.categoryId)),
    ])
      ..addColumns([_db.entries.createdAt, _db.categories.colorHex])
      ..where(_db.entries.createdAt.isBiggerOrEqualValue(start))
      ..where(_db.entries.createdAt.isSmallerThanValue(end));
    return q.watch().map((rows) {
      final out = <int, Map<String, int>>{};
      for (final r in rows) {
        final month = r.read(_db.entries.createdAt)!.month;
        final hex = r.read(_db.categories.colorHex) ?? '#8E2DE2';
        final m = out.putIfAbsent(month, () => <String, int>{});
        m[hex] = (m[hex] ?? 0) + 1;
      }
      return out;
    });
  }

  /// Numbers for the statistics screen (T-33), live. Everything is computed by
  /// SQL aggregates; entries are never loaded. [now] is only for tests.
  Stream<StatsData> watchStats({DateTime? now}) {
    return _db
        .customSelect(
          'SELECT COUNT(*) AS c FROM entries',
          readsFrom: {_db.entries, _db.categories},
        )
        .watch()
        .asyncMap((_) => _loadStats(now ?? DateTime.now()));
  }

  Future<StatsData> _loadStats(DateTime now) async {
    int secs(DateTime d) => d.millisecondsSinceEpoch ~/ 1000;
    final monthStart = DateTime(now.year, now.month);
    final yearStart = DateTime(now.year);
    final firstMonth = DateTime(now.year, now.month - 11);
    const hasText = "length(trim(replace(replace(text, char(10), ' '), char(13), ' '))) > 0";
    const words =
        "CASE WHEN $hasText THEN length(trim(replace(replace(text, char(10), ' '), char(13), ' '))) "
        "- length(replace(replace(replace(trim(replace(replace(text, char(10), ' '), char(13), ' ')), ' ', ''), char(10), ''), char(13), '')) + 1 ELSE 0 END";

    final t = (await _db.customSelect(
      'SELECT COUNT(*) AS total, '
      'COALESCE(SUM(created_at >= ?1), 0) AS this_month, '
      'COALESCE(SUM(created_at >= ?2), 0) AS this_year, '
      'COALESCE(SUM(duration_ms), 0) AS duration_ms, '
      'COALESCE(SUM(CASE WHEN $hasText THEN 1 ELSE 0 END), 0) AS with_text, '
      'COALESCE(SUM($words), 0) AS words '
      'FROM entries',
      variables: [
        Variable<int>(secs(monthStart)),
        Variable<int>(secs(yearStart)),
      ],
      readsFrom: {_db.entries},
    ).getSingle())
        .data;

    final monthRows = await _db.customSelect(
      "SELECT strftime('%Y-%m', created_at, 'unixepoch', 'localtime') AS ym, "
      'COUNT(*) AS c FROM entries WHERE created_at >= ?1 GROUP BY ym',
      variables: [Variable<int>(secs(firstMonth))],
      readsFrom: {_db.entries},
    ).get();
    final byYm = {for (final r in monthRows) r.read<String>('ym'): r.read<int>('c')};
    final perMonth = <MonthCount>[
      for (var i = 0; i < 12; i++)
        () {
          final m = DateTime(firstMonth.year, firstMonth.month + i);
          final key = '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';
          return MonthCount(m, byYm[key] ?? 0);
        }(),
    ];

    final catRows = await _db.customSelect(
      'SELECT c.name AS name, c.color_hex AS color, COUNT(*) AS n '
      'FROM entries e JOIN categories c ON c.id = e.category_id '
      'GROUP BY c.id ORDER BY n DESC, c.name LIMIT 5',
      readsFrom: {_db.entries, _db.categories},
    ).get();

    final wdRows = await _db.customSelect(
      "SELECT CAST(strftime('%w', created_at, 'unixepoch', 'localtime') AS INTEGER) AS wd, "
      'COUNT(*) AS n FROM entries GROUP BY wd ORDER BY n DESC, wd LIMIT 1',
      readsFrom: {_db.entries},
    ).get();
    int? busiest;
    if (wdRows.isNotEmpty) {
      final wd = wdRows.first.read<int>('wd'); // 0 = Sunday
      busiest = wd == 0 ? DateTime.sunday : wd;
    }

    return StatsData(
      total: t['total'] as int,
      thisMonth: t['this_month'] as int,
      thisYear: t['this_year'] as int,
      totalDuration: Duration(milliseconds: t['duration_ms'] as int),
      withText: t['with_text'] as int,
      totalWords: t['words'] as int,
      perMonth: perMonth,
      topCategories: [
        for (final r in catRows)
          CategoryCount(
            r.read<String>('name'),
            r.read<String>('color'),
            r.read<int>('n'),
          ),
      ],
      busiestWeekday: busiest,
    );
  }

  /// Inserts (no id) or updates (id set); returns the row id.
  Future<int> save(EntriesCompanion entry) =>
      _db.into(_db.entries).insertOnConflictUpdate(entry);

  Future<void> delete(int id) =>
      (_db.delete(_db.entries)..where((e) => e.id.equals(id))).go();

  /// NOTE Sonnet 12 (T-57): bulk actions of the journal selection mode.
  /// Sets the category of all [ids] in one transaction ([categoryId] null =
  /// uncategorised). Returns how many rows changed.
  Future<int> setCategoryMany(Iterable<int> ids, int? categoryId) {
    final list = ids.toSet().toList();
    return _db.transaction(() async {
      var changed = 0;
      for (var i = 0; i < list.length; i += _chunk) {
        final part = list.sublist(i, (i + _chunk).clamp(0, list.length));
        changed += await (_db.update(_db.entries)
              ..where((e) => e.id.isIn(part)))
            .write(EntriesCompanion(categoryId: Value(categoryId)));
      }
      return changed;
    });
  }

  /// Deletes all [ids] in one transaction (all or nothing). Returns the audio
  /// file names that no remaining entry uses any more: only these may be
  /// deleted from storage by the caller, after this returns. A file still used
  /// by an entry outside [ids] is never in the list (see [audioInUse]).
  Future<List<String>> deleteMany(Iterable<int> ids) {
    final list = ids.toSet().toList();
    return _db.transaction(() async {
      final names = <String>{};
      for (var i = 0; i < list.length; i += _chunk) {
        final part = list.sublist(i, (i + _chunk).clamp(0, list.length));
        final rows = await (_db.selectOnly(_db.entries)
              ..addColumns([_db.entries.audioFileName])
              ..where(_db.entries.id.isIn(part)))
            .get();
        for (final r in rows) {
          final n = r.read(_db.entries.audioFileName);
          if (n != null) names.add(n);
        }
        await (_db.delete(_db.entries)..where((e) => e.id.isIn(part))).go();
      }
      final free = <String>[];
      for (final n in names) {
        // The rows are gone: any row left that points at the file uses it.
        if (!await audioInUse(n, exceptId: -1)) free.add(n);
      }
      return free;
    });
  }

  /// Live number of entries per category id (entries without one are left out).
  Stream<Map<int, int>> watchCategoryCounts() {
    final count = _db.entries.id.count();
    final q = _db.selectOnly(_db.entries)
      ..addColumns([_db.entries.categoryId, count])
      ..where(_db.entries.categoryId.isNotNull())
      ..groupBy([_db.entries.categoryId]);
    return q.watch().map((rows) => {
          for (final r in rows)
            r.read(_db.entries.categoryId)!: r.read(count) ?? 0,
        });
  }

  /// Ids of all entries on [days] (local days), for "select all". Reads the id
  /// column only.
  Future<List<int>> idsOfDays(
    Iterable<DateTime> days, {
    bool onlyFavorites = false,
    int? categoryId,
  }) async {
    final out = <int>[];
    for (final day in days) {
      final start = DateTime(day.year, day.month, day.day);
      final end = DateTime(day.year, day.month, day.day + 1);
      final rows = await (_db.selectOnly(_db.entries)
            ..addColumns([_db.entries.id])
            ..where(_db.entries.createdAt.isBiggerOrEqualValue(start) &
                _db.entries.createdAt.isSmallerThanValue(end))
            ..where(onlyFavorites
                ? _db.entries.isFavorite.equals(true)
                : const Constant(true))
            ..where(categoryId == null
                ? const Constant(true)
                : _db.entries.categoryId.equals(categoryId)))
          .get();
      out.addAll(rows.map((r) => r.read(_db.entries.id)!));
    }
    return out;
  }

  static const int _chunk = 500;

  /// True when an entry other than [exceptId] still points at [fileName]; its file
  /// must then not be deleted (T-50: never remove audio something else uses).
  Future<bool> audioInUse(String fileName, {required int exceptId}) async {
    final rows = await (_db.selectOnly(_db.entries)
          ..addColumns([_db.entries.id])
          ..where(_db.entries.audioFileName.equals(fileName) &
              _db.entries.id.equals(exceptId).not())
          ..limit(1))
        .get();
    return rows.isNotEmpty;
  }
}

/// Entries in one calendar month ([month] is the first day).
class MonthCount {
  const MonthCount(this.month, this.count);
  final DateTime month;
  final int count;
}

class CategoryCount {
  const CategoryCount(this.name, this.colorHex, this.count);
  final String name;
  final String colorHex;
  final int count;
}

/// Aggregates for the statistics screen (see [EntryRepository.watchStats]).
class StatsData {
  const StatsData({
    required this.total,
    required this.thisMonth,
    required this.thisYear,
    required this.totalDuration,
    required this.withText,
    required this.totalWords,
    required this.perMonth,
    required this.topCategories,
    required this.busiestWeekday,
  });

  final int total;
  final int thisMonth;
  final int thisYear;
  final Duration totalDuration;
  final int withText;
  final int totalWords;

  /// The last 12 months, oldest first, empty months included.
  final List<MonthCount> perMonth;
  final List<CategoryCount> topCategories;

  /// `DateTime.monday`..`DateTime.sunday`, null without entries.
  final int? busiestWeekday;

  Duration get averageDuration =>
      total == 0 ? Duration.zero : totalDuration ~/ total;
  int get averageWords => total == 0 ? 0 : (totalWords / total).round();
  int get withoutText => total - withText;
}

/// Turns user input into a safe FTS5 query: `"word1"* "word2"*`.
/// Returns null when nothing searchable remains.
String? buildMatchQuery(String input) {
  final words = foldForSearch(input)
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((w) => w.isNotEmpty);
  if (words.isEmpty) return null;
  return words.map((w) => '"$w"*').join(' ');
}
