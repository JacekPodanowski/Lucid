import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/log.dart';
import '../migration/wav_scan.dart';
import '../transcription/transcription_platform.dart';

/// Peaks (100 bytes, 0..255, the recorder's scale) of a 16-bit PCM WAV file, or
/// null when the file cannot be read as one. The file is streamed in an
/// isolate, never loaded whole and never on the UI isolate; it is only read.
Future<List<int>?> peaksOfWav(File wav) async {
  final path = wav.path;
  try {
    final scan = await Isolate.run(() => scanWav(File(path)));
    return scan.peaks;
  } on WavFormatException catch (e) {
    AppLog.info('PEAKS', 'cannot read ${p.basename(path)}: ${e.message}');
    return null;
  } catch (e) {
    AppLog.info('PEAKS', 'failed for ${p.basename(path)}: $e');
    return null;
  }
}

/// Gets the peaks of a recording in Music/Lucid by its file name.
abstract class PeaksExtractor {
  /// Null when the recording cannot be decoded or read.
  Future<List<int>?> extract(String fileName);
}

/// Decodes the recording (m4a or wav) to a temporary 16 kHz mono WAV with the
/// native decoder, scans that, and deletes the temporary file. The recording
/// itself is only read.
class NativePeaksExtractor implements PeaksExtractor {
  NativePeaksExtractor({TranscriptionPlatform? platform, Future<Directory> Function()? tempDir})
      : _platform = platform ?? AndroidTranscriptionPlatform(),
        _tempDir = tempDir ?? getTemporaryDirectory;

  final TranscriptionPlatform _platform;
  final Future<Directory> Function() _tempDir;

  @override
  Future<List<int>?> extract(String fileName) async {
    final tmp = File(p.join(
        (await _tempDir()).path, 'peaks_${DateTime.now().microsecondsSinceEpoch}.wav'));
    try {
      final r = await _platform.decodeToWav(fileName, tmp.path);
      if (!r.isOk) {
        AppLog.info('PEAKS', 'decode failed for $fileName: ${r.error}');
        return null;
      }
      return await peaksOfWav(tmp);
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }
}
