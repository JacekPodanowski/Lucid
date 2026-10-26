import 'dart:io';

/// Pure helpers for the speech-model benchmark (T-10): candidate list,
/// real-time factor, peak memory parsing, CSV formatting and model file
/// resolution. No Flutter and no FFI here, so it can be unit tested.

/// Base of the sherpa-onnx ASR model release (k2-fsa/sherpa-onnx, tag `asr-models`).
const String asrReleaseBaseUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models';

/// Seconds of audio per decode call. Whisper's encoder always works on a
/// 30 s window, so every candidate gets the same 28 s chunks for a fair run.
const int benchmarkChunkSeconds = 28;

/// Threads used by the benchmark recognizer (fresh isolate per run).
const int benchmarkNumThreads = 3;

/// Name of the results file, written to the app documents directory. Since
/// T-35 every repetition is a row with a `run` column; the file of the older
/// format (`benchmark_results.csv`, no `run` column) is never touched, so no
/// row is lost.
const String benchmarkCsvFileName = 'benchmark_results_v3.csv';

/// The recording of the known text (the owner reads [referenceText] aloud and
/// the file is put in the app documents folder under this name). Quality
/// (WER) is computed only for this recording.
///
/// The benchmark recordings are not journal entries (they were removed from
/// the journal on 2026-10-16) and are not in Music/Lucid. The benchmark reads
/// only the WAV copies in the app documents folder; the originals (m4a and
/// WAV) are kept on the phone in `/sdcard/Lucid/benchmark/` (a `.nomedia`
/// folder outside Music/Lucid, so the app and the gallery never list them).
const String referenceAudioFile = 'lucid_hesitations.wav';

/// The same text read plainly, without hesitations.
const String normalAudioFile = 'lucid_normal.wav';

/// Known text of a recording by file name; null for any other recording.
String? knownTextOf(String audioFile) => switch (audioFile) {
  referenceAudioFile => referenceText,
  normalAudioFile => normalText,
  _ => null,
};

/// What the owner reads in [normalAudioFile].
const String normalText =
    'Dzisiaj w nocy przyśniło mi się, że stoję na szczycie wysokiej góry w '
    'Tatrach. Było około czwartej nad ranem, a niebo miało kolor głębokiej '
    'fioletowej mgły. Obok mnie szedł mój brat Michał i niósł czerwony plecak '
    'z dwunastoma kanapkami. Nagle zza chmur wyleciał ogromny smok i zaczął '
    'mówić po angielsku, ale z dziwnym, szczecińskim akcentem. Zapytał mnie, '
    'czy wiem, ile kosztuje bilet do Zakopanego. Odpowiedziałem, że dwadzieścia '
    'pięć złotych i pięćdziesiąt groszy. Potem zaczęło padać, a wszystkie '
    'drzewa zmieniły się w szeleszczące, szklane lampy. Obudziłem się o '
    'szóstej piętnaście, zdziwiony, że wciąż czuję zapach świeżego chleba.';

/// What the owner reads in [referenceAudioFile], hesitations included.
const String referenceText =
    'Dzisiaj w nocy przyśniło mi się, że... yyy... stoję na szczycie wysokiej '
    'góry w Tatrach. Było około, eee, czwartej nad ranem, a niebo miało kolor, '
    'hmm, głębokiej fioletowej mgły. Obok mnie szedł mój brat Michał i niósł, '
    'uh, czerwony plecak z dwunastoma kanapkami. Nagle zza chmur wyleciał '
    'ogromny smok i zaczął mówić po angielsku, ale, yyy, z dziwnym, '
    'szczecińskim akcentem. Zapytał mnie, czy wiem, ile kosztuje, eee, bilet '
    'do Zakopanego. Odpowiedziałem, że... no... dwadzieścia pięć złotych i '
    'pięćdziesiąt groszy. Potem zaczęło padać, a wszystkie drzewa zmieniły '
    'się w, hmm, szeleszczące, szklane lampy. Obudziłem się o szóstej '
    'piętnaście, zdziwiony, że wciąż czuję, uh, zapach świeżego chleba.';

/// Hesitation sounds. Models write them differently or leave them out, so the
/// "content" error rate drops them from both texts.
const Set<String> fillerWords = {
  'y', 'yy', 'yyy', 'yyyy', 'e', 'ee', 'eee', 'eeee', 'hm', 'hmm', 'hmmm',
  'mm', 'mmm', 'uh', 'um', 'uhm', 'eh', 'ehm', 'ah', 'aha',
};

/// Lower-case words of [text] without punctuation (letters and digits only).
List<String> normalizeWords(String text, {bool dropFillers = false}) {
  final words = text
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty);
  return [
    for (final w in words)
      if (!dropFillers || !fillerWords.contains(w)) w,
  ];
}

/// Word error rate (edits / reference words) of [hypothesis] against
/// [reference]; 0 is perfect, can exceed 1. Null when the reference is empty.
double? wordErrorRate(
  String reference,
  String hypothesis, {
  bool dropFillers = false,
}) {
  final r = normalizeWords(reference, dropFillers: dropFillers);
  final h = normalizeWords(hypothesis, dropFillers: dropFillers);
  if (r.isEmpty) return null;
  var prev = List<int>.generate(h.length + 1, (j) => j);
  for (var i = 1; i <= r.length; i++) {
    final cur = List<int>.filled(h.length + 1, 0)..[0] = i;
    for (var j = 1; j <= h.length; j++) {
      final sub = prev[j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1);
      final del = prev[j] + 1;
      final ins = cur[j - 1] + 1;
      cur[j] = sub < del ? (sub < ins ? sub : ins) : (del < ins ? del : ins);
    }
    prev = cur;
  }
  return prev[h.length] / r.length;
}

/// The results file of the format before T-35 (no `run` column). Kept as is.
const String benchmarkLegacyCsvFileName = 'benchmark_results.csv';

/// Models downloaded and unpacked at the same time before the tests start
/// (unpacking a .tar.bz2 is memory hungry, so not all six at once).
const int benchmarkParallelDownloads = 3;

/// Runs [task] for every item with at most [limit] running at the same time.
/// A task that throws does not stop the others; its error is rethrown after
/// all have finished (the first one).
Future<void> forEachParallel<T>(
  List<T> items,
  int limit,
  Future<void> Function(T item) task,
) async {
  var next = 0;
  Object? firstError;
  StackTrace? firstStack;
  Future<void> worker() async {
    while (next < items.length) {
      final item = items[next++];
      try {
        await task(item);
      } catch (e, st) {
        firstError ??= e;
        firstStack ??= st;
      }
    }
  }

  final workers = limit < 1 ? 1 : (limit > items.length ? items.length : limit);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
  if (firstError != null) Error.throwWithStackTrace(firstError!, firstStack!);
}

/// Models with an archive above this size (MB) count as big.
const double benchmarkBigModelMb = 150;

/// Recordings per model: light models 10, big models 5 (owner, 2026-10-16).
int recordingsFor(BenchmarkCandidate c) =>
    (c.archiveSizeMb ?? 0) > benchmarkBigModelMb ? 5 : 10;

/// How many times every (model, recording) pair runs in a row (T-35).
const int benchmarkRepetitions = 3;

enum ModelKind {
  /// Whisper encoder/decoder/tokens (`OfflineWhisperModelConfig`).
  whisper,

  /// NeMo transducer encoder/decoder/joiner/tokens (`nemo_transducer`).
  transducer,

  /// NeMo CTC: one `model.int8.onnx` plus tokens (`nemo_ctc`,
  /// `OfflineNemoEncDecCtcModelConfig`). No decoder, no joiner.
  nemoCtc,
}

/// Fast-tier targets from T-11 (a candidate "meets fast targets" when all hold).
const double fastTargetMaxRtf = 0.1;
const double fastTargetMaxSizeMb = 100;
const double fastTargetMaxPeakRamMb = 300;

/// True when a run meets all three fast-tier targets. Unknown numbers (null)
/// never qualify.
bool meetsFastTargets({
  required double? rtf,
  required double? sizeMb,
  required double? peakRamMb,
}) {
  if (rtf == null || sizeMb == null || peakRamMb == null) return false;
  return rtf <= fastTargetMaxRtf &&
      sizeMb <= fastTargetMaxSizeMb &&
      peakRamMb <= fastTargetMaxPeakRamMb;
}

class BenchmarkCandidate {
  const BenchmarkCandidate({
    required this.id,
    required this.title,
    required this.kind,
    required this.archiveName,
    this.archiveSizeMb,
  });

  /// Folder name under the models root, also the CSV model column.
  final String id;

  /// Name shown on screen.
  final String title;
  final ModelKind kind;

  /// File name of the `.tar.bz2` archive in the k2-fsa release.
  final String archiveName;

  /// Size of the archive in the release (MB, from the GitHub release assets);
  /// used for the `meets_fast_targets` CSV column. The extracted int8 files are
  /// about the same size.
  final double? archiveSizeMb;

  String get url => '$asrReleaseBaseUrl/$archiveName';
}

// ---------------------------------------------------------------------------
// BENCHMARK RESULTS (owner's phone, Xiaomi Mi Note 10 Lite, 2026-10-16)
//
// Profile build, phone charging, 3 runs per (model, recording), int8 files,
// 3 threads, audio cut in 28 s chunks. Quality = word error rate (WER) against
// the known text on two recordings read by the owner: "normal" (40 s) and
// "hesitations" (50 s, with yyy / eee / hmm / uh); "content" drops the
// hesitation words from both texts. Numbers written as digits by a model
// ("25 zl") count as errors, which penalises Parakeet and Whisper a little.
// Peak RAM is the whole app's peak (VmHWM), not only the model. Load = time to
// create the recognizer. RTF = decode time / audio time (lower is faster).
//
//   model                 archive  load   RTF avg  RTF max  peak RAM  WER normal  WER hesit. (all / content)
//   NeMo transducer (FAST)  107 MB  1.7 s   0.078    0.094    0.8 GB    11.5 %      18.1 % / 11.3 %   <- CHOSEN
//   NeMo CTC                102 MB  1.7 s   0.066    0.085    0.8 GB    12.5 %      21.0 % / 15.5 %
//   Parakeet TDT 0.6B v3    487 MB  4.2 s   0.231    0.244    1.4 GB    14.6 %      25.7 % / 20.6 %
//   Whisper small           639 MB  3.6 s   1.688    2.415    1.4 GB    24.0 %      24.8 % / 18.6 %
//   Whisper base            208 MB  1.2 s   0.462    0.686    0.9 GB    53.1 %      41.9 % / 38.1 %
//   Whisper tiny            116 MB  0.8 s   0.324    0.836    0.8 GB   128.0 %      64.8 % / 61.9 %
//
// Whisper small ran only 7 of its planned runs (the owner called the
// benchmark done: it was slower than real time and worse than the fast model).
// Whisper tiny was measured in an earlier partial run (22 runs).
//
// Findings: the bigger "quality" models were NOT better than the NeMo
// transducer on these recordings, and cost 3 to 20 times more time and about
// 1.8 times more RAM. Repetitions of one pair gave identical text; only the
// RTF varied (about 5 %). Typical mistakes of the winner: "stoi" for "stoję",
// "flotowej" for "fioletowej", "plecek", "trzywa" for "drzewa". The raw rows
// and transcripts are in docs/benchmarks/benchmark_results_v3.csv (and
// benchmark_results_v3_part1.csv for the first partial run).
//
// DECISION (owner, 2026-10-16): the NeMo transducer is the only model; there
// is no quality tier for now (see lib/features/transcription/
// transcription_config.dart, where the quality slot is kept for a better model
// found some day).
//
// REMOVED CANDIDATES (re-add the entry to [benchmarkCandidates] to test again;
// all archives are in the sherpa-onnx `asr-models` release):
//   whisper-tiny     sherpa-onnx-whisper-tiny.tar.bz2          116.2 MB  ModelKind.whisper
//   whisper-base     sherpa-onnx-whisper-base.tar.bz2          207.6 MB  ModelKind.whisper
//   whisper-small    sherpa-onnx-whisper-small.tar.bz2         639.4 MB  ModelKind.whisper
//   parakeet-tdt-0.6b-v3  sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2  487.2 MB  ModelKind.transducer
//   nemo-fastconformer-ctc-multi-int8  sherpa-onnx-nemo-fast-conformer-ctc-be-de-en-es-fr-hr-it-pl-ru-uk-20k-int8.tar.bz2  102.3 MB  ModelKind.nemoCtc
// ---------------------------------------------------------------------------

/// The candidates of the benchmark page. Only the chosen fast model is left
/// (owner, 2026-10-16); see the results and the removed candidates above.
const List<BenchmarkCandidate> benchmarkCandidates = [
  BenchmarkCandidate(
    id: 'nemo-fastconformer-transducer-multi-int8',
    title: 'NeMo FastConformer transducer multi (pl, int8)',
    kind: ModelKind.transducer,
    archiveName:
        'sherpa-onnx-nemo-fast-conformer-transducer-be-de-en-es-fr-hr-it-pl-ru-uk-20k-int8.tar.bz2',
    archiveSizeMb: 106.5,
  ),
];


/// Whether an archive entry (by its base name) is needed at run time: the int8
/// model files and the tokens file. fp32 variants are skipped to save space.
bool isWantedArchiveEntry(String baseName) {
  return baseName.endsWith('.int8.onnx') || baseName.endsWith('tokens.txt');
}

/// Model file names (base names inside the model folder).
class ModelFiles {
  const ModelFiles({
    required this.encoder,
    required this.decoder,
    required this.tokens,
    this.joiner,
  });

  final String encoder;
  final String decoder;
  final String tokens;

  /// Only for transducer models.
  final String? joiner;
}

/// Picks the model files out of [fileNames]; null when a required one is missing.
ModelFiles? resolveModelFiles(ModelKind kind, Iterable<String> fileNames) {
  final names = fileNames.toList();
  String? find(String suffix) {
    for (final name in names) {
      if (name.endsWith(suffix)) return name;
    }
    return null;
  }

  if (kind == ModelKind.nemoCtc) {
    // NeMo CTC export: `model.int8.onnx` (fall back to any int8 file that is
    // not an encoder/decoder/joiner part). The decoder slot repeats the model
    // file because the CTC model has no decoder; callers ignore it.
    final tokens = find('tokens.txt');
    String? model = find('model.int8.onnx');
    if (model == null) {
      for (final name in names) {
        if (name.endsWith('.int8.onnx') &&
            !name.contains('encoder') &&
            !name.contains('decoder') &&
            !name.contains('joiner')) {
          model = name;
          break;
        }
      }
    }
    if (model == null || tokens == null) return null;
    return ModelFiles(encoder: model, decoder: model, tokens: tokens);
  }

  final encoder = find('encoder.int8.onnx');
  final decoder = find('decoder.int8.onnx');
  final tokens = find('tokens.txt');
  if (encoder == null || decoder == null || tokens == null) return null;

  if (kind == ModelKind.whisper) {
    return ModelFiles(encoder: encoder, decoder: decoder, tokens: tokens);
  }
  final joiner = find('joiner.int8.onnx');
  if (joiner == null) return null;
  return ModelFiles(
    encoder: encoder,
    decoder: decoder,
    tokens: tokens,
    joiner: joiner,
  );
}

/// Real-time factor: decode seconds per second of audio (below 1 is faster
/// than real time). Null when there is no audio.
double? realTimeFactor(double decodeSeconds, double audioSeconds) {
  if (audioSeconds <= 0) return null;
  return decodeSeconds / audioSeconds;
}

/// Reads `VmHWM` (peak resident set, kB) from the text of `/proc/self/status`.
int? parseVmHwmKb(String statusText) {
  for (final line in statusText.split('\n')) {
    if (!line.startsWith('VmHWM:')) continue;
    final digits = RegExp(r'\d+').firstMatch(line);
    if (digits == null) return null;
    return int.tryParse(digits.group(0)!);
  }
  return null;
}

/// Peak memory of the current process in MB, from `/proc/self/status`.
/// Null when the file is not there (not Linux/Android) or has no VmHWM line.
double? readPeakRssMb() {
  try {
    final file = File('/proc/self/status');
    if (!file.existsSync()) return null;
    final kb = parseVmHwmKb(file.readAsStringSync());
    return kb == null ? null : kb / 1024.0;
  } catch (_) {
    return null;
  }
}

/// Resets the peak counter (`VmHWM`) by writing `5` to `/proc/self/clear_refs`
/// (Linux 4.0+). Returns false when the system does not allow it, in which
/// case the peak shown later is the highest since app start.
bool resetPeakRssCounter() {
  try {
    final file = File('/proc/self/clear_refs');
    if (!file.existsSync()) return false;
    file.writeAsStringSync('5');
    return true;
  } catch (_) {
    return false;
  }
}

/// One benchmark run. Errors are kept as text so a failed run is still a row.
class BenchmarkResult {
  const BenchmarkResult({
    required this.modelId,
    required this.audioFile,
    required this.audioSeconds,
    required this.loadSeconds,
    required this.decodeSeconds,
    required this.peakRssMb,
    required this.rssResetOk,
    required this.text,
    this.error,
    this.modelSizeMb,
    this.run = 1,
  });

  final String modelId;

  /// Repetition number of this (model, recording) pair, 1-based.
  final int run;

  /// Download size of the model (MB), for `meets_fast_targets`; null if unknown.
  final double? modelSizeMb;
  final String audioFile;
  final double audioSeconds;
  final double loadSeconds;
  final double decodeSeconds;

  /// Null when the platform does not expose `/proc/self/status`.
  final double? peakRssMb;

  /// Whether the peak counter was reset before the run.
  final bool rssResetOk;
  final String text;
  final String? error;

  bool get ok => error == null;

  /// Word error rate against [referenceText]; null for any other recording
  /// or a failed run. Hesitations count.
  double? get wer {
    final known = knownTextOf(audioFile);
    return ok && known != null ? wordErrorRate(known, text) : null;
  }

  /// Same, with hesitation sounds dropped from both texts (the content only).
  double? get werContent {
    final known = knownTextOf(audioFile);
    return ok && known != null
        ? wordErrorRate(known, text, dropFillers: true)
        : null;
  }

  double? get rtf => realTimeFactor(decodeSeconds, audioSeconds);

  /// RTF <= 0.1, size <= 100 MB, peak RAM <= 300 MB. A failed run never qualifies.
  bool get meetsTargets =>
      ok &&
      meetsFastTargets(rtf: rtf, sizeMb: modelSizeMb, peakRamMb: peakRssMb);

  static const List<String> csvHeader = [
    'timestamp',
    'model',
    'audio_file',
    'run',
    'audio_seconds',
    'load_seconds',
    'decode_seconds',
    'rtf',
    'peak_rss_mb',
    'rss_reset_ok',
    'meets_fast_targets',
    'error',
    'text',
    'wer',
    'wer_content',
  ];

  /// One CSV row (no line break), fields escaped per RFC 4180.
  String toCsvRow(DateTime at) {
    return [
      at.toIso8601String(),
      modelId,
      audioFile,
      '$run',
      audioSeconds.toStringAsFixed(2),
      loadSeconds.toStringAsFixed(2),
      decodeSeconds.toStringAsFixed(2),
      _fixed(rtf, 3),
      _fixed(peakRssMb, 1),
      rssResetOk ? 'yes' : 'no',
      meetsTargets ? 'yes' : 'no',
      error ?? '',
      text,
      _fixed(wer, 3),
      _fixed(werContent, 3),
    ].map(csvField).join(',');
  }
}

/// A row for a failure that has no recording behind it (download, unpack or
/// run of a whole model failed). [audioFile] is empty then.
BenchmarkResult errorResult({
  required String modelId,
  required String error,
  String audioFile = '',
  double? modelSizeMb,
  int run = 1,
}) {
  return BenchmarkResult(
    run: run,
    modelId: modelId,
    audioFile: audioFile,
    audioSeconds: 0,
    loadSeconds: 0,
    decodeSeconds: 0,
    peakRssMb: null,
    rssResetOk: false,
    text: '',
    error: error,
    modelSizeMb: modelSizeMb,
  );
}

/// Candidates with the smallest archive first (unknown sizes last), keeping
/// the given order among equal sizes.
List<BenchmarkCandidate> orderBySize(Iterable<BenchmarkCandidate> candidates) {
  final indexed = candidates.toList().asMap().entries.toList();
  indexed.sort((a, b) {
    final sa = a.value.archiveSizeMb ?? double.infinity;
    final sb = b.value.archiveSizeMb ?? double.infinity;
    final bySize = sa.compareTo(sb);
    return bySize != 0 ? bySize : a.key.compareTo(b.key);
  });
  return [for (final e in indexed) e.value];
}

/// Picks up to [max] recordings spread evenly from the shortest to the
/// longest (file size is the length proxy; WAV size grows with duration).
/// Returns paths ordered from short to long.
List<String> pickSpreadAudio(Map<String, int> sizeByPath, {int max = 10}) {
  final paths = sizeByPath.keys.toList()
    ..sort((a, b) {
      final bySize = sizeByPath[a]!.compareTo(sizeByPath[b]!);
      return bySize != 0 ? bySize : a.compareTo(b);
    });
  if (max <= 0 || paths.isEmpty) return [];
  if (paths.length <= max) return paths;
  if (max == 1) return [paths[paths.length ~/ 2]];
  final picked = {
    for (var i = 0; i < max; i++) paths[(i * (paths.length - 1) / (max - 1)).round()],
  }.toList();
  // The recording of the known text is always tested (it is the only one that
  // gives a quality number); it takes the place of the pick nearest in size.
  for (final name in [referenceAudioFile, normalAudioFile]) {
    final ref = paths.where((p) => p.endsWith(name)).firstOrNull;
    if (ref == null || picked.contains(ref)) continue;
    final size = sizeByPath[ref]!;
    // Replace the pick nearest in size, but never another known recording.
    final others = picked.where((p) => knownTextOf(p.split(RegExp(r'[\\/]')).last) == null).toList();
    if (others.isEmpty) continue;
    others.sort((a, b) =>
        (sizeByPath[a]! - size).abs().compareTo((sizeByPath[b]! - size).abs()));
    picked[picked.indexOf(others.first)] = ref;
  }
  picked.sort((a, b) => sizeByPath[a]!.compareTo(sizeByPath[b]!));
  return picked;
}

/// All runs of one model, condensed for the final table.
class ModelSummary {
  const ModelSummary({
    required this.modelId,
    required this.sizeMb,
    required this.runs,
    required this.okRuns,
    required this.avgRtf,
    required this.worstRtf,
    required this.peakRssMb,
    required this.meetsFast,
    this.error,
    this.meanWer,
    this.meanWerContent,
  });

  final String modelId;

  /// Mean word error rate on the reference recording over the successful
  /// runs (all words / content words only); null without such a run.
  final double? meanWer;
  final double? meanWerContent;
  final double? sizeMb;
  final int runs;
  final int okRuns;

  /// Mean RTF over the successful runs; null when none succeeded.
  final double? avgRtf;

  /// Worst (highest) RTF over the successful runs; null when none succeeded.
  final double? worstRtf;

  /// Highest peak memory over the successful runs.
  final double? peakRssMb;

  /// True when there is at least one run, every run succeeded and the WORST
  /// RTF and the WORST peak RAM (over all repetitions) meet the fast targets.
  final bool meetsFast;

  /// First error text when at least one run failed.
  final String? error;
}

/// One [ModelSummary] per model, in the order the models first appear in
/// [results].
List<ModelSummary> summarizeResults(List<BenchmarkResult> results) {
  final byModel = <String, List<BenchmarkResult>>{};
  for (final r in results) {
    byModel.putIfAbsent(r.modelId, () => []).add(r);
  }
  return [
    for (final entry in byModel.entries) _summarize(entry.key, entry.value),
  ];
}

ModelSummary _summarize(String modelId, List<BenchmarkResult> runs) {
  final ok = runs.where((r) => r.ok).toList();
  final rtfs = [for (final r in ok) if (r.rtf != null) r.rtf!];
  final peaks = [for (final r in ok) if (r.peakRssMb != null) r.peakRssMb!];
  String? error;
  for (final r in runs) {
    if (!r.ok) {
      error = r.error;
      break;
    }
  }
  double? size;
  for (final r in runs) {
    if (r.modelSizeMb != null) {
      size = r.modelSizeMb;
      break;
    }
  }
  final worstRtf = maxOf(rtfs);
  final worstPeak = maxOf(peaks);
  // Every successful run must have both numbers, else the model cannot qualify.
  final complete = ok.every((r) => r.rtf != null && r.peakRssMb != null);
  return ModelSummary(
    modelId: modelId,
    sizeMb: size,
    runs: runs.length,
    okRuns: ok.length,
    avgRtf: meanOf(rtfs),
    meanWer: meanOf([for (final r in ok) ?r.wer]),
    meanWerContent: meanOf([for (final r in ok) ?r.werContent]),
    worstRtf: worstRtf,
    peakRssMb: worstPeak,
    meetsFast: runs.isNotEmpty &&
        ok.length == runs.length &&
        complete &&
        meetsFastTargets(rtf: worstRtf, sizeMb: size, peakRamMb: worstPeak),
    error: error,
  );
}

/// The fastest model that meets the fast targets, judged and ranked on the
/// WORST RTF of its repetitions; null when none qualifies.
ModelSummary? bestFastModel(List<ModelSummary> summaries) {
  ModelSummary? best;
  for (final s in summaries) {
    if (!s.meetsFast || s.worstRtf == null) continue;
    if (best == null || s.worstRtf! < best.worstRtf!) best = s;
  }
  return best;
}

/// The model with the lowest content WER on the reference recording; null
/// when no model has one.
ModelSummary? bestQualityModel(List<ModelSummary> summaries) {
  ModelSummary? best;
  for (final s in summaries) {
    if (s.meanWerContent == null) continue;
    if (best == null || s.meanWerContent! < best.meanWerContent!) best = s;
  }
  return best;
}

/// Mean of [values]; null when empty.
double? meanOf(Iterable<double> values) {
  if (values.isEmpty) return null;
  return values.reduce((a, b) => a + b) / values.length;
}

/// Largest of [values]; null when empty.
double? maxOf(Iterable<double> values) {
  if (values.isEmpty) return null;
  return values.reduce((a, b) => a > b ? a : b);
}

/// "0.21 / 0.19 / 0.20": every value in run order, `-` for a missing one.
String formatValues(Iterable<double?> values, int digits) {
  return values.map((v) => v == null ? '-' : v.toStringAsFixed(digits)).join(' / ');
}

/// Whitespace-insensitive form of a transcript, to compare repetitions.
String _normalizeText(String text) => text.trim().replaceAll(RegExp(r'\s+'), ' ');

/// The repetitions of one (model, recording) pair, in run order.
class RepetitionGroup {
  RepetitionGroup({
    required this.modelId,
    required this.audioFile,
    required List<BenchmarkResult> runs,
  }) : runs = List.unmodifiable(
          [...runs]..sort((a, b) => a.run.compareTo(b.run)),
        );

  final String modelId;
  final String audioFile;

  /// Sorted by run number.
  final List<BenchmarkResult> runs;

  List<BenchmarkResult> get okRuns => [for (final r in runs) if (r.ok) r];

  /// One value per run, null for a failed run.
  List<double?> get rtfs => [for (final r in runs) r.ok ? r.rtf : null];
  List<double?> get loadSeconds =>
      [for (final r in runs) r.ok ? r.loadSeconds : null];
  List<double?> get peakRssMbs =>
      [for (final r in runs) r.ok ? r.peakRssMb : null];

  static List<double> _present(List<double?> v) => [for (final x in v) ?x];

  double? get meanRtf => meanOf(_present(rtfs));
  double? get worstRtf => maxOf(_present(rtfs));
  double? get meanLoad => meanOf(_present(loadSeconds));
  double? get worstLoad => maxOf(_present(loadSeconds));
  double? get meanPeak => meanOf(_present(peakRssMbs));
  double? get worstPeak => maxOf(_present(peakRssMbs));

  double? get modelSizeMb {
    for (final r in runs) {
      if (r.modelSizeMb != null) return r.modelSizeMb;
    }
    return null;
  }

  String? get error {
    for (final r in runs) {
      if (!r.ok) return r.error;
    }
    return null;
  }

  /// Every repetition succeeded and the worst RTF and worst peak RAM meet the
  /// fast targets (with the model size).
  bool get meetsFast {
    if (runs.isEmpty || okRuns.length != runs.length) return false;
    if (rtfs.any((v) => v == null) || peakRssMbs.any((v) => v == null)) {
      return false;
    }
    return meetsFastTargets(
      rtf: worstRtf,
      sizeMb: modelSizeMb,
      peakRamMb: worstPeak,
    );
  }

  /// Transcript of the first successful run (empty when none).
  String get firstText => okRuns.isEmpty ? '' : okRuns.first.text;

  /// True when the successful runs did not all produce the same text
  /// (ignoring surrounding and repeated whitespace).
  bool get transcriptsDiffer {
    final texts = {for (final r in okRuns) _normalizeText(r.text)};
    return texts.length > 1;
  }
}

/// Groups [results] by (model, recording), in the order each pair first
/// appears; the runs inside a group are sorted by run number.
List<RepetitionGroup> groupRepetitions(List<BenchmarkResult> results) {
  final byKey = <String, List<BenchmarkResult>>{};
  for (final r in results) {
    byKey.putIfAbsent('${r.modelId}\u0000${r.audioFile}', () => []).add(r);
  }
  return [
    for (final runs in byKey.values)
      RepetitionGroup(
        modelId: runs.first.modelId,
        audioFile: runs.first.audioFile,
        runs: runs,
      ),
  ];
}

String _fixed(double? value, int digits) {
  return value == null ? '' : value.toStringAsFixed(digits);
}

/// Escapes one CSV field: quoted when it holds a comma, quote or line break.
String csvField(String value) {
  final needsQuotes = value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r');
  if (!needsQuotes) return value;
  return '"${value.replaceAll('"', '""')}"';
}

/// Splits CSV text into rows of fields (RFC 4180: quoted fields may hold
/// commas, doubled quotes and line breaks).
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        field.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(field.toString());
      field.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(field.toString());
      field.clear();
      rows.add(row);
      row = <String>[];
    } else {
      field.write(ch);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}

/// Models with at least one successful row in a results CSV.
Set<String> measuredModelIds(String csvText) {
  final rows = parseCsv(csvText);
  if (rows.isEmpty) return {};
  final header = rows.first;
  final modelCol = header.indexOf('model');
  final errorCol = header.indexOf('error');
  if (modelCol < 0 || errorCol < 0) return {};
  return {
    for (final r in rows.skip(1))
      if (r.length > errorCol && r[errorCol].isEmpty && r[modelCol].isNotEmpty)
        r[modelCol],
  };
}

/// Appends [rows] to [file] (one row per line), writing the header first
/// when the file is new. Creates the file if needed.
void appendCsvRows(File file, List<String> rows) {
  final isNew = !file.existsSync() || file.lengthSync() == 0;
  final buffer = StringBuffer();
  if (isNew) {
    buffer.writeln(BenchmarkResult.csvHeader.map(csvField).join(','));
  }
  for (final row in rows) {
    buffer.writeln(row);
  }
  file.writeAsStringSync(buffer.toString(), mode: FileMode.append, flush: true);
}
