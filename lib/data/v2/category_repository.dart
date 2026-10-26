import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';

/// Categories in the new database (see `entryRepositoryV2Provider`).
final categoryRepositoryV2Provider = Provider<CategoryRepository>(
  (ref) => CategoryRepository(ref.watch(appDatabaseProvider)),
);

class CategoryRepository {
  CategoryRepository(this._db);

  final AppDatabase _db;

  Stream<List<Category>> watchAll() => (_db.select(_db.categories)
        ..orderBy([(c) => OrderingTerm.asc(c.name)]))
      .watch();

  Future<int> save(CategoriesCompanion category) =>
      _db.into(_db.categories).insertOnConflictUpdate(category);

  /// Deletes the category; entries that used it become uncategorised.
  Future<void> delete(int id) => _db.transaction(() async {
        await (_db.update(_db.entries)..where((e) => e.categoryId.equals(id)))
            .write(const EntriesCompanion(categoryId: Value(null)));
        await (_db.delete(_db.categories)..where((c) => c.id.equals(id))).go();
      });
}
