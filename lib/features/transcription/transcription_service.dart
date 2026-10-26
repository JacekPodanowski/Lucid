import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/recorder/recorder_service.dart';
import 'package:lucid/features/transcription/asr_engine.dart';
import 'package:lucid/features/transcription/checkpoint.dart';
import 'package:lucid/features/transcription/fast_job.dart';
import 'package:lucid/features/transcription/quality_job.dart';
import 'package:lucid/features/transcription/transcription_config.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/features/transcription/transcription_runner.dart';
import 'package:lucid/features/transcription/transcription_store.dart';

/// The app's transcription service (UI engine). Started once by the shell.
final transcriptionServiceProvider = Provider<TranscriptionService>((ref) {
  final service = TranscriptionService(
    store: TranscriptionStore(ref.watch(appDatabaseProvider)),
    platform: AndroidTranscriptionPlatform(),
    recording: _recordingStateOrNull(ref),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Id of the entry the fast run is transcribing right now (null otherwise).
/// Read-only for the UI: the journal tile and the detail screen animate it.
final transcribingEntryIdProvider = Provider<ValueListenable<int?>>(
  (ref) => ref.watch(transcriptionServiceProvider).transcribingId,
);

/// The recorder's "recording in progress" state; null when the recorder cannot
/// be created (then only the cross-engine flag of the background job applies).
ValueListenable<bool>? _recordingStateOrNull(Ref ref) {
  try {
    return ref.read(recorderServiceProvider).recordingState;
  } catch (e, st) {
    AppLog.error('TRANSCRIBE', e, st);
    return null;
  }
}

/// Whether the fast speech model is on the phone: true / false, null while
/// unknown (or when no fast model is configured). Shared by the journal
/// banner and the detail screen. It is a plain notifier, not the service, so
/// screens (and their tests) never create the service just to read it; the
/// service fills it at start and after every download or delete.
final ValueNotifier<bool?> fastModelReadyNotifier = ValueNotifier<bool?>(null);

final fastModelReadyProvider = Provider<ValueListenable<bool?>>(
  (ref) => fastModelReadyNotifier,
);

/// Polish text for a failed model download.
String modelDownloadErrorText(Object e) {
  if (e is SocketException || e is HttpException) {
    final detail = e is HttpException ? ' (${e.message})' : '';
    return 'Pobieranie przerwane: brak połączenia z serwerem$detail.';
  }
  if (e is TimeoutException) {
    return 'Pobieranie lub rozpakowanie utknęło.';
  }
  if (e is FileSystemException) {
    return 'Nie udało się zapisać modelu: za mało miejsca w telefonie?';
  }
  return 'Pobieranie nie powiodło się.';
}

/// What the fast tier is doing (for Settings).
@immutable
class FastStatus {
  const FastStatus._(this.kind, {this.title, this.done = 0, this.total = 0});

  static const idle = FastStatus._(FastKind.idle);
  static const off = FastStatus._(FastKind.off);
  static const noModel = FastStatus._(FastKind.noModel);
  static const loading = FastStatus._(FastKind.loading);
  static const paused = FastStatus._(FastKind.paused);
  const FastStatus.working(String title, int done, int total)
      : this._(FastKind.working, title: title, done: done, total: total);

  final FastKind kind;
  final String? title;
  final int done;
  final int total;
}

enum FastKind { idle, off, noModel, loading, working, paused }

/// Download state of one model (for Settings).
@immutable
class ModelDownload {
  const ModelDownload({required this.stage, this.fraction, this.error});
  final String stage;
  final double? fraction;
  final String? error;
}

const _kPrefNotifAsked = 'transcription_notification_asked';

/// Fast tier and the glue around the quality tier:
/// - fast: right after a recording is saved; NEVER while a recording is in
///   progress (checked before the model loads, before every segment, and a
///   recording that starts aborts the segment in progress at once). In the
///   foreground it runs here; when the app goes to the background with entries
///   waiting, a one-off WorkManager job (`fast_job.dart`) takes over and this
///   service steps back. No notification, no wake lock; model loaded lazily
///   and unloaded after [kFastIdleUnload];
/// - quality: queues the WorkManager job (charging only, see `quality_job.dart`);
/// - models: download (resumable, through [AsrModelStore]), size, delete.
class TranscriptionService with WidgetsBindingObserver {
  TranscriptionService({
    required this.store,
    required this.platform,
    AsrEngineFactory engineFactory = IsolateAsrEngine.start,
    Future<AsrModelStore> Function()? modelStore,
    Future<Directory> Function()? workRoot,
    Future<bool> Function()? scheduleQuality,
    Future<bool> Function()? scheduleFastInBackground,
    Future<void> Function()? cancelFastInBackground,
    ValueListenable<bool>? recording,
    this.modelOf = modelOfTier,
  })  : _engineFactory = engineFactory,
        _modelStoreOpener = modelStore ?? AsrModelStore.open,
        _workRoot = workRoot ?? _defaultWorkRoot,
        _scheduleQuality = scheduleQuality ?? scheduleQualityJob,
        _scheduleFastBg = scheduleFastInBackground ?? scheduleFastJob,
        _cancelFastBg = cancelFastInBackground ?? cancelFastJob,
        _recording = recording {
    _recording?.addListener(_onRecordingChanged);
  }

  final TranscriptionStore store;
  final TranscriptionPlatform platform;
  final AsrEngineFactory _engineFactory;
  final Future<AsrModelStore> Function() _modelStoreOpener;
  final Future<Directory> Function() _workRoot;
  final Future<bool> Function() _scheduleQuality;
  final Future<bool> Function() _scheduleFastBg;
  final Future<void> Function() _cancelFastBg;
  final ValueListenable<bool>? _recording;

  bool get _isRecording => _recording?.value ?? false;

  /// A recording started: the model is unloaded at once, which abandons the
  /// segment in progress (its checkpoint keeps the finished ones). A recording
  /// that ended: the queue goes on.
  void _onRecordingChanged() {
    if (_disposed) return;
    if (_isRecording) {
      status.value = FastStatus.paused;
      unawaited(_unload());
    } else {
      kick();
    }
  }

  /// The model of a tier (replaceable in tests).
  final BenchmarkCandidate? Function(TranscriptionTier tier) modelOf;

  /// False while the quality slot is empty (`kQualityModelId == null`): then
  /// a fast text is final and nothing is ever queued for charging.
  bool get hasQuality => modelOf(TranscriptionTier.quality) != null;

  static Future<Directory> _defaultWorkRoot() async =>
      Directory(p.join((await getApplicationSupportDirectory()).path, 'transcription'));

  final ValueNotifier<FastStatus> status = ValueNotifier(FastStatus.idle);

  /// Is the fast model installed? See [fastModelReadyProvider].
  ValueNotifier<bool?> get fastModelReady => fastModelReadyNotifier;

  /// Looks at the disk and updates [fastModelReady]. Never throws.
  Future<void> refreshFastModelReady() async {
    try {
      final c = modelOf(TranscriptionTier.fast);
      if (c == null) {
        fastModelReady.value = null;
        return;
      }
      fastModelReady.value = (await (await models()).readyFiles(c)) != null;
    } catch (_) {
      // Unknown: no banner.
    }
  }

  /// The entry being transcribed by the fast run, null between runs.
  final ValueNotifier<int?> transcribingId = ValueNotifier(null);
  final ValueNotifier<Map<String, ModelDownload>> downloads = ValueNotifier(const {});

  AsrModelStore? _models;
  TranscriptionRunner? _runner;
  AsrEngine? _engine;
  String? _engineModelId;
  Timer? _idleTimer;
  Timer? _retryTimer;
  ReceivePort? _uiPort;

  bool _started = false;
  bool _foreground = true;
  bool _running = false;
  bool _again = false;
  bool _disposed = false;

  /// Entries whose fast run failed in this session (not retried until restart).
  final Set<int> _failedThisSession = {};

  Future<AsrModelStore> models() async => _models ??= await _modelStoreOpener();

  Future<TranscriptionRunner> _runnerOf() async {
    if (_runner != null) return _runner!;
    final dirs = TranscriptionDirs(await _workRoot());
    return _runner = TranscriptionRunner(
      platform: platform,
      checkpoints: CheckpointStore(dirs.checkpoints),
      pcmDir: dirs.pcm,
    );
  }

  /// Called once by the app shell after the first frame.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _listenForBackgroundChanges();
    unawaited(refreshFastModelReady());
    kick();
    unawaited(_scheduleQualityIfWaiting());
  }

  /// A new recording was saved (recorder screen): fast now, quality later.
  Future<void> onRecorded(int entryId) async {
    kick();
    if (!hasQuality) return; // fast only: no job, no notification permission
    await _askNotificationPermissionOnce();
    await _scheduleQuality();
  }

  /// The quality job writes from another engine: drift's streams in this
  /// isolate are told through a named port.
  void _listenForBackgroundChanges() {
    try {
      final port = ReceivePort();
      IsolateNameServer.removePortNameMapping(kTranscriptionUiPortName);
      IsolateNameServer.registerPortWithName(port.sendPort, kTranscriptionUiPortName);
      port.listen((_) => store.notifyEntriesChanged());
      _uiPort = port;
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    }
  }

  Future<void> _scheduleQualityIfWaiting() async {
    try {
      if (!hasQuality) {
        await _scheduleQuality(); // cancels a job left from an older build
        return;
      }
      if ((await store.qualityQueue()).isNotEmpty) await _scheduleQuality();
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    }
  }

  /// The notification permission is asked only when the first quality run is
  /// queued (Android 13+), never at start.
  Future<void> _askNotificationPermissionOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_kPrefNotifAsked) == true) return;
      await prefs.setBool(_kPrefNotifAsked, true);
      await Permission.notification.request();
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _foreground = true;
        store.notifyEntriesChanged(); // a background job may have written
        // The app takes the queue back from the background job; kick() waits
        // until the job has let go of it.
        unawaited(_cancelFastBg());
        kick();
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        if (!_foreground) return;
        _foreground = false;
        // The segment in progress is abandoned (the checkpoint keeps the
        // others) and the background job continues the queue, unless a
        // recording is running (the job checks that itself and retries later).
        unawaited(_unload().then((_) => _handOverToBackgroundJob()));
      case AppLifecycleState.inactive:
        break;
    }
  }

  Future<void> _handOverToBackgroundJob() async {
    try {
      if (_foreground || _disposed || modelOf(TranscriptionTier.fast) == null) return;
      if ((await store.fastQueue()).isEmpty) return;
      await _scheduleFastBg();
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    }
  }

  /// True while the background job holds the queue. Waits a little for it to
  /// let go after it was cancelled; false when it still holds it.
  Future<bool> _backgroundJobGone() async {
    final root = await _workRoot();
    for (var i = 0; i < 12; i++) {
      if (!await FastJobLock.isHeld(root)) return true;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return false;
  }

  /// Runs the fast queue unless it is already running.
  void kick() {
    if (_disposed) return;
    if (_isRecording) {
      status.value = FastStatus.paused;
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    unawaited(_runFastQueue());
  }

  Future<void> _runFastQueue() async {
    final candidate = modelOf(TranscriptionTier.fast);
    if (candidate == null) {
      status.value = FastStatus.off;
      await _parkIfNoTier();
      return;
    }
    _running = true;
    _idleTimer?.cancel();
    try {
      if (!await _backgroundJobGone()) {
        // The background job still holds the queue: try again shortly.
        _retryTimer?.cancel();
        _retryTimer = Timer(const Duration(seconds: 5), kick);
        return;
      }
      do {
        _again = false;
        await _drain(candidate);
      } while (_again && _foreground && !_disposed && !_isRecording);
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    } finally {
      _running = false;
      transcribingId.value = null;
      if (status.value.kind == FastKind.working || status.value.kind == FastKind.loading) {
        status.value = _foreground ? FastStatus.idle : FastStatus.paused;
      }
      _idleTimer?.cancel();
      _idleTimer = Timer(kFastIdleUnload, () => unawaited(_unload()));
    }
  }

  Future<void> _drain(BenchmarkCandidate candidate) async {
    while (_foreground && !_disposed && !_isRecording) {
      final queue = (await store.fastQueue())
          .where((e) => !_failedThisSession.contains(e.id))
          .toList();
      if (queue.isEmpty) {
        status.value = FastStatus.idle;
        return;
      }
      final engine = await _ensureEngine(candidate);
      if (_isRecording) return; // started while the model loaded
      if (engine == null) {
        if (status.value.kind == FastKind.noModel) await _parkIfNoTier();
        return;
      }
      final entry = queue.first;
      final runner = await _runnerOf();
      final rules = await store.textRules();
      final title = entry.title.trim().isEmpty ? 'Bez Tytułu' : entry.title.trim();
      transcribingId.value = entry.id;
      final result = await runner.run(
        entry: entry,
        tier: TranscriptionTier.fast,
        modelId: candidate.id,
        engine: engine,
        rules: rules,
        mayContinue: () async => _foreground && !_disposed && !_isRecording,
        onProgress: (done, total) => status.value = FastStatus.working(title, done, total),
      );
      transcribingId.value = null;
      switch (result.outcome) {
        case RunOutcome.done:
          await store.saveFast(entry.id, result.text ?? '');
          await runner.cleanup(entry.id, TranscriptionTier.fast);
        case RunOutcome.failedPermanent:
          // The quality tier will meet the same file; mark it now.
          await store.markFailed(entry.id, result.error ?? 'Błąd transkrypcji');
          await runner.cleanup(entry.id, TranscriptionTier.fast);
        case RunOutcome.failedTransient:
          AppLog.error('TRANSCRIBE', 'fast ${entry.id}: ${result.error}');
          _failedThisSession.add(entry.id);
          // Without a quality tier nothing else would pick it up: no hourglass
          // forever; it is tried again on the next start (fast queue).
          if (!hasQuality) await store.parkWaitingForFast(id: entry.id);
          if ((result.error ?? '').startsWith('model_not_loaded')) await _unload();
        case RunOutcome.stopped:
          status.value = FastStatus.paused;
          return;
      }
    }
    if (!_foreground) status.value = FastStatus.paused;
  }

  /// No quality tier and no usable fast model: waiting entries lose the
  /// hourglass (`none`) until the fast model is downloaded.
  Future<void> _parkIfNoTier() async {
    if (hasQuality) return;
    try {
      await store.parkWaitingForFast();
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
    }
  }

  Future<AsrEngine?> _ensureEngine(BenchmarkCandidate candidate) async {
    if (_engine != null && _engineModelId == candidate.id) return _engine;
    await _unload();
    final spec = await modelSpecOf(await models(), candidate, numThreads: kFastNumThreads);
    if (spec == null) {
      status.value = FastStatus.noModel;
      return null;
    }
    status.value = FastStatus.loading;
    try {
      final engine = await _engineFactory(spec);
      if (!_foreground || _disposed || _isRecording) {
        await engine.close();
        return null;
      }
      _engine = engine;
      _engineModelId = candidate.id;
      return engine;
    } catch (e, st) {
      AppLog.error('TRANSCRIBE', e, st);
      status.value = FastStatus.noModel;
      return null;
    }
  }

  Future<void> _unload() async {
    _idleTimer?.cancel();
    final engine = _engine;
    _engine = null;
    _engineModelId = null;
    await engine?.close();
  }

  // ---- Models (Settings) ----------------------------------------------------

  /// Bytes on disk of a downloaded model (null when not downloaded).
  Future<int?> modelSizeOnDisk(BenchmarkCandidate c) async {
    final store = await models();
    if (await store.readyFiles(c) == null) return null;
    var total = 0;
    await for (final f in store.modelDir(c).list()) {
      if (f is File) total += await f.length();
    }
    return total;
  }

  /// Downloads (resumable) and unpacks [c]. Safe to call again after a failure.
  Future<void> download(BenchmarkCandidate c) async {
    if (downloads.value.containsKey(c.id) && downloads.value[c.id]!.error == null) return;
    void set(ModelDownload? d) {
      final next = Map<String, ModelDownload>.of(downloads.value);
      if (d == null) {
        next.remove(c.id);
      } else {
        next[c.id] = d;
      }
      downloads.value = next;
    }

    var stage = 'Pobieranie';
    set(ModelDownload(stage: stage));
    try {
      await (await models()).ensureReady(
        c,
        onStage: (s) {
          stage = s;
          set(ModelDownload(stage: s));
        },
        onProgress: (f) => set(ModelDownload(stage: stage, fraction: f)),
      );
      set(null);
      unawaited(refreshFastModelReady());
      if (c.id == modelOf(TranscriptionTier.fast)?.id) kick();
      if (c.id == modelOf(TranscriptionTier.quality)?.id) await _scheduleQualityIfWaiting();
    } catch (e, st) {
      // Cancelled by the user: cancelDownload already cleared the state.
      if (e is StateError && e.message.contains('cancelled')) return;
      AppLog.error('MODELS', e, st);
      set(ModelDownload(stage: stage, error: modelDownloadErrorText(e)));
    }
  }

  /// Stops a running download/unpacking and clears the busy state, so the
  /// model can be downloaded again at once.
  Future<void> cancelDownload(BenchmarkCandidate c) async {
    (await models()).cancel();
    final next = Map<String, ModelDownload>.of(downloads.value)..remove(c.id);
    downloads.value = next;
  }

  /// Deletes the model files (and any partial download).
  Future<void> deleteModel(BenchmarkCandidate c) async {
    if (_engineModelId == c.id) await _unload();
    await (await models()).delete(c);
    unawaited(refreshFastModelReady());
    final next = Map<String, ModelDownload>.of(downloads.value)..remove(c.id);
    downloads.value = next;
  }

  /// Failed entries back into the queue.
  Future<int> retryFailed() async {
    final n = await store.retryFailed(hasQuality: hasQuality);
    _failedThisSession.clear();
    kick();
    await _scheduleQualityIfWaiting();
    return n;
  }

  void dispose() {
    _disposed = true;
    _recording?.removeListener(_onRecordingChanged);
    _retryTimer?.cancel();
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _idleTimer?.cancel();
    unawaited(_unload());
    if (_uiPort != null) {
      IsolateNameServer.removePortNameMapping(kTranscriptionUiPortName);
      _uiPort!.close();
    }
    // The notifiers are not disposed: a run that is still finishing may set
    // them once more; nobody listens any more.
  }
}
