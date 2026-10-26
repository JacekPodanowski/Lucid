import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Makes the multilingual fast model write Latin script only (T-56).
///
/// The NeMo FastConformer transducer knows 10 languages and sometimes writes
/// Russian for a Polish clip. Its output layer is `joint_net.2` with a float
/// bias per token (kept float in the int8 file). Lowering the bias of every
/// token that has a non-Latin letter makes the decoder unable to pick it. The
/// patch is a same-length float overwrite inside the ONNX protobuf, so no
/// length field changes. The original joiner stays untouched; the patched copy
/// is written next to it as [kPolishJoinerName] (temp file, then rename).

/// File name of the patched joiner, next to the original `joiner.int8.onnx`.
const String kPolishJoinerName = 'joiner_pl.int8.onnx';

/// Name of the output-layer bias tensor of the NeMo joiner.
const String kJoinerBiasName = 'joint_net.2.bias';

/// Added to the bias of a blocked token (a very negative logit shift).
const double kBlockDelta = -1000;

/// A bias at or below this is already blocked (keeps patching idempotent).
const double _kBlockedBelow = -500;

final RegExp _letter = RegExp(r'\p{L}', unicode: true);
final RegExp _latinLetter = RegExp(r'\p{Script=Latin}', unicode: true);

/// True when [token] contains a letter outside the Latin script (Cyrillic,
/// Greek, ...). Digits, punctuation and the word marker `▁` do not count.
bool isNonLatinToken(String token) {
  for (final rune in token.runes) {
    final ch = String.fromCharCode(rune);
    if (_letter.hasMatch(ch) && !_latinLetter.hasMatch(ch)) return true;
  }
  return false;
}

/// Ids of the tokens to block, read from the text of a `tokens.txt`
/// (`<token> <id>` per line; the id is after the last space).
Set<int> nonLatinTokenIds(String tokensText) {
  final ids = <int>{};
  for (final line in tokensText.split('\n')) {
    final l = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
    final cut = l.lastIndexOf(' ');
    if (cut <= 0) continue;
    final id = int.tryParse(l.substring(cut + 1));
    if (id == null) continue;
    if (isNonLatinToken(l.substring(0, cut))) ids.add(id);
  }
  return ids;
}

/// Where the float data of the tensor named [kJoinerBiasName] sits in [onnx].
class BiasLocation {
  const BiasLocation(this.offset, this.length);
  final int offset;
  final int length;
  int get count => length ~/ 4;
}

/// Finds the raw float data of [tensorName] in a serialized ONNX ModelProto
/// (model.graph.initializer[]), walking the protobuf; null when absent.
BiasLocation? findBias(Uint8List onnx, {String tensorName = kJoinerBiasName}) {
  final model = _Reader(onnx, 0, onnx.length);
  while (model.more) {
    final tag = model.tag();
    if (tag == null) return null;
    if (tag.$1 == 7 && tag.$2 == 2) {
      final graph = model.bytes();
      if (graph == null) return null;
      final r = _Reader(onnx, graph.$1, graph.$1 + graph.$2);
      while (r.more) {
        final t = r.tag();
        if (t == null) return null;
        if (t.$1 == 5 && t.$2 == 2) {
          final init = r.bytes();
          if (init == null) return null;
          final found = _tensorBias(onnx, init.$1, init.$1 + init.$2, tensorName);
          if (found != null) return found;
        } else if (!r.skip(t.$2)) {
          return null;
        }
      }
      return null;
    }
    if (!model.skip(tag.$2)) return null;
  }
  return null;
}

BiasLocation? _tensorBias(Uint8List b, int start, int end, String name) {
  final r = _Reader(b, start, end);
  String? tensorName;
  (int, int)? raw;
  while (r.more) {
    final t = r.tag();
    if (t == null) return null;
    if (t.$1 == 8 && t.$2 == 2) {
      final s = r.bytes();
      if (s == null) return null;
      tensorName = String.fromCharCodes(b.sublist(s.$1, s.$1 + s.$2));
    } else if (t.$1 == 9 && t.$2 == 2) {
      raw = r.bytes();
      if (raw == null) return null;
    } else if (!r.skip(t.$2)) {
      return null;
    }
  }
  if (tensorName != name || raw == null || raw.$2 % 4 != 0) return null;
  return BiasLocation(raw.$1, raw.$2);
}

class _Reader {
  _Reader(this.b, this.pos, this.end);
  final Uint8List b;
  int pos;
  final int end;

  bool get more => pos < end;

  int? varint() {
    var result = 0;
    var shift = 0;
    while (pos < end && shift < 64) {
      final v = b[pos++];
      result |= (v & 0x7f) << shift;
      if (v & 0x80 == 0) return result;
      shift += 7;
    }
    return null;
  }

  /// (field number, wire type)
  (int, int)? tag() {
    final v = varint();
    if (v == null) return null;
    return (v >> 3, v & 7);
  }

  /// A length-delimited value: (offset, length).
  (int, int)? bytes() {
    final len = varint();
    if (len == null || len < 0 || pos + len > end) return null;
    final at = pos;
    pos += len;
    return (at, len);
  }

  bool skip(int wire) {
    switch (wire) {
      case 0:
        return varint() != null;
      case 1:
        pos += 8;
      case 2:
        return bytes() != null;
      case 5:
        pos += 4;
      default:
        return false;
    }
    return pos <= end;
  }
}

/// Lowers the bias of every id in [blocked] by [kBlockDelta], in place.
/// Returns how many were changed (ids already blocked are left alone).
/// Throws [FormatException] when the bias tensor is missing or too short.
int patchJoinerBias(Uint8List onnx, Set<int> blocked) {
  final loc = findBias(onnx);
  if (loc == null) throw const FormatException('joiner bias not found');
  final data = ByteData.sublistView(onnx, loc.offset, loc.offset + loc.length);
  var changed = 0;
  for (final id in blocked) {
    if (id < 0 || id >= loc.count) {
      throw FormatException('token id $id outside the bias (${loc.count})');
    }
    final v = data.getFloat32(id * 4, Endian.little);
    if (v > _kBlockedBelow) {
      data.setFloat32(id * 4, v + kBlockDelta, Endian.little);
      changed++;
    }
  }
  return changed;
}

/// True when every id in [blocked] is already blocked in [onnx].
bool isJoinerPatched(Uint8List onnx, Set<int> blocked) {
  final loc = findBias(onnx);
  if (loc == null || blocked.isEmpty) return false;
  final data = ByteData.sublistView(onnx, loc.offset, loc.offset + loc.length);
  for (final id in blocked) {
    if (id >= loc.count) return false;
    if (data.getFloat32(id * 4, Endian.little) > _kBlockedBelow) return false;
  }
  return true;
}

/// The joiner to load: the Polish-only copy of [joinerPath] (made on first
/// use, in a background isolate), or [joinerPath] itself when anything goes
/// wrong. Never throws. The original file is never modified.
Future<String> ensurePolishJoiner(String joinerPath, String tokensPath) async {
  try {
    final patched = p.join(p.dirname(joinerPath), kPolishJoinerName);
    final original = File(joinerPath);
    final target = File(patched);
    if (await target.exists() &&
        await target.length() == await original.length()) {
      return patched;
    }
    final ok = await Isolate.run(() => _buildPatchedFile(joinerPath, tokensPath, patched));
    return ok ? patched : joinerPath;
  } catch (_) {
    return joinerPath;
  }
}

bool _buildPatchedFile(String joinerPath, String tokensPath, String target) {
  final tmp = File('$target.tmp');
  try {
    final blocked = nonLatinTokenIds(File(tokensPath).readAsStringSync());
    if (blocked.isEmpty) return false;
    final bytes = File(joinerPath).readAsBytesSync();
    patchJoinerBias(bytes, blocked);
    tmp.writeAsBytesSync(bytes, flush: true);
    // Read back and check before the rename makes it visible.
    final back = tmp.readAsBytesSync();
    if (back.length != bytes.length || !isJoinerPatched(back, blocked)) {
      tmp.deleteSync();
      return false;
    }
    tmp.renameSync(target);
    return true;
  } catch (_) {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    return false;
  }
}
