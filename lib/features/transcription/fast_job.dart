import 'dart:async';
import 'dart:io';
import 'dart:ui' show IsolateNameServer;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import 'package:lucid/core/background_jobs.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/core/recording_flag.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/settings/auto_backup.dart';
import 'package:lucid/features/transcription/asr_engine.dart';
import 'package:lucid/features/transcription/checkpoint.dart';
import 'package:lucid/features/transcription/quality_job.dart' show kTranscriptionUiPortName;
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/features/transcription/transcription_runner.dart';
import 'package:lucid/features/transcription/transcription_store.dart';

const kFastUniqueName = 'lucid_fast_transcription';
const kFastTask = 'lucid_fast_transcription_task';

/// The background fast run uses fewer threads than the foreground one so the
/// phone stays cooler.
const int kFastBackgroundThreads = 2;

/// One background fast job runs at most this long (WorkManager stops a normal
/// job after 10 minutes), then queues its own continuation.
const Duration kFastJobBudget = Duration(minutes: 8);

/// How long a continuation waits when a recording was in progress.
const Duration kFastRecordingRetry = Duration(minutes: 1);

/// Why a background fast run ended.
enum FastJobEnd {
  nothingToDo,
  finished,
  noModel,
  modelFailed,

  /// A recording is in progress: nothing was (or no more is) transcribed.
  recording,
  budget,
  stopped,
}

/// Marks that the background fast job owns the queue, so the UI service does
/// not work on the same entry at the same time. Refreshed every [heartbeat];
/// a mark older than [staleAfter] is a leftover of a killed job.
class FastJobLock {
  FastJobLock(this.dir);

  final Directory dir;
  static const heartbeat = Duration(seconds: 5);
  static const staleAfter = Duration(seconds: 20);
  Timer? _timer;

  File get _file => File(p.join(dir.path, 'fast_job.lock'));

  Future<void> acquire() async {
    await _touch();
    _timer = Timer.periodic(heartbeat, (_) => unawaited(_touch()));
  }

  Future<void> release() async {
    _timer?.cancel();
    _timer = null;
    try {
      if (await _file.exists()) await _file.delete();
    } catch (_) {}
  }

  Future<void> _touch() async {
    try {
      await dir.create(recursive: true);
      await _file.writeAsString(DateTime.now().millisecondsSinceEpoch.toString(), flush: true);
    } catch (_) {}
  }

  /// Whether a background job holds the lock in [dir] right now.
  static Future<bool> isHeld(Directory dir, {DateTime? now}) async {
    try {
      final f = File(p.join(dir.path, 'fast_job.lock'));
      if (!await f.exists()) return false;
      return (now ?? DateTime.now()).difference(await f.lastModified()) < staleAfter;
    } catch (_) {
      return false;
    }
  }
}

/// One run of the fast tier inside a WorkManager job (the app is in the
/// background). Rules, all enforced here and not only by the caller:
/// - never while a recording is in progress ([isRecording] is checked before
///   the model loads, before every segment and while waiting for a segment);
/// - no sound, no vibration, no notification of its own;
/// - stops when the queue is empty or the budget is used; progress is kept per
///   segment (checkpoints), so a kill resumes where it stopped.
class FastJob {
  FastJob({
    required this.store,
    required this.runner,
    required this.modelStore,
    required this.isRecording,
    this.lock,
    this.engineFactory = IsolateAsrEngine.start,
    this.budget = kFastJobBudget,
    this.pollInterval = const Duration(seconds: 1),
    this.onSaved,
    this.modelOf = modelOfTier,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final TranscriptionStore store;
  final TranscriptionRunner runner;
  final AsrModelStore modelStore;
  final Future<bool> Function() isRecording;
  final FastJobLock? lock;
  final AsrEngineFactory engineFactory;
  final Duration budget;
  final Duration pollInterval;
  final Future<void> Function(int entryId)? onSaved;
  final BenchmarkCandidate? Function(TranscriptionTier tier) modelOf;
  final DateTime Function() _clock;

  /// The run in progress in this isolate (for WorkManager's stop callback).
  static FastJob? current;

  AsrEngine? _engine;
  FastJobEnd? _stopReason;

  /// Stops the run: the segment in progress is abandoned (its checkpoint keeps
  /// the finished ones).
  Future<void> stop([FastJobEnd reason = FastJobEnd.stopped]) async {
    _stopReason ??= reason;
    final engine = _engine;
    _engine = null;
    await engine?.close();
  }

  Future<FastJobEnd> run() async {
    current = this;
    final started = _clock();
    Timer? poller;
    try {
      final candidate = modelOf(TranscriptionTier.fast);
      if (candidate == null) return FastJobEnd.noModel;
      if (await isRecording()) return FastJobEnd.recording;

      var queue = await store.fastQueue();
      if (queue.isEmpty) return FastJobEnd.nothingToDo;

      final spec = await modelSpecOf(modelStore, candidate, numThreads: kFastBackgroundThreads);
      if (spec == null) return FastJobEnd.noModel;

      await lock?.acquire();
      if (await isRecording()) return FastJobEnd.recording;
      try {
        _engine = await engineFactory(spec);
      } catch (e, st) {
        AppLog.error('FASTJOB', e, st);
        return FastJobEnd.modelFailed;
      }
      if (_stopReason != null) return _stopReason!;

      // A recording that starts while a segment decodes ends the run at once.
      var checking = false;
      poller = Timer.periodic(pollInterval, (_) async {
        if (checking || _stopReason != null) return;
        checking = true;
        try {
          if (await isRecording()) await stop(FastJobEnd.recording);
        } finally {
          checking = false;
        }
      });

      final rules = await store.textRules();
      final skipped = <int>{};
      while (true) {
        queue = (await store.fastQueue()).where((e) => !skipped.contains(e.id)).toList();
        if (queue.isEmpty) return FastJobEnd.finished;
        final entry = queue.first;
        if (_stopReason != null) return _stopReason!;
        if (_clock().difference(started) >= budget) return FastJobEnd.budget;
        final engine = _engine;
        if (engine == null) return _stopReason ?? FastJobEnd.stopped;

        final result = await runner.run(
          entry: entry,
          tier: TranscriptionTier.fast,
          modelId: spec.modelId,
          engine: engine,
          rules: rules,
          mayContinue: () async {
            if (_stopReason != null) return false;
            if (_clock().difference(started) >= budget) {
              _stopReason = FastJobEnd.budget;
              return false;
            }
            if (await isRecording()) {
              await stop(FastJobEnd.recording);
              return false;
            }
            return true;
          },
        );

        switch (result.outcome) {
          case RunOutcome.done:
            final saved = await store.saveFast(entry.id, result.text ?? '');
            await runner.cleanup(entry.id, TranscriptionTier.fast);
            if (saved) await onSaved?.call(entry.id);
          case RunOutcome.failedPermanent:
            await store.markFailed(entry.id, result.error ?? 'Błąd transkrypcji');
            await runner.cleanup(entry.id, TranscriptionTier.fast);
            await onSaved?.call(entry.id);
          case RunOutcome.failedTransient:
            AppLog.error('FASTJOB', 'entry ${entry.id}: ${result.error}');
            if ((result.error ?? '').startsWith('model_not_loaded')) {
              return FastJobEnd.modelFailed;
            }
            skipped.add(entry.id);
          case RunOutcome.stopped:
            return _stopReason ?? FastJobEnd.stopped;
        }
      }
    } catch (e, st) {
      AppLog.error('FASTJOB', e, st);
      return _stopReason ?? FastJobEnd.stopped;
    } finally {
      poller?.cancel();
      final engine = _engine;
      _engine = null;
      await engine?.close();
      await lock?.release();
      if (identical(current, this)) current = null;
    }
  }
}

/// How long to wait before the next job when [end] left work; null = no job.
Duration? fastContinuationDelay(FastJobEnd end) => switch (end) {
      FastJobEnd.budget => Duration.zero,
      // Stopped from outside (the app came back, or WorkManager's own limit,
      // which reschedules by itself): no continuation of ours.
      FastJobEnd.recording => kFastRecordingRetry,
      _ => null,
    };

Constraints fastConstraints() => Constraints(
      networkType: NetworkType.notRequired,
      requiresBatteryNotLow: true,
    );

/// Queues the background fast job (UI side, when the app goes to the
/// background with entries waiting). A plain one-off job: not expedited, so no
/// notification, no foreground service and no new permission are needed.
/// Never throws.
Future<bool> scheduleFastJob() async {
  try {
    if (!kBackgroundJobsSupported) return false;
    if (modelOfTier(TranscriptionTier.fast) == null) return false;
    await ensureBackgroundJobsInitialized();
    await Workmanager().registerOneOffTask(
      kFastUniqueName,
      kFastTask,
      constraints: fastConstraints(),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.linear,
      backoffPolicyDelay: const Duration(minutes: 5),
    );
    return true;
  } catch (e, st) {
    AppLog.error('FASTJOB', e, st);
    return false;
  }
}

/// Cancels the background job (the app is back in the foreground and takes
/// over). The running job is told to stop and keeps its checkpoint. Never throws.
Future<void> cancelFastJob() async {
  try {
    if (!kBackgroundJobsSupported) return;
    await ensureBackgroundJobsInitialized();
    await Workmanager().cancelByUniqueName(kFastUniqueName);
  } catch (e, st) {
    AppLog.error('FASTJOB', e, st);
  }
}

/// Body of the WorkManager task (background engine).
Future<bool> runFastJobInBackground() async {
  final db = AppDatabase.open();
  try {
    final support = await getApplicationSupportDirectory();
    final root = Directory(p.join(support.path, 'transcription'));
    final dirs = TranscriptionDirs(root);
    final platform = AndroidTranscriptionPlatform();
    final store = TranscriptionStore(db);
    final job = FastJob(
      store: store,
      runner: TranscriptionRunner(
        platform: platform,
        checkpoints: CheckpointStore(dirs.checkpoints),
        pcmDir: dirs.pcm,
      ),
      modelStore: await AsrModelStore.open(),
      isRecording: () => RecordingFlag.isRaised(dir: () async => support),
      lock: FastJobLock(root),
      onSaved: (_) async {
        IsolateNameServer.lookupPortByName(kTranscriptionUiPortName)?.send('changed');
        await WorkmanagerAutoBackupScheduler().schedule();
      },
    );
    final end = await job.run();
    AppLog.info('FASTJOB', 'run ended: ${end.name}');
    final delay = fastContinuationDelay(end);
    if (delay != null && (await store.fastQueue()).isNotEmpty) {
      await Workmanager().registerOneOffTask(
        kFastUniqueName,
        kFastTask,
        constraints: fastConstraints(),
        initialDelay: delay,
        existingWorkPolicy: ExistingWorkPolicy.update,
        backoffPolicy: BackoffPolicy.linear,
        backoffPolicyDelay: const Duration(minutes: 5),
      );
    }
    return true;
  } catch (e, st) {
    AppLog.error('FASTJOB', e, st);
    return false;
  } finally {
    await db.close();
  }
}

/// WorkManager's stop callback (cancelled, time limit).
Future<void> stopFastJob() async {
  await FastJob.current?.stop(FastJobEnd.stopped);
}
