import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/transcription/asr_engine.dart';
import 'package:lucid/features/transcription/checkpoint.dart';
import 'package:lucid/features/transcription/pcm_wav.dart';
import 'package:lucid/features/transcription/polish_joiner.dart';
import 'package:lucid/features/transcription/segmenter.dart';
import 'package:lucid/features/transcription/text_commands.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';

enum RunOutcome {
  /// All segments transcribed; [EntryRunResult.text] holds the final text.
  done,

  /// Stopped before the end (unplugged, hot, app in the background, time
  /// limit); the checkpoint keeps the finished segments.
  stopped,

  /// The file is missing or cannot be decoded: the entry is marked failed.
  failedPermanent,

  /// Something that may work next time (model not loaded, I/O): nothing changes.
  failedTransient,
}

class EntryRunResult {
  const EntryRunResult(this.outcome, {this.text, this.error});
  final RunOutcome outcome;
  final String? text;
  final String? error;
}

/// Transcribes one entry with one loaded model, segment by segment:
/// decode the m4a to a 16 kHz WAV (cache), plan the segments (silence
/// skipped), then ask [AsrEngine] for each segment, saving a checkpoint after
/// every one. Shared by the fast tier (UI engine) and the quality job
/// (WorkManager engine). Never throws.
class TranscriptionRunner {
  TranscriptionRunner({
    required this.platform,
    required this.checkpoints,
    required this.pcmDir,
  });

  final TranscriptionPlatform platform;
  final CheckpointStore checkpoints;

  /// Where decoded WAVs are kept while an entry is being transcribed.
  final Directory pcmDir;

  /// One file per entry AND tier: the fast tier (UI engine) and the quality
  /// job (WorkManager engine) may work on the same entry at the same time
  /// (a just-recorded entry is in both queues while the phone charges). With
  /// one shared `<id>.wav` one tier deleted (or re-decoded) the file under the
  /// other: `decode_failed: PathNotFoundException .../pcm/<id>.wav`.
  String wavPathOf(int entryId, TranscriptionTier tier) =>
      p.join(pcmDir.path, '$entryId.${tier.name}.wav');

  Future<EntryRunResult> run({
    required Entry entry,
    required TranscriptionTier tier,
    required String modelId,
    required AsrEngine engine,
    required List<TextCommandRule> rules,
    required Future<bool> Function() mayContinue,
    void Function(int done, int total)? onProgress,
  }) async {
    final fileName = entry.audioFileName;
    if (fileName == null || fileName.isEmpty) {
      return const EntryRunResult(RunOutcome.failedPermanent, error: 'Brak pliku nagrania');
    }
    final wavPath = wavPathOf(entry.id, tier);
    final clock = Stopwatch()..start();
    try {
      // 1. Decoded audio (kept from an interrupted run, else decoded now).
      PcmWav? wav = _openOrNull(wavPath);
      if (wav == null) {
        await pcmDir.create(recursive: true);
        final decoded = await platform.decodeToWav(fileName, wavPath);
        if (!decoded.isOk) {
          await _deleteWav(entry.id, tier);
          final msg = decoded.error!.startsWith('file_missing')
              ? 'Plik nagrania niedostępny'
              : 'Nie można odczytać nagrania (${decoded.error})';
          return EntryRunResult(
            decoded.isPermanent ? RunOutcome.failedPermanent : RunOutcome.failedTransient,
            error: msg,
          );
        }
        wav = _openOrNull(wavPath);
        if (wav == null) {
          await _deleteWav(entry.id, tier);
          return const EntryRunResult(RunOutcome.failedPermanent,
              error: 'Nie można odczytać nagrania (wav)');
        }
      }

      // 2. Segment plan: from the checkpoint when it matches, else new.
      var cp = await checkpoints.load(entry.id, tier);
      if (cp == null ||
          !cp.matches(
            modelId: modelId,
            audioFileName: fileName,
            totalSamples: wav.totalSamples,
          )) {
        cp = TranscriptionCheckpoint(
          entryId: entry.id,
          modelId: modelId,
          audioFileName: fileName,
          totalSamples: wav.totalSamples,
          segments: planSegments(
            frameRms: wav.frameLevels(),
            totalSamples: wav.totalSamples,
            sampleRate: wav.sampleRate,
            maxSegmentMs: kMaxSegmentMs,
            cutSearchMs: kCutSearchMs,
            padMs: kSpeechPadMs,
          ),
        );
        await checkpoints.save(cp, tier);
      }
      onProgress?.call(cp.done, cp.total);

      // 3. Segments, one at a time; the caller may stop us before each one.
      while (!cp.isComplete) {
        if (!await mayContinue()) {
          await _deleteWav(entry.id, tier); // decoding again is cheap; the plan is kept
          return const EntryRunResult(RunOutcome.stopped);
        }
        final segment = cp.segments[cp.done];
        String text;
        try {
          text = await engine.transcribe(wavPath, segment);
        } on AsrAborted {
          await _deleteWav(entry.id, tier);
          return const EntryRunResult(RunOutcome.stopped);
        } on StateError catch (e) {
          if (e.message.startsWith('model_not_loaded')) {
            return EntryRunResult(RunOutcome.failedTransient, error: e.message);
          }
          // One bad segment does not block the entry: it stays without text.
          AppLog.error('TRANSCRIBE', 'segment ${cp.done} of ${entry.id}: ${e.message}');
          text = '';
        }
        cp.texts.add(text);
        await checkpoints.save(cp, tier);
        onProgress?.call(cp.done, cp.total);
      }

      final audioMs = wav.totalSamples * 1000 ~/ wav.sampleRate;
      final took = clock.elapsedMilliseconds;
      AppLog.info(
        'ASR',
        'entry ${entry.id} ${tier.name} $modelId: audio ${audioMs}ms, took ${took}ms, '
        'RTF ${audioMs > 0 ? (took / audioMs).toStringAsFixed(2) : '-'}, '
        '${cp.total} segments, ${cp.joinedText().length} chars',
      );
      return EntryRunResult(
        RunOutcome.done,
        text: applyTextCommands(cp.joinedText(), rules),
      );
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
      return EntryRunResult(RunOutcome.failedTransient, error: e.toString());
    }
  }

  /// Removes the checkpoint and the decoded audio of a finished (or failed) entry.
  Future<void> cleanup(int entryId, TranscriptionTier tier) async {
    await checkpoints.delete(entryId, tier);
    await _deleteWav(entryId, tier);
  }

  PcmWav? _openOrNull(String path) {
    try {
      if (!File(path).existsSync()) return null;
      return PcmWav.open(path);
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteWav(int entryId, TranscriptionTier tier) async {
    try {
      final f = File(wavPathOf(entryId, tier));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Full paths of a downloaded model, or null when it is not downloaded.
Future<AsrModelSpec?> modelSpecOf(
  AsrModelStore store,
  BenchmarkCandidate candidate, {
  required int numThreads,
}) async {
  final files = await store.readyFiles(candidate);
  if (files == null) return null;
  final joiner = files.joiner == null ? null : store.pathOf(candidate, files.joiner!);
  // Polish-only joiner (T-56); the original when the patch is not possible.
  final usedJoiner = joiner == null
      ? null
      : await ensurePolishJoiner(joiner, store.pathOf(candidate, files.tokens));
  return AsrModelSpec(
    modelId: candidate.id,
    kind: candidate.kind,
    encoderPath: store.pathOf(candidate, files.encoder),
    decoderPath: store.pathOf(candidate, files.decoder),
    tokensPath: store.pathOf(candidate, files.tokens),
    joinerPath: usedJoiner,
    joinerFallbackPath: joiner,
    numThreads: numThreads,
  );
}

/// `<support>/transcription/{pcm,checkpoints}`.
class TranscriptionDirs {
  const TranscriptionDirs(this.root);
  final Directory root;
  Directory get pcm => Directory(p.join(root.path, 'pcm'));
  Directory get checkpoints => Directory(p.join(root.path, 'checkpoints'));
}
