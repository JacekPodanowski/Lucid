import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:lucid/features/settings/asr_benchmark_core.dart';

/// Downloads and unpacks the benchmark models into the app documents folder:
/// `<documents>/asr_models/<id>/`. Models are never bundled in the APK.
class AsrModelStore {
  AsrModelStore(this.rootDir);

  /// `<documents>/asr_models`.
  final Directory rootDir;

  static const String _readyMarker = 'READY';

  static Future<AsrModelStore> open() async {
    final docs = await getApplicationDocumentsDirectory();
    return AsrModelStore(Directory(p.join(docs.path, 'asr_models')));
  }

  Directory modelDir(BenchmarkCandidate candidate) =>
      Directory(p.join(rootDir.path, candidate.id));

  File _archiveFile(BenchmarkCandidate candidate) =>
      File(p.join(rootDir.path, candidate.archiveName));

  /// The model files when the model is fully unpacked, else null.
  Future<ModelFiles?> readyFiles(BenchmarkCandidate candidate) async {
    final dir = modelDir(candidate);
    if (!await File(p.join(dir.path, _readyMarker)).exists()) return null;
    return _resolveIn(candidate, dir);
  }

  /// Resolves the model files in [dir] without needing the READY marker (the
  /// marker is only written after this succeeds right after unpacking).
  Future<ModelFiles?> _resolveIn(BenchmarkCandidate candidate, Directory dir) async {
    if (!await dir.exists()) return null;
    final names = await dir
        .list()
        .where((e) => e is File)
        .map((e) => p.basename(e.path))
        .toList();
    return resolveModelFiles(candidate.kind, names);
  }

  /// Full path of [name] inside the model folder of [candidate].
  String pathOf(BenchmarkCandidate candidate, String name) =>
      p.join(modelDir(candidate).path, name);

  /// Downloads (resumable) and unpacks the model. Returns the model files.
  /// [onStage] gets a short Polish label; [onProgress] gets the download
  /// fraction (0..1, null while unknown). Throws on failure; a partial
  /// download is kept, so the next call resumes it.
  Future<ModelFiles> ensureReady(
    BenchmarkCandidate candidate, {
    required void Function(String stage) onStage,
    required void Function(double? fraction) onProgress,
  }) async {
    _cancelled = false;
    final existing = await readyFiles(candidate);
    if (existing != null) return existing;

    await rootDir.create(recursive: true);
    final archive = _archiveFile(candidate);
    if (!await archive.exists()) {
      onStage('Pobieranie');
      await _download(candidate.url, archive, onProgress: onProgress);
    }

    onStage('Rozpakowywanie');
    onProgress(null);
    final dir = modelDir(candidate);
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    try {
      if (!await _extractNative(archive.path, dir.path, onProgress)) {
        await _extract(archive.path, dir.path, onProgress);
      }
    } catch (e) {
      // A broken or half-unpacked archive must not block the next try: drop
      // both, so POBIERZ downloads a fresh copy.
      await _wipe(candidate);
      rethrow;
    }

    final files = await _resolveIn(candidate, dir);
    if (files == null) {
      await _wipe(candidate);
      throw StateError(
        'W archiwum brak potrzebnych plików modelu (encoder, decoder, tokens)',
      );
    }
    await File(p.join(dir.path, _readyMarker)).writeAsString('ok');
    await archive.delete();
    return files;
  }

  bool _cancelled = false;
  void Function()? _abort;

  /// Stops a running download or unpacking (the next [ensureReady] starts
  /// clean). Leaves the partial download in place so it can resume.
  void cancel() {
    _cancelled = true;
    _abort?.call();
  }

  /// Removes the unpacked folder and the archive (not the resumable .part).
  Future<void> _wipe(BenchmarkCandidate candidate) async {
    try {
      final dir = modelDir(candidate);
      if (await dir.exists()) await dir.delete(recursive: true);
      final archive = _archiveFile(candidate);
      if (await archive.exists()) await archive.delete();
    } catch (_) {}
  }

  static const MethodChannel _native = MethodChannel('lucid/transcription');

  /// Unpacks with the Android library (commons-compress, several times faster
  /// than the Dart decoder). Returns false when the platform has no such
  /// method (tests, other platforms) or it failed, so the Dart unpacker runs.
  Future<bool> _extractNative(
    String archivePath,
    String outDir,
    void Function(double? fraction) onProgress,
  ) async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    var running = true;
    final poll = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      if (!running) return;
      try {
        final r = await _native.invokeMapMethod<String, Object?>('unpackProgress');
        final read = (r?['read'] as num?)?.toInt() ?? 0;
        final total = (r?['total'] as num?)?.toInt() ?? 0;
        if (running && total > 0) onProgress((read / total).clamp(0.0, 1.0));
      } catch (_) {}
    });
    _abort = () {};
    try {
      final r = await _native.invokeMapMethod<String, Object?>('unpackTarBz2', {
        'archive': archivePath,
        'outDir': outDir,
        'suffixes': ['.int8.onnx', 'tokens.txt'],
      }).timeout(_stallLimit * 2);
      if (_cancelled) throw StateError('cancelled');
      return r?['ok'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      return false;
    } finally {
      running = false;
      poll.cancel();
      _abort = null;
    }
  }

  /// Unpacks in a background isolate that reports how far it has read the
  /// archive. No progress for [_stallLimit] kills the isolate (a hung unpack
  /// never leaves the screen busy forever).
  Future<void> _extract(
    String archivePath,
    String outDir,
    void Function(double? fraction) onProgress,
  ) async {
    final port = ReceivePort();
    final done = Completer<void>();
    var lastSign = DateTime.now();
    final sub = port.listen((m) {
      lastSign = DateTime.now();
      if (m is double) {
        onProgress(m);
      } else if (m == 'done') {
        if (!done.isCompleted) done.complete();
      } else if (m is String && m.startsWith('error:')) {
        if (!done.isCompleted) done.completeError(StateError(m));
      }
    });
    final isolate = await Isolate.spawn(
      _extractEntry,
      [archivePath, outDir, port.sendPort],
      onError: port.sendPort,
      errorsAreFatal: true,
    );
    _abort = () {
      isolate.kill(priority: Isolate.immediate);
      if (!done.isCompleted) done.completeError(StateError('cancelled'));
    };
    final watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
      if (DateTime.now().difference(lastSign) > _stallLimit) {
        isolate.kill(priority: Isolate.immediate);
        if (!done.isCompleted) {
          done.completeError(TimeoutException('Rozpakowywanie utknęło'));
        }
      }
    });
    try {
      if (_cancelled) throw StateError('cancelled');
      await done.future;
    } finally {
      watchdog.cancel();
      _abort = null;
      await sub.cancel();
      port.close();
      isolate.kill(priority: Isolate.immediate);
    }
  }

  static const Duration _stallLimit = Duration(seconds: 300);

  /// Deletes the unpacked model (and any partial download).
  Future<void> delete(BenchmarkCandidate candidate) async {
    final dir = modelDir(candidate);
    if (await dir.exists()) await dir.delete(recursive: true);
    final archive = _archiveFile(candidate);
    if (await archive.exists()) await archive.delete();
    final part = File('${archive.path}.part');
    if (await part.exists()) await part.delete();
  }

  Future<void> _download(
    String url,
    File target, {
    required void Function(double? fraction) onProgress,
  }) async {
    final part = File('${target.path}.part');
    var have = await part.exists() ? await part.length() : 0;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(Uri.parse(url));
      if (have > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      }
      final response = await request.close();

      final int? total;
      final FileMode mode;
      if (response.statusCode == HttpStatus.partialContent) {
        total = response.contentLength < 0 ? null : have + response.contentLength;
        mode = FileMode.append;
      } else if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        // The partial file does not match the server file: start over next time.
        await response.drain<void>();
        await part.delete();
        throw HttpException('Zakres pobierania nieprawidłowy, spróbuj ponownie');
      } else if (response.statusCode == HttpStatus.ok) {
        have = 0;
        total = response.contentLength < 0 ? null : response.contentLength;
        mode = FileMode.write;
      } else {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}');
      }

      var received = have;
      onProgress(total == null || total == 0 ? null : received / total);
      final sink = part.openWrite(mode: mode);
      var lastReport = DateTime.now();
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 45))) {
          if (_cancelled) throw StateError('cancelled');
          sink.add(chunk);
          received += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastReport) >= const Duration(milliseconds: 250)) {
            lastReport = now;
            onProgress(total == null || total == 0 ? null : received / total);
          }
        }
      } finally {
        await sink.close();
      }
      if (total != null && received != total) {
        throw HttpException('Pobieranie przerwane ($received z $total B)');
      }
      await part.rename(target.path);
    } finally {
      client.close(force: true);
    }
  }
}

/// Runs in a background isolate: streams `<archive>.tar.bz2`, writes the
/// wanted entries flat into [outDir]. Never loads the archive into memory.
void _extractEntry(List<dynamic> args) {
  final port = args[2] as SendPort;
  try {
    _extractWanted(args[0] as String, args[1] as String, port);
    port.send('done');
  } catch (e) {
    port.send('error: $e');
  }
}

void _extractWanted(String archivePath, String outDir, [SendPort? progress]) {
  final input = InputFileStream(archivePath, bufferSize: 1 << 20);
  final extractor = TarBz2Extractor(outDir, isWantedArchiveEntry);
  var last = DateTime.fromMillisecondsSinceEpoch(0); // first tick goes out at once
  extractor.onChunk = () {
    final now = DateTime.now();
    if (now.difference(last) < const Duration(milliseconds: 250)) return;
    last = now;
    final total = input.length;
    if (total > 0) progress?.send((input.position / total).clamp(0.0, 1.0));
  };
  try {
    BZip2Decoder().decodeStream(input, extractor);
  } finally {
    input.closeSync();
    extractor.close();
  }
}

/// Receives the decompressed tar bytes and writes the wanted regular files
/// into [outDir] by base name. A minimal ustar reader: 512-byte headers,
/// data padded to 512. GNU long names and PAX headers are skipped (the
/// wanted files have short names).
class TarBz2Extractor extends OutputStreamBase {
  TarBz2Extractor(this.outDir, this.keep);

  final String outDir;
  final bool Function(String baseName) keep;

  /// Base names written so far.
  final List<String> extracted = [];

  /// Called after every chunk of decompressed bytes (progress reporting).
  void Function()? onChunk;
  int _sinceTick = 0;

  static const int _block = 512;
  static const int _typeRegular0 = 0x00;
  static const int _typeRegular = 0x30; // '0'

  final Uint8List _header = Uint8List(_block);
  int _headerFill = 0;
  int _length = 0;

  /// Bytes still expected for the current data or padding section.
  int _left = 0;
  int _padAfterData = 0;
  _TarState _state = _TarState.header;
  bool _ended = false;
  RandomAccessFile? _out;

  @override
  int get length => _length + _fill;

  /// The bz2 decoder writes one byte at a time; running the tar state machine
  /// per byte is slow, so single bytes are collected here and handed over in
  /// blocks (about 3x faster unpacking on the phone).
  final Uint8List _buf = Uint8List(64 * 1024);
  int _fill = 0;

  @override
  void flush() {
    if (_fill == 0) return;
    final n = _fill;
    _fill = 0;
    _consume(_buf, 0, n);
  }

  @override
  void writeByte(int value) {
    _buf[_fill++] = value & 0xff;
    if (_fill == _buf.length) flush();
  }

  @override
  void writeBytes(List<int> bytes, [int? len]) {
    flush();
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    _consume(data, 0, len ?? data.length);
  }

  @override
  void writeInputStream(InputStreamBase stream) {
    while (!stream.isEOS) {
      writeByte(stream.readByte());
    }
  }

  @override
  void writeUint16(int value) {
    writeByte(value & 0xff);
    writeByte((value >> 8) & 0xff);
  }

  @override
  void writeUint32(int value) {
    writeUint16(value & 0xffff);
    writeUint16((value >> 16) & 0xffff);
  }

  @override
  void writeUint64(int value) {
    writeUint32(value & 0xffffffff);
    writeUint32((value >> 32) & 0xffffffff);
  }

  /// Closes the file being written, if any.
  void close() {
    flush();
    _out?.closeSync();
    _out = null;
  }

  void _consume(Uint8List bytes, int start, int end) {
    _length += end - start;
    // Progress tick every 64 KiB, whichever write method the decoder uses.
    _sinceTick += end - start;
    if (_sinceTick >= 65536) {
      _sinceTick = 0;
      onChunk?.call();
    }
    var i = start;
    while (i < end && !_ended) {
      if (_state == _TarState.header) {
        final n = (end - i) < (_block - _headerFill) ? end - i : _block - _headerFill;
        _header.setRange(_headerFill, _headerFill + n, bytes, i);
        _headerFill += n;
        i += n;
        if (_headerFill == _block) {
          _headerFill = 0;
          _onHeader();
        }
      } else {
        final n = (end - i) < _left ? end - i : _left;
        if (_state == _TarState.data) {
          _out?.writeFromSync(bytes, i, i + n);
        }
        i += n;
        _left -= n;
        if (_left == 0) {
          if (_state == _TarState.data) close();
          if (_state == _TarState.data && _padAfterData > 0) {
            _state = _TarState.pad;
            _left = _padAfterData;
            _padAfterData = 0;
          } else {
            _state = _TarState.header;
          }
        }
      }
    }
  }

  void _onHeader() {
    if (_header.every((b) => b == 0)) {
      // End-of-archive block: nothing more to read.
      _ended = true;
      return;
    }
    final size = _octal(124, 136);
    final typeFlag = _header[156];
    // ustar prefix (bytes 345-500) is used only when the magic says ustar.
    final isUstar = _header[257] == 0x75; // 'u' of "ustar"
    final prefix = isUstar ? _cString(345, 500) : '';
    final name = prefix.isEmpty ? _cString(0, 100) : '$prefix/${_cString(0, 100)}';
    final slash = name.lastIndexOf('/');
    final baseName = slash < 0 ? name : name.substring(slash + 1);

    final isRegular = typeFlag == _typeRegular || typeFlag == _typeRegular0;
    if (isRegular && baseName.isNotEmpty && keep(baseName)) {
      _out = File('$outDir${Platform.pathSeparator}$baseName')
          .openSync(mode: FileMode.write);
      extracted.add(baseName);
    } else {
      _out = null;
    }

    final pad = (_block - size % _block) % _block;
    _padAfterData = pad;
    _left = size;
    if (size > 0) {
      _state = _TarState.data;
    } else {
      // Empty entry: close the (empty) file right away.
      _out?.closeSync();
      _out = null;
      _state = _TarState.pad;
      _left = pad;
      _padAfterData = 0;
      if (_left == 0) _state = _TarState.header;
    }
  }

  int _octal(int from, int to) {
    final text = _cString(from, to).trim();
    if (text.isEmpty) return 0;
    return int.parse(text, radix: 8);
  }

  String _cString(int from, int to) {
    var end = from;
    while (end < to && _header[end] != 0) {
      end++;
    }
    return String.fromCharCodes(_header.sublist(from, end));
  }
}

enum _TarState { header, data, pad }
