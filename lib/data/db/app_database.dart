import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'tables.dart';

export 'tables.dart';

part 'app_database.g.dart';

/// The app database, opened once per provider scope and closed with it.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase.open();
  ref.onDispose(db.close);
  return db;
});

/// One category of the app's fixed set. [legacyNames] are older names that
/// are renamed to [name] (the row keeps its id and entries).
class CategoryDef {
  const CategoryDef(this.name, this.colorHex, [this.legacyNames = const []]);
  final String name;
  final String colorHex;
  final List<String> legacyNames;
}

/// The category set (owner 2026-10-17). Colours are chosen to stay readable
/// on the black UI: they drive card glow, calendar cells and the waveform.
const kCategorySet = <CategoryDef>[
  CategoryDef('Sen', '#8E2DE2'),
  CategoryDef('Złote Myśli', '#FFC83D'),
  CategoryDef('Mistyczne', '#FFFFFF'),
  CategoryDef('Dziennik', '#E8D9A8', ['Zapiski', 'Zapisy']),
  CategoryDef('Wdzięczność', '#36A547'),
];

/// Maps a category name from an old backup to the current set (legacy names
/// become their new name; unknown names are returned unchanged).
String canonicalCategoryName(String name) {
  final lower = name.toLowerCase();
  for (final def in kCategorySet) {
    if (def.name.toLowerCase() == lower) return def.name;
    for (final old in def.legacyNames) {
      if (old.toLowerCase() == lower) return def.name;
    }
  }
  return name;
}

/// Colour of a category of the set, or null for a custom category.
String? canonicalCategoryColor(String name) {
  for (final def in kCategorySet) {
    if (def.name == name) return def.colorHex;
  }
  return null;
}

@DriftDatabase(tables: [Entries, Categories, Commands])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  /// Opens the on-device database file (`lucid_v2.sqlite`).
  factory AppDatabase.open() =>
      AppDatabase(driftDatabase(name: 'lucid_v2'));

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createSearch();
          await _seed();
        },
        onUpgrade: (m, from, to) async {
          // v1 indexed the raw text; FTS5 cannot fold 'ł', so v2 rebuilds the
          // index from a folded copy. The index is derived data: nothing is lost.
          if (from < 2) await rebuildSearchIndex();
          // v3: the new category set (T-44).
          if (from < 3) await applyCategorySet();
          // v4: Wdzięczność green a little more vivid (same set, new colour).
          if (from < 4) await applyCategorySet();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
          // NOTE Opus 1 (T-11): the quality job writes from a WorkManager
          // engine while the app may be open: wait for a lock, don't fail.
          await customStatement('PRAGMA busy_timeout = 5000');
          // Every journal page, day query, calendar month and stats query
          // filters or sorts by created_at: without this they scan the table.
          await customStatement('CREATE INDEX IF NOT EXISTS '
              'idx_entries_created_at ON entries(created_at)');
        },
      );

  /// SQL that maps Polish 'ł' to 'l' (it has no Unicode decomposition, so the
  /// FTS tokenizer cannot remove its stroke). The tokenizer folds other accents.
  static String _foldSql(String column) =>
      "replace(replace($column, 'ł', 'l'), 'Ł', 'L')";

  /// FTS5 index over folded title and text. It is a standalone table (not
  /// external content) that keeps its own folded copy, kept in sync by
  /// triggers. `remove_diacritics 2` folds case and accents.
  Future<void> _createSearch() async {
    await customStatement('''
CREATE VIRTUAL TABLE entries_fts USING fts5(
  title, text,
  tokenize='unicode61 remove_diacritics 2'
)''');
    await customStatement('''
CREATE TRIGGER entries_ai AFTER INSERT ON entries BEGIN
  INSERT INTO entries_fts(rowid, title, text)
  VALUES (new.id, ${_foldSql('new.title')}, ${_foldSql('new.text')});
END''');
    await customStatement('''
CREATE TRIGGER entries_ad AFTER DELETE ON entries BEGIN
  DELETE FROM entries_fts WHERE rowid = old.id;
END''');
    await customStatement('''
CREATE TRIGGER entries_au AFTER UPDATE OF title, text ON entries BEGIN
  DELETE FROM entries_fts WHERE rowid = old.id;
  INSERT INTO entries_fts(rowid, title, text)
  VALUES (new.id, ${_foldSql('new.title')}, ${_foldSql('new.text')});
END''');
  }

  /// Drops and rebuilds the search index from the entries table. Used by the
  /// v2 migration; safe to run again.
  Future<void> rebuildSearchIndex() async {
    await customStatement('DROP TRIGGER IF EXISTS entries_ai');
    await customStatement('DROP TRIGGER IF EXISTS entries_ad');
    await customStatement('DROP TRIGGER IF EXISTS entries_au');
    await customStatement('DROP TABLE IF EXISTS entries_fts');
    await _createSearch();
    await customStatement('INSERT INTO entries_fts(rowid, title, text) '
        'SELECT id, ${_foldSql('title')}, ${_foldSql('text')} FROM entries');
  }

  /// Renames, recolours and adds the categories of [kCategorySet]. Never
  /// deletes a category that has entries: a legacy name whose canonical
  /// category already exists is merged (entries moved, then the empty row
  /// dropped). Safe to run again.
  Future<void> applyCategorySet() => transaction(() async {
        final rows = await select(categories).get();
        Category? find(String name) {
          for (final c in rows) {
            if (c.name.toLowerCase() == name.toLowerCase()) return c;
          }
          return null;
        }

        for (final def in kCategorySet) {
          var row = find(def.name);
          if (row == null) {
            for (final old in def.legacyNames) {
              final legacy = find(old);
              if (legacy == null) continue;
              // Rename in place: same id, so its entries keep the category.
              await (update(categories)..where((c) => c.id.equals(legacy.id)))
                  .write(CategoriesCompanion(name: Value(def.name)));
              row = legacy;
              break;
            }
          } else {
            for (final old in def.legacyNames) {
              final legacy = find(old);
              if (legacy == null || legacy.id == row.id) continue;
              await (update(entries)..where((e) => e.categoryId.equals(legacy.id)))
                  .write(EntriesCompanion(categoryId: Value(row.id)));
              await (delete(categories)..where((c) => c.id.equals(legacy.id))).go();
            }
          }
          if (row == null) {
            await into(categories).insert(CategoriesCompanion.insert(
                name: def.name, colorHex: Value(def.colorHex)));
          } else {
            await (update(categories)..where((c) => c.id.equals(row!.id)))
                .write(CategoriesCompanion(colorHex: Value(def.colorHex)));
          }
        }
      });

  Future<void> _seed() async {
    await applyCategorySet();
    await into(commands).insert(
      CommandsCompanion.insert(
        title: 'Nowa linia',
        inputs: const Value('["nowa linia,","nowa linia.","nowa linia "]'),
        // Same literal as the old Isar seed (command_service expands it).
        output: const Value(r'\n\n'),
      ),
    );
  }
}
