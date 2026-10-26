import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';

void main() {
  group('real-time factor', () {
    test('decode seconds divided by audio seconds', () {
      expect(realTimeFactor(2.0, 10.0), closeTo(0.2, 1e-9));
      expect(realTimeFactor(15.0, 10.0), closeTo(1.5, 1e-9));
    });

    test('no audio gives null, not a division by zero', () {
      expect(realTimeFactor(1.0, 0.0), isNull);
    });
  });

  group('peak memory', () {
    test('reads VmHWM in kB from a status text', () {
      const status = 'Name:\tlucid\n'
          'VmPeak:\t 2000000 kB\n'
          'VmHWM:\t  512340 kB\n'
          'VmRSS:\t  400000 kB\n';
      expect(parseVmHwmKb(status), 512340);
    });

    test('missing VmHWM gives null', () {
      expect(parseVmHwmKb('Name:\tlucid\nVmRSS:\t 400 kB\n'), isNull);
    });
  });

  group('CSV formatting', () {
    test('quotes fields with commas, quotes and line breaks', () {
      expect(csvField('plain'), 'plain');
      expect(csvField('a,b'), '"a,b"');
      expect(csvField('say "hi"'), '"say ""hi"""');
      expect(csvField('line1\nline2'), '"line1\nline2"');
    });

    test('a result row has every column, numbers fixed, text escaped', () {
      final result = BenchmarkResult(
        modelId: 'whisper-small',
        audioFile: 'lucid_1.wav',
        audioSeconds: 10.0,
        loadSeconds: 1.234,
        decodeSeconds: 4.5,
        peakRssMb: 512.34,
        rssResetOk: true,
        text: 'Ala, ma "kota"',
      );
      final row = result.toCsvRow(DateTime(2026, 10, 16, 6, 0));
      expect(
        row,
        '2026-10-16T06:00:00.000,whisper-small,lucid_1.wav,1,10.00,1.23,4.50,'
        '0.450,512.3,yes,no,,"Ala, ma ""kota""",,',
      );
      expect(BenchmarkResult.csvHeader.length, 15);
      expect(BenchmarkResult.csvHeader[3], 'run');
      expect(BenchmarkResult.csvHeader[10], 'meets_fast_targets');
      expect(BenchmarkResult.csvHeader[12], 'text');
      expect(BenchmarkResult.csvHeader.last, 'wer_content');
      expect(benchmarkCsvFileName, isNot(benchmarkLegacyCsvFileName));
    });

    test('a failed run keeps empty numeric fields and the error', () {
      const result = BenchmarkResult(
        modelId: 'parakeet-tdt-0.6b-v3',
        audioFile: 'lucid_2.wav',
        audioSeconds: 0,
        loadSeconds: 0.5,
        decodeSeconds: 0,
        peakRssMb: null,
        rssResetOk: false,
        text: '',
        error: 'Pusty plik audio',
      );
      expect(result.ok, isFalse);
      expect(
        result.toCsvRow(DateTime(2026, 10, 16)),
        '2026-10-16T00:00:00.000,parakeet-tdt-0.6b-v3,lucid_2.wav,1,0.00,0.50,0.00,'
        ',,no,no,Pusty plik audio,,,',
      );
    });

    test('the run number is written to the run column', () {
      const result = BenchmarkResult(
        modelId: 'm',
        audioFile: 'a.wav',
        audioSeconds: 10,
        loadSeconds: 1,
        decodeSeconds: 1,
        peakRssMb: 100,
        rssResetOk: true,
        text: 'x',
        run: 3,
      );
      final cells = result.toCsvRow(DateTime(2026)).split(',');
      expect(cells[BenchmarkResult.csvHeader.indexOf('run')], '3');
    });

    test('meets_fast_targets is yes only when rtf, size and RAM all pass', () {
      BenchmarkResult run({double decode = 1.0, double? ram = 250, double? mb}) =>
          BenchmarkResult(
            modelId: 'm',
            audioFile: 'a.wav',
            audioSeconds: 10,
            loadSeconds: 1,
            decodeSeconds: decode,
            peakRssMb: ram,
            rssResetOk: true,
            text: 'x',
            modelSizeMb: mb,
          );
      expect(run(mb: 90).meetsTargets, isTrue); // rtf 0.1 is allowed
      expect(run(mb: 90).toCsvRow(DateTime(2026)), contains(',yes,yes,,x,,'));
      expect(run(decode: 1.1, mb: 90).meetsTargets, isFalse);
      expect(run(mb: 100.1).meetsTargets, isFalse);
      expect(run(mb: 90, ram: 301).meetsTargets, isFalse);
      expect(run(mb: 90, ram: null).meetsTargets, isFalse);
      expect(run().meetsTargets, isFalse); // unknown size
    });

    test('appendCsvRows writes the header once', () {
      final dir = Directory.systemTemp.createTempSync('asr_csv_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, benchmarkCsvFileName));

      appendCsvRows(file, ['row,1']);
      appendCsvRows(file, ['row,2']);

      final lines = file.readAsLinesSync();
      expect(lines.first, BenchmarkResult.csvHeader.join(','));
      expect(lines.sublist(1), ['row,1', 'row,2']);
    });
  });

  group('model files', () {
    test('wanted archive entries are the int8 models and tokens', () {
      expect(isWantedArchiveEntry('small-encoder.int8.onnx'), isTrue);
      expect(isWantedArchiveEntry('small-tokens.txt'), isTrue);
      expect(isWantedArchiveEntry('small-encoder.onnx'), isFalse);
      expect(isWantedArchiveEntry('test.wav'), isFalse);
    });

    test('whisper needs encoder, decoder and tokens', () {
      final files = resolveModelFiles(ModelKind.whisper, [
        'small-encoder.int8.onnx',
        'small-decoder.int8.onnx',
        'small-tokens.txt',
        'small-encoder.onnx',
      ]);
      expect(files, isNotNull);
      expect(files!.encoder, 'small-encoder.int8.onnx');
      expect(files.decoder, 'small-decoder.int8.onnx');
      expect(files.tokens, 'small-tokens.txt');
      expect(files.joiner, isNull);

      expect(
        resolveModelFiles(ModelKind.whisper, ['small-encoder.int8.onnx']),
        isNull,
      );
    });

    test('transducer also needs the joiner', () {
      const names = [
        'encoder.int8.onnx',
        'decoder.int8.onnx',
        'joiner.int8.onnx',
        'tokens.txt',
      ];
      final files = resolveModelFiles(ModelKind.transducer, names);
      expect(files!.joiner, 'joiner.int8.onnx');
      expect(
        resolveModelFiles(ModelKind.transducer, names.take(3)),
        isNull,
      );
    });
  });

  group('candidates (T-23)', () {
    test('ids and archive names are unique, urls point at the release', () {
      final ids = benchmarkCandidates.map((c) => c.id).toSet();
      expect(ids.length, benchmarkCandidates.length);
      for (final c in benchmarkCandidates) {
        expect(c.url, startsWith(asrReleaseBaseUrl));
        expect(c.url, endsWith('.tar.bz2'));
        expect(c.archiveSizeMb, isNotNull, reason: c.id);
      }
    });

    test('the NeMo multilingual (Polish) transducer is listed with the right kind',
        () {
      // The CTC sibling and the Whisper/Parakeet candidates were removed
      // (owner, 2026-10-16); their results are kept in comments in the core.
      final byId = {for (final c in benchmarkCandidates) c.id: c};
      final tdt = byId['nemo-fastconformer-transducer-multi-int8']!;
      expect(tdt.kind, ModelKind.transducer);
      expect(tdt.archiveName, contains('-pl-'));
    });

    test('NeMo CTC needs model.int8.onnx and tokens, no decoder or joiner', () {
      final files = resolveModelFiles(
        ModelKind.nemoCtc,
        ['model.int8.onnx', 'tokens.txt'],
      );
      expect(files, isNotNull);
      expect(files!.encoder, 'model.int8.onnx');
      expect(files.tokens, 'tokens.txt');
      expect(files.joiner, isNull);
      expect(resolveModelFiles(ModelKind.nemoCtc, ['model.int8.onnx']), isNull);
      expect(resolveModelFiles(ModelKind.nemoCtc, ['tokens.txt']), isNull);
      // fallback name, but never a transducer part
      expect(
        resolveModelFiles(ModelKind.nemoCtc, ['x.int8.onnx', 'tokens.txt']),
        isNotNull,
      );
      expect(
        resolveModelFiles(
            ModelKind.nemoCtc, ['encoder.int8.onnx', 'tokens.txt']),
        isNull,
      );
    });
  });

  group('tar.bz2 extraction', () {
    test('writes only wanted regular files, flat, with exact contents', () {
      final random = Random(7);
      Uint8List bytesOf(int n) =>
          Uint8List.fromList(List<int>.generate(n, (_) => random.nextInt(256)));

      final wanted = {
        'pack/a.int8.onnx': bytesOf(1000),
        'pack/c-tokens.txt': Uint8List(0),
        'pack/d.int8.onnx': bytesOf(512),
        'pack/e.int8.onnx': bytesOf(513),
        'pack/f.int8.onnx': bytesOf(5000),
      };
      final unwanted = {
        'pack/b.onnx': bytesOf(300),
        'pack/test.wav': bytesOf(700),
      };

      final archive = Archive();
      for (final entry in {...wanted, ...unwanted}.entries) {
        archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
      }
      final tar = TarEncoder().encode(archive);
      final bz2 = BZip2Encoder().encode(tar);

      final dir = Directory.systemTemp.createTempSync('asr_tar_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final archiveFile = File(p.join(dir.path, 'pack.tar.bz2'))
        ..writeAsBytesSync(bz2);
      final outDir = Directory(p.join(dir.path, 'out'))..createSync();

      final extractor = TarBz2Extractor(outDir.path, isWantedArchiveEntry);
      final input = InputFileStream(archiveFile.path);
      try {
        BZip2Decoder().decodeStream(input, extractor);
      } finally {
        input.closeSync();
        extractor.close();
      }

      expect(
        extractor.extracted.toSet(),
        wanted.keys.map(p.basename).toSet(),
      );
      for (final entry in wanted.entries) {
        final written = File(p.join(outDir.path, p.basename(entry.key)));
        expect(written.readAsBytesSync(), entry.value, reason: entry.key);
      }
      expect(File(p.join(outDir.path, 'b.onnx')).existsSync(), isFalse);
      expect(File(p.join(outDir.path, 'test.wav')).existsSync(), isFalse);
    });
  });
}
