import 'dart:isolate';

import 'package:sherpa_onnx/sherpa_onnx.dart';

import 'package:lucid/features/settings/asr_benchmark_core.dart';

/// Input of one benchmark run: full paths of the model files and the audio.
/// Plain values only, so it can be sent to a background isolate.
class BenchmarkRunRequest {
  const BenchmarkRunRequest({
    required this.modelId,
    required this.kind,
    required this.encoderPath,
    required this.decoderPath,
    required this.tokensPath,
    required this.audioPath,
    required this.audioFile,
    required this.rssResetOk,
    this.joinerPath,
    this.modelSizeMb,
    this.run = 1,
  });

  /// Repetition number (1-based); every repetition builds a fresh recognizer.
  final int run;

  /// Download size (MB) for the `meets_fast_targets` column.
  final double? modelSizeMb;

  final String modelId;
  final ModelKind kind;
  final String encoderPath;
  final String decoderPath;
  final String tokensPath;

  /// Transducer models only.
  final String? joinerPath;

  final String audioPath;

  /// Base name of the audio file, for the results.
  final String audioFile;

  /// Whether the peak memory counter was reset before this run.
  final bool rssResetOk;
}

/// Runs one model on one WAV file in a fresh isolate with
/// [benchmarkNumThreads] threads. Never throws: a failure comes back as a
/// result with `error` set. Audio is cut into [benchmarkChunkSeconds] chunks,
/// the same for every model. Only the decode loop counts as decode time;
/// model creation counts as load time.
Future<BenchmarkResult> runBenchmark(BenchmarkRunRequest request) {
  return Isolate.run(() => _benchmarkInIsolate(request));
}

BenchmarkResult _benchmarkInIsolate(BenchmarkRunRequest r) {
  final loadWatch = Stopwatch()..start();
  OfflineRecognizer? recognizer;
  var audioSeconds = 0.0;
  var loadSeconds = 0.0;

  BenchmarkResult failed(String message) => BenchmarkResult(
        run: r.run,
        modelId: r.modelId,
        audioFile: r.audioFile,
        audioSeconds: audioSeconds,
        loadSeconds: loadSeconds,
        decodeSeconds: 0,
        peakRssMb: readPeakRssMb(),
        rssResetOk: r.rssResetOk,
        text: '',
        error: message,
        modelSizeMb: r.modelSizeMb,
      );

  try {
    initBindings(); // every isolate needs its own binding setup

    final isWhisper = r.kind == ModelKind.whisper;
    final isCtc = r.kind == ModelKind.nemoCtc;
    final isTransducer = r.kind == ModelKind.transducer;
    final modelConfig = OfflineModelConfig(
      tokens: r.tokensPath,
      numThreads: benchmarkNumThreads,
      debug: false,
      modelType: isWhisper
          ? 'whisper'
          : isCtc
              ? 'nemo_ctc'
              : 'nemo_transducer',
      // For NeMo CTC the single model file arrives in encoderPath.
      nemoCtc: isCtc
          ? OfflineNemoEncDecCtcModelConfig(model: r.encoderPath)
          : const OfflineNemoEncDecCtcModelConfig(),
      whisper: isWhisper
          ? OfflineWhisperModelConfig(
              encoder: r.encoderPath,
              decoder: r.decoderPath,
              language: 'pl',
              task: 'transcribe',
            )
          : const OfflineWhisperModelConfig(),
      transducer: isTransducer
          ? OfflineTransducerModelConfig(
              encoder: r.encoderPath,
              decoder: r.decoderPath,
              joiner: r.joinerPath ?? '',
            )
          : const OfflineTransducerModelConfig(),
    );
    final config = OfflineRecognizerConfig(
      model: modelConfig,
      feat: FeatureConfig(sampleRate: 16000, featureDim: 80),
    );
    recognizer = OfflineRecognizer(config);
    loadSeconds = loadWatch.elapsedMicroseconds / 1e6;

    final wave = readWave(r.audioPath);
    final total = wave.samples.length;
    if (total == 0) return failed('Pusty plik audio');
    audioSeconds = total / wave.sampleRate;

    final window = wave.sampleRate * benchmarkChunkSeconds;
    final texts = <String>[];
    final decodeWatch = Stopwatch()..start();
    for (var offset = 0; offset < total; offset += window) {
      final end = offset + window < total ? offset + window : total;
      final stream = recognizer.createStream();
      try {
        stream.acceptWaveform(
          samples: wave.samples.sublist(offset, end),
          sampleRate: wave.sampleRate,
        );
        recognizer.decode(stream);
        final text = recognizer.getResult(stream).text.trim();
        if (text.isNotEmpty) texts.add(text);
      } finally {
        stream.free();
      }
    }
    decodeWatch.stop();

    return BenchmarkResult(
      run: r.run,
      modelId: r.modelId,
      audioFile: r.audioFile,
      audioSeconds: audioSeconds,
      loadSeconds: loadSeconds,
      decodeSeconds: decodeWatch.elapsedMicroseconds / 1e6,
      peakRssMb: readPeakRssMb(),
      rssResetOk: r.rssResetOk,
      text: texts.join(' '),
      modelSizeMb: r.modelSizeMb,
    );
  } catch (e) {
    return failed(e.toString());
  } finally {
    recognizer?.free();
  }
}
