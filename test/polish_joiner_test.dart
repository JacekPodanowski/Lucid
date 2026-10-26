import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lucid/features/transcription/polish_joiner.dart';
import 'package:path/path.dart' as p;

List<int> _varint(int v) {
  final out = <int>[];
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v);
  return out;
}

List<int> _field(int no, List<int> payload) =>
    [..._varint(no << 3 | 2), ..._varint(payload.length), ...payload];

/// A tiny ModelProto: a decoy tensor and the bias tensor in graph.initializer.
Uint8List _model(List<double> bias, {String name = kJoinerBiasName}) {
  final raw = ByteData(bias.length * 4);
  for (var i = 0; i < bias.length; i++) {
    raw.setFloat32(i * 4, bias[i], Endian.little);
  }
  final tensor = [
    ..._varint(1 << 3), ..._varint(bias.length), // dims
    ..._varint(2 << 3), 1, // data_type float
    ..._field(8, name.codeUnits),
    ..._field(9, raw.buffer.asUint8List()),
  ];
  final decoy = [
    ..._field(8, 'other'.codeUnits),
    ..._field(9, Uint8List(8)),
  ];
  final graph = [
    ..._field(1, [..._field(1, kJoinerBiasName.codeUnits)]), // node mentioning the name
    ..._field(5, decoy),
    ..._field(5, tensor),
  ];
  return Uint8List.fromList([
    ..._varint(1 << 3), 8, // ir_version
    ..._field(7, graph),
  ]);
}

double _at(Uint8List m, int id) {
  final loc = findBias(m)!;
  return ByteData.sublistView(m).getFloat32(loc.offset + id * 4, Endian.little);
}

void main() {
  realModelTest();
  test('isNonLatinToken: Cyrillic and Greek yes, Polish and punctuation no', () {
    expect(isNonLatinToken('ва'), isTrue);
    expect(isNonLatinToken('▁ра'), isTrue);
    expect(isNonLatinToken('αβ'), isTrue);
    expect(isNonLatinToken('▁zażółć'), isFalse);
    expect(isNonLatinToken('ą'), isFalse);
    expect(isNonLatinToken('▁'), isFalse);
    expect(isNonLatinToken('.'), isFalse);
    expect(isNonLatinToken('<unk>'), isFalse);
  });

  test('nonLatinTokenIds reads the id after the last space', () {
    expect(nonLatinTokenIds('<unk> 0\n▁ 1\nва 2\nsię 3\r\nя 4\n'), {2, 4});
  });

  test('patch lowers only the blocked ids and is idempotent', () {
    final m = _model([1.5, 2.5, 3.5, 4.5]);
    expect(patchJoinerBias(m, {1, 3}), 2);
    expect(_at(m, 0), 1.5);
    expect(_at(m, 1), lessThan(-900));
    expect(_at(m, 2), 3.5);
    expect(_at(m, 3), lessThan(-900));
    final before = Uint8List.fromList(m);
    expect(patchJoinerBias(m, {1, 3}), 0);
    expect(m, before);
    expect(isJoinerPatched(m, {1, 3}), isTrue);
    expect(isJoinerPatched(m, {0}), isFalse);
  });

  test('missing bias or out-of-range id throws FormatException', () {
    expect(() => patchJoinerBias(_model([1], name: 'x'), {0}), throwsFormatException);
    expect(() => patchJoinerBias(_model([1, 2]), {5}), throwsFormatException);
    expect(findBias(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('ensurePolishJoiner writes a copy, keeps the original, falls back', () async {
    final dir = await Directory.systemTemp.createTemp('pj');
    try {
      final joiner = File(p.join(dir.path, 'joiner.int8.onnx'));
      final tokens = File(p.join(dir.path, 'tokens.txt'));
      final orig = _model([1, 2, 3]);
      await joiner.writeAsBytes(orig);
      await tokens.writeAsString('a 0\nва 1\nb 2\n');
      final used = await ensurePolishJoiner(joiner.path, tokens.path);
      expect(p.basename(used), kPolishJoinerName);
      expect(await joiner.readAsBytes(), orig); // original untouched
      expect(_at(await File(used).readAsBytes(), 1), lessThan(-900));
      expect(File('$used.tmp').existsSync(), isFalse);
      // second call reuses the file
      expect(await ensurePolishJoiner(joiner.path, tokens.path), used);

      // garbage joiner: original path comes back, nothing written
      final bad = File(p.join(dir.path, 'x', 'joiner.int8.onnx'))..createSync(recursive: true);
      await bad.writeAsBytes([1, 2, 3, 4]);
      expect(await ensurePolishJoiner(bad.path, tokens.path), bad.path);
      expect(File(p.join(bad.parent.path, kPolishJoinerName)).existsSync(), isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}

/// Real-model check: only runs where the benchmark model copy exists (the
/// owner's PC), compares the Dart patch with the python/onnx reference.
void realModelTest() {
  const dir = r'C:/Users/Jacek/AppData/Local/Temp/claude/c--Users-Jacek-Stuff-Sprzety-Lucid/ae5de85e-1222-4a5d-8f48-f3cb76bb51e5/scratchpad';
  final src = File('$dir/models/nemo-fastconformer-transducer-multi-int8/joiner.int8.onnx');
  final ref = File('$dir/patched/joiner.int8.onnx');
  final tok = File('$dir/models/nemo-fastconformer-transducer-multi-int8/tokens.txt');
  test('real joiner: Dart patch equals the onnx-python reference',
      skip: !(src.existsSync() && ref.existsSync() && tok.existsSync()), () {
    final bytes = src.readAsBytesSync();
    final ids = nonLatinTokenIds(tok.readAsStringSync());
    expect(ids.length, 720);
    expect(patchJoinerBias(bytes, ids), 720);
    final want = ref.readAsBytesSync();
    final a = findBias(bytes)!, b = findBias(want)!;
    expect(a.count, 2561);
    expect(b.count, 2561);
    final da = ByteData.sublistView(bytes), db = ByteData.sublistView(want);
    for (var i = 0; i < a.count; i++) {
      expect(da.getFloat32(a.offset + 4 * i, Endian.little),
          db.getFloat32(b.offset + 4 * i, Endian.little));
    }
  });
}
