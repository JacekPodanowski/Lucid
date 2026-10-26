import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';

/// Text commands in the new database (see `entryRepositoryV2Provider`).
final commandRepositoryV2Provider = Provider<CommandRepository>(
  (ref) => CommandRepository(ref.watch(appDatabaseProvider)),
);

class CommandRepository {
  CommandRepository(this._db);

  final AppDatabase _db;

  Stream<List<Command>> watchAll() => _db.select(_db.commands).watch();

  Future<List<Command>> enabled() =>
      (_db.select(_db.commands)..where((c) => c.isEnabled.equals(true))).get();

  Future<int> save(CommandsCompanion command) =>
      _db.into(_db.commands).insertOnConflictUpdate(command);

  Future<void> delete(int id) =>
      (_db.delete(_db.commands)..where((c) => c.id.equals(id))).go();
}
