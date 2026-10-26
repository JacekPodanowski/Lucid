import 'package:lucid/features/settings/asr_benchmark_core.dart';

/// The two transcription tiers (owner's decisions, docs/REWORK_PLAN.md).
enum TranscriptionTier { fast, quality }

/// FAST tier model (owner, 2026-10-16): NeMo FastConformer transducer multi,
/// int8 (RTF ~0.08, load ~1.7 s on the Mi Note 10 Lite). `null` switches the
/// fast tier off: recordings then wait for the quality run while charging.
// ignore: unnecessary_nullable_for_final_variable_declarations
const String? kFastModelId = 'nemo-fastconformer-transducer-multi-int8';

/// QUALITY tier model: a kept-but-empty slot (owner, 2026-10-16: the fast
/// model only; no candidate was worth the charging-only run). With `null`
/// there is no quality tier at all: a recording ends as `fast`, nothing is
/// queued, no WorkManager job, no notification, no charging requirement.
/// The owner may find a better model some day: put its id here (any
/// [benchmarkCandidates] id works; the candidate must be re-added there, the
/// removed ones are kept in comments in `asr_benchmark_core.dart`).
// ignore: unnecessary_nullable_for_final_variable_declarations
const String? kQualityModelId = null;

/// Whether the quality tier exists.
bool get hasQualityTier => modelOfTier(TranscriptionTier.quality) != null;

/// Threads for the recognizer. The benchmark measured with 3.
const int kFastNumThreads = 3;
const int kQualityNumThreads = 3;

/// Longest audio segment given to the model at once. Whisper encodes a 30 s
/// window, so segments stay under it; the same limit keeps transducer memory low.
const int kMaxSegmentMs = 28000;

/// A long segment is cut at the quietest 100 ms frame of its last part.
const int kCutSearchMs = 6000;

/// Silence kept before and after speech.
const int kSpeechPadMs = 300;

/// Quality run: pause when the battery is hotter than this (°C).
const double kMaxBatteryTempC = 40;

/// Quality run: one WorkManager job runs at most this long, then queues its
/// own continuation (WorkManager stops a normal job after 10 minutes).
const Duration kQualityJobBudget = Duration(minutes: 8);

/// Quality run: how often the charger is checked while a segment decodes.
const Duration kChargePollInterval = Duration(seconds: 2);

/// Fast tier: the model is unloaded after this long without work.
const Duration kFastIdleUnload = Duration(seconds: 60);

/// The candidate with [id], or null.
BenchmarkCandidate? candidateById(String? id) {
  if (id == null) return null;
  for (final c in benchmarkCandidates) {
    if (c.id == id) return c;
  }
  return null;
}

/// The model of [tier], or null when the tier has no model (fast switched off
/// or an unknown id).
BenchmarkCandidate? modelOfTier(TranscriptionTier tier) => switch (tier) {
      TranscriptionTier.fast => candidateById(kFastModelId),
      TranscriptionTier.quality => candidateById(kQualityModelId),
    };
