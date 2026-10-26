import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:lucid/core/transitions.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:lucid/core/ios_audio_storage.dart';
import 'package:lucid/core/log.dart';
import 'package:lucid/features/settings/asr_benchmark_core.dart';
import 'package:lucid/features/settings/asr_benchmark_runner.dart';
import 'package:lucid/features/settings/asr_model_store.dart';
import 'package:lucid/features/transcription/transcription_platform.dart';
import 'package:lucid/theme/app_theme.dart';

/// Debug screen (route `/asr-benchmark`, not in release builds): downloads the
/// candidate speech models, runs each one on a chosen WAV file and shows the
/// load time, real-time factor, peak memory and text. Every result is also
/// appended to `benchmark_results.csv` in the app documents folder.
///
/// Only one model runs at a time. Measure on the phone, not the emulator.
class AsrBenchmarkScreen extends StatefulWidget {
  const AsrBenchmarkScreen({super.key});

  @override
  State<AsrBenchmarkScreen> createState() => _AsrBenchmarkScreenState();
}

/// Per-model UI state (mutable on purpose: updated during downloads).
class _ModelRow {
  bool ready = false;
  String? stage;
  double? progress;
  String? error;
}

class _AsrBenchmarkScreenState extends State<AsrBenchmarkScreen> {
  AsrModelStore? _store;
  Directory? _docs;
  final Map<String, _ModelRow> _rows = {};
  List<String> _audioPaths = [];
  String? _selectedAudio;
  final List<BenchmarkResult> _results = [];

  /// Title of the candidate that is downloading or running; null when idle.
  String? _busyTitle;

  bool get _busy => _busyTitle != null;

  // State of "URUCHOM CAŁY BENCHMARK".
  bool _allRunning = false;
  bool _stopRequested = false;
  bool _showSummary = false;
  String _overallLine = '';
  final List<BenchmarkResult> _runAllResults = [];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final store = await AsrModelStore.open();
      final docs = store.rootDir.parent;
      for (final c in benchmarkCandidates) {
        final row = _ModelRow();
        row.ready = await store.readyFiles(c) != null;
        _rows[c.id] = row;
      }
      if (!mounted) return;
      setState(() {
        _store = store;
        _docs = docs;
      });
      await _refreshAudio();
    } catch (e, st) {
      AppLog.error('ASR', e, st);
      _snack('Nie udało się otworzyć folderu aplikacji: $e');
    }
  }

  Future<void> _refreshAudio() async {
    final docs = _docs;
    final paths = <String>[];
    if (docs != null && await docs.exists()) {
      await for (final entity in docs.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.wav')) {
          paths.add(entity.path);
        }
      }
    }
    // iOS keeps the real recordings as m4a in Documents/Lucid (not WAV in the
    // documents root); the benchmark converts them to WAV when it runs.
    if (Platform.isIOS) {
      final r = await IosAudioStorage().list();
      for (final a in r.value ?? const []) {
        final path = await IosAudioStorage().resolve(a.fileName);
        if (path != null) paths.add(path);
      }
    }
    paths.sort((a, b) => b.compareTo(a)); // newest recordings (larger ms) first
    if (!mounted) return;
    setState(() {
      _audioPaths = paths;
      if (!paths.contains(_selectedAudio)) {
        _selectedAudio = paths.isEmpty ? null : paths.first;
      }
    });
  }

  Future<void> _download(BenchmarkCandidate c) async {
    final store = _store;
    if (store == null || _busy) return;
    final row = _rows[c.id]!;
    setState(() {
      _busyTitle = c.title;
      row.error = null;
      row.stage = 'Start';
      row.progress = null;
    });
    try {
      await store.ensureReady(
        c,
        onStage: (stage) {
          if (!mounted) return;
          setState(() {
            row.stage = stage;
            row.progress = null;
          });
        },
        onProgress: (fraction) {
          if (!mounted) return;
          setState(() => row.progress = fraction);
        },
      );
      row.ready = true;
    } catch (e, st) {
      AppLog.error('ASR', 'Pobieranie ${c.id} nie powiodło się: $e', st);
      row.error = '$e';
    } finally {
      row.stage = null;
      row.progress = null;
      if (mounted) setState(() => _busyTitle = null);
    }
  }

  Future<void> _run(BenchmarkCandidate c) async {
    final store = _store;
    final audio = _selectedAudio;
    if (store == null || _busy) return;
    if (audio == null) {
      _snack('Brak nagrania WAV do testu');
      return;
    }
    final files = await store.readyFiles(c);
    if (files == null) {
      _snack('Model nie jest gotowy, najpierw go pobierz');
      return;
    }
    final row = _rows[c.id]!;
    setState(() {
      _busyTitle = c.title;
      row.stage = 'Uruchamianie (może potrwać kilka minut)';
      row.progress = null;
    });
    try {
      await _runRepetitions(
        store,
        c,
        files,
        audio,
        onRun: (n) => _update(() => row.stage =
            'Uruchamianie $n/$benchmarkRepetitions (może potrwać kilka minut)'),
      );
    } catch (e, st) {
      AppLog.error('ASR', 'Benchmark ${c.id} nie powiódł się: $e', st);
      _snack('Benchmark nie powiódł się: $e');
    } finally {
      row.stage = null;
      if (mounted) setState(() => _busyTitle = null);
    }
  }

  /// Runs one (model, recording) pair [benchmarkRepetitions] times in a row,
  /// each time in a fresh isolate with a fresh recognizer (so each repetition
  /// has its own load time and peak memory). Every repetition is shown and
  /// written to the CSV right away. A failed repetition ends the series (the
  /// error row is kept). [onRun] gets the 1-based repetition about to start.
  /// Never throws for a failed run; "Przerwij" stops the whole benchmark only.
  Future<void> _runRepetitions(
    AsrModelStore store,
    BenchmarkCandidate c,
    ModelFiles files,
    String audio, {
    void Function(int run)? onRun,
    bool toSummary = false,
  }) async {
    if (audio.toLowerCase().endsWith('.m4a')) {
      final tmp = p.join((await getTemporaryDirectory()).path, '${p.basenameWithoutExtension(audio)}.wav');
      final d = await AndroidTranscriptionPlatform().decodeToWav(p.basename(audio), tmp);
      if (!d.isOk) {
        await _record(
          errorResult(
            modelId: c.id,
            error: 'Dekodowanie m4a: ${d.error}',
            audioFile: p.basename(audio),
            modelSizeMb: c.archiveSizeMb,
            run: 1,
          ),
          toSummary: toSummary,
        );
        return;
      }
      audio = tmp;
    }
    for (var n = 1; n <= benchmarkRepetitions; n++) {
      if (toSummary && _stopRequested) break;
      onRun?.call(n);
      BenchmarkResult result;
      try {
        final rssReset = resetPeakRssCounter();
        result = await runBenchmark(
          BenchmarkRunRequest(
            modelId: c.id,
            kind: c.kind,
            encoderPath: store.pathOf(c, files.encoder),
            decoderPath: store.pathOf(c, files.decoder),
            tokensPath: store.pathOf(c, files.tokens),
            joinerPath:
                files.joiner == null ? null : store.pathOf(c, files.joiner!),
            modelSizeMb: c.archiveSizeMb,
            audioPath: audio,
            audioFile: p.basename(audio),
            rssResetOk: rssReset,
            run: n,
          ),
        );
      } catch (e, st) {
        AppLog.error('ASR', 'Benchmark ${c.id} nie powiódł się: $e', st);
        result = errorResult(
          modelId: c.id,
          error: 'Uruchomienie: $e',
          audioFile: p.basename(audio),
          modelSizeMb: c.archiveSizeMb,
          run: n,
        );
      }
      AppLog.info(
        'ASR',
        '${c.id} on ${p.basename(audio)} run $n: '
            '${result.ok ? 'rtf=${result.rtf}' : 'error=${result.error}'}',
      );
      await _record(result, toSummary: toSummary);
      if (!result.ok) break;
    }
  }

  Future<void> _appendCsv(BenchmarkResult result) async {
    final docs = _docs;
    if (docs == null) return;
    final csvPath = p.join(docs.path, benchmarkCsvFileName);
    final row = result.toCsvRow(DateTime.now());
    try {
      // Off the UI isolate; the path and the row are plain strings.
      await Isolate.run(() => appendCsvRows(File(csvPath), [row]));
    } catch (e, st) {
      AppLog.error('ASR', 'Zapis CSV nie powiódł się: $e', st);
      _snack('Nie udało się zapisać wyniku do pliku CSV');
    }
  }

  Future<void> _delete(BenchmarkCandidate c) async {
    final store = _store;
    if (store == null || _busy) return;
    final sure = await showLucidDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Usunąć model?'),
        content: Text('${c.title} zostanie usunięty z telefonu. Można go pobrać ponownie.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: const Text('ANULUJ')),
          TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: const Text('USUŃ')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busyTitle = c.title);
    try {
      await store.delete(c);
      _rows[c.id]!.ready = false;
    } catch (e, st) {
      AppLog.error('ASR', 'Usuwanie ${c.id} nie powiodło się: $e', st);
      _snack('Nie udało się usunąć modelu: $e');
    } finally {
      if (mounted) setState(() => _busyTitle = null);
    }
  }

  // ---- Whole benchmark (T-34) -------------------------------------------

  static const MethodChannel _screenChannel = MethodChannel('lucid/screen');

  /// Keeps the display on while the long run lasts (Kotlin `FLAG_KEEP_SCREEN_ON`
  /// in `MainActivity`). Never throws (no plugin on tests or other platforms).
  Future<void> _keepScreenOn(bool on) async {
    try {
      await _screenChannel.invokeMethod<void>('keepOn', on);
    } catch (_) {}
  }

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  /// "Model 3/6: Whisper tiny — pobieranie 40%".
  void _setOverall(int index, int total, BenchmarkCandidate c, String detail) {
    _update(() => _overallLine = 'Model ${index + 1}/$total: ${c.title} — $detail');
  }

  Future<Map<String, int>> _wavSizes() async {
    final sizes = <String, int>{};
    for (final path in _audioPaths) {
      try {
        sizes[path] = await File(path).length();
      } catch (_) {}
    }
    return sizes;
  }

  Future<void> _record(BenchmarkResult result, {bool toSummary = true}) async {
    _update(() {
      if (toSummary) _runAllResults.add(result);
      _results.add(result);
    });
    await _appendCsv(result);
  }

  /// Does everything by itself, one model at a time: download (skipped when
  /// READY), run on up to 10 spread recordings, CSV rows, free the model, next.
  /// A failure of one model is logged, written as an error row and does not
  /// stop the rest. "Przerwij" finishes the current step and stops.
  ///
  /// Note for the owner: unpacking the .tar.bz2 archives in a debug build is
  /// very slow (pure Dart); use a profile or release build for this run.
  Future<void> _runAll() async {
    final store = _store;
    if (store == null || _busy) return;
    await _refreshAudio();
    final sizes = await _wavSizes();
    final picks = pickSpreadAudio(sizes);
    if (picks.isEmpty) {
      _snack('Brak nagrania WAV do testu');
      return;
    }
    // Models that already have results in the CSV are not measured again
    // (owner, 2026-10-16); delete their rows to measure them anew.
    var measured = <String>{};
    final docs = _docs;
    if (docs != null) {
      try {
        final csv = File(p.join(docs.path, benchmarkCsvFileName));
        if (await csv.exists()) measured = measuredModelIds(await csv.readAsString());
      } catch (e, st) {
        AppLog.error('ASR', 'Odczyt CSV nie powiódł się: $e', st);
      }
    }
    final order = [
      for (final c in orderBySize(benchmarkCandidates))
        if (!measured.contains(c.id)) c,
    ];
    if (order.isEmpty) {
      _snack('Wszystkie modele mają już wyniki w pliku CSV');
      return;
    }
    _update(() {
      _busyTitle = 'all';
      _allRunning = true;
      _stopRequested = false;
      _runAllResults.clear();
      _overallLine = 'Start';
    });
    await _keepScreenOn(true);
    AppLog.info('ASR', 'Cały benchmark: ${order.length} modeli, ${picks.length} nagrań');
    try {
      // 1. Download and unpack ALL models first, several at a time (resumable,
      // skipped when already READY). A failed model is an error row and is
      // left out of the test phase.
      final filesById = <String, ModelFiles>{};
      var fetched = 0;
      _update(() => _overallLine = 'Pobieranie modeli 0/${order.length}');
      await forEachParallel<BenchmarkCandidate>(
        order,
        benchmarkParallelDownloads,
        (c) async {
          if (_stopRequested) return;
          final row = _rows[c.id] ?? (_rows[c.id] = _ModelRow());
          try {
            filesById[c.id] = await store.ensureReady(
              c,
              onStage: (stage) => _update(() => row.stage = stage),
              onProgress: (fraction) => _update(() => row.progress = fraction),
            );
            row.ready = true;
            row.error = null;
          } catch (e, st) {
            AppLog.error('ASR', 'Pobieranie ${c.id} nie powiodło się: $e', st);
            row.error = '$e';
            await _record(errorResult(
              modelId: c.id,
              error: 'Pobieranie lub rozpakowanie: $e',
              modelSizeMb: c.archiveSizeMb,
            ));
          } finally {
            fetched++;
            _update(() {
              row.stage = null;
              row.progress = null;
              _overallLine = 'Pobieranie modeli $fetched/${order.length}';
            });
          }
        },
      );

      // 2. Test the models one by one, smallest first.
      for (var i = 0; i < order.length; i++) {
        if (_stopRequested) break;
        final c = order[i];
        final files = filesById[c.id];
        if (files == null) continue;

        // 2. Run on every picked recording (a failed run is an error row).
        // Big models run on fewer recordings (they are slow).
        final modelPicks = pickSpreadAudio(sizes, max: recordingsFor(c));
        for (var a = 0; a < modelPicks.length; a++) {
          if (_stopRequested) break;
          final audio = modelPicks[a];
          await _runRepetitions(
            store,
            c,
            files,
            audio,
            toSummary: true,
            onRun: (n) => _setOverall(
              i,
              order.length,
              c,
              'nagranie ${a + 1}/${modelPicks.length}, powtórzenie $n/$benchmarkRepetitions',
            ),
          );
        }
        // The recognizer lives in the run isolate and is freed there, so the
        // model's RAM is already released here.
        AppLog.info('ASR', '${c.id}: model zwolniony');
      }
    } finally {
      await _keepScreenOn(false);
      final stopped = _stopRequested;
      _update(() {
        _busyTitle = null;
        _allRunning = false;
        _overallLine = stopped ? 'Przerwano' : 'Zakończono';
        _showSummary = _runAllResults.isNotEmpty;
      });
    }
  }

  Future<void> _copyCsvPath() async {
    final docs = _docs;
    if (docs == null) return;
    await Clipboard.setData(
      ClipboardData(text: p.join(docs.path, benchmarkCsvFileName)),
    );
    _snack('Skopiowano ścieżkę');
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  String _titleOf(String modelId) {
    for (final c in benchmarkCandidates) {
      if (c.id == modelId) return c.title;
    }
    return modelId;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: AppTheme.background,
        title: const Text('Benchmark modeli mowy'),
        actions: [
          IconButton(
            tooltip: 'Odśwież listę nagrań',
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : _refreshAudio,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Pobiera każdy model (z wznawianiem), uruchamia go na wybranym '
            'nagraniu WAV i zapisuje wynik do benchmark_results.csv. Pomiar '
            'rób na telefonie, z niczym innym w tle.',
            style: TextStyle(color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 12),
          _runAllPanel(),
          const SizedBox(height: 16),
          _audioPicker(),
          const SizedBox(height: 12),
          for (final c in benchmarkCandidates) ...[
            _candidateCard(c),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 14),
          const Text(
            'Wyniki (ta sesja)',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (_results.isEmpty)
            const Text(
              'Brak wyników. Pojawią się tutaj po uruchomieniu modelu.',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          for (final g in groupRepetitions(_results).reversed) ...[
            _groupCard(g),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _runAllPanel() {
    final docs = _docs;
    final csvPath = docs == null ? null : p.join(docs.path, benchmarkCsvFileName);
    return Card(
      color: AppTheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_allRunning) ...[
              Text(
                _overallLine,
                style: const TextStyle(color: AppTheme.textPrimary),
              ),
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _stopRequested
                    ? null
                    : () => setState(() {
                          _stopRequested = true;
                          _overallLine = 'Kończenie bieżącego kroku…';
                        }),
                child: const Text('Przerwij'),
              ),
            ] else ...[
              FilledButton(
                onPressed: _busy || _store == null ? null : _runAll,
                child: const Text('URUCHOM CAŁY BENCHMARK'),
              ),
              if (_overallLine.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  _overallLine,
                  style: const TextStyle(color: AppTheme.textSecondary),
                ),
              ],
            ],
            const SizedBox(height: 6),
            const Text(
              'Pobiera po kolei każdy model (od najmniejszego), uruchamia go na '
              'maks. 10 nagraniach WAV (duże modele: 5; krótkich, średnich i długich) i zapisuje '
              'wyniki do CSV. Ekran zostaje włączony. Rozpakowywanie .tar.bz2 '
              'w wersji debug jest bardzo wolne: użyj wersji profile lub release.',
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            if (csvPath != null) ...[
              const SizedBox(height: 8),
              SelectableText(
                csvPath,
                style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
              TextButton(
                onPressed: _copyCsvPath,
                child: const Text('Skopiuj ścieżkę'),
              ),
            ],
            if (_showSummary && !_allRunning) ...[
              const Divider(),
              _summaryCard(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _summaryCard() {
    final summaries = summarizeResults(_runAllResults);
    final best = bestFastModel(summaries);
    const head = TextStyle(
      color: AppTheme.textSecondary,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    );
    const cell = TextStyle(color: AppTheme.textPrimary, fontSize: 12);
    String num(double? v, int digits) => v == null ? '-' : v.toStringAsFixed(digits);
    String pct(double? v) => v == null ? '-' : (v * 100).toStringAsFixed(1);
    final bestQuality = bestQualityModel(summaries);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Podsumowanie',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 32,
            dataRowMinHeight: 32,
            dataRowMaxHeight: 44,
            columnSpacing: 14,
            columns: const [
              DataColumn(label: Text('Model', style: head)),
              DataColumn(label: Text('MB', style: head), numeric: true),
              DataColumn(label: Text('RTF śr.', style: head), numeric: true),
              DataColumn(label: Text('RTF max', style: head), numeric: true),
              DataColumn(label: Text('RAM max MB', style: head), numeric: true),
              DataColumn(label: Text('Szybki', style: head)),
              DataColumn(label: Text('WER %', style: head), numeric: true),
              DataColumn(label: Text('WER treść %', style: head), numeric: true),
            ],
            rows: [
              for (final s in summaries)
                DataRow(cells: [
                  DataCell(Text(_titleOf(s.modelId), style: cell)),
                  DataCell(Text(num(s.sizeMb, 0), style: cell)),
                  DataCell(Text(
                    s.okRuns == 0 ? 'błąd' : num(s.avgRtf, 3),
                    style: cell,
                  )),
                  DataCell(Text(
                    s.okRuns == 0 ? 'błąd' : num(s.worstRtf, 3),
                    style: cell,
                  )),
                  DataCell(Text(num(s.peakRssMb, 0), style: cell)),
                  DataCell(Text(s.meetsFast ? 'tak' : 'nie', style: cell)),
                  DataCell(Text(pct(s.meanWer), style: cell)),
                  DataCell(Text(pct(s.meanWerContent), style: cell)),
                ]),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          best == null
              ? 'Żaden model nie spełnia wymagań szybkiej ścieżki'
              : 'Najlepszy szybki model: ${_titleOf(best.modelId)} '
                  '(wg najgorszego z $benchmarkRepetitions przebiegów)',
          style: const TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          bestQuality == null
              ? 'Jakość (WER) liczona tylko dla nagrań $referenceAudioFile i '
                  '$normalAudioFile (znany tekst); nie ma ich w pamięci aplikacji.'
              : 'Najlepsza jakość: ${_titleOf(bestQuality.modelId)} '
                  '(WER treści ${pct(bestQuality.meanWerContent)}%). '
                  'WER = błędy słów względem tekstu wzorcowego; „treść” '
                  'pomija yyy, eee, hmm, uh.',
          style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
        ),
      ],
    );
  }

  Widget _audioPicker() {
    if (_audioPaths.isEmpty) {
      return const Text(
        'Brak nagrań w pamięci aplikacji (WAV lub, na iOS, m4a z folderu Lucid).',
        style: TextStyle(color: AppTheme.textSecondary),
      );
    }
    return Card(
      color: AppTheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: DropdownButton<String>(
          isExpanded: true,
          dropdownColor: AppTheme.surface,
          value: _selectedAudio,
          items: [
            for (final path in _audioPaths)
              DropdownMenuItem(value: path, child: Text(p.basename(path))),
          ],
          onChanged: _busy ? null : (value) => setState(() => _selectedAudio = value),
        ),
      ),
    );
  }

  Widget _candidateCard(BenchmarkCandidate c) {
    final row = _rows[c.id] ?? _ModelRow();
    final isBusy = _busyTitle == c.title;

    String status;
    if (row.error != null) {
      status = 'Błąd: ${row.error}';
    } else if (isBusy && row.stage != null) {
      final percent = row.progress == null
          ? ''
          : ' ${(row.progress! * 100).toStringAsFixed(0)}%';
      status = '${row.stage}$percent';
    } else {
      status = row.ready ? 'Gotowy' : 'Nie pobrany';
    }

    return Card(
      color: AppTheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              c.title,
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              c.archiveName,
              style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Text(
              status,
              style: TextStyle(
                color: row.error != null ? Colors.redAccent : AppTheme.textPrimary,
              ),
            ),
            if (isBusy) ...[
              const SizedBox(height: 6),
              LinearProgressIndicator(value: row.progress),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (!row.ready)
                  FilledButton(
                    onPressed: _busy ? null : () => _download(c),
                    child: const Text('Pobierz'),
                  ),
                if (row.ready)
                  FilledButton(
                    onPressed: _busy || _selectedAudio == null
                        ? null
                        : () => _run(c),
                    child: const Text('Uruchom na nagraniu'),
                  ),
                if (row.ready)
                  TextButton(
                    onPressed: _busy ? null : () => _delete(c),
                    child: const Text('Usuń model'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _groupCard(RepetitionGroup g) {
    const labelStyle = TextStyle(color: AppTheme.textSecondary, fontSize: 13);
    final ok = g.okRuns;
    final first = ok.isEmpty ? null : ok.first;
    String mm(double? mean, double? worst, int digits, String unit) =>
        'śr. ${mean == null ? '-' : mean.toStringAsFixed(digits)}$unit · '
        'max ${worst == null ? '-' : worst.toStringAsFixed(digits)}$unit';
    return Card(
      color: AppTheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_titleOf(g.modelId)} · ${g.audioFile}',
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            if (first != null) ...[
              Text(
                'Przebiegi: ${g.runs.length}/$benchmarkRepetitions · '
                'nagranie ${first.audioSeconds.toStringAsFixed(1)} s',
                style: labelStyle,
              ),
              Text(
                'RTF ${formatValues(g.rtfs, 2)} '
                '(${mm(g.meanRtf, g.worstRtf, 3, '')})',
                style: labelStyle,
              ),
              Text(
                'Ładowanie ${formatValues(g.loadSeconds, 2)} s '
                '(${mm(g.meanLoad, g.worstLoad, 2, ' s')})',
                style: labelStyle,
              ),
              Text(
                'Pamięć szczytowa ${formatValues(g.peakRssMbs, 0)} MB '
                '(${mm(g.meanPeak, g.worstPeak, 0, ' MB')})'
                '${first.rssResetOk ? '' : ' (od startu aplikacji)'}',
                style: labelStyle,
              ),
              Text(
                g.meetsFast
                    ? 'Spełnia wymagania szybkiej ścieżki (wg najgorszego przebiegu)'
                    : 'Nie spełnia wymagań szybkiej ścieżki (wg najgorszego przebiegu)',
                style: labelStyle,
              ),
              if (g.transcriptsDiffer)
                const Text(
                  'transkrypcje różne',
                  style: TextStyle(
                    color: Colors.orangeAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              const SizedBox(height: 6),
              SelectableText(
                g.firstText.isEmpty ? '(brak tekstu)' : g.firstText,
                style: const TextStyle(color: AppTheme.textPrimary),
              ),
            ],
            if (g.error != null)
              Text(
                'Błąd: ${g.error}',
                style: const TextStyle(color: Colors.redAccent),
              ),
          ],
        ),
      ),
    );
  }

}
