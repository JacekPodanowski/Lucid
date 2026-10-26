import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/db/app_database.dart';
import '../recorder/recorder_service.dart';
import 'peaks.dart';

/// Gives recordings that have no waveform their peaks, one at a time, newest
/// first. Entries only count when they have a playable file; the audio is only
/// read. A file that cannot be decoded is logged and skipped for the rest of
/// this run (it is tried again at the next app start, never in a loop).
class PeaksBackfill {
  PeaksBackfill({
    required AppDatabase db,
    required PeaksExtractor extractor,
    bool Function()? isPaused,
    this.pause = const Duration(milliseconds: 300),
    this.pausedPoll = const Duration(seconds: 2),
  })  : _db = db,
        _extractor = extractor,
        _isPaused = isPaused ?? (() => false);

  final AppDatabase _db;
  final PeaksExtractor _extractor;
  final bool Function() _isPaused;

  /// Rest between two entries so the UI isolate and the disk are never starved.
  final Duration pause;

  /// How often to look again while a recording is running.
  final Duration pausedPoll;

  bool _running = false;
  bool _stop = false;
  final Set<int> _failed = {};

  /// Ids of entries still waiting for peaks, newest first.
  Future<List<int>> pendingIds() async {
    final rows = await (_db.selectOnly(_db.entries)
          ..addColumns([_db.entries.id])
          ..where(_db.entries.peaks.isNull() &
              _db.entries.audioFileName.isNotNull() &
              _db.entries.audioMissing.equals(false))
          ..orderBy([OrderingTerm.desc(_db.entries.createdAt)]))
        .get();
    return [for (final r in rows) r.read(_db.entries.id)!];
  }

  void stop() => _stop = true;

  /// Runs until nothing is left (or [stop]). Returns how many entries got peaks.
  /// A second call while one is running does nothing.
  Future<int> run() async {
    if (_running) return 0;
    _running = true;
    _stop = false;
    var done = 0;
    try {
      for (final id in await pendingIds()) {
        if (_stop) break;
        while (_isPaused() && !_stop) {
          await Future<void>.delayed(pausedPoll);
        }
        if (_stop) break;
        if (_failed.contains(id)) continue;
        try {
          if (await _fill(id)) done++;
        } catch (e, s) {
          _failed.add(id);
          AppLog.error('PEAKS', e, s);
        }
        await Future<void>.delayed(pause);
      }
    } finally {
      _running = false;
    }
    if (done > 0) AppLog.info('PEAKS', 'backfilled $done waveforms');
    return done;
  }

  Future<bool> _fill(int id) async {
    final entry = await (_db.select(_db.entries)..where((e) => e.id.equals(id))).getSingleOrNull();
    final name = entry?.audioFileName;
    if (entry == null || name == null || entry.peaks != null || entry.audioMissing) return false;
    final peaks = await _extractor.extract(name);
    if (peaks == null || peaks.length != kPeakCount) {
      _failed.add(id);
      return false;
    }
    // Only a still-empty row of the same file is written; the audio is untouched.
    final changed = await (_db.update(_db.entries)
          ..where((e) => e.id.equals(id) & e.peaks.isNull() & e.audioFileName.equals(name)))
        .write(EntriesCompanion(peaks: Value(Uint8List.fromList(peaks))));
    return changed > 0;
  }
}

final peaksBackfillProvider = Provider<PeaksBackfill>((ref) {
  final backfill = PeaksBackfill(
    db: ref.watch(appDatabaseProvider),
    extractor: NativePeaksExtractor(),
    isPaused: () => ref.read(recorderServiceProvider).isRecording,
  );
  ref.onDispose(backfill.stop);
  return backfill;
});
