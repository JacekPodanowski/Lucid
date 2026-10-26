import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:lucid/features/transcription/segmenter.dart';
import 'package:lucid/features/transcription/transcription_config.dart';

/// Progress of one entry in one tier: the segment plan and the text of every
/// finished segment. Saved after each segment, so an interrupted run (unplug,
/// app in the background, job time limit) resumes instead of restarting.
class TranscriptionCheckpoint {
  TranscriptionCheckpoint({
    required this.entryId,
    required this.modelId,
    required this.audioFileName,
    required this.totalSamples,
    required this.segments,
    List<String>? texts,
  }) : texts = texts ?? [];

  final int entryId;
  final String modelId;
  final String audioFileName;
  final int totalSamples;
  final List<AudioSegment> segments;

  /// Text of segments `0..texts.length-1` (finished ones, in order).
  final List<String> texts;

  int get done => texts.length;
  int get total => segments.length;
  bool get isComplete => texts.length >= segments.length;

  /// Whether this checkpoint belongs to the same audio and model.
  bool matches({
    required String modelId,
    required String audioFileName,
    required int totalSamples,
  }) =>
      this.modelId == modelId &&
      this.audioFileName == audioFileName &&
      this.totalSamples == totalSamples;

  /// The finished texts joined with spaces (empty segments skipped).
  String joinedText() =>
      texts.map((t) => t.trim()).where((t) => t.isNotEmpty).join(' ');

  Map<String, Object?> toJson() => {
        'v': 1,
        'entryId': entryId,
        'modelId': modelId,
        'audioFileName': audioFileName,
        'totalSamples': totalSamples,
        'segments': [for (final s in segments) s.toJson()],
        'texts': texts,
      };

  static TranscriptionCheckpoint fromJson(Map<String, Object?> json) =>
      TranscriptionCheckpoint(
        entryId: (json['entryId'] as num).toInt(),
        modelId: json['modelId'] as String,
        audioFileName: json['audioFileName'] as String,
        totalSamples: (json['totalSamples'] as num).toInt(),
        segments: [
          for (final s in json['segments'] as List<Object?>) AudioSegment.fromJson(s),
        ],
        texts: [for (final t in json['texts'] as List<Object?>) t as String],
      );
}

/// Checkpoint files, one per entry and tier: `<dir>/<entryId>_<tier>.json`.
/// Writes are atomic (temp file, then rename). A damaged file reads as none.
class CheckpointStore {
  CheckpointStore(this.dir);

  final Directory dir;

  File _file(int entryId, TranscriptionTier tier) =>
      File(p.join(dir.path, '${entryId}_${tier.name}.json'));

  Future<TranscriptionCheckpoint?> load(int entryId, TranscriptionTier tier) async {
    final f = _file(entryId, tier);
    try {
      if (!await f.exists()) return null;
      final json = jsonDecode(await f.readAsString());
      if (json is! Map<String, Object?>) return null;
      final cp = TranscriptionCheckpoint.fromJson(json);
      return cp.entryId == entryId ? cp : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(TranscriptionCheckpoint cp, TranscriptionTier tier) async {
    await dir.create(recursive: true);
    final f = _file(cp.entryId, tier);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(cp.toJson()), flush: true);
    await tmp.rename(f.path);
  }

  Future<void> delete(int entryId, TranscriptionTier tier) async {
    final f = _file(entryId, tier);
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
