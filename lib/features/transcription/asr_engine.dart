import 'dart:async';
import 'dart:isolate';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/transcription/pcm_wav.dart';
import 'package:lucid/features/transcription/segmenter.dart';

/// Everything a recognizer needs, as plain values (sent to the worker isolate).
class AsrModelSpec {
  const AsrModelSpec({
    required this.modelId,
    required this.kind,
    required this.encoderPath,
    required this.decoderPath,
    required this.tokensPath,
    required this.numThreads,
    this.joinerPath,
    this.joinerFallbackPath,
  });

  final String modelId;
  final ModelKind kind;
  final String encoderPath;
  final String decoderPath;
  final String tokensPath;
  final String? joinerPath;

  /// The unpatched joiner: used when the Polish-only joiner fails to load.
  final String? joinerFallbackPath;
  final int numThreads;

  AsrModelSpec withJoiner(String? path) => AsrModelSpec(
        modelId: modelId,
        kind: kind,
        encoderPath: encoderPath,
        decoderPath: decoderPath,
        tokensPath: tokensPath,
        numThreads: numThreads,
        joinerPath: path,
      );
}

/// Thrown by [AsrEngine.transcribe] when the engine was closed mid-segment.
class AsrAborted implements Exception {
  const AsrAborted();
  @override
  String toString() => 'AsrAborted';
}

/// A loaded model that turns audio segments into text.
abstract class AsrEngine {
  /// Text of samples `[segment.start, segment.end)` of the 16 kHz mono WAV.
  Future<String> transcribe(String wavPath, AudioSegment segment);

  /// Unloads the model. A segment in progress finishes in the worker, then
  /// the native memory is freed; its caller gets [AsrAborted] right away.
  Future<void> close();
}

typedef AsrEngineFactory = Future<AsrEngine> Function(AsrModelSpec spec);

/// The real engine: one long-lived isolate holding one sherpa-onnx
/// recognizer, so the UI isolate never runs ML. Loading happens once in
/// [start]; [close] frees the model.
class IsolateAsrEngine implements AsrEngine {
  IsolateAsrEngine._(this._isolate, this._toWorker, this._fromWorker, this._replies);

  final Isolate _isolate;
  final SendPort _toWorker;
  final ReceivePort _fromWorker;
  final Stream<Object?> _replies;
  final Map<int, Completer<String>> _pending = {};
  StreamSubscription<Object?>? _sub;
  int _nextId = 1;
  bool _closed = false;

  /// Spawns the worker and loads the model. Throws a [StateError] with the
  /// loader's message when the model cannot be loaded.
  static Future<AsrEngine> start(AsrModelSpec spec) async {
    final fallback = spec.joinerFallbackPath;
    if (fallback == null || fallback == spec.joinerPath) return _start(spec);
    try {
      return await _start(spec);
    } catch (_) {
      // The patched (Polish-only) joiner did not load: use the original.
      return _start(spec.withJoiner(fallback));
    }
  }

  static Future<AsrEngine> _start(AsrModelSpec spec) async {
    final port = ReceivePort();
    final replies = port.asBroadcastStream();
    final isolate = await Isolate.spawn(
      _workerMain,
      [port.sendPort, spec],
      debugName: 'asr-${spec.modelId}',
    );
    final first = await replies.first;
    if (first is! List || first.length != 2 || first[0] is! SendPort) {
      port.close();
      isolate.kill(priority: Isolate.immediate);
      throw StateError('asr_worker_bad_handshake');
    }
    final error = first[1];
    final engine = IsolateAsrEngine._(isolate, first[0] as SendPort, port, replies);
    if (error != null) {
      await engine.close();
      throw StateError(error as String);
    }
    engine._listen();
    return engine;
  }

  void _listen() {
    _sub = _replies.listen((msg) {
      if (msg is! List || msg.length != 3) return;
      final c = _pending.remove(msg[0] as int);
      if (c == null || c.isCompleted) return;
      final error = msg[2] as String?;
      if (error != null) {
        c.completeError(StateError(error));
      } else {
        c.complete(msg[1] as String);
      }
    });
  }

  @override
  Future<String> transcribe(String wavPath, AudioSegment segment) {
    if (_closed) return Future.error(const AsrAborted());
    final id = _nextId++;
    final c = Completer<String>();
    _pending[id] = c;
    _toWorker.send([id, wavPath, segment.start, segment.end]);
    return c.future;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(const AsrAborted());
    }
    _pending.clear();
    // The worker handles 'close' after the segment it is decoding, frees the
    // recognizer and exits by itself (killing it would leak native memory).
    _toWorker.send(null);
    await _sub?.cancel();
    _fromWorker.close();
    // A worker stuck for minutes is killed as a last resort.
    Timer(const Duration(minutes: 3), () => _isolate.kill());
  }
}

OfflineRecognizerConfig _configOf(AsrModelSpec s) {
  final isWhisper = s.kind == ModelKind.whisper;
  final isCtc = s.kind == ModelKind.nemoCtc;
  final isTransducer = s.kind == ModelKind.transducer;
  return OfflineRecognizerConfig(
    model: OfflineModelConfig(
      tokens: s.tokensPath,
      numThreads: s.numThreads,
      debug: false,
      modelType: isWhisper
          ? 'whisper'
          : isCtc
              ? 'nemo_ctc'
              : 'nemo_transducer',
      nemoCtc: isCtc
          ? OfflineNemoEncDecCtcModelConfig(model: s.encoderPath)
          : const OfflineNemoEncDecCtcModelConfig(),
      whisper: isWhisper
          ? OfflineWhisperModelConfig(
              encoder: s.encoderPath,
              decoder: s.decoderPath,
              language: 'pl',
              task: 'transcribe',
            )
          : const OfflineWhisperModelConfig(),
      transducer: isTransducer
          ? OfflineTransducerModelConfig(
              encoder: s.encoderPath,
              decoder: s.decoderPath,
              joiner: s.joinerPath ?? '',
            )
          : const OfflineTransducerModelConfig(),
    ),
    feat: const FeatureConfig(sampleRate: 16000, featureDim: 80),
  );
}

/// Worker isolate: loads the recognizer, then answers
/// `[id, wavPath, start, end]` with `[id, text, error]`; `null` closes it.
void _workerMain(List<Object?> args) {
  final toMain = args[0] as SendPort;
  final spec = args[1] as AsrModelSpec;
  final inbox = ReceivePort();
  OfflineRecognizer? recognizer;
  try {
    initBindings();
    recognizer = OfflineRecognizer(_configOf(spec));
    toMain.send([inbox.sendPort, null]);
  } catch (e) {
    toMain.send([inbox.sendPort, 'model_load_failed: $e']);
  }

  inbox.listen((msg) {
    if (msg == null) {
      recognizer?.free();
      recognizer = null;
      inbox.close();
      Isolate.exit();
    }
    final m = msg as List<Object?>;
    final id = m[0] as int;
    final rec = recognizer;
    if (rec == null) {
      toMain.send([id, '', 'model_not_loaded']);
      return;
    }
    try {
      // The header is read for every segment (a few bytes): a cached header
      // would go stale when the file at this path is decoded again (relinked
      // recording) and then read the wrong range.
      final wav = PcmWav.open(m[1] as String);
      final samples = wav.readSamples(m[2] as int, m[3] as int);
      final stream = rec.createStream();
      try {
        stream.acceptWaveform(samples: samples, sampleRate: wav.sampleRate);
        rec.decode(stream);
        toMain.send([id, rec.getResult(stream).text.trim(), null]);
      } finally {
        stream.free();
      }
    } catch (e) {
      toMain.send([id, '', 'decode_failed: $e']);
    }
  });
}
