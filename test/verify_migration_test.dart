import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tools/verify_migration_core.dart';

// Fixture times: the file name carries the real recording time (epoch ms, UTC).
const _epochA = 1744185600000; // "Sen o morzu", 2 s, audio lucid_<epoch>.wav
const _epochB = 1744272000000; // "Las", 3 s
final _noAudioAt = DateTime.parse('2026-03-01T08:30:00').toUtc(); // no audio, time from JSON

Map<String, Object?> oldEntry({
  required String title,
  required String content,
  String? audio,
  int seconds = 0,
  String timestamp = '2026-03-01T08:30:00',
}) =>
    {
      'title': title,
      'content': content,
      'timestamp': timestamp,
      'category': 'Sen',
      'color': '#8E2DE2',
      'favorite': false,
      'durationSeconds': seconds,
      'audioPath': audio == null ? null : 'audio/$audio',
      'isTranscribed': true,
      'isEdited': false,
    };

Map<String, Object?> newEntry({
  required String title,
  required String text,
  required int createdMs,
  String? audio,
  int durationMs = 0,
}) =>
    {
      'title': title,
      'text': text,
      'audioFileName': audio,
      'durationMs': durationMs,
      'createdAt': createdMs,
      'category': 'Sen',
      'peaks': null,
      'transcriptState': 'quality',
      'transcriptError': null,
      'isFavorite': false,
      'isEdited': false,
      'audioMissing': false,
    };

Map<String, Object?> newExport(List<Map<String, Object?>> entries) => {
      'format': 'lucid-backup',
      'version': 4,
      'createdAt': 0,
      'categories': <Object?>[],
      'commands': <Object?>[],
      'entries': entries,
    };

/// Canonical fixture data: A and B have audio, C has none.
List<Map<String, Object?>> oldEntriesAll() => [
      oldEntry(
        title: 'Sen o morzu',
        content: 'Tekst A',
        audio: 'lucid_$_epochA.wav',
        seconds: 2,
      ),
      oldEntry(
        title: 'Las',
        content: 'Tekst B; z "cudzysłowem"',
        audio: 'lucid_$_epochB.wav',
        seconds: 3,
      ),
      oldEntry(title: 'Bez dźwięku', content: 'Tekst C'),
    ];

List<Map<String, Object?>> newEntriesMatching() => [
      newEntry(
        title: 'Sen o morzu',
        text: 'Tekst A',
        createdMs: _epochA,
        audio: 'lucid_$_epochA.m4a', // converted: same stem, other extension
        durationMs: 2000,
      ),
      newEntry(
        title: 'Las',
        text: 'Tekst B; z "cudzysłowem"',
        createdMs: _epochB,
        audio: 'lucid_$_epochB.wav',
        durationMs: 3000,
      ),
      newEntry(
        title: 'Bez dźwięku',
        text: 'Tekst C',
        createdMs: _noAudioAt.millisecondsSinceEpoch,
      ),
    ];

/// WAV header (mono 16-bit PCM, 32000 bytes/s) followed by [dataBytes] of zeros.
Uint8List wav({required int dataBytes, int byteRate = 32000}) {
  final out = ByteData(44 + dataBytes);
  void ascii(int at, String s) {
    for (var i = 0; i < 4; i++) {
      out.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little); // PCM
  out.setUint16(22, 1, Endian.little); // mono
  out.setUint32(24, 16000, Endian.little);
  out.setUint32(28, byteRate, Endian.little);
  out.setUint16(32, 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, dataBytes, Endian.little);
  return out.buffer.asUint8List();
}

/// WAV with [dataBytes] of audio in the header, of which only [present] are written.
Uint8List wavTruncated({required int dataBytes, required int present}) =>
    wav(dataBytes: dataBytes).sublist(0, 44 + present);

List<int> _u32be(int v) => [(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff];

List<int> _box(String type, List<int> body) =>
    [..._u32be(8 + body.length), ...type.codeUnits, ...body];

/// Minimal M4A: ftyp, moov/mvhd (version 0, timescale 1000) and mdat.
Uint8List m4a({required int seconds, bool moov = true, bool mdat = true}) {
  final ftyp = _box('ftyp', [...'M4A '.codeUnits, 0, 0, 0, 0, ...'M4A '.codeUnits]);
  final mvhd = _box('mvhd', [
    0, 0, 0, 0, // version 0, flags
    ..._u32be(0), // creation
    ..._u32be(0), // modification
    ..._u32be(1000), // timescale
    ..._u32be(seconds * 1000), // duration
  ]);
  return Uint8List.fromList([
    ...ftyp,
    if (moov) ..._box('moov', mvhd),
    if (mdat) ..._box('mdat', List<int>.filled(2000, 0)), // over the 1 KB minimum
  ]);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('verify_migration_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> writeZip(String name, Map<String, List<int>> files) async {
    final archive = Archive();
    files.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
    await File('${tmp.path}${Platform.pathSeparator}$name')
        .writeAsBytes(ZipEncoder().encode(archive)!);
  }

  Future<void> writeText(String name, String text) =>
      File('${tmp.path}${Platform.pathSeparator}$name').writeAsString(text);

  List<int> json(Object? v) => utf8.encode(jsonEncode(v));

  /// Two old zips (same data in both, the second has one more entry); with [broken]
  /// also a zip that cannot be read.
  Future<void> writeOldZips({bool broken = false}) async {
    await writeZip('lucid_backup_a.zip', {
      'data.json': json({
        'version': 3,
        'entries': [oldEntriesAll()[0], oldEntriesAll()[1]],
        'categories': <Object?>[],
        'commands': <Object?>[],
      }),
      'audio/lucid_$_epochA.wav': wav(dataBytes: 64000),
      'audio/lucid_$_epochB.wav': wav(dataBytes: 96000),
    });
    await writeZip('lucid_autobackup.zip', {
      'data.json': json({
        'version': 3,
        'entries': oldEntriesAll(),
        'categories': <Object?>[],
        'commands': <Object?>[],
      }),
    });
    if (broken) await writeText('lucid_bad.zip', 'to nie jest zip');
  }

  group('parseNewBackup', () {
    test('reads format 4 entries in UTC and counts unusable entries', () {
      final backup = parseNewBackup(newExport([
        ...newEntriesMatching(),
        {'title': 'bez czasu', 'text': 'x'}, // no createdAt: bad
      ]));
      expect(backup.version, 4);
      expect(backup.badEntries, 1);
      expect(backup.entries, hasLength(3));
      final a = backup.entries[0];
      expect(a.title, 'Sen o morzu');
      expect(a.audioFileName, 'lucid_$_epochA.m4a');
      expect(a.durationMs, 2000);
      expect(a.createdAt.isUtc, isTrue);
      expect(a.createdAt.millisecondsSinceEpoch, _epochA);
      expect(backup.entries[2].audioFileName, isNull);
    });

    test('rejects a legacy backup, another format and a newer version', () {
      expect(() => parseNewBackup(json2([oldEntriesAll()[0]])), throwsFormatException);
      expect(
        () => parseNewBackup({'format': 'other', 'entries': <Object?>[]}),
        throwsFormatException,
      );
      expect(
        () => parseNewBackup({'format': 'lucid-backup', 'version': 5, 'entries': <Object?>[]}),
        throwsFormatException,
      );
    });
  });

  group('readOldZips', () {
    test('reads the zips in name order, skips duplicates, lists the broken zip', () async {
      await writeOldZips(broken: true);
      final old = await readOldZips(tmp);
      expect(old.zips, ['lucid_autobackup.zip', 'lucid_backup_a.zip']);
      expect(old.zipErrors, hasLength(1));
      expect(old.zipErrors.single, startsWith('lucid_bad.zip:'));
      expect(old.records, hasLength(5)); // 3 in autobackup + 2 in backup_a
      final first = old.records.firstWhere((r) => r.entry.title == 'Sen o morzu');
      expect(first.zip, 'lucid_autobackup.zip');
      expect(first.entry.createdAt.millisecondsSinceEpoch, _epochA);
    });

    test('an audio file held by any zip counts as in the zip', () async {
      await writeOldZips();
      final old = await readOldZips(tmp);
      final a = old.records.where((r) => r.entry.title == 'Sen o morzu');
      // autobackup has no audio file, backup_a has it.
      expect(a.map((r) => r.audioInZip), [false, true]);
      final result = await verifyMigration(old: old, neu: parseNewBackup(newExport(newEntriesMatching())));
      expect(result.recoverable, 0);
    });
  });

  group('verifyMigration', () {
    test('all entries match and every audio file is fine', () async {
      await writeOldZips();
      final audioDir = Directory('${tmp.path}${Platform.pathSeparator}audio')..createSync();
      File('${audioDir.path}${Platform.pathSeparator}lucid_$_epochA.m4a')
          .writeAsBytesSync(m4a(seconds: 2));
      File('${audioDir.path}${Platform.pathSeparator}lucid_$_epochB.wav')
          .writeAsBytesSync(wav(dataBytes: 96000));

      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport(newEntriesMatching())),
        checkAudio: (name, ms) => inspectAudioFile(
          File('${audioDir.path}${Platform.pathSeparator}$name'),
          ms,
        ),
      );
      expect(result.oldDistinct, 3);
      expect(result.duplicates, 2);
      expect(result.matched, 3);
      expect(result.mismatched, 0);
      expect(result.missingInNew, 0);
      expect(result.extraInNew, 0);
      expect(result.audioCounts, {'ok': 2, 'no_audio': 1});
      expect(result.zipConflicts, 0);
      expect(result.verdict, 'OK');
    });

    test('without an audio folder the verdict is INCOMPLETE', () async {
      await writeOldZips();
      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport(newEntriesMatching())),
      );
      expect(result.audioChecked, isFalse);
      expect(result.audioCounts, {'not_checked': 2, 'no_audio': 1});
      expect(result.verdict, 'INCOMPLETE');
      expect(summaryLine(result), contains('audio not checked'));
    });

    test('a changed title, a lost entry and a new entry are reported', () async {
      await writeOldZips();
      final entries = newEntriesMatching();
      final changed = newEntry(
        title: 'Las!',
        text: 'Tekst B; z "cudzysłowem"',
        createdMs: _epochB,
        audio: 'lucid_$_epochB.wav',
        durationMs: 3000,
      );
      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport([
          entries[0],
          changed,
          // "Bez dźwięku" is missing in the new export
          newEntry(
            title: 'Nowy zapis',
            text: 'po migracji',
            createdMs: 1760000000000,
            audio: '2026-10-16_0900_nowy.m4a',
            durationMs: 5000,
          ),
        ])),
        checkAudio: (name, ms) async => const AudioCheck('ok'),
      );
      expect(result.matched, 2);
      expect(result.mismatched, 1);
      expect(result.missingInNew, 1);
      expect(result.extraInNew, 1);
      final mismatch = result.rows.singleWhere((r) => r.status == 'mismatch');
      expect(mismatch.problems, ['title differs']);
      expect(result.rows.where((r) => r.status == 'missing_in_new'), hasLength(1));
      expect(result.verdict, 'PROBLEMS');
    });

    test('a missing audio file is counted and recoverable from the old zip', () async {
      await writeOldZips();
      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport(newEntriesMatching())),
        checkAudio: (name, ms) => inspectAudioFile(
          File('${tmp.path}${Platform.pathSeparator}nothere$name'),
          ms,
        ),
      );
      expect(result.audioCounts['missing'], 2);
      expect(result.recoverable, 2);
      expect(result.audioProblems, 2);
      expect(result.verdict, 'PROBLEMS');
    });

    test('copies of one entry that disagree are reported as a conflict', () async {
      await writeZip('lucid_autobackup.zip', {
        'data.json': json({
          'version': 3,
          'entries': [oldEntry(title: 'Sen o morzu', content: 'Inny tekst', audio: 'lucid_$_epochA.wav', seconds: 2)],
        }),
      });
      await writeZip('lucid_backup_a.zip', {
        'data.json': json({
          'version': 3,
          'entries': [oldEntriesAll()[0]],
        }),
      });
      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport([newEntriesMatching()[0]])),
        checkAudio: (name, ms) async => const AudioCheck('ok'),
      );
      expect(result.zipConflicts, 1);
      expect(result.duplicates, 1);
      // The first zip (autobackup) is the one compared: its text differs from the export.
      expect(result.mismatched, 1);
      expect(result.rows.single.problems, containsAll(['text differs', 'copies differ in lucid_backup_a.zip']));
    });
  });

  group('inspectAudioFile', () {
    Future<File> put(String name, List<int> bytes) async {
      final f = File('${tmp.path}${Platform.pathSeparator}$name');
      await f.writeAsBytes(bytes);
      return f;
    }

    test('a 2 s WAV and a 2 s M4A are ok', () async {
      final w = await inspectAudioFile(await put('a.wav', wav(dataBytes: 64000)), 2000);
      expect(w.status, 'ok');
      expect(w.seconds, closeTo(2.0, 0.01));
      final m = await inspectAudioFile(await put('a.m4a', m4a(seconds: 2)), 2000);
      expect(m.status, 'ok');
      expect(m.seconds, closeTo(2.0, 0.01));
    });

    test('a length far from the stored duration is length_off', () async {
      final r = await inspectAudioFile(await put('a.wav', wav(dataBytes: 64000)), 10000);
      expect(r.status, 'length_off');
      expect(r.seconds, closeTo(2.0, 0.01));
    });

    test('a truncated WAV is damaged', () async {
      final r = await inspectAudioFile(
        await put('t.wav', wavTruncated(dataBytes: 64000, present: 5000)),
        2000,
      );
      expect(r.status, 'damaged');
      expect(r.note, contains('truncated'));
    });

    test('a WAV whose header says 0 bytes is damaged', () async {
      final bytes = [...wav(dataBytes: 0), ...List<int>.filled(2000, 0)];
      final r = await inspectAudioFile(await put('z.wav', bytes), 2000);
      expect(r.status, 'damaged');
      expect(r.note, contains('data length 0'));
    });

    test('an M4A without moov or cut short is damaged', () async {
      final noMoov = await inspectAudioFile(await put('n.m4a', m4a(seconds: 2, moov: false)), 2000);
      expect(noMoov.status, 'damaged');
      expect(noMoov.note, contains('moov'));
      final full = m4a(seconds: 2);
      final cut = await inspectAudioFile(
        await put('c.m4a', full.sublist(0, full.length - 50)),
        2000,
      );
      expect(cut.status, 'damaged');
      expect(cut.note, contains('truncated'));
    });

    test('a missing file, a tiny file and an unknown format', () async {
      final tmpDir = tmp.path;
      expect(
        (await inspectAudioFile(File('$tmpDir${Platform.pathSeparator}none.wav'), 2000)).status,
        'missing',
      );
      expect((await inspectAudioFile(await put('s.wav', [1, 2, 3]), 2000)).status, 'damaged');
      expect(
        (await inspectAudioFile(await put('x.aac', List<int>.filled(4000, 0)), 2000)).status,
        'unknown_format',
      );
    });
  });

  group('report', () {
    test('CSV has a BOM, quotes cells with ; and quotes, and the summary is one line', () async {
      await writeOldZips();
      final result = await verifyMigration(
        old: await readOldZips(tmp),
        neu: parseNewBackup(newExport([
          newEntry(
            title: 'Ala; ma "kota"',
            text: 'Tekst A',
            createdMs: _epochA,
            audio: 'lucid_$_epochA.m4a',
            durationMs: 2000,
          ),
          newEntriesMatching()[1],
          newEntriesMatching()[2],
        ])),
        checkAudio: (name, ms) async => const AudioCheck('ok'),
      );
      final csv = migrationCsv(result);
      expect(csv.codeUnitAt(0), 0xFEFF);
      expect(csv.split('\r\n').first, contains('row;status;old_zip'));
      expect(csv, contains('"Ala; ma ""kota"""'));
      expect(csv, contains('mismatch'));

      final line = summaryLine(result, reportPath: 'C:\\tmp\\migration_report.csv');
      expect(line, isNot(contains('\n')));
      expect(line, startsWith('PROBLEMS: old 3 entries'));
      expect(line, contains('matched 3, mismatched 1, missing in new 0'));
      expect(line, contains('audio of migrated entries: 2 ok'));
    });
  });
}

/// Legacy-style backup object (format missing), for the rejection test.
Map<String, Object?> json2(List<Map<String, Object?>> entries) => {'version': 3, 'entries': entries};
