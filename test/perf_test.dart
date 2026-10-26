import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';

void main() {
  test('entries are indexed by created_at', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final rows = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND name = 'idx_entries_created_at'",
        )
        .get();
    expect(rows, hasLength(1));
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN SELECT * FROM entries '
          'ORDER BY created_at DESC LIMIT 1',
        )
        .get();
    expect(plan.map((r) => r.data['detail']).join(' '), contains('idx_entries_created_at'));
  });

  test('speech models are not bundled and Outfit is', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('assets/models')));
    expect(pubspec, contains('assets/google_fonts/'));
    for (final w in [
      'ExtraLight', 'Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold', 'Black',
    ]) {
      expect(File('assets/google_fonts/Outfit-$w.ttf').existsSync(), isTrue, reason: w);
    }
  });
}
