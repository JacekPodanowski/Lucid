import 'package:flutter_test/flutter_test.dart';

import 'package:lucid/features/settings/asr_benchmark_core.dart';

BenchmarkResult _run(
  String id, {
  double decode = 1,
  double audio = 20,
  double? peak = 200,
  double? size = 100,
  String? error,
  int run = 1,
  double load = 1,
  String text = 'x',
  String audioFile = 'a.wav',
}) {
  return BenchmarkResult(
    run: run,
    modelId: id,
    audioFile: audioFile,
    audioSeconds: audio,
    loadSeconds: load,
    decodeSeconds: decode,
    peakRssMb: peak,
    rssResetOk: true,
    text: text,
    error: error,
    modelSizeMb: size,
  );
}

void main() {
  // Owner, 2026-10-16: only the NeMo transducer is left as a candidate; the
  // ordering and size rules are tested on made-up candidates.
  BenchmarkCandidate fake(String id, double? mb) => BenchmarkCandidate(
        id: id,
        title: id,
        kind: ModelKind.whisper,
        archiveName: '$id.tar.bz2',
        archiveSizeMb: mb,
      );

  test('candidates are ordered smallest archive first', () {
    final ids = orderBySize([
      fake('big', 639.4),
      fake('small', 102.3),
      fake('mid', 207.6),
    ]).map((c) => c.id).toList();
    expect(ids, ['small', 'mid', 'big']);
  });

  test('the only candidate is the NeMo transducer, no whisper tiny', () {
    expect(benchmarkCandidates.map((c) => c.id),
        ['nemo-fastconformer-transducer-multi-int8']);
  });

  test('big models run on 5 recordings, light ones on 10', () {
    expect(recordingsFor(fake('big', 639.4)), 5);
    expect(recordingsFor(fake('mid', 207.6)), 5);
    expect(recordingsFor(fake('light', 106.5)), 10);
    expect(recordingsFor(benchmarkCandidates.single), 10);
  });

  test('models with a successful CSV row count as measured', () {
    final ok = BenchmarkResult(
      modelId: 'a',
      audioFile: 'x.wav',
      audioSeconds: 10,
      loadSeconds: 1,
      decodeSeconds: 1,
      peakRssMb: 1,
      rssResetOk: true,
      text: 'Ala, "ma"\nkota',
    ).toCsvRow(DateTime(2026));
    final bad = errorResult(modelId: 'b', error: 'boom').toCsvRow(DateTime(2026));
    final csv = '${BenchmarkResult.csvHeader.join(',')}\n$ok\n$bad\n';
    expect(measuredModelIds(csv), {'a'});
    expect(measuredModelIds(''), isEmpty);
  });

  group('pickSpreadAudio', () {
    test('keeps all when there are at most max', () {
      final picked = pickSpreadAudio({'b': 20, 'a': 10, 'c': 30}, max: 10);
      expect(picked, ['a', 'b', 'c']);
    });

    test('spreads 25 files over short to long, 10 of them', () {
      final sizes = {for (var i = 0; i < 25; i++) 'f$i': (i + 1) * 100};
      final picked = pickSpreadAudio(sizes);
      expect(picked.length, 10);
      expect(picked.first, 'f0');
      expect(picked.last, 'f24');
      expect(picked.toSet().length, 10);
      final s = [for (final p in picked) sizes[p]!];
      expect([...s]..sort(), s);
    });

    test('empty gives empty', () {
      expect(pickSpreadAudio({}), isEmpty);
    });
  });

  group('error rows', () {
    test('a model-level failure is a CSV row with the error', () {
      final r = errorResult(modelId: 'm', error: 'brak, miejsca', modelSizeMb: 50);
      expect(r.ok, isFalse);
      expect(r.meetsTargets, isFalse);
      final row = r.toCsvRow(DateTime(2026, 10, 16));
      expect(row, contains(',m,'));
      expect(row, contains('"brak, miejsca"'));
      expect(row, contains(',no,')); // meets_fast_targets
    });
  });

  group('summary', () {
    test('averages RTF, takes max peak, counts failures', () {
      final s = summarizeResults([
        _run('a', decode: 1, audio: 20, peak: 100),
        _run('a', decode: 3, audio: 20, peak: 250),
        _run('a', error: 'boom'),
        _run('b'),
      ]);
      expect(s.map((e) => e.modelId), ['a', 'b']);
      final a = s.first;
      expect(a.runs, 3);
      expect(a.okRuns, 2);
      expect(a.avgRtf, closeTo(0.1, 1e-9));
      expect(a.peakRssMb, 250);
      expect(a.meetsFast, isFalse); // one run failed
      expect(a.error, 'boom');
    });

    test('best fast model is the lowest RTF among those meeting targets', () {
      final s = summarizeResults([
        _run('slow', decode: 2, audio: 20), // rtf 0.1, meets
        _run('quick', decode: 1, audio: 20), // rtf 0.05, meets
        _run('big', decode: 1, audio: 20, size: 600), // too big
        errorResult(modelId: 'broken', error: 'x'),
      ]);
      expect(bestFastModel(s)?.modelId, 'quick');
    });

    test('no model meets the targets gives null', () {
      final s = summarizeResults([
        _run('big', size: 600),
        errorResult(modelId: 'broken', error: 'x'),
      ]);
      expect(bestFastModel(s), isNull);
    });

    test('targets are judged on the worst of the repetitions', () {
      // The mean RTF 0.07 would pass, the worst run (0.11) does not.
      final slowRun = summarizeResults([
        _run('m', run: 1, decode: 1, peak: 200),
        _run('m', run: 2, decode: 1, peak: 200),
        _run('m', run: 3, decode: 2.2, peak: 200), // rtf 0.11
      ]).single;
      expect(slowRun.avgRtf, closeTo(0.07, 1e-9));
      expect(slowRun.worstRtf, closeTo(0.11, 1e-9));
      expect(slowRun.meetsFast, isFalse);

      final bigRam = summarizeResults([
        _run('m', run: 1, peak: 200),
        _run('m', run: 2, peak: 200),
        _run('m', run: 3, peak: 301),
      ]).single;
      expect(bigRam.meetsFast, isFalse);

      final good = summarizeResults([
        _run('m', run: 1, decode: 1, peak: 200),
        _run('m', run: 2, decode: 1.5, peak: 250),
        _run('m', run: 3, decode: 2, peak: 300), // exactly on the limits
      ]).single;
      expect(good.meetsFast, isTrue);
    });

    test('best fast model is ranked by the worst RTF', () {
      final s = summarizeResults([
        // a: mean 0.04 (lower), worst 0.1
        _run('a', run: 1, decode: 0.2),
        _run('a', run: 2, decode: 2),
        _run('a', run: 3, decode: 0.2),
        // b: mean 0.065, worst 0.07 (lower)
        _run('b', run: 1, decode: 1.4),
        _run('b', run: 2, decode: 1.2),
        _run('b', run: 3, decode: 1.3),
      ]);
      expect(bestFastModel(s)?.modelId, 'b');
    });
  });

  group('repetitions', () {
    test('groups by model and recording, runs sorted', () {
      final groups = groupRepetitions([
        _run('a', run: 2),
        _run('b', run: 1),
        _run('a', run: 1),
        _run('a', run: 1, audioFile: 'other.wav'),
        _run('a', run: 3),
      ]);
      expect(groups.length, 3);
      expect(groups[0].modelId, 'a');
      expect(groups[0].audioFile, 'a.wav');
      expect(groups[0].runs.map((r) => r.run), [1, 2, 3]);
      expect(groups[1].modelId, 'b');
      expect(groups[2].audioFile, 'other.wav');
    });

    test('mean, max and per-run values of RTF, load and RAM', () {
      final g = groupRepetitions([
        _run('a', run: 1, decode: 2, load: 1.0, peak: 100),
        _run('a', run: 2, decode: 4, load: 3.0, peak: 300),
        _run('a', run: 3, decode: 3, load: 2.0, peak: 200),
      ]).single;
      expect(g.rtfs, [closeTo(0.1, 1e-9), closeTo(0.2, 1e-9), closeTo(0.15, 1e-9)]);
      expect(g.meanRtf, closeTo(0.15, 1e-9));
      expect(g.worstRtf, closeTo(0.2, 1e-9));
      expect(g.meanLoad, closeTo(2.0, 1e-9));
      expect(g.worstLoad, 3.0);
      expect(g.meanPeak, closeTo(200, 1e-9));
      expect(g.worstPeak, 300);
      expect(formatValues(g.rtfs, 2), '0.10 / 0.20 / 0.15');
      expect(formatValues([1.0, null, 3.456], 1), '1.0 / - / 3.5');
    });

    test('group meets targets only on its worst run', () {
      final ok = groupRepetitions([
        _run('a', run: 1, decode: 1),
        _run('a', run: 2, decode: 2),
        _run('a', run: 3, decode: 1.5),
      ]).single;
      expect(ok.meetsFast, isTrue);
      final bad = groupRepetitions([
        _run('a', run: 1, decode: 1),
        _run('a', run: 2, decode: 2.5),
        _run('a', run: 3, decode: 1.5),
      ]).single;
      expect(bad.meetsFast, isFalse);
    });

    test('a failed run keeps its error and disqualifies the group', () {
      final g = groupRepetitions([
        _run('a', run: 1),
        _run('a', run: 2, error: 'boom'),
      ]).single;
      expect(g.okRuns.length, 1);
      expect(g.error, 'boom');
      expect(g.meetsFast, isFalse);
      expect(g.rtfs[1], isNull);
    });

    test('first transcript is shown and differing transcripts are flagged', () {
      final same = groupRepetitions([
        _run('a', run: 1, text: 'Ala ma kota'),
        _run('a', run: 2, text: ' Ala  ma kota '),
        _run('a', run: 3, text: 'Ala ma kota'),
      ]).single;
      expect(same.transcriptsDiffer, isFalse);
      expect(same.firstText, 'Ala ma kota');

      final diff = groupRepetitions([
        _run('a', run: 1, text: 'Ala ma kota'),
        _run('a', run: 2, text: 'Ala ma kot'),
        _run('a', run: 3, text: 'Ala ma kota'),
      ]).single;
      expect(diff.transcriptsDiffer, isTrue);
      expect(diff.firstText, 'Ala ma kota');
    });
  });

  group('quality (WER) against the reference text', () {
    BenchmarkResult result(String text,
            {String file = referenceAudioFile, String? error}) =>
        BenchmarkResult(
          modelId: 'm',
          audioFile: file,
          audioSeconds: 40,
          loadSeconds: 1,
          decodeSeconds: 4,
          peakRssMb: 200,
          rssResetOk: true,
          text: text,
          error: error,
        );

    test('the exact reference is 0, ignoring case and punctuation', () {
      expect(wordErrorRate(referenceText, referenceText.toUpperCase()), 0);
      expect(wordErrorRate('Ala ma kota.', 'ala, ma kota'), 0);
    });

    test('counts substitutions, deletions and insertions', () {
      expect(wordErrorRate('a b c d', 'a x c d'), 0.25);
      expect(wordErrorRate('a b c d', 'a c d'), 0.25);
      expect(wordErrorRate('a b c d', 'a b x c d'), 0.25);
      expect(wordErrorRate('a b', 'x y z'), 1.5);
      expect(wordErrorRate('', 'a'), isNull);
    });

    test('Polish letters are kept, fillers can be dropped', () {
      expect(normalizeWords('Zażółć gęślą, jaźń!'), ['zażółć', 'gęślą', 'jaźń']);
      expect(normalizeWords('no... yyy, eee tak', dropFillers: true), ['no', 'tak']);
      final noFillers = referenceText
          .replaceAll(RegExp(r'\b(yyy|eee|hmm|uh)\b,?\s*'), '');
      expect(wordErrorRate(referenceText, noFillers), greaterThan(0));
      expect(
        wordErrorRate(referenceText, noFillers, dropFillers: true),
        0,
      );
    });

    test('only the reference recording gets a WER, failed runs none', () {
      expect(result(referenceText).wer, 0);
      expect(result(referenceText, file: 'lucid_1.wav').wer, isNull);
      expect(result(referenceText, error: 'x').werContent, isNull);
      // The plain reading has its own text: the hesitation text scores worse
      // against it only by the hesitation words.
      expect(result(normalText, file: normalAudioFile).wer, 0);
      expect(result(referenceText, file: normalAudioFile).wer, greaterThan(0));
      // Only the spoken "no" is left over once the hesitation sounds are gone.
      expect(
        result(referenceText, file: normalAudioFile).werContent,
        closeTo(0.01, 0.005),
      );
      final row = result(referenceText).toCsvRow(DateTime(2026)).split(',');
      expect(row[row.length - 2], '0.000');
      expect(row.last, '0.000');
    });

    test('summary averages the WER and picks the best model', () {
      final good = result(referenceText);
      final bad = BenchmarkResult(
        modelId: 'bad',
        audioFile: referenceAudioFile,
        audioSeconds: 40,
        loadSeconds: 1,
        decodeSeconds: 4,
        peakRssMb: 200,
        rssResetOk: true,
        text: 'zupełnie inny tekst',
      );
      final s = summarizeResults([good, bad]);
      expect(s[0].meanWer, 0);
      expect(s[1].meanWer, closeTo(1, 0.1));
      expect(bestQualityModel(s)!.modelId, 'm');
    });
  });

  group('parallel downloads', () {
    test('never more than the limit at once, everything runs', () async {
      var running = 0;
      var peak = 0;
      final done = <int>[];
      await forEachParallel<int>(List.generate(7, (i) => i), 3, (i) async {
        running++;
        if (running > peak) peak = running;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        running--;
        done.add(i);
      });
      expect(peak, 3);
      expect(done.toSet(), {0, 1, 2, 3, 4, 5, 6});
    });

    test('a failing task does not stop the others; the error is rethrown', () async {
      final done = <int>[];
      await expectLater(
        forEachParallel<int>([0, 1, 2, 3], 2, (i) async {
          if (i == 1) throw StateError('boom');
          done.add(i);
        }),
        throwsStateError,
      );
      expect(done.toSet(), {0, 2, 3});
    });
  });

  test('the reference recording is always among the picks', () {
    final sizes = {
      for (var i = 0; i < 30; i++) '/d/lucid_$i.wav': 1000 + i * 100,
      '/d/$referenceAudioFile': 1250,
    };
    final picks = pickSpreadAudio(sizes);
    expect(picks.length, 10);
    expect(picks, contains('/d/$referenceAudioFile'));
  });
}
