import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/transcription/asr_engine.dart';
import 'package:lucid/features/transcription/checkpoint.dart';
import 'package:lucid/features/transcription/fast_job.dart';
import 'package:lucid/features/transcription/pcm_wav.dart';
import 'package:lucid/features/transcription/quality_job.dart';
import 'package:lucid/features/transcription/segmenter.dart';
import 'package:lucid/features/transcription/text_commands.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/features/transcription/transcription_runner.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/features/transcription/transcription_store.dart';

const int rate = 16000;

/// Stand-in quality model: the real quality slot is empty (owner, 2026-10-16),
/// the quality path is still tested through an injected candidate.
const fakeQuality = BenchmarkCandidate(
  id: 'fake-quality',
  title: 'Fake quality',
  kind: ModelKind.whisper,
  archiveName: 'fake-quality.tar.bz2',
);

BenchmarkCandidate? withFakeQuality(TranscriptionTier t) =>
    t == TranscriptionTier.quality ? fakeQuality : modelOfTier(t);

/// [parts]: (seconds, loud?) pieces; loud = a 220 Hz tone, else silence.
Int16List audio(List<(double, bool)> parts) {
  final out = <int>[];
  for (final (secs, loud) in parts) {
    final n = (secs * rate).round();
    for (var i = 0; i < n; i++) {
      out.add(loud ? (math.sin(2 * math.pi * 220 * i / rate) * 9000).round() : 0);
    }
  }
  return Int16List.fromList(out);
}

class FakeEngine implements AsrEngine {
  FakeEngine({this.onSegment});
  final List<AudioSegment> calls = [];
  final Future<void> Function(AudioSegment s)? onSegment;
  bool closed = false;
  Completer<void>? _closing;

  @override
  Future<String> transcribe(String wavPath, AudioSegment segment) async {
    if (closed) throw const AsrAborted();
    calls.add(segment);
    _closing = Completer<void>();
    await Future.any([
      onSegment?.call(segment) ?? Future<void>.value(),
      _closing!.future,
    ]);
    if (closed) throw const AsrAborted();
    return 'seg${calls.length}';
  }

  @override
  Future<void> close() async {
    closed = true;
    if (_closing != null && !_closing!.isCompleted) _closing!.complete();
  }
}

/// Like the real worker: opens the WAV at [wavPath] for every segment.
class _FileReadingEngine implements AsrEngine {
  _FileReadingEngine({this.before});
  final Future<void> Function()? before;
  final List<Object> errors = [];

  @override
  Future<String> transcribe(String wavPath, AudioSegment segment) async {
    await before?.call();
    try {
      final wav = PcmWav.open(wavPath);
      wav.readSamples(segment.start, segment.end);
      return 'ok';
    } catch (e) {
      errors.add(e);
      throw StateError('decode_failed: $e');
    }
  }

  @override
  Future<void> close() async {}
}

class FakePlatform implements TranscriptionPlatform {
  FakePlatform(this.sources);

  /// fileName -> WAV on disk to "decode".
  final Map<String, String> sources;
  PowerStatus? power = const PowerStatus(charging: true, temperatureC: 30);
  final List<String> progress = [];
  int cancels = 0;
  int decodes = 0;

  @override
  Future<DecodeResult> decodeToWav(String fileName, String outPath) async {
    decodes++;
    final src = sources[fileName];
    if (src == null) return const DecodeResult.fail('file_missing');
    await File(src).copy(outPath);
    return const DecodeResult.ok();
  }

  @override
  Future<PowerStatus?> powerStatus() async => power;

  @override
  Future<void> showProgress({
    required String title,
    required String text,
    required int done,
    required int total,
  }) async =>
      progress.add('$done/$total');

  @override
  Future<void> cancelProgress() async => cancels++;
}

void main() {
  group('segmenter', () {
    List<double> levels(Int16List s) {
      final bytes = s.buffer.asUint8List();
      return [
        for (var o = 0; o < bytes.length; o += 3200)
          rmsOfPcm16(bytes, o, math.min(3200, bytes.length - o)),
      ];
    }

    test('only silence gives no segments', () {
      final s = audio([(5, false)]);
      expect(planSegments(frameRms: levels(s), totalSamples: s.length), isEmpty);
    });

    test('silence around speech is trimmed, with padding kept', () {
      final s = audio([(3, false), (4, true), (3, false)]);
      final segs = planSegments(frameRms: levels(s), totalSamples: s.length);
      expect(segs, hasLength(1));
      expect(segs.single.start, (2.7 * rate).round());
      expect(segs.single.end, (7.3 * rate).round());
    });

    test('long speech is cut under the limit at the quiet gap', () {
      // 25 s speech, 0.5 s pause, 20 s speech: the cut falls in the pause.
      final s = audio([(25, true), (0.5, false), (20, true)]);
      final segs = planSegments(
        frameRms: levels(s),
        totalSamples: s.length,
        maxSegmentMs: 28000,
        cutSearchMs: 6000,
      );
      expect(segs, hasLength(2));
      expect(segs[0].length, lessThanOrEqualTo(28 * rate));
      expect(segs[0].end, inInclusiveRange(25 * rate, (25.5 * rate).round()));
      expect(segs[1].start, segs[0].end);
      expect(segs.last.end, s.length);
    });

    test('continuous speech is still cut at the limit', () {
      final s = audio([(70, true)]);
      final segs = planSegments(frameRms: levels(s), totalSamples: s.length);
      expect(segs.length, 3);
      for (final seg in segs) {
        expect(seg.length, lessThanOrEqualTo(28 * rate));
      }
      expect(segs.first.start, 0);
      expect(segs.last.end, s.length);
    });

    test('a long silent stretch inside is skipped', () {
      final s = audio([(5, true), (60, false), (5, true)]);
      final segs = planSegments(frameRms: levels(s), totalSamples: s.length);
      final covered = segs.fold<int>(0, (a, b) => a + b.length);
      expect(covered, lessThan(40 * rate));
      expect(segs.first.start, 0);
      expect(segs.last.end, s.length);
    });

    test('quiet speech over digital silence still counts', () {
      final quiet = Int16List.fromList(
          [for (final v in audio([(3, true)])) (v / 60).round()]); // about -50 dBFS
      final s = Int16List.fromList([...audio([(2, false)]), ...quiet, ...audio([(2, false)])]);
      expect(planSegments(frameRms: levels(s), totalSamples: s.length), hasLength(1));
    });
  });

  group('PCM WAV reader', () {
    test('reads header, segments and frame levels', () {
      final dir = Directory.systemTemp.createTempSync('pcm');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'a.wav');
      final s = audio([(1, false), (1, true)]);
      writePcm16Wav(path, s);
      final wav = PcmWav.open(path);
      expect(wav.sampleRate, rate);
      expect(wav.totalSamples, 2 * rate);
      expect(wav.duration, const Duration(seconds: 2));
      final part = wav.readSamples(rate, rate + 100);
      expect(part.length, 100);
      expect(part[50], closeTo(s[rate + 50] / 32768.0, 1e-6));
      final lv = wav.frameLevels();
      expect(lv.length, 20);
      expect(lv.first, 0);
      expect(lv.last, greaterThan(0.1));
    });

    test('rejects a file that is not WAV', () {
      final dir = Directory.systemTemp.createTempSync('pcm');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'x.wav');
      File(path).writeAsStringSync('not a wav at all');
      expect(() => PcmWav.open(path), throwsFormatException);
    });
  });

  group('text commands (pure)', () {
    const seed = TextCommandRule(
      phrases: ['nowa linia,', 'nowa linia.', 'nowa linia '],
      output: r'\n\n',
    );

    test('"nowa linia" becomes an empty line, case-insensitive', () {
      expect(
        applyTextCommands('Byłem w lesie. Nowa linia. Potem w domu.', [seed]),
        'Byłem w lesie.\n\nPotem w domu.',
      );
      expect(applyTextCommands('raz nowa linia dwa', [seed]), 'raz\n\ndwa');
    });

    test('case-sensitive rule only matches the exact case', () {
      const rule = TextCommandRule(phrases: ['Kropka'], output: '.', caseSensitive: true);
      expect(applyTextCommands('a Kropka b kropka', [rule]), 'a . b kropka');
    });

    test('rules from database rows: disabled and broken ones are skipped', () {
      Command cmd(String inputs, {bool enabled = true}) => Command(
            id: 1,
            title: 't',
            inputs: inputs,
            output: 'X',
            isEnabled: enabled,
            isCaseSensitive: false,
          );
      expect(rulesFromCommands([cmd('["a"]')]).single.phrases, ['a']);
      expect(rulesFromCommands([cmd('["a"]', enabled: false)]), isEmpty);
      expect(rulesFromCommands([cmd('not json')]), isEmpty);
      expect(rulesFromCommands([cmd('[]')]), isEmpty);
    });

    test('no rules: only trimmed', () {
      expect(applyTextCommands('  tekst  ', const []), 'tekst');
    });
  });

  group('checkpoints', () {
    test('save, load, match and delete', () async {
      final dir = Directory.systemTemp.createTempSync('cp');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = CheckpointStore(dir);
      final cp = TranscriptionCheckpoint(
        entryId: 7,
        modelId: 'm',
        audioFileName: 'a.m4a',
        totalSamples: 100,
        segments: const [AudioSegment(0, 50), AudioSegment(50, 100)],
        texts: ['raz'],
      );
      await store.save(cp, TranscriptionTier.quality);
      final back = (await store.load(7, TranscriptionTier.quality))!;
      expect(back.segments, cp.segments);
      expect(back.texts, ['raz']);
      expect(back.done, 1);
      expect(back.matches(modelId: 'm', audioFileName: 'a.m4a', totalSamples: 100), isTrue);
      expect(back.matches(modelId: 'x', audioFileName: 'a.m4a', totalSamples: 100), isFalse);
      expect(await store.load(7, TranscriptionTier.fast), isNull);
      await store.delete(7, TranscriptionTier.quality);
      expect(await store.load(7, TranscriptionTier.quality), isNull);
    });

    test('a damaged file reads as no checkpoint', () async {
      final dir = Directory.systemTemp.createTempSync('cp');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, '3_fast.json')).writeAsStringSync('{broken');
      expect(await CheckpointStore(dir).load(3, TranscriptionTier.fast), isNull);
    });
  });

  group('queue in the database', () {
    late AppDatabase db;
    late TranscriptionStore store;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      store = TranscriptionStore(db);
    });
    tearDown(() => db.close());

    Future<int> add({
      String text = '',
      TranscriptState state = TranscriptState.queuedQuality,
      String? file = 'a.m4a',
      bool edited = false,
      bool missing = false,
      DateTime? at,
    }) =>
        db.into(db.entries).insert(EntriesCompanion.insert(
              createdAt: at ?? DateTime(2026, 10, 16, 8),
              body: Value(text),
              transcriptState: Value(state),
              audioFileName: Value(file),
              isEdited: Value(edited),
              audioMissing: Value(missing),
            ));

    test('fast and quality queues pick the right entries, newest first', () async {
      final newRec = await add(at: DateTime(2026, 10, 16, 9));
      final older = await add(at: DateTime(2026, 10, 15));
      final fastDone = await add(text: 'szybki', state: TranscriptState.fast);
      await add(text: 'stary', state: TranscriptState.none);
      await add(text: 'gotowe', state: TranscriptState.quality);
      await add(state: TranscriptState.queuedQuality, file: null);
      await add(state: TranscriptState.queuedQuality, missing: true);
      final parked = await add(state: TranscriptState.none, at: DateTime(2026, 10, 1));
      expect((await store.fastQueue()).map((e) => e.id), [newRec, older, parked]);
      expect((await store.qualityQueue()).map((e) => e.id).toSet(), {newRec, older, fastDone});
    });

    test('fast text is saved only into an untouched waiting entry', () async {
      final a = await add();
      final edited = await add(text: 'moje', edited: true);
      expect(await store.saveFast(a, 'tekst'), isTrue);
      expect(await store.saveFast(edited, 'tekst'), isFalse);
      final e = (await store.entry(a))!;
      expect(e.body, 'tekst');
      expect(e.transcriptState, TranscriptState.fast);
      expect((await store.entry(edited))!.body, 'moje');
      // Fast does not run twice.
      expect(await store.saveFast(a, 'inny'), isFalse);
    });

    test('quality replaces the text unless it was edited', () async {
      final a = await add(text: 'szybki', state: TranscriptState.fast);
      final b = await add(text: 'poprawiony', state: TranscriptState.fast, edited: true);
      final done = await add(text: 'gotowe', state: TranscriptState.quality);
      expect(await store.saveQuality(a, 'jakościowy'), isTrue);
      expect(await store.saveQuality(b, 'jakościowy'), isTrue);
      expect(await store.saveQuality(done, 'x'), isFalse);
      expect((await store.entry(a))!.body, 'jakościowy');
      expect((await store.entry(a))!.transcriptState, TranscriptState.quality);
      expect((await store.entry(b))!.body, 'poprawiony');
      expect((await store.entry(b))!.transcriptState, TranscriptState.quality);
    });

    test('failed entries leave the queue and come back on retry', () async {
      final a = await add(text: 'szybki', state: TranscriptState.fast);
      await store.markFailed(a, 'Plik nagrania niedostępny');
      expect(await store.qualityQueue(), isEmpty);
      expect(await store.failedCount(), 1);
      expect((await store.entry(a))!.body, 'szybki');
      expect(await store.retryFailed(hasQuality: true), 1);
      expect((await store.qualityQueue()).single.id, a);
    });

    test('fast only: retry puts an empty entry back to the fast queue, '
        'an entry with text just keeps it', () async {
      final empty = await add();
      final withText = await add(text: 'stary tekst', state: TranscriptState.fast);
      await store.markFailed(empty, 'x');
      await store.markFailed(withText, 'x');
      expect(await store.retryFailed(hasQuality: false), 2);
      expect((await store.fastQueue()).single.id, empty);
      final t = (await store.entry(withText))!;
      expect(t.transcriptState, TranscriptState.none);
      expect(t.body, 'stary tekst');
      expect(t.transcriptError, isNull);
    });

    test('waiting entries are parked as none and still found by the fast queue',
        () async {
      final waiting = await add();
      final withText = await add(text: 'tekst');
      expect(await store.parkWaitingForFast(), 1);
      expect((await store.entry(waiting))!.transcriptState, TranscriptState.none);
      expect((await store.entry(withText))!.transcriptState, TranscriptState.queuedQuality);
      expect((await store.fastQueue()).single.id, waiting);
      // A parked entry still takes the fast text.
      expect(await store.saveFast(waiting, 'szybki'), isTrue);
      expect((await store.entry(waiting))!.transcriptState, TranscriptState.fast);
    });

    test('the queue survives closing and reopening the database', () async {
      final dir = Directory.systemTemp.createTempSync('q');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, 'q.sqlite'));
      var fileDb = AppDatabase(NativeDatabase(file));
      final id = await fileDb.into(fileDb.entries).insert(EntriesCompanion.insert(
            createdAt: DateTime(2026, 10, 16),
            audioFileName: const Value('a.m4a'),
            transcriptState: const Value(TranscriptState.queuedQuality),
          ));
      await fileDb.close();
      fileDb = AppDatabase(NativeDatabase(file));
      final q = await TranscriptionStore(fileDb).fastQueue();
      expect(q.single.id, id);
      expect(q.single.transcriptState, TranscriptState.queuedQuality);
      await fileDb.close();
    });
  });

  group('runner and quality job', () {
    late Directory dir;
    late AppDatabase db;
    late TranscriptionStore store;
    late FakePlatform platform;
    late TranscriptionRunner runner;
    late AsrModelStore models;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('tr');
      db = AppDatabase(NativeDatabase.memory());
      store = TranscriptionStore(db);
      // 65 s of speech: three segments.
      final src = p.join(dir.path, 'src.wav');
      writePcm16Wav(src, audio([(65, true)]));
      platform = FakePlatform({'a.m4a': src});
      runner = TranscriptionRunner(
        platform: platform,
        checkpoints: CheckpointStore(Directory(p.join(dir.path, 'cp'))),
        pcmDir: Directory(p.join(dir.path, 'pcm')),
      );
      // A "downloaded" quality model (files only need to exist). The real
      // quality slot is empty, so the job tests use [fakeQuality].
      models = AsrModelStore(Directory(p.join(dir.path, 'asr_models')));
      final m = models.modelDir(fakeQuality)
        ..createSync(recursive: true);
      for (final f in [
        'x-encoder.int8.onnx',
        'x-decoder.int8.onnx',
        'x-joiner.int8.onnx',
        'tokens.txt',
        'READY',
      ]) {
        File(p.join(m.path, f)).writeAsStringSync('x');
      }
    });
    tearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });

    Future<int> add({String file = 'a.m4a', String text = ''}) =>
        db.into(db.entries).insert(EntriesCompanion.insert(
              createdAt: DateTime(2026, 10, 16),
              title: const Value('Sen o morzu'),
              body: Value(text),
              audioFileName: Value(file),
              transcriptState: const Value(TranscriptState.queuedQuality),
            ));

    test('runs all segments, applies text commands', () async {
      final id = await add();
      final engine = FakeEngine();
      final r = await runner.run(
        entry: (await store.entry(id))!,
        tier: TranscriptionTier.fast,
        modelId: 'm',
        engine: engine,
        rules: const [TextCommandRule(phrases: ['seg2'], output: 'DWA')],
        mayContinue: () async => true,
      );
      expect(r.outcome, RunOutcome.done);
      expect(engine.calls, hasLength(3));
      expect(r.text, 'seg1 DWA seg3');
    });

    test('stops between segments and resumes from the checkpoint', () async {
      final id = await add();
      final entry = (await store.entry(id))!;
      var allowed = 1;
      final first = FakeEngine();
      final r1 = await runner.run(
        entry: entry,
        tier: TranscriptionTier.quality,
        modelId: 'm',
        engine: first,
        rules: const [],
        mayContinue: () async => allowed-- > 0,
      );
      expect(r1.outcome, RunOutcome.stopped);
      expect(first.calls, hasLength(1));
      expect((await runner.checkpoints.load(id, TranscriptionTier.quality))!.done, 1);

      final second = FakeEngine();
      final r2 = await runner.run(
        entry: entry,
        tier: TranscriptionTier.quality,
        modelId: 'm',
        engine: second,
        rules: const [],
        mayContinue: () async => true,
      );
      expect(r2.outcome, RunOutcome.done);
      expect(second.calls, hasLength(2)); // the first segment is not redone
      expect(r2.text, 'seg1 seg1 seg2');
    });

    test('a missing file fails permanently', () async {
      final id = await add(file: 'gone.m4a');
      final r = await runner.run(
        entry: (await store.entry(id))!,
        tier: TranscriptionTier.quality,
        modelId: 'm',
        engine: FakeEngine(),
        rules: const [],
        mayContinue: () async => true,
      );
      expect(r.outcome, RunOutcome.failedPermanent);
    });

    test('fast and quality on the same entry at once do not delete each '
        "other's decoded audio (PathNotFoundException pcm/<id>.wav)", () async {
      final id = await add();
      final entry = (await store.entry(id))!;
      final fastGate = Completer<void>();
      // Reads the decoded WAV like the real worker isolate, after the gate.
      final fastEngine = _FileReadingEngine(before: () => fastGate.future);
      final fastRun = runner.run(
        entry: entry,
        tier: TranscriptionTier.fast,
        modelId: 'm',
        engine: fastEngine,
        rules: const [],
        mayContinue: () async => true,
      );
      // Quality: one segment, then stopped (deletes its own decoded file).
      var allowed = 1;
      final q = await runner.run(
        entry: entry,
        tier: TranscriptionTier.quality,
        modelId: 'q',
        engine: _FileReadingEngine(),
        rules: const [],
        mayContinue: () async => allowed-- > 0,
      );
      expect(q.outcome, RunOutcome.stopped);
      await runner.cleanup(id, TranscriptionTier.quality);
      fastGate.complete();
      final f = await fastRun;
      expect(f.outcome, RunOutcome.done);
      expect(fastEngine.errors, isEmpty);
      expect(f.text, 'ok ok ok');
    });

    QualityJob job(FakeEngine engine, {Duration? budget}) => QualityJob(
          store: store,
          runner: runner,
          platform: platform,
          modelStore: models,
          engineFactory: (_) async => engine,
          budget: budget ?? const Duration(minutes: 8),
          pollInterval: const Duration(milliseconds: 20),
          modelOf: withFakeQuality,
        );

    test('no quality model configured: the job ends at once, '
        'without even reading the battery', () async {
      await add();
      expect(kQualityModelId, isNull);
      platform.power = null; // would read as "unplugged" if it were checked
      var loaded = false;
      final j = QualityJob(
        store: store,
        runner: runner,
        platform: platform,
        modelStore: models,
        engineFactory: (_) async {
          loaded = true;
          return FakeEngine();
        },
      );
      expect(await j.run(), QualityJobEnd.noModel);
      expect(loaded, isFalse);
      expect(platform.decodes, 0);
      expect(platform.progress, isEmpty);
      expect(continuationDelay(QualityJobEnd.noModel), isNull);
    });

    test('not charging: nothing is loaded, nothing runs', () async {
      await add();
      platform.power = const PowerStatus(charging: false);
      var loaded = false;
      final j = QualityJob(
        store: store,
        runner: runner,
        platform: platform,
        modelStore: models,
        modelOf: withFakeQuality,
        engineFactory: (_) async {
          loaded = true;
          return FakeEngine();
        },
      );
      expect(await j.run(), QualityJobEnd.unplugged);
      expect(loaded, isFalse);
      expect(platform.decodes, 0);
      expect(platform.progress, isEmpty);
    });

    test('hot battery: the run does not start', () async {
      await add();
      platform.power = const PowerStatus(charging: true, temperatureC: 41.5);
      expect(await job(FakeEngine()).run(), QualityJobEnd.hot);
      expect(platform.decodes, 0);
    });

    test('charging: quality text replaces the fast one, progress shown then removed',
        () async {
      final id = await add(text: 'szybki');
      await (db.update(db.entries)..where((e) => e.id.equals(id)))
          .write(const EntriesCompanion(transcriptState: Value(TranscriptState.fast)));
      final saved = <int>[];
      final j = QualityJob(
        store: store,
        runner: runner,
        platform: platform,
        modelStore: models,
        engineFactory: (_) async => FakeEngine(),
        onQualitySaved: (e) async => saved.add(e),
        modelOf: withFakeQuality,
      );
      expect(await j.run(), QualityJobEnd.finished);
      final e = (await store.entry(id))!;
      expect(e.body, 'seg1 seg2 seg3');
      expect(e.transcriptState, TranscriptState.quality);
      expect(saved, [id]);
      expect(platform.progress.first, '0/3');
      expect(platform.progress.last, '3/3');
      expect(platform.cancels, greaterThanOrEqualTo(1));
      expect(await runner.checkpoints.load(id, TranscriptionTier.quality), isNull);
    });

    test('unplugging mid-segment stops the run and keeps the checkpoint', () async {
      final id = await add();
      final engine = FakeEngine(onSegment: (s) async {
        if (s.start > 0) {
          platform.power = const PowerStatus(charging: false);
          await Future<void>.delayed(const Duration(seconds: 5)); // a slow segment
        }
      });
      final watch = Stopwatch()..start();
      expect(await job(engine).run(), QualityJobEnd.unplugged);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(engine.closed, isTrue);
      expect(platform.cancels, greaterThanOrEqualTo(1));
      final cp = (await runner.checkpoints.load(id, TranscriptionTier.quality))!;
      expect(cp.done, 1);
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
      expect(continuationDelay(QualityJobEnd.unplugged), Duration.zero);

      // Next charge: resumes with the two remaining segments.
      platform.power = const PowerStatus(charging: true);
      final again = FakeEngine();
      expect(await job(again).run(), QualityJobEnd.finished);
      expect(again.calls, hasLength(2));
      expect((await store.entry(id))!.transcriptState, TranscriptState.quality);
    });

    test('a missing file marks the entry failed and the queue goes on', () async {
      final bad = await add(file: 'gone.m4a');
      final good = await add();
      expect(await job(FakeEngine()).run(), QualityJobEnd.finished);
      expect((await store.entry(bad))!.transcriptState, TranscriptState.failed);
      expect((await store.entry(bad))!.transcriptError, 'Plik nagrania niedostępny');
      expect((await store.entry(good))!.transcriptState, TranscriptState.quality);
    });

    test('no downloaded model: nothing runs', () async {
      await add();
      await models.delete(fakeQuality);
      expect(await job(FakeEngine()).run(), QualityJobEnd.noModel);
      expect(platform.decodes, 0);
    });

    test('time budget ends the run with a continuation', () async {
      await add();
      expect(await job(FakeEngine(), budget: Duration.zero).run(), QualityJobEnd.budget);
      expect(continuationDelay(QualityJobEnd.budget), Duration.zero);
      expect(continuationDelay(QualityJobEnd.finished), isNull);
    });

    /// The fast model folder, "downloaded".
    void downloadFastModel() {
      final fast = modelOfTier(TranscriptionTier.fast)!;
      final m = models.modelDir(fast)..createSync(recursive: true);
      for (final f in [
        'encoder.int8.onnx',
        'decoder.int8.onnx',
        'joiner.int8.onnx',
        'tokens.txt',
        'READY',
      ]) {
        File(p.join(m.path, f)).writeAsStringSync('x');
      }
    }

    Future<void> waitForState(int id, TranscriptState s) async {
      for (var i = 0; i < 200; i++) {
        if ((await store.entry(id))!.transcriptState == s) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('fast tier: text appears, no notification, runs only in foreground', () async {
      downloadFastModel();
      final id = await add();
      var qualityScheduled = 0;
      final service = TranscriptionService(
        store: store,
        platform: platform,
        engineFactory: (_) async => FakeEngine(),
        modelStore: () async => models,
        workRoot: () async => Directory(p.join(dir.path, 'work')),
        scheduleQuality: () async {
          qualityScheduled++;
          return true;
        },
      );
      expect(service.hasQuality, isFalse);
      // In the background nothing runs.
      service.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await service.onRecorded(id);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
      expect(platform.decodes, 0);
      // Back in the foreground the fast run starts.
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitForState(id, TranscriptState.fast);
      final e = (await store.entry(id))!;
      expect(e.transcriptState, TranscriptState.fast); // final: no quality tier
      expect(e.body, 'seg1 seg2 seg3');
      expect(platform.progress, isEmpty); // fast never shows a notification
      expect(platform.cancels, 0);
      // Fast only: no quality job was queued, nothing waits for a charger.
      expect(qualityScheduled, 0);
      expect(await store.fastQueue(), isEmpty);
      service.dispose();
    });

    test('fast only, model not downloaded: no hourglass forever; '
        'picked up once the model is there', () async {
      final id = await add();
      final service = TranscriptionService(
        store: store,
        platform: platform,
        engineFactory: (_) async => FakeEngine(),
        modelStore: () async => models,
        workRoot: () async => Directory(p.join(dir.path, 'work')),
        scheduleQuality: () async => true,
      );
      service.kick();
      await waitForState(id, TranscriptState.none);
      expect((await store.entry(id))!.transcriptState, TranscriptState.none);
      expect(service.status.value.kind, FastKind.noModel);

      downloadFastModel();
      service.kick();
      await waitForState(id, TranscriptState.fast);
      final e = (await store.entry(id))!;
      expect(e.transcriptState, TranscriptState.fast);
      expect(e.body, 'seg1 seg2 seg3');
      service.dispose();
    });

    test('with a quality model the fast entry is queued for quality', () async {
      downloadFastModel();
      final id = await add();
      var qualityScheduled = 0;
      final service = TranscriptionService(
        store: store,
        platform: platform,
        engineFactory: (_) async => FakeEngine(),
        modelStore: () async => models,
        workRoot: () async => Directory(p.join(dir.path, 'work')),
        scheduleQuality: () async {
          qualityScheduled++;
          return true;
        },
        modelOf: withFakeQuality,
      );
      service.kick();
      await waitForState(id, TranscriptState.fast);
      expect((await store.qualityQueue()).single.id, id);
      expect(await service.retryFailed(), 0);
      expect(qualityScheduled, greaterThan(0));
      service.dispose();
    });

    // ---- Recording guard and the background fast job (T-46) ------------------

    TranscriptionService serviceWith(
      ValueNotifier<bool> recording,
      AsrEngineFactory factory, {
      Future<bool> Function()? scheduleFast,
      Future<void> Function()? cancelFast,
    }) =>
        TranscriptionService(
          store: store,
          platform: platform,
          engineFactory: factory,
          modelStore: () async => models,
          workRoot: () async => Directory(p.join(dir.path, 'work')),
          scheduleQuality: () async => true,
          scheduleFastInBackground: scheduleFast ?? () async => true,
          cancelFastInBackground: cancelFast ?? () async {},
          recording: recording,
        );

    test('recording in progress: the fast run does not even load the model; '
        'it starts when the recording ends', () async {
      downloadFastModel();
      final id = await add();
      final rec = ValueNotifier(true);
      var loads = 0;
      final service = serviceWith(rec, (_) async {
        loads++;
        return FakeEngine();
      });
      service.kick();
      await service.onRecorded(id);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(loads, 0);
      expect(platform.decodes, 0);
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
      rec.value = false; // saved / stopped
      await waitForState(id, TranscriptState.fast);
      expect((await store.entry(id))!.transcriptState, TranscriptState.fast);
      service.dispose();
    });

    test('a recording that starts mid-run stops it at once: no segment is '
        'decoded or transcribed while recording; it resumes afterwards', () async {
      downloadFastModel();
      final id = await add();
      final rec = ValueNotifier(false);
      final engines = <FakeEngine>[];
      var recordingSegments = 0;
      final service = serviceWith(rec, (_) async {
        final e = FakeEngine(onSegment: (s) async {
          if (rec.value) recordingSegments++;
          if (engines.length == 1 && !rec.value) {
            rec.value = true; // the owner presses record during segment 1
            await Future<void>.delayed(const Duration(seconds: 5));
          }
        });
        engines.add(e);
        return e;
      });
      service.kick();
      for (var i = 0; i < 200 && !rec.value; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(rec.value, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(engines.first.closed, isTrue, reason: 'model unloaded at once');
      expect(engines.first.calls.length, 1);
      final decodesWhileRecording = platform.decodes;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(platform.decodes, decodesWhileRecording);
      expect(engines.length, 1);
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
      rec.value = false;
      await waitForState(id, TranscriptState.fast);
      expect((await store.entry(id))!.transcriptState, TranscriptState.fast);
      expect(recordingSegments, 0); // the running segment started before recording
      service.dispose();
    });

    test('app to the background with entries waiting: the background job is '
        'queued; back in the foreground it is cancelled', () async {
      downloadFastModel();
      await add();
      final rec = ValueNotifier(false);
      var scheduled = 0;
      var cancelled = 0;
      final service = serviceWith(rec, (_) async => FakeEngine(),
          scheduleFast: () async {
        scheduled++;
        return true;
      }, cancelFast: () async {
        cancelled++;
      });
      service.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(scheduled, 1);
      expect(platform.decodes, 0); // the UI service itself does nothing in the background
      service.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(cancelled, 1);
      service.dispose();
    });

    test('nothing waiting: going to the background queues no job', () async {
      downloadFastModel();
      final rec = ValueNotifier(false);
      var scheduled = 0;
      final service = serviceWith(rec, (_) async => FakeEngine(),
          scheduleFast: () async {
        scheduled++;
        return true;
      });
      service.didChangeAppLifecycleState(AppLifecycleState.hidden);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(scheduled, 0);
      service.dispose();
    });

    FastJob fastJob(FakeEngine engine, Future<bool> Function() isRecording,
            {Duration? budget, FastJobLock? lock}) =>
        FastJob(
          store: store,
          runner: runner,
          modelStore: models,
          isRecording: isRecording,
          lock: lock,
          engineFactory: (_) async => engine,
          budget: budget ?? const Duration(minutes: 8),
          pollInterval: const Duration(milliseconds: 20),
        );

    test('fast job: transcribes the queue, then stops (empty queue), '
        'and holds the lock only while it works', () async {
      downloadFastModel();
      final id = await add();
      final lockDir = Directory(p.join(dir.path, 'work'));
      final lock = FastJobLock(lockDir);
      var heldWhileWorking = false;
      final e = FakeEngine(onSegment: (_) async {
        heldWhileWorking = await FastJobLock.isHeld(lockDir);
      });
      expect(await fastJob(e, () async => false, lock: lock).run(), FastJobEnd.finished);
      final entry = (await store.entry(id))!;
      expect(entry.transcriptState, TranscriptState.fast);
      expect(entry.body, 'seg1 seg2 seg3');
      expect(heldWhileWorking, isTrue);
      expect(await FastJobLock.isHeld(lockDir), isFalse);
      expect(platform.progress, isEmpty); // no notification of our own
      expect(await fastJob(FakeEngine(), () async => false).run(), FastJobEnd.nothingToDo);
    });

    test('fast job: a recording in progress means nothing is decoded', () async {
      downloadFastModel();
      final id = await add();
      var loaded = false;
      final j = FastJob(
        store: store,
        runner: runner,
        modelStore: models,
        isRecording: () async => true,
        engineFactory: (_) async {
          loaded = true;
          return FakeEngine();
        },
      );
      expect(await j.run(), FastJobEnd.recording);
      expect(loaded, isFalse);
      expect(platform.decodes, 0);
      expect(fastContinuationDelay(FastJobEnd.recording), isNotNull);
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
    });

    test('fast job: a recording that starts mid-run ends it; the checkpoint '
        'lets the next job resume', () async {
      downloadFastModel();
      final id = await add();
      var rec = false;
      var firstCalls = 0;
      final first = FakeEngine(onSegment: (s) async {
        if (firstCalls++ == 0) return; // segment 1 completes
        rec = true; // recording starts during segment 2
        await Future<void>.delayed(const Duration(seconds: 5));
      });
      final end = await fastJob(first, () async => rec).run();
      expect(end, FastJobEnd.recording);
      expect((await store.entry(id))!.transcriptState, TranscriptState.queuedQuality);
      // Next job (recording over): only the segments that are left.
      rec = false;
      final second = FakeEngine();
      expect(await fastJob(second, () async => false).run(), FastJobEnd.finished);
      expect(second.calls.length, 2);
      final entry = (await store.entry(id))!;
      expect(entry.transcriptState, TranscriptState.fast);
      expect(entry.body.split(' ').length, 3);
    });
  });
}
