import 'dart:math' as math;
import 'dart:typed_data';

/// One piece of audio given to the model, in samples: `[start, end)`.
class AudioSegment {
  const AudioSegment(this.start, this.end);
  final int start;
  final int end;

  int get length => end - start;

  List<int> toJson() => [start, end];

  static AudioSegment fromJson(Object? json) {
    final l = json as List<Object?>;
    return AudioSegment((l[0] as num).toInt(), (l[1] as num).toInt());
  }

  @override
  bool operator ==(Object other) =>
      other is AudioSegment && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'AudioSegment($start, $end)';
}

/// Lowest level that can count as speech (RMS of samples in -1..1, about
/// -56 dBFS). Keeps quiet whispers while dropping digital silence.
const double kMinSpeechRms = 0.0015;

/// Speech must be this many times louder than the noise floor.
const double kSpeechOverFloor = 3.0;

/// The level above which a frame counts as speech: [kSpeechOverFloor] times
/// the noise floor (20th percentile of the frame levels), at least
/// [kMinSpeechRms]. When nearly the whole recording is speech the "floor" is
/// speech too, so the threshold never exceeds a quarter of the loud level
/// (95th percentile): continuous speech or steady noise is kept, not dropped.
double speechThreshold(List<double> frameRms) {
  if (frameRms.isEmpty) return kMinSpeechRms;
  final sorted = List<double>.of(frameRms)..sort();
  double pct(double q) => sorted[(sorted.length * q).floor().clamp(0, sorted.length - 1)];
  final byFloor = math.max(pct(0.2) * kSpeechOverFloor, kMinSpeechRms);
  final cap = math.max(pct(0.95) * 0.25, kMinSpeechRms);
  return math.min(byFloor, cap);
}

/// Cuts a recording into segments the model can take (a light voice activity
/// detector, pure Dart):
/// - leading and trailing silence is dropped (with [padMs] kept around speech),
///   and so is every silence longer than [longSilenceMs] that does not fit
///   into a neighbouring segment;
/// - a stretch longer than [maxSegmentMs] is cut at the quietest frame in its
///   last [cutSearchMs], so words are rarely split;
/// - segments without any speech frame are dropped (no model time on silence,
///   and Whisper does not invent text for it).
///
/// [frameRms] has one RMS level per frame of [frameMs]; [totalSamples] and
/// [sampleRate] map frames back to samples. Returns an empty list when the
/// recording has no speech at all.
List<AudioSegment> planSegments({
  required List<double> frameRms,
  required int totalSamples,
  int sampleRate = 16000,
  int frameMs = 100,
  int maxSegmentMs = 28000,
  int cutSearchMs = 6000,
  int padMs = 300,
  int longSilenceMs = 1000,
}) {
  if (frameRms.isEmpty || totalSamples <= 0) return const [];
  final threshold = speechThreshold(frameRms);
  final voiced = [for (final e in frameRms) e >= threshold];

  if (!voiced.contains(true)) return const [];

  final pad = (padMs / frameMs).ceil();
  final maxFrames = math.max(1, maxSegmentMs ~/ frameMs);
  final searchFrames = math.min(maxFrames, math.max(1, cutSearchMs ~/ frameMs));
  final longGap = math.max(1, longSilenceMs ~/ frameMs);
  final n = frameRms.length;

  // 1. Speech regions (padded); pauses shorter than [longSilenceMs] stay inside.
  final regions = <(int, int)>[];
  int? regionStart;
  var lastVoiced = -1;
  for (var i = 0; i < n; i++) {
    if (!voiced[i]) continue;
    if (regionStart != null && i - lastVoiced > longGap) {
      regions.add((regionStart, lastVoiced + 1));
      regionStart = null;
    }
    regionStart ??= i;
    lastVoiced = i;
  }
  regions.add((regionStart!, lastVoiced + 1));

  // 2. Pack neighbouring regions into one segment while it stays under the
  //    limit (Whisper costs a whole window per segment, so fewer is cheaper);
  //    a silence longer than [longSilenceMs] * 5 is never packed.
  final packed = <(int, int)>[];
  for (final (a0, b0) in regions) {
    final a = math.max(0, a0 - pad);
    final b = math.min(n, b0 + pad);
    if (packed.isNotEmpty) {
      final (pa, pb) = packed.last;
      final fits = b - pa <= maxFrames && a - pb <= longGap * 5;
      if (fits || a <= pb) {
        packed[packed.length - 1] = (pa, math.max(pb, b));
        continue;
      }
    }
    packed.add((a, b));
  }

  // 3. Anything still too long is cut at the quietest frame near the limit.
  final frameRanges = <(int, int)>[];
  for (final (first, endFrame) in packed) {
    var start = first;
    while (start < endFrame) {
      if (endFrame - start <= maxFrames) {
        frameRanges.add((start, endFrame));
        break;
      }
      final from = start + maxFrames - searchFrames;
      final to = start + maxFrames; // exclusive
      var cut = to - 1;
      for (var i = to - 1; i >= from; i--) {
        if (frameRms[i] < frameRms[cut]) cut = i;
      }
      if (cut <= start) cut = start + maxFrames;
      frameRanges.add((start, cut));
      start = cut;
    }
  }
  final endFrame = frameRanges.last.$2;

  final samplesPerFrame = sampleRate * frameMs ~/ 1000;
  final out = <AudioSegment>[];
  for (final (a, b) in frameRanges) {
    var hasSpeech = false;
    for (var i = a; i < b; i++) {
      if (voiced[i]) {
        hasSpeech = true;
        break;
      }
    }
    if (!hasSpeech) continue;
    final s = math.min(a * samplesPerFrame, totalSamples);
    final e = math.min(b * samplesPerFrame, totalSamples);
    if (e > s) out.add(AudioSegment(s, e));
  }
  // The last frame may be partial: the final segment reaches the real end.
  if (out.isNotEmpty && endFrame == frameRms.length) {
    final last = out.removeLast();
    out.add(AudioSegment(last.start, totalSamples));
  }
  return out;
}

/// RMS level of 16-bit PCM samples (little endian) in [bytes], scaled to 0..1.
double rmsOfPcm16(Uint8List bytes, [int offset = 0, int? length]) {
  final n = (length ?? bytes.length - offset) ~/ 2;
  if (n <= 0) return 0;
  final data = ByteData.sublistView(bytes, offset, offset + n * 2);
  var sum = 0.0;
  for (var i = 0; i < n; i++) {
    final v = data.getInt16(i * 2, Endian.little) / 32768.0;
    sum += v * v;
  }
  return math.sqrt(sum / n);
}
