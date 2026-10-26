import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../core/log.dart';
import '../../core/recording_flag.dart';

/// Number of peak values stored per recording.
const int kPeakCount = 100;

/// Recordings of this size or smaller are rejected, in bytes.
const int kMinRecordingBytes = 2048;

/// Prefix of temp files, used to find leftovers after a crash.
const String kTempPrefix = 'lucid_rec_';

/// Quietest level mapped to 0 (dBFS).
const double kFloorDb = -60;

/// Maps a dBFS amplitude (as `record` reports it, <= 0) to 0..255.
int normaliseAmplitude(double db) {
  if (db.isNaN) return 0;
  final clamped = db.clamp(kFloorDb, 0.0);
  return (((clamped - kFloorDb) / -kFloorDb) * 255).round();
}

/// Reduces [samples] to exactly [count] values by averaging equal buckets.
/// Fewer samples than [count] are spread (each value repeated across its
/// share); no samples gives [count] zeros.
List<int> downsamplePeaks(List<int> samples, {int count = kPeakCount}) {
  if (samples.isEmpty) return List<int>.filled(count, 0);
  final out = List<int>.filled(count, 0);
  final n = samples.length;
  for (var i = 0; i < count; i++) {
    var start = (i * n) ~/ count;
    var end = ((i + 1) * n) ~/ count;
    if (end <= start) end = start + 1;
    if (end > n) {
      end = n;
      start = n - 1;
    }
    var sum = 0;
    for (var j = start; j < end; j++) {
      sum += samples[j];
    }
    out[i] = (sum / (end - start)).round();
  }
  return out;
}

/// Why a finished recording was rejected.
enum RecordingError { notRecording, missingFile, tooSmall, noDuration, failed }

/// Result of stopping a recording: either a valid file or an [error].
class RecordingResult {
  const RecordingResult.ok({
    required String this.path,
    required Duration this.duration,
    required List<int> this.peaks,
  }) : error = null;

  const RecordingResult.failure(RecordingError this.error)
      : path = null,
        duration = null,
        peaks = null;

  final String? path;
  final Duration? duration;
  final List<int>? peaks;
  final RecordingError? error;

  bool get isOk => error == null;
}

/// Checks a stopped recording: the file must exist, be larger than
/// [kMinRecordingBytes] and the timer duration must be positive.
RecordingError? validateRecording({
  required bool fileExists,
  required int fileSize,
  required Duration duration,
}) {
  if (!fileExists) return RecordingError.missingFile;
  if (fileSize <= kMinRecordingBytes) return RecordingError.tooSmall;
  if (duration <= Duration.zero) return RecordingError.noDuration;
  return null;
}

/// Records AAC-LC `.m4a` (44.1 kHz mono 128 kbps) with the `record` package only.
/// Never uses a second recorder: two recorders on one microphone was the old
/// bug.
class RecorderService {
  RecorderService({
    AudioRecorder? recorder,
    Future<Directory> Function()? tempDir,
    RecordingFlag? flag,
  })  : _recorder = recorder ?? AudioRecorder(),
        _tempDir = tempDir ?? _defaultTempDir,
        _extraLeftoverDirs = tempDir == null ? const [_cacheDir] : const [],
        _flag = flag ?? RecordingFlag();

  /// The cache folder may be emptied by Android at any time (low storage), so
  /// an unsaved recording lives in the app's files folder instead.
  static Future<Directory> _defaultTempDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}recordings_tmp');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Where earlier builds kept the temp recording (still searched for leftovers).
  static Future<Directory> _cacheDir() => getTemporaryDirectory();

  final AudioRecorder _recorder;
  final Future<Directory> Function() _tempDir;
  final List<Future<Directory> Function()> _extraLeftoverDirs;
  final RecordingFlag _flag;

  final ValueNotifier<bool> _recordingState = ValueNotifier<bool>(false);

  /// True from a successful [start] until the recording is stopped or
  /// cancelled. The transcription service pauses while this is true.
  ValueListenable<bool> get recordingState => _recordingState;

  final StreamController<int> _levels = StreamController<int>.broadcast();
  StreamSubscription<Amplitude>? _ampSub;
  final List<int> _samples = <int>[];
  final Stopwatch _clock = Stopwatch();
  String? _path;

  /// Live level (0..255) every 50 ms while recording.
  Stream<int> get levels => _levels.stream;

  bool get isRecording => _path != null;

  Duration get elapsed => _clock.elapsed;

  Future<bool> hasPermission() => _recorder.hasPermission();

  /// Starts recording. Returns false (and logs) if it could not start.
  Future<bool> start() async {
    if (isRecording) return false;
    try {
      if (!await _recorder.hasPermission()) return false;
      final dir = await _tempDir();
      final path =
          '${dir.path}${Platform.pathSeparator}$kTempPrefix${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          // Owner, 2026-10-16: better listening quality (about 1 MB per
          // minute). Transcription resamples to 16 kHz itself.
          sampleRate: 44100,
          numChannels: 1,
          bitRate: 128000,
          // Foreground service of type microphone: keeps recording when the
          // app goes to the background.
          androidConfig: AndroidRecordConfig(
            service: AndroidService(
              title: 'Lucid',
              content: 'Nagrywanie...',
            ),
          ),
        ),
        path: path,
      );
      _path = path;
      _recordingState.value = true;
      await _flag.raise();
      _samples.clear();
      _clock
        ..reset()
        ..start();
      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 50))
          .listen((a) {
        final v = normaliseAmplitude(a.current);
        _samples.add(v);
        if (!_levels.isClosed) _levels.add(v);
      }, onError: (Object _) {});
      return true;
    } catch (e, st) {
      AppLog.error('RECORDER', e, st);
      _path = null;
      _recordingState.value = false;
      await _flag.lower();
      return false;
    }
  }

  /// Stops and validates. A bad file is deleted and reported as an error
  /// result, so the caller never creates an empty entry.
  Future<RecordingResult> stop() async {
    final path = _path;
    if (path == null) {
      return const RecordingResult.failure(RecordingError.notRecording);
    }
    _clock.stop();
    final duration = _clock.elapsed;
    _path = null;
    try {
      await _ampSub?.cancel();
      _ampSub = null;
      final String stopped;
      try {
        stopped = await _recorder.stop() ?? path;
      } finally {
        _recordingState.value = false;
        await _flag.lower();
      }
      final file = File(stopped);
      final exists = await file.exists();
      final size = exists ? await file.length() : 0;
      final err = validateRecording(
          fileExists: exists, fileSize: size, duration: duration);
      if (err != null) {
        if (exists) await _tryDelete(file);
        return RecordingResult.failure(err);
      }
      return RecordingResult.ok(
        path: stopped,
        duration: duration,
        peaks: downsamplePeaks(_samples),
      );
    } catch (e, st) {
      AppLog.error('RECORDER', e, st);
      return const RecordingResult.failure(RecordingError.failed);
    }
  }

  /// Stops and throws the recording away.
  Future<void> cancel() async {
    final path = _path;
    _path = null;
    _clock.stop();
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      await _recorder.cancel();
    } catch (_) {}
    _recordingState.value = false;
    await _flag.lower();
    if (path != null) await _tryDelete(File(path));
  }

  /// Temp recordings left by a crash or kill; the caller offers recovery
  /// (they are never deleted here). Call before [start].
  Future<List<File>> findLeftovers() async {
    try {
      final out = <File>[];
      for (final open in [_tempDir, ..._extraLeftoverDirs]) {
        try {
          final dir = await open();
          if (!await dir.exists()) continue;
          await for (final e in dir.list(followLinks: false)) {
            if (e is File) {
              final name = e.uri.pathSegments.last;
              if (name.startsWith(kTempPrefix) && name.endsWith('.m4a')) {
                if (await e.length() > kMinRecordingBytes) out.add(e);
              }
            }
          }
        } catch (_) {}
      }
      out.sort((a, b) => a.path.compareTo(b.path));
      return out;
    } catch (_) {
      return const <File>[];
    }
  }

  Future<void> dispose() async {
    await _ampSub?.cancel();
    await _levels.close();
    await _flag.lower();
    _recordingState.dispose();
    try {
      await _recorder.dispose();
    } catch (_) {}
  }

  Future<void> _tryDelete(File f) async {
    try {
      await f.delete();
    } catch (_) {}
  }
}

final recorderServiceProvider = Provider<RecorderService>((ref) {
  final s = RecorderService();
  ref.onDispose(s.dispose);
  return s;
});
