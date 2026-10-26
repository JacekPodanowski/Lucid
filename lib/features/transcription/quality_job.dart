import 'dart:async';
import 'dart:io';
import 'dart:ui' show IsolateNameServer;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';

import 'package:lucid/core/background_jobs.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/settings/auto_backup.dart';
import 'package:lucid/features/transcription/asr_engine.dart';
import 'package:lucid/features/transcription/checkpoint.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/features/transcription/transcription_runner.dart';
import 'package:lucid/features/transcription/transcription_store.dart';

const kQualityUniqueName = 'lucid_quality_transcription';
const kQualityTask = 'lucid_quality_transcription_task';

/// Name under which the UI isolate listens for "entries changed" from the job.
const kTranscriptionUiPortName = 'lucid_transcription_ui';

/// Why a quality run ended.
enum QualityJobEnd {
  /// Nothing waits for the quality tier.
  nothingToDo,

  /// Every waiting entry was handled.
  finished,

  /// The quality model is not downloaded (Settings shows "Pobierz").
  noModel,

  /// The model could not be loaded.
  modelFailed,

  /// The charger was removed (or the state could not be read).
  unplugged,

  /// The battery is hotter than [kMaxBatteryTempC].
  hot,

  /// The job used its time budget; a continuation is queued.
  budget,

  /// WorkManager stopped the job.
  stopped,
}

/// One run of the quality tier, inside the WorkManager job. The battery rule
/// is enforced here a second time: the job only starts while charging
/// (WorkManager constraint), checks the charger before every segment and every
/// [pollInterval] while a segment decodes, and stops at once on unplug or heat.
class QualityJob {
  QualityJob({
    required this.store,
    required this.runner,
    required this.platform,
    required this.modelStore,
    this.engineFactory = IsolateAsrEngine.start,
    this.budget = kQualityJobBudget,
    this.pollInterval = kChargePollInterval,
    this.onQualitySaved,
    this.modelOf = modelOfTier,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// The model of a tier (replaceable in tests: the quality slot is empty now).
  final BenchmarkCandidate? Function(TranscriptionTier tier) modelOf;

  final TranscriptionStore store;
  final TranscriptionRunner runner;
  final TranscriptionPlatform platform;
  final AsrModelStore modelStore;
  final AsrEngineFactory engineFactory;
  final Duration budget;
  final Duration pollInterval;

  /// Called after a quality text was saved (auto-backup, UI refresh).
  final Future<void> Function(int entryId)? onQualitySaved;
  final DateTime Function() _clock;

  /// The run in progress in this isolate (for WorkManager's stop callback).
  static QualityJob? current;

  AsrEngine? _engine;
  QualityJobEnd? _stopReason;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Stops the run: the waiting segment is abandoned (its native decode ends
  /// on its own), the notification is removed.
  Future<void> stop([QualityJobEnd reason = QualityJobEnd.stopped]) async {
    _stopReason ??= reason;
    final engine = _engine;
    _engine = null;
    await engine?.close();
    await platform.cancelProgress();
  }

  /// Battery check: null when the run may go on, else why it must stop.
  Future<QualityJobEnd?> _powerProblem() async {
    final s = await platform.powerStatus();
    if (s == null || !s.charging) return QualityJobEnd.unplugged;
    final t = s.temperatureC;
    if (t != null && t > kMaxBatteryTempC) return QualityJobEnd.hot;
    return null;
  }

  Future<QualityJobEnd> run() async {
    current = this;
    final started = _clock();
    Timer? poller;
    try {
      // No quality tier (slot empty): nothing to do, nothing is checked.
      final candidate = modelOf(TranscriptionTier.quality);
      if (candidate == null) return QualityJobEnd.noModel;

      final problem = await _powerProblem();
      if (problem != null) return problem;

      var queue = await store.qualityQueue();
      if (queue.isEmpty) return QualityJobEnd.nothingToDo;

      final spec = await modelSpecOf(modelStore, candidate, numThreads: kQualityNumThreads);
      if (spec == null) return QualityJobEnd.noModel;

      try {
        _engine = await engineFactory(spec);
      } catch (e, st) {
        AppLog.error('QUALITY', e, st);
        return QualityJobEnd.modelFailed;
      }
      if (_stopReason != null) return _stopReason!;

      // Watches the charger while a segment decodes.
      var checking = false;
      poller = Timer.periodic(pollInterval, (_) async {
        if (checking || _stopReason != null) return;
        checking = true;
        try {
          final p = await _powerProblem();
          if (p != null) await stop(p);
        } finally {
          checking = false;
        }
      });

      final rules = await store.textRules();
      final skipped = <int>{}; // transient failures in this run
      while (true) {
        queue = (await store.qualityQueue()).where((e) => !skipped.contains(e.id)).toList();
        if (queue.isEmpty) return QualityJobEnd.finished;

        for (final entry in queue) {
          if (_stopReason != null) return _stopReason!;
          if (_clock().difference(started) >= budget) return QualityJobEnd.budget;
          final engine = _engine;
          if (engine == null) return _stopReason ?? QualityJobEnd.stopped;

          final result = await runner.run(
            entry: entry,
            tier: TranscriptionTier.quality,
            modelId: spec.modelId,
            engine: engine,
            rules: rules,
            mayContinue: () async {
              if (_stopReason != null) return false;
              if (_clock().difference(started) >= budget) {
                _stopReason = QualityJobEnd.budget;
                return false;
              }
              final p = await _powerProblem();
              if (p != null) {
                await stop(p);
                return false;
              }
              return true;
            },
            onProgress: (done, total) => _notify(entry, done, total),
          );

          switch (result.outcome) {
            case RunOutcome.done:
              final saved = await store.saveQuality(entry.id, result.text ?? '');
              await runner.cleanup(entry.id, TranscriptionTier.quality);
              // The fast checkpoint is not needed any more either.
              await runner.checkpoints.delete(entry.id, TranscriptionTier.fast);
              if (saved) await onQualitySaved?.call(entry.id);
            case RunOutcome.failedPermanent:
              await store.markFailed(entry.id, result.error ?? 'Błąd transkrypcji');
              await runner.cleanup(entry.id, TranscriptionTier.quality);
              await onQualitySaved?.call(entry.id);
            case RunOutcome.failedTransient:
              AppLog.error('QUALITY', 'entry ${entry.id}: ${result.error}');
              if ((result.error ?? '').startsWith('model_not_loaded')) {
                return QualityJobEnd.modelFailed;
              }
              skipped.add(entry.id);
            case RunOutcome.stopped:
              return _stopReason ?? QualityJobEnd.stopped;
          }
        }
      }
    } catch (e, st) {
      AppLog.error('QUALITY', e, st);
      return _stopReason ?? QualityJobEnd.stopped;
    } finally {
      poller?.cancel();
      final engine = _engine;
      _engine = null;
      await engine?.close();
      await platform.cancelProgress();
      if (identical(current, this)) current = null;
    }
  }

  /// Progress notification, at most once per second (and always at 0 and at
  /// the end of an entry).
  void _notify(Entry entry, int done, int total) {
    if (_stopReason != null) return;
    final now = _clock();
    if (done != 0 && done != total && now.difference(_lastNotify) < const Duration(seconds: 1)) {
      return;
    }
    _lastNotify = now;
    final percent = total == 0 ? 100 : (done * 100 / total).round();
    final title = entry.title.trim().isEmpty ? 'Bez Tytułu' : entry.title.trim();
    unawaited(platform.showProgress(
      title: 'Transkrypcja jakościowa',
      text: '$title · $done/$total · $percent%',
      done: done,
      total: total,
    ));
  }
}

/// Whether the run must be continued by another job, and after how long.
Duration? continuationDelay(QualityJobEnd end) => switch (end) {
      QualityJobEnd.budget => Duration.zero,
      QualityJobEnd.unplugged => Duration.zero, // the charging constraint waits
      QualityJobEnd.stopped => Duration.zero,
      QualityJobEnd.hot => const Duration(minutes: 15),
      _ => null,
    };

Constraints qualityConstraints() => Constraints(
      networkType: NetworkType.notRequired,
      requiresCharging: true,
      requiresBatteryNotLow: true,
    );

/// Queues the quality job (UI side). KEEP: a queued or running job is left
/// alone; it re-reads the queue before it ends.
/// Without a quality tier nothing is queued, and a job left from an older
/// build is cancelled.
Future<bool> scheduleQualityJob() async {
  try {
    if (!kBackgroundJobsSupported) return false;
    await ensureBackgroundJobsInitialized();
    if (!hasQualityTier) {
      await Workmanager().cancelByUniqueName(kQualityUniqueName);
      return false;
    }
    await Workmanager().registerOneOffTask(
      kQualityUniqueName,
      kQualityTask,
      constraints: qualityConstraints(),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.linear,
      backoffPolicyDelay: const Duration(minutes: 5),
    );
    return true;
  } catch (e, st) {
    AppLog.error('QUALITY', e, st);
    return false;
  }
}

/// Body of the WorkManager task (background engine): opens its own database
/// and model store, runs, queues a continuation when work is left.
Future<bool> runQualityJobInBackground() async {
  final db = AppDatabase.open();
  try {
    final support = await getApplicationSupportDirectory();
    final dirs = TranscriptionDirs(Directory(p.join(support.path, 'transcription')));
    final platform = AndroidTranscriptionPlatform();
    final store = TranscriptionStore(db);
    final job = QualityJob(
      store: store,
      runner: TranscriptionRunner(
        platform: platform,
        checkpoints: CheckpointStore(dirs.checkpoints),
        pcmDir: dirs.pcm,
      ),
      platform: platform,
      modelStore: await AsrModelStore.open(),
      onQualitySaved: (_) async {
        IsolateNameServer.lookupPortByName(kTranscriptionUiPortName)?.send('changed');
        await WorkmanagerAutoBackupScheduler().schedule();
      },
    );
    final end = await job.run();
    AppLog.info('QUALITY', 'run ended: ${end.name}');
    final delay = continuationDelay(end);
    if (delay != null && (await store.qualityQueue()).isNotEmpty) {
      // appendOrReplace: runs after this job, still only while charging.
      await Workmanager().registerOneOffTask(
        kQualityUniqueName,
        kQualityTask,
        constraints: qualityConstraints(),
        initialDelay: delay,
        existingWorkPolicy: ExistingWorkPolicy.update,
        backoffPolicy: BackoffPolicy.linear,
        backoffPolicyDelay: const Duration(minutes: 5),
      );
    }
    return true;
  } catch (e, st) {
    AppLog.error('QUALITY', e, st);
    return false;
  } finally {
    await db.close();
  }
}

/// WorkManager's stop callback (unplugged, cancelled, time limit).
Future<void> stopQualityJob() async {
  await QualityJob.current?.stop(QualityJobEnd.stopped);
}
