import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/db/search_fold.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/search/search_screen.dart';

Future<int> _add(EntryRepository repo, String title, String text) =>
    repo.save(EntriesCompanion.insert(
        title: Value(title),
        body: Value(text),
        createdAt: DateTime(2026, 3, 1, 8)));

void main() {
  group('foldForSearch', () {
    test('maps Polish letters to plain ASCII and lower case', () {
      expect(foldForSearch('Łódź'), 'lodz');
      expect(foldForSearch('MAŁY Ąę'), 'maly ae');
      expect(foldForSearch('zażółć'), 'zazolc');
    });

    test('keeps the length of the text', () {
      const text = 'Śniła mi się Łąka';
      expect(foldForSearch(text).length, text.length);
    });
  });

  group('search with Polish letters', () {
    late AppDatabase db;
    late EntryRepository repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = EntryRepository(db);
    });
    tearDown(() => db.close());

    test('ł finds l and l finds ł, in titles and texts', () async {
      final lodz = await _add(repo, 'Łódź', 'Jechałem do Łodzi');
      final laka = await _add(repo, 'Inny', 'łąka pełna kwiatów');
      final maly = await _add(repo, 'Mały', 'Mały kot');

      Future<List<int>> ids(String q) async =>
          (await repo.search(q)).map((e) => e.id).toList();

      expect(await ids('lodz'), [lodz]);
      expect(await ids('łódź'), [lodz]);
      expect(await ids('ŁÓDŹ'), [lodz]);
      expect(await ids('laka'), [laka]);
      expect(await ids('łąka'), [laka]);
      expect(await ids('maly'), [maly]);
      expect(await ids('mały'), [maly]);
      expect((await ids('ł')).toSet(), {lodz, laka});
      expect(await ids('lodzi'), [lodz]);
    });

    test('an entry edited to contain ł is found by the plain form', () async {
      final id = await _add(repo, 'Sen', 'nic');
      final e = (await repo.getEntry(id))!;
      await repo.save(EntriesCompanion(
          id: Value(id),
          body: const Value('Płynąłem łodzią'),
          createdAt: Value(e.createdAt)));
      expect((await repo.search('plynalem')).map((e) => e.id), [id]);
      expect((await repo.search('łodzia')).map((e) => e.id), [id]);
    });
  });

  group('search snippet with Polish letters', () {
    test('finds the match with the plain form and returns the original text',
        () {
      final s = searchSnippet('Śniło mi się Łódź w nocy', 'lodz');
      expect(s, isNotNull);
      expect(s!.match, 'Łódź');
      expect(s.before, 'Śniło mi się ');
    });
  });

  test('v1 index (raw text, external content) is rebuilt on upgrade',
      () async {
    final dir = await Directory.systemTemp.createTemp('lucid_fts_');
    final path = '${dir.path}/lucid_v2.sqlite';
    late AppDatabase db;
    try {
      // Build the current schema, then turn it into a v1 file: old external
      // content index, old triggers, user_version 1.
      db = AppDatabase(NativeDatabase(File(path)));
      final repo = EntryRepository(db);
      final id = await _add(repo, 'Łódź', 'Śniła o Łące');
      await db.customStatement('DROP TRIGGER entries_ai');
      await db.customStatement('DROP TRIGGER entries_ad');
      await db.customStatement('DROP TRIGGER entries_au');
      await db.customStatement('DROP TABLE entries_fts');
      await db.customStatement('''
CREATE VIRTUAL TABLE entries_fts USING fts5(
  title, text,
  content='entries', content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
)''');
      await db.customStatement('''
CREATE TRIGGER entries_ai AFTER INSERT ON entries BEGIN
  INSERT INTO entries_fts(rowid, title, text) VALUES (new.id, new.title, new.text);
END''');
      await db.customStatement('''
CREATE TRIGGER entries_ad AFTER DELETE ON entries BEGIN
  INSERT INTO entries_fts(entries_fts, rowid, title, text) VALUES ('delete', old.id, old.title, old.text);
END''');
      await db.customStatement('''
CREATE TRIGGER entries_au AFTER UPDATE ON entries BEGIN
  INSERT INTO entries_fts(entries_fts, rowid, title, text) VALUES ('delete', old.id, old.title, old.text);
  INSERT INTO entries_fts(rowid, title, text) VALUES (new.id, new.title, new.text);
END''');
      await db.customStatement(
          "INSERT INTO entries_fts(entries_fts) VALUES ('rebuild')");
      await db.customStatement('PRAGMA user_version = 1');
      await db.close();

      // Opening it runs the v2 migration.
      db = AppDatabase(NativeDatabase(File(path)));
      final upgraded = EntryRepository(db);
      expect((await upgraded.search('lodz')).map((e) => e.id), [id]);
      expect((await upgraded.search('lace')).map((e) => e.id), [id]);
      expect((await upgraded.search('laka')), isEmpty);
      final version = await db
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(version.read<int>('user_version'), 4);

      // New writes after the upgrade are indexed too.
      final newId = await _add(upgraded, 'Ląd', 'Mały');
      expect((await upgraded.search('lad')).map((e) => e.id), [newId]);
    } finally {
      await db.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {
        // A locked temp file is not a test failure.
      }
    }
  });
}
