import 'package:drift/drift.dart';

import 'package:lucid/data/db/app_database.dart';
import 'package:lucid/features/transcription/text_commands.dart';

/// The transcription queue lives in the database, in `transcriptState`, so it
/// survives restarts:
/// - `queuedQuality` with an empty text: just recorded, waits for the fast
///   tier (hourglass);
/// - `none` with an empty text and an audio file: waits for the fast model to
///   be downloaded (no icon, no text). Without a quality tier a waiting entry
///   is moved here when the fast model is missing, so nothing shows an
///   hourglass forever; it is picked up once the model is downloaded;
/// - `fast`: fast text; with a quality tier (or `queuedQuality` with text) it
///   also waits for the quality tier, without one it is final;
/// - `quality`: done; `failed`: the file is missing or cannot be decoded
///   (retry puts it back to `queuedQuality`); `none` with text: old entries,
///   never touched.
class TranscriptionStore {
  TranscriptionStore(this._db);

  final AppDatabase _db;

  Expression<bool> _hasAudio($EntriesTable e) =>
      e.audioFileName.isNotNull() & e.audioMissing.equals(false);

  Expression<bool> _waitsForFast($EntriesTable e) =>
      (e.transcriptState.equalsValue(TranscriptState.queuedQuality) |
          e.transcriptState.equalsValue(TranscriptState.none)) &
      e.body.trim().equals('') &
      _hasAudio(e);

  /// Entries waiting for the fast tier, newest first.
  Future<List<Entry>> fastQueue() {
    final q = _db.select(_db.entries)
      ..where(_waitsForFast)
      ..orderBy([(e) => OrderingTerm.desc(e.createdAt)]);
    return q.get();
  }

  /// No quality tier and no usable fast model: waiting entries (hourglass)
  /// become `none` (no icon). Returns how many.
  /// With [id] only that entry.
  Future<int> parkWaitingForFast({int? id}) {
    return (_db.update(_db.entries)
          ..where((e) =>
              (id == null ? const Constant(true) : e.id.equals(id)) &
              e.transcriptState.equalsValue(TranscriptState.queuedQuality) &
              e.body.trim().equals('')))
        .write(const EntriesCompanion(transcriptState: Value(TranscriptState.none)));
  }

  /// Entries waiting for the quality tier, newest first.
  Future<List<Entry>> qualityQueue() {
    final q = _db.select(_db.entries)
      ..where((e) =>
          (e.transcriptState.equalsValue(TranscriptState.fast) |
              e.transcriptState.equalsValue(TranscriptState.queuedQuality)) &
          _hasAudio(e))
      ..orderBy([(e) => OrderingTerm.desc(e.createdAt)]);
    return q.get();
  }

  Future<int> qualityQueueLength() async => (await qualityQueue()).length;

  Future<int> failedCount() async {
    final q = _db.selectOnly(_db.entries)
      ..addColumns([_db.entries.id.count()])
      ..where(_db.entries.transcriptState.equalsValue(TranscriptState.failed));
    return (await q.getSingle()).read(_db.entries.id.count()) ?? 0;
  }

  Future<Entry?> entry(int id) =>
      (_db.select(_db.entries)..where((e) => e.id.equals(id))).getSingleOrNull();

  /// Enabled text commands as rules.
  Future<List<TextCommandRule>> textRules() async => rulesFromCommands(
        await (_db.select(_db.commands)..where((c) => c.isEnabled.equals(true))).get(),
      );

  /// Saves the fast text. Only while the entry still waits for it and its text
  /// was not edited meanwhile; returns whether the entry changed.
  Future<bool> saveFast(int id, String text) async {
    final n = await (_db.update(_db.entries)
          ..where((e) =>
              e.id.equals(id) &
              e.isEdited.equals(false) &
              e.body.trim().equals('') &
              (e.transcriptState.equalsValue(TranscriptState.queuedQuality) |
                  e.transcriptState.equalsValue(TranscriptState.none))))
        .write(EntriesCompanion(
      body: Value(text),
      transcriptState: const Value(TranscriptState.fast),
      transcriptError: const Value(null),
    ));
    return n > 0;
  }

  /// Saves the quality text: replaces the text unless the owner edited it, and
  /// marks the entry `quality` either way. Only for entries still queued.
  Future<bool> saveQuality(int id, String text) async {
    return _db.transaction(() async {
      final e = await entry(id);
      if (e == null) return false;
      if (e.transcriptState != TranscriptState.fast &&
          e.transcriptState != TranscriptState.queuedQuality) {
        return false;
      }
      await (_db.update(_db.entries)..where((x) => x.id.equals(id))).write(
        EntriesCompanion(
          body: e.isEdited ? const Value.absent() : Value(text),
          transcriptState: const Value(TranscriptState.quality),
          transcriptError: const Value(null),
        ),
      );
      return true;
    });
  }

  /// Marks an entry that can never be transcribed (missing or broken file).
  /// Its text, if any, is kept.
  Future<void> markFailed(int id, String error) async {
    await (_db.update(_db.entries)..where((e) => e.id.equals(id))).write(
      EntriesCompanion(
        transcriptState: const Value(TranscriptState.failed),
        transcriptError: Value(error),
      ),
    );
  }

  /// Puts every failed entry back into the queue. Returns how many. An entry
  /// without text waits for the fast tier again; one with text waits for the
  /// quality tier when there is one ([hasQuality]), else it simply keeps its
  /// text (`none`, nothing left to do).
  Future<int> retryFailed({required bool hasQuality}) async {
    Expression<bool> failed($EntriesTable e) =>
        e.transcriptState.equalsValue(TranscriptState.failed);
    final empty = await (_db.update(_db.entries)
          ..where((e) => failed(e) & e.body.trim().equals('')))
        .write(const EntriesCompanion(
      transcriptState: Value(TranscriptState.queuedQuality),
      transcriptError: Value(null),
    ));
    final withText = await (_db.update(_db.entries)..where(failed)).write(EntriesCompanion(
      transcriptState:
          Value(hasQuality ? TranscriptState.queuedQuality : TranscriptState.none),
      transcriptError: const Value(null),
    ));
    return empty + withText;
  }

  /// Tells the UI's queries that entries changed in another isolate.
  void notifyEntriesChanged() => _db.markTablesUpdated({_db.entries});
}
