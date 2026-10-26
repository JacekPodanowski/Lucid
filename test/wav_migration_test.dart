import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/migration/wav_migration.dart';
import 'package:lucid/features/migration/wav_scan.dart';
import 'package:path/path.dart' as p;

/// A 16-bit PCM WAV. [samples] are interleaved when [channels] > 1.
Uint8List makeWav(
  List<int> samples, {
  int rate = 16000,
  int channels = 1,
  bool listChunk = false,
  bool extensible = false,
  int? dataSizeField,
  int tag = 1,
}) {
  final fmtSize = extensible ? 40 : 16;
  final pre = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 255, (v >> 8) & 255]);
  void u32(BytesBuilder b, int v) =>
      b.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
  final dataLen = samples.length * 2;
  final body = BytesBuilder();
  body.add('WAVE'.codeUnits);
  body.add('fmt '.codeUnits);
  u32(body, fmtSize);
  u16(body, extensible ? 0xFFFE : tag);
  u16(body, channels);
  u32(body, rate);
  u32(body, rate * channels * 2);
  u16(body, channels * 2);
  u16(body, 16);
  if (extensible) {
    u16(body, 22);
    u16(body, 16);
    u32(body, 4);
    u16(body, tag); // first two bytes of the sub-format GUID
    body.add(List<int>.filled(14, 0));
  }
  if (listChunk) {
    body.add('LIST'.codeUnits);
    u32(body, 5); // odd size: padded to 6
    body.add('INFOx'.codeUnits);
    body.addByte(0);
  }
  body.add('data'.codeUnits);
  u32(body, dataSizeField ?? dataLen);
  for (final s in samples) {
    u16(body, s);
  }
  pre.add('RIFF'.codeUnits);
  u32(pre, body.length);
  pre.add(body.toBytes());
  return pre.toBytes();
}

class FakeStorage implements AudioStorage {
  final files = <String, Uint8List>{};
  int publishCalls = 0;
  bool failPublish = false;

  @override
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName) async {
    publishCalls++;
    if (failPublish) return const StorageResult.fail('disk_full');
    files[displayName] = await File(tempPath).readAsBytes();
    return StorageResult.ok(StoredAudio(fileName: displayName, size: files[displayName]!.length));
  }

  @override
  Future<String?> resolve(String fileName) async =>
      files.containsKey(fileName) ? 'content://x/$fileName' : null;

  @override
  noSuchMethod(Invocation i) => throw UnimplementedError();
}

class FakeConverter implements WavConverter {
  FakeConverter(this.storage);
  final FakeStorage storage;

  /// Stored WAVs (Music/Lucid).
  final wavs = <String, Uint8List>{};
  final archived = <String>[];
  final encodeCalls = <String>[];

  String? encodeError;
  String? archiveError;
  int? durationOverride;
  int encodedSize = 5000;

  @override
  Future<StorageResult<void>> stage(String fileName, String dstPath) async {
    final b = wavs[fileName];
    if (b == null) return const StorageResult.fail('file_missing');
    await File(dstPath).writeAsBytes(b);
    return const StorageResult.ok(null);
  }

  @override
  Future<StorageResult<int>> encode(String wavPath, String m4aPath) async {
    encodeCalls.add(p.basename(wavPath));
    if (encodeError != null) return StorageResult.fail(encodeError);
    await File(m4aPath).writeAsBytes(Uint8List(encodedSize)..[0] = 1);
    final scan = await scanWav(File(wavPath));
    return StorageResult.ok(durationOverride ?? scan.durationMs);
  }

  @override
  Future<StorageResult<void>> archiveOriginal(String fileName) async {
    if (archiveError != null) return StorageResult.fail(archiveError);
    archived.add(fileName);
    wavs.remove(fileName);
    return const StorageResult.ok(null);
  }
}

void main() {
  late Directory tmp;
  late AppDatabase db;
  late FakeStorage storage;
  late FakeConverter conv;
  late WavMigration migration;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('wavmig');
    db = AppDatabase(NativeDatabase.memory());
    storage = FakeStorage();
    conv = FakeConverter(storage);
    migration = WavMigration(db: db, audio: storage, converter: conv, tempDir: () async => tmp);
  });
  tearDown(() async {
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<int> addEntry(String? audio, {int durationMs = 0, bool missing = false}) => db
      .into(db.entries)
      .insert(EntriesCompanion.insert(
        title: const Value('t'),
        createdAt: DateTime(2026, 3, 1),
        audioFileName: Value(audio),
        durationMs: Value(durationMs),
        audioMissing: Value(missing),
      ));

  Future<Entry> entry(int id) =>
      (db.select(db.entries)..where((e) => e.id.equals(id))).getSingle();

  List<int> tone(int n, int amp) => List.generate(n, (i) => i.isEven ? amp : -amp);

  group('scanWav', () {
    Future<WavScan> scan(Uint8List bytes) async {
      final f = File(p.join(tmp.path, 'x.wav'));
      await f.writeAsBytes(bytes);
      return scanWav(f);
    }

    test('44-byte header: duration and 100 peaks', () async {
      final s = await scan(makeWav(tone(32000, 8000)));
      expect(s.sampleRate, 16000);
      expect(s.channels, 1);
      expect(s.durationMs, 2000);
      expect(s.peaks.length, 100);
      expect(s.peaks.toSet().length, 1); // constant level
      expect(s.peaks.first, inInclusiveRange(150, 250));
    });

    test('quiet then loud gives rising peaks, silence gives 0', () async {
      final samples = [...List.filled(8000, 0), ...tone(8000, 20000)];
      final s = await scan(makeWav(samples));
      expect(s.peaks.first, 0);
      expect(s.peaks.last, greaterThan(200));
      expect(s.peaks.every((v) => v >= 0 && v <= 255), isTrue);
      // the switch happens in the middle
      expect(s.peaks[49], 0);
      expect(s.peaks[50], greaterThan(200));
    });

    test('extended header with a LIST chunk and an extensible fmt', () async {
      final s = await scan(makeWav(tone(16000, 5000), listChunk: true, extensible: true));
      expect(s.durationMs, 1000);
    });

    test('stereo: duration counts frames, not samples', () async {
      final s = await scan(makeWav(tone(64000, 5000), channels: 2));
      expect(s.channels, 2);
      expect(s.durationMs, 2000);
    });

    test('data size 0xFFFFFFFF or 0 uses the rest of the file', () async {
      final a = await scan(makeWav(tone(16000, 5000), dataSizeField: 0xFFFFFFFF));
      final b = await scan(makeWav(tone(16000, 5000), dataSizeField: 0));
      expect(a.durationMs, 1000);
      expect(b.durationMs, 1000);
    });

    test('fewer frames than buckets still gives 100 values', () async {
      final s = await scan(makeWav(tone(40, 9000)));
      expect(s.peaks.length, 100);
      expect(s.peaks.every((v) => v > 0), isTrue);
    });

    test('rejects non-PCM, garbage and empty data', () async {
      await expectLater(scan(makeWav(tone(100, 1), tag: 3)), throwsA(isA<WavFormatException>()));
      await expectLater(scan(Uint8List.fromList(List.filled(100, 7))), throwsA(isA<WavFormatException>()));
      await expectLater(scan(makeWav(const [])), throwsA(isA<WavFormatException>()));
    });
  });

  group('WavMigration', () {
    Uint8List wav2s() => makeWav(tone(32000, 6000));

    test('converts: publishes m4a, links entry with peaks, archives the WAV', () async {
      conv.wavs['a.wav'] = wav2s();
      final id = await addEntry('a.wav');
      expect(await migration.pendingCount(), 1);

      final r = await migration.run();
      expect(r.converted, 1);
      expect(r.running, isFalse);

      final e = await entry(id);
      expect(e.audioFileName, 'a.m4a');
      expect(e.peaks!.length, 100);
      expect(e.audioMissing, isFalse);
      expect(e.durationMs, 2000); // was 0, filled from the WAV
      expect(storage.files.containsKey('a.m4a'), isTrue);
      expect(conv.archived, ['a.wav']);
      expect(await migration.pendingCount(), 0);
      expect(tmp.listSync(), isEmpty); // temp files cleaned
    });

    test('keeps an existing duration', () async {
      conv.wavs['a.wav'] = wav2s();
      final id = await addEntry('a.wav', durationMs: 1900);
      await migration.run();
      expect((await entry(id)).durationMs, 1900);
    });

    test('resumes: a second run does nothing, entries without a WAV are ignored', () async {
      conv.wavs['a.wav'] = wav2s();
      await addEntry('a.wav');
      await addEntry('already.m4a');
      await addEntry(null);
      await migration.run();
      conv.encodeCalls.clear();
      final r = await migration.run();
      expect(r.total, 0);
      expect(conv.encodeCalls, isEmpty);
    });

    test('crash after publish: the next run uses a fresh name and never overwrites', () async {
      conv.wavs['a.wav'] = wav2s();
      final id = await addEntry('a.wav');
      storage.files['a.m4a'] = Uint8List(10); // left by the crashed run
      await migration.run();
      expect((await entry(id)).audioFileName, 'a_2.m4a');
      expect(storage.files['a.m4a']!.length, 10);
    });

    test('undecodable WAV: kept, entry flagged, the next entry still converts', () async {
      conv.wavs['bad.wav'] = Uint8List.fromList(List.filled(5000, 3));
      conv.wavs['ok.wav'] = wav2s();
      final bad = await addEntry('bad.wav');
      final ok = await addEntry('ok.wav');
      final r = await migration.run();
      expect(r.unplayable, 1);
      expect(r.converted, 1);
      final b = await entry(bad);
      expect(b.audioFileName, 'bad.wav'); // still points at the original
      expect(b.audioMissing, isTrue);
      expect(conv.wavs.containsKey('bad.wav'), isTrue); // never touched
      expect((await entry(ok)).audioFileName, 'ok.m4a');
      expect(await migration.pendingCount(), 0); // the flagged one is not retried
    });

    test('encoder says the file is permanently bad: flagged', () async {
      conv.wavs['a.wav'] = wav2s();
      conv.encodeError = 'wav_not_pcm16';
      final id = await addEntry('a.wav');
      final r = await migration.run();
      expect(r.unplayable, 1);
      expect((await entry(id)).audioMissing, isTrue);
      expect(conv.archived, isEmpty);
    });

    test('temporary encoder error: untouched and retried on the next run', () async {
      conv.wavs['a.wav'] = wav2s();
      conv.encodeError = 'encode_stalled';
      final id = await addEntry('a.wav');
      final r = await migration.run();
      expect(r.skipped, 1);
      var e = await entry(id);
      expect(e.audioFileName, 'a.wav');
      expect(e.audioMissing, isFalse);
      expect(await migration.pendingCount(), 1);

      conv.encodeError = null;
      expect((await migration.run()).converted, 1);
      e = await entry(id);
      expect(e.audioFileName, 'a.m4a');
    });

    test('missing WAV file: flagged', () async {
      final id = await addEntry('gone.wav');
      final r = await migration.run();
      expect(r.unplayable, 1);
      expect((await entry(id)).audioMissing, isTrue);
    });

    test('verification: too small an m4a is not published', () async {
      conv.wavs['a.wav'] = wav2s();
      conv.encodedSize = 2048; // must be larger than 2 KB
      final id = await addEntry('a.wav');
      final r = await migration.run();
      expect(r.skipped, 1);
      expect(storage.publishCalls, 0);
      expect((await entry(id)).audioFileName, 'a.wav');
      expect(conv.archived, isEmpty);
    });

    test('verification: duration within 1 s passes, more fails', () async {
      conv.wavs['a.wav'] = wav2s();
      conv.durationOverride = 2900; // 900 ms off
      await addEntry('a.wav');
      expect((await migration.run()).converted, 1);

      conv.wavs['b.wav'] = wav2s();
      conv.durationOverride = 3100; // 1100 ms off
      final id = await addEntry('b.wav');
      final r = await migration.run();
      expect(r.skipped, 1);
      expect((await entry(id)).audioFileName, 'b.wav');
    });

    test('publish failure leaves the entry and the WAV alone', () async {
      conv.wavs['a.wav'] = wav2s();
      storage.failPublish = true;
      final id = await addEntry('a.wav');
      final r = await migration.run();
      expect(r.skipped, 1);
      expect((await entry(id)).audioFileName, 'a.wav');
      expect(conv.archived, isEmpty);
    });

    test('original that cannot be moved stays; the entry is still converted', () async {
      conv.wavs['a.wav'] = wav2s();
      conv.archiveError = 'move_failed';
      final id = await addEntry('a.wav');
      final r = await migration.run();
      expect(r.converted, 1);
      expect(r.originalsKept, 1);
      expect((await entry(id)).audioFileName, 'a.m4a');
      expect(conv.wavs.containsKey('a.wav'), isTrue); // never deleted
    });

    test('progress is reported per entry and cancel stops after the current one', () async {
      for (var i = 0; i < 3; i++) {
        conv.wavs['w$i.wav'] = wav2s();
        await addEntry('w$i.wav');
      }
      final seen = <int>[];
      final r = await migration.run(onProgress: (pr) {
        seen.add(pr.done);
        if (pr.done == 1) migration.cancel();
      });
      expect(r.done, 1);
      expect(r.total, 3);
      expect(seen, containsAllInOrder([0, 1]));
      expect(await migration.pendingCount(), 2);
      // The next run picks up where it stopped.
      expect((await migration.run()).converted, 2);
    });
  });
}
