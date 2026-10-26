import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Streaming reader for the old zip (stored or deflated entries, no zip64,
/// no encryption). Reads the central directory once, then copies one entry
/// at a time in 64 KB chunks: the zip is never loaded whole and an entry is
/// never held in memory unless it is `data.json` (a few tens of KB).
class LegacyZipReader {
  LegacyZipReader._(this._raf, this._entries);

  static const _chunk = 64 * 1024;
  static const _eocdSig = 0x06054b50;
  static const _cdSig = 0x02014b50;
  static const _localSig = 0x04034b50;

  final RandomAccessFile _raf;
  final Map<String, _ZipEntry> _entries;

  /// Names in the zip (directories excluded), `/` separators.
  Iterable<String> get names => _entries.keys;

  static Future<LegacyZipReader> open(File file) async {
    final raf = await file.open();
    try {
      final entries = await _readDirectory(raf);
      return LegacyZipReader._(raf, entries);
    } catch (_) {
      await raf.close();
      rethrow;
    }
  }

  Future<void> close() => _raf.close();

  /// True when the zip holds [name] (exact path, e.g. `data.json`).
  bool contains(String name) => _entries.containsKey(name);

  /// Finds an entry by file name, preferring `audio/<name>`, then a top-level or
  /// any other entry with the same base name. Returns its path or null.
  String? findByBaseName(String baseName) {
    if (_entries.containsKey('audio/$baseName')) return 'audio/$baseName';
    if (_entries.containsKey(baseName)) return baseName;
    for (final n in _entries.keys) {
      if (n.endsWith('/$baseName')) return n;
    }
    return null;
  }

  /// Reads a small entry (metadata) as text.
  Future<String> readText(String name) async {
    final b = BytesBuilder(copy: false);
    final entry = _require(name);
    await for (final c in _dataStream(entry)) {
      b.add(c);
    }
    return utf8.decode(b.takeBytes(), allowMalformed: true);
  }

  /// Streams entry [name] into [dest] (overwrites). Returns false when the zip
  /// has no such entry. Throws when the data is damaged or truncated.
  Future<bool> extract(String name, File dest) async {
    final entry = _entries[name];
    if (entry == null) return false;
    final sink = dest.openWrite();
    try {
      await sink.addStream(_dataStream(entry));
    } finally {
      await sink.close();
    }
    final written = await dest.length();
    if (written != entry.uncompressedSize) {
      throw FormatException('size mismatch for $name: $written != ${entry.uncompressedSize}');
    }
    return true;
  }

  _ZipEntry _require(String name) {
    final e = _entries[name];
    if (e == null) throw FormatException('no entry $name');
    return e;
  }

  /// Decompressed bytes of [e], read and decoded chunk by chunk.
  Stream<List<int>> _dataStream(_ZipEntry e) async* {
    final start = await _dataStart(e);
    final raw = _rawChunks(start, e.compressedSize);
    if (e.method == 0) {
      yield* raw;
    } else if (e.method == 8) {
      yield* raw.transform(ZLibDecoder(raw: true));
    } else {
      throw FormatException('unsupported compression ${e.method} for ${e.name}');
    }
  }

  Stream<List<int>> _rawChunks(int start, int length) async* {
    var pos = start;
    var left = length;
    while (left > 0) {
      final n = left < _chunk ? left : _chunk;
      await _raf.setPosition(pos);
      final bytes = await _raf.read(n);
      if (bytes.isEmpty) throw const FormatException('truncated zip');
      yield bytes;
      pos += bytes.length;
      left -= bytes.length;
    }
  }

  /// Offset of the data: the local header has its own name and extra lengths.
  Future<int> _dataStart(_ZipEntry e) async {
    await _raf.setPosition(e.localHeaderOffset);
    final h = await _raf.read(30);
    if (h.length < 30 || _u32(h, 0) != _localSig) {
      throw FormatException('bad local header for ${e.name}');
    }
    return e.localHeaderOffset + 30 + _u16(h, 26) + _u16(h, 28);
  }

  static Future<Map<String, _ZipEntry>> _readDirectory(RandomAccessFile raf) async {
    final length = await raf.length();
    // End of central directory: last 22 bytes, plus up to 64 KB of comment.
    final tailLen = length < 65557 ? length : 65557;
    await raf.setPosition(length - tailLen);
    final tail = await raf.read(tailLen);
    var eocd = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (_u32(tail, i) == _eocdSig) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) throw const FormatException('not a zip (no end record)');
    final cdSize = _u32(tail, eocd + 12);
    final cdOffset = _u32(tail, eocd + 16);
    if (cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
      throw const FormatException('zip64 is not supported');
    }

    await raf.setPosition(cdOffset);
    final cd = await raf.read(cdSize);
    if (cd.length != cdSize) throw const FormatException('truncated central directory');

    final entries = <String, _ZipEntry>{};
    var p = 0;
    while (p + 46 <= cd.length && _u32(cd, p) == _cdSig) {
      final method = _u16(cd, p + 10);
      final compSize = _u32(cd, p + 20);
      final uncompSize = _u32(cd, p + 24);
      final nameLen = _u16(cd, p + 28);
      final extraLen = _u16(cd, p + 30);
      final commentLen = _u16(cd, p + 32);
      final localOffset = _u32(cd, p + 42);
      final name = utf8
          .decode(cd.sublist(p + 46, p + 46 + nameLen), allowMalformed: true)
          .replaceAll('\\', '/');
      if (!name.endsWith('/')) {
        entries[name] = _ZipEntry(name, method, compSize, uncompSize, localOffset);
      }
      p += 46 + nameLen + extraLen + commentLen;
    }
    return entries;
  }

  static int _u16(List<int> b, int i) => b[i] | (b[i + 1] << 8);

  static int _u32(List<int> b, int i) =>
      b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);
}

class _ZipEntry {
  const _ZipEntry(this.name, this.method, this.compressedSize, this.uncompressedSize,
      this.localHeaderOffset);
  final String name;
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
}
