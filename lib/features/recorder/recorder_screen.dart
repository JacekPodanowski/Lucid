import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:lucid/core/transitions.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucid/core/audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/data/v2/entry_repository.dart';
import 'package:lucid/features/recorder/recorder_service.dart';
import 'package:lucid/features/settings/backup_service.dart';
import 'package:lucid/features/transcription/transcription_service.dart';
import 'package:lucid/theme/app_theme.dart';

/// Logo behind the recorder, as in the old recorder screen.
const String kRecorderBackgroundPath = 'assets/images/logo2.jpeg';
const double kRecorderLogoOpacity = 0.5;
const double kRecorderGradientTopOpacity = 0.5;

/// Bars in the live waveform (the last N levels, newest on the right).
const int kLiveBars = 60;

enum _Phase { idle, recording, saving }

enum _LeaveChoice { discard, save }

/// Records one voice note and saves it as a journal entry.
///
/// Pops with the new entry id when saved, or with nothing when discarded.
/// Recording is never dropped silently: leaving while recording asks first.
class RecorderScreen extends ConsumerStatefulWidget {
  const RecorderScreen({super.key});

  @override
  ConsumerState<RecorderScreen> createState() => _RecorderScreenState();
}

class _RecorderScreenState extends ConsumerState<RecorderScreen>
    with SingleTickerProviderStateMixin {
  _Phase _phase = _Phase.idle;
  late final Ticker _ticker;
  final ValueNotifier<Duration> _elapsed = ValueNotifier(Duration.zero);
  final _LevelHistory _history = _LevelHistory();
  StreamSubscription<int>? _levelsSub;

  @override
  void initState() {
    super.initState();
    // One ticker drives the timer label; it only rebuilds when the second
    // changes, so the rest of the screen stays still.
    _ticker = createTicker((elapsed) {
      final rounded = Duration(seconds: elapsed.inSeconds);
      if (rounded != _elapsed.value) _elapsed.value = rounded;
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _levelsSub?.cancel();
    _elapsed.dispose();
    _history.dispose();
    super.dispose();
  }

  // ---- Recording flow -------------------------------------------------

  Future<void> _onControlTap() async {
    switch (_phase) {
      case _Phase.idle:
        await _start();
      case _Phase.recording:
        await _stopAndSave();
      case _Phase.saving:
        break; // Ignore taps while the entry is being saved.
    }
  }

  Future<void> _start() async {
    final service = ref.read(recorderServiceProvider);
    final ok = await service.start();
    if (!mounted) return;
    if (!ok) {
      _snack('Nie udało się rozpocząć nagrywania. Sprawdź dostęp do mikrofonu.');
      return;
    }
    HapticFeedback.mediumImpact();
    _history.clear();
    _elapsed.value = Duration.zero;
    _levelsSub = service.levels.listen(_history.add);
    _ticker.start();
    setState(() => _phase = _Phase.recording);
  }

  Future<void> _stopAndSave() async {
    final service = ref.read(recorderServiceProvider);
    HapticFeedback.mediumImpact();
    _ticker.stop();
    unawaited(_levelsSub?.cancel());
    _levelsSub = null;
    final result = await service.stop();
    if (!mounted) return;
    if (!result.isOk) {
      setState(() => _phase = _Phase.idle);
      _snack(_errorText(result.error!));
      return;
    }
    // The recording is stopped and kept in the cache. The title dialog saves
    // (an empty title becomes "Bez Tytułu") or, after a confirmation, discards.
    final title = await _askTitle();
    if (!mounted) return;
    if (title == null) {
      unawaited(_deleteCacheCopy(result.path!));
      setState(() => _phase = _Phase.idle);
      _snack('Nagranie odrzucone');
      return;
    }
    await _save(result, title);
  }

  /// The title to save with, or null when the owner discarded the recording.
  Future<String?> _askTitle() {
    return showLucidDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _TitleDialog(),
    );
  }

  Future<void> _save(RecordingResult rec, String title) async {
    setState(() => _phase = _Phase.saving);
    final now = DateTime.now();
    final storage = ref.read(audioStorageProvider);

    final published = await storage.publish(
      rec.path!,
      buildAudioFileName(now, title),
    );
    if (!published.isOk) {
      AppLog.error('RECORDER', 'publish failed: ${published.error}', null);
      _fail('Nie udało się zapisać pliku nagrania');
      return;
    }
    // The audio is verified in Music/Lucid; the cache copy is no longer needed.
    // Not awaited: the save must not wait on cache cleanup.
    unawaited(_deleteCacheCopy(rec.path!));

    try {
      final id = await ref.read(entryRepositoryV2Provider).save(
            EntriesCompanion.insert(
              title: Value(title.trim().isEmpty ? 'Bez Tytułu' : title.trim()),
              audioFileName: Value(published.value!.fileName),
              durationMs: Value(rec.duration!.inMilliseconds),
              createdAt: now,
              peaks: Value(Uint8List.fromList(rec.peaks!)),
              // Empty text + queuedQuality = waits for the fast tier, then quality.
              transcriptState: const Value(TranscriptState.queuedQuality),
            ),
          );
      // Queue the metadata auto-backup (5 min delay, one unique job). Not awaited.
      unawaited(ref.read(backupServiceV2Provider).scheduleAutoBackup());
      // T-11: fast transcription now (foreground only), quality job queued
      // (charging only). The quality job queues the auto-backup itself.
      unawaited(ref.read(transcriptionServiceProvider).onRecorded(id));
      if (!mounted) return;
      Navigator.of(context).pop(id);
    } catch (e, st) {
      AppLog.error('RECORDER', e, st);
      _fail('Nagranie jest w Music/Lucid, ale nie udało się dodać wpisu');
    }
  }

  // ---- Leaving the screen ---------------------------------------------

  /// Only reached while recording or saving (idle pops straight away).
  Future<void> _onPopInvoked(bool didPop) async {
    if (didPop || _phase != _Phase.recording) return;
    // Ask instead of dropping the recording. Null means "ANULUJ": keep going.
    final choice = await showLucidDialog<_LeaveChoice>(
      context: context,
      builder: (_) => const _LeaveDialog(),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _LeaveChoice.save:
        await _stopAndSave();
      case _LeaveChoice.discard:
        await _discardRecording();
        if (mounted) Navigator.of(context).pop();
    }
  }

  static Future<void> _deleteCacheCopy(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  Future<void> _discardRecording() async {
    _ticker.stop();
    unawaited(_levelsSub?.cancel());
    _levelsSub = null;
    await ref.read(recorderServiceProvider).cancel();
    _history.clear();
    if (mounted) setState(() => _phase = _Phase.idle);
  }

  // ---- Helpers --------------------------------------------------------

  void _fail(String message) {
    if (!mounted) return;
    setState(() => _phase = _Phase.idle);
    _snack(message);
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  static String _errorText(RecordingError error) => switch (error) {
        RecordingError.notRecording => 'Nagrywanie nie zostało uruchomione',
        RecordingError.missingFile => 'Nagranie nie zapisało się na dysku',
        RecordingError.tooSmall => 'Nagranie jest za krótkie',
        RecordingError.noDuration => 'Nagranie jest za krótkie',
        RecordingError.failed => 'Nie udało się zakończyć nagrywania',
      };

  static String _formatDuration(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inMinutes)}:${two(d.inSeconds.remainder(60))}';
  }

  // ---- Build ----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final statusLabel = switch (_phase) {
      _Phase.idle => 'GOTOWY',
      _Phase.recording => 'SŁUCHAM...',
      _Phase.saving => 'ZAPISUJĘ...',
    };

    return PopScope(
      canPop: _phase == _Phase.idle,
      onPopInvokedWithResult: (didPop, _) => _onPopInvoked(didPop),
      child: Scaffold(
        backgroundColor: AppTheme.background,
        body: Stack(
          children: [
            Positioned.fill(
              child: Opacity(
                opacity: kRecorderLogoOpacity,
                child: Image.asset(kRecorderBackgroundPath, fit: BoxFit.cover),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AppTheme.background.withValues(alpha: kRecorderGradientTopOpacity),
                      AppTheme.background,
                    ],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: IconButton(
                        tooltip: 'Wstecz',
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Colors.white.withValues(alpha: 0.3),
                          size: 20,
                        ),
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    statusLabel,
                    style: text.titleSmall?.copyWith(
                      color: const Color(0xFF8E2DE2),
                      letterSpacing: 4,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  ValueListenableBuilder<Duration>(
                    valueListenable: _elapsed,
                    builder: (context, d, _) => Text(
                      _formatDuration(d),
                      style: text.displayMedium?.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w200,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: SizedBox(
                          height: 150,
                          width: double.infinity,
                          child: RepaintBoundary(
                            child: CustomPaint(
                              painter: _LiveWaveformPainter(_history),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 40),
                    child: _buildControl(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControl() {
    final recording = _phase == _Phase.recording;
    return Semantics(
      button: true,
      label: recording ? 'Zatrzymaj nagrywanie' : 'Rozpocznij nagrywanie',
      child: GestureDetector(
        onTap: _onControlTap,
        child: Container(
          height: 90,
          width: 90,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: AppTheme.primaryGradient,
            boxShadow: const [
              BoxShadow(color: Color(0x4D4A00E0), blurRadius: 20, spreadRadius: 5),
            ],
          ),
          child: Icon(
            recording ? Icons.stop_rounded : Icons.mic_rounded,
            color: Colors.white,
            size: 40,
          ),
        ),
      ),
    );
  }
}

/// The last [kLiveBars] levels from the recorder. Repaints the waveform
/// without rebuilding the screen.
class _LevelHistory extends ChangeNotifier {
  final List<int> _values = List<int>.filled(kLiveBars, 0);

  List<int> get values => _values;

  void add(int level) {
    // Shift left in place: the list is fixed-length.
    _values.setRange(0, _values.length - 1, _values, 1);
    _values[_values.length - 1] = level;
    notifyListeners();
  }

  void clear() {
    _values.fillRange(0, _values.length, 0);
    notifyListeners();
  }
}

class _LiveWaveformPainter extends CustomPainter {
  _LiveWaveformPainter(this.history) : super(repaint: history);

  final _LevelHistory history;
  static final Paint _paint = Paint()..color = const Color(0xFF8E2DE2);

  @override
  void paint(Canvas canvas, Size size) {
    final values = history.values;
    final slot = size.width / values.length;
    final barWidth = slot * 0.6;
    final mid = size.height / 2;
    for (var i = 0; i < values.length; i++) {
      final h = (values[i] / 255) * size.height * 0.9;
      final rect = Rect.fromCenter(
        center: Offset(slot * i + slot / 2, mid),
        width: barWidth,
        height: h < 2 ? 2 : h,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(barWidth / 2)),
        _paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LiveWaveformPainter oldDelegate) =>
      oldDelegate.history != history;
}

/// "NADAJ TYTUŁ": one field, always saves (empty is allowed).
class _TitleDialog extends StatefulWidget {
  const _TitleDialog();

  @override
  State<_TitleDialog> createState() => _TitleDialogState();
}

class _TitleDialogState extends State<_TitleDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'NADAJ TYTUŁ',
          style: const TextStyle(
            color: AppTheme.textPrimary,
            letterSpacing: 2,
            fontSize: 16,
          ),
        ),
        content: TextField(
          controller: _controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: 'np. Lot nad miastem',
            hintStyle: TextStyle(color: AppTheme.textSecondary.withValues(alpha: 0.3)),
            enabledBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: Color(0xFF8E2DE2)),
            ),
            focusedBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: Colors.white),
            ),
          ),
          onSubmitted: (_) => _save(),
        ),
        actions: [
          TextButton(
            onPressed: _discard,
            child: const Text('ODRZUĆ', style: TextStyle(color: Colors.white60)),
          ),
          TextButton(
            onPressed: _save,
            child: const Text(
              'ZAPISZ',
              style: TextStyle(color: Color(0xFF8E2DE2), fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  void _save() {
    FocusScope.of(context).unfocus();
    Navigator.of(context).pop(_controller.text.trim());
  }

  /// Asks once more (a recording cannot be recovered), then pops null.
  Future<void> _discard() async {
    FocusScope.of(context).unfocus();
    final sure = await showLucidDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Odrzucić nagranie?'),
        content: const Text('Nagranie zostanie usunięte i nie da się go odzyskać.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: const Text('ODRZUĆ', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (sure == true && mounted) Navigator.of(context).pop();
  }
}

/// "Zapisać nagranie?" shown when leaving while recording.
class _LeaveDialog extends StatelessWidget {
  const _LeaveDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text(
        'Zapisać nagranie?',
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 18),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('ANULUJ', style: TextStyle(color: Colors.white60)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_LeaveChoice.discard),
          child: const Text('ODRZUĆ', style: TextStyle(color: Colors.white60)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_LeaveChoice.save),
          child: const Text(
            'ZAPISZ',
            style: TextStyle(color: Color(0xFF8E2DE2), fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
