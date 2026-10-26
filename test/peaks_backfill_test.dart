import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/recorder/recorder_service.dart' show kPeakCount;
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/features/waveform/peaks.dart';
import 'package:lucid/features/waveform/peaks_backfill.dart';
import 'package:path/path.dart' as p;

import 'wav_migration_test.dart' show makeWav;

class FakeExtractor implements PeaksExtractor {
  final Map<String, List<int>?> byName = {};
  final List<String> asked = [];
  @override
  Future<List<int>?> extract(String fileName) async {
    asked.add(fileName);
    return byName[fileName];
  }
}

class FakePlatform implements TranscriptionPlatform {
  FakePlatform(this.wav);
  final Uint8List? wav;
  @override
  Future<DecodeResult> decodeToWav(String fileName, String outPath) async {
    if (wav == null) return const DecodeResult.fail('decode_failed');
    await File(outPath).writeAsBytes(wav!);
    return const DecodeResult.ok();
  }

  @override
  Future<PowerStatus?> powerStatus() async => null;
  @override
  Future<void> showProgress({
    required String title,
    required String text,
    required int done,
    required int total,
  }) async {}
  @override
  Future<void> cancelProgress() async {}
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('lucid_peaks_test'));
  tearDown(() async => tmp.delete(recursive: true));

  group('peaksOfWav', () {
    test('100 peaks that follow the loudness, quiet part low and loud part high', () async {
      // 2 s at 16 kHz: first second quiet, second second loud.
      final samples = [
        for (var i = 0; i < 32000; i++) i < 16000 ? 100 : 20000,
      ];
      final f = File(p.join(tmp.path, 'a.wav'))..writeAsBytesSync(makeWav(samples));
      final peaks = await peaksOfWav(f);
      expect(peaks, isNotNull);
      expect(peaks!.length, kPeakCount);
      expect(peaks.every((v) => v >= 0 && v <= 255), isTrue);
      expect(peaks.first, lessThan(peaks.last));
      // Loud 20000/32768 is about -4 dBFS, so near the top of the 0..255 scale.
      expect(peaks.last, greaterThan(230));
    });

    test('silence gives zeros, not an error', () async {
      final f = File(p.join(tmp.path, 's.wav'))..writeAsBytesSync(makeWav(List.filled(16000, 0)));
      expect(await peaksOfWav(f), List<int>.filled(kPeakCount, 0));
    });

    test('a broken file gives null', () async {
      final f = File(p.join(tmp.path, 'b.wav'))..writeAsBytesSync(List.filled(500, 7));
      expect(await peaksOfWav(f), isNull);
    });
  });

  group('NativePeaksExtractor', () {
    test('decodes through the platform, scans, and removes the temp file', () async {
      final wav = makeWav([for (var i = 0; i < 16000; i++) 8000]);
      final ex = NativePeaksExtractor(platform: FakePlatform(wav), tempDir: () async => tmp);
      final peaks = await ex.extract('x.m4a');
      expect(peaks!.length, kPeakCount);
      expect(tmp.listSync(), isEmpty);
    });

    test('a decode failure gives null', () async {
      final ex = NativePeaksExtractor(platform: FakePlatform(null), tempDir: () async => tmp);
      expect(await ex.extract('x.m4a'), isNull);
    });
  });

  group('PeaksBackfill', () {
    late AppDatabase db;
    late FakeExtractor ex;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      ex = FakeExtractor();
    });
    tearDown(() => db.close());

    Future<int> add(String? file,
        {Uint8List? peaks, bool missing = false, required DateTime at}) {
      return db.into(db.entries).insert(EntriesCompanion.insert(
            createdAt: at,
            audioFileName: Value(file),
            peaks: Value(peaks),
            audioMissing: Value(missing),
          ));
    }

    PeaksBackfill make({bool Function()? paused}) => PeaksBackfill(
          db: db,
          extractor: ex,
          isPaused: paused,
          pause: Duration.zero,
          pausedPoll: const Duration(milliseconds: 5),
        );

    test('picks only entries with a file, no peaks and not missing', () async {
      final keep = Uint8List.fromList(List.filled(kPeakCount, 9));
      final empty = await add('empty.m4a', at: DateTime(2026, 1, 1));
      await add('has.m4a', peaks: keep, at: DateTime(2026, 1, 2));
      await add('gone.wav', missing: true, at: DateTime(2026, 1, 3));
      await add(null, at: DateTime(2026, 1, 4));
      ex.byName['empty.m4a'] = List.filled(kPeakCount, 42);

      final done = await make().run();
      expect(done, 1);
      expect(ex.asked, ['empty.m4a']);
      final row = await (db.select(db.entries)..where((e) => e.id.equals(empty))).getSingle();
      expect(row.peaks, Uint8List.fromList(List.filled(kPeakCount, 42)));
      // The one that had peaks is untouched.
      final other = await (db.select(db.entries)..where((e) => e.audioFileName.equals('has.m4a'))).getSingle();
      expect(other.peaks, keep);
    });

    test('a broken file is skipped, the next one still gets peaks, no loop', () async {
      final bad = await add('bad.m4a', at: DateTime(2026, 2, 2)); // newest, first
      final good = await add('good.m4a', at: DateTime(2026, 2, 1));
      ex.byName['bad.m4a'] = null;
      ex.byName['good.m4a'] = List.filled(kPeakCount, 5);

      final b = make();
      expect(await b.run(), 1);
      expect(ex.asked, ['bad.m4a', 'good.m4a']);
      expect((await (db.select(db.entries)..where((e) => e.id.equals(bad))).getSingle()).peaks, isNull);
      expect((await (db.select(db.entries)..where((e) => e.id.equals(good))).getSingle()).peaks, isNotNull);

      // A second run in the same session does not ask for the broken file again.
      ex.asked.clear();
      expect(await b.run(), 0);
      expect(ex.asked, isEmpty);
    });

    test('waits while a recording runs', () async {
      await add('a.m4a', at: DateTime(2026, 3, 1));
      ex.byName['a.m4a'] = List.filled(kPeakCount, 1);
      var recording = true;
      final run = make(paused: () => recording).run();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(ex.asked, isEmpty);
      recording = false;
      expect(await run, 1);
      expect(ex.asked, ['a.m4a']);
    });
  });
}
