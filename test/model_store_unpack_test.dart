import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';

const _c = BenchmarkCandidate(
  id: 'unpack-test',
  title: 'Unpack test',
  kind: ModelKind.transducer,
  archiveName: 'unpack-test.tar.bz2',
);

void main() {
  late Directory root;
  late AsrModelStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('model_store_unpack');
    store = AsrModelStore(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('an archive that is already downloaded is unpacked in the isolate', () async {
    final archive = Archive();
    for (final n in [
      'encoder.int8.onnx',
      'decoder.int8.onnx',
      'joiner.int8.onnx',
      'tokens.txt',
    ]) {
      final data = Uint8List.fromList(
          List.generate(60000, (i) => (i * 7919 + i ~/ 13) % 251));
      archive.addFile(ArchiveFile('pack/$n', data.length, data));
    }
    File(p.join(root.path, _c.archiveName)).writeAsBytesSync(
        BZip2Encoder().encode(TarEncoder().encode(archive)));

    final stages = <String>[];
    final fractions = <double>[];
    final files = await store.ensureReady(_c,
        onStage: stages.add,
        onProgress: (f) {
          if (f != null) fractions.add(f);
        });
    expect(fractions, isNotEmpty); // the unpack bar moves
    expect(stages, contains('Rozpakowywanie'));
    expect(files.tokens, endsWith('tokens.txt'));
    expect(File(p.join(root.path, _c.archiveName)).existsSync(), isFalse);
    expect(await store.readyFiles(_c), isNotNull);
  });

  test('a broken archive fails, is removed, and nothing half-unpacked stays',
      () async {
    final archiveFile = File(p.join(root.path, _c.archiveName))
      ..writeAsBytesSync(List.filled(500, 3));
    await expectLater(
      store.ensureReady(_c, onStage: (_) {}, onProgress: (_) {}),
      throwsA(anything),
    );
    expect(archiveFile.existsSync(), isFalse); // next try downloads again
    expect(await store.readyFiles(_c), isNull);
  });
}
