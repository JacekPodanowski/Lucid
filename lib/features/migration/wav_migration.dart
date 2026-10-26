import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/audio_storage.dart';
import '../../core/log.dart';
import '../../data/db/app_database.dart';
import 'wav_scan.dart';

/// The encoded file must be larger than this, in bytes.
const int kMinConvertedBytes = 2048;

/// The encoded file may differ from the WAV by this much, in milliseconds.
const int kMaxDurationDriftMs = 1000;

/// Platform part of the conversion (Android `MediaCodec`). Never throws.
abstract class WavConverter {
  /// Copies the stored WAV [fileName] (Music/Lucid) to [dstPath]. Error `file_missing`
  /// when the file is not there.
  Future<StorageResult<void>> stage(String fileName, String dstPath);

  /// Encodes the 16-bit PCM WAV at [wavPath] to AAC-LC m4a at [m4aPath]; the value is
  /// the duration of the written file in milliseconds. Errors starting with `wav_` or
  /// `rate_` mean this file can never be converted; any other error is retried next run.
  Future<StorageResult<int>> encode(String wavPath, String m4aPath);

  /// Moves the stored original to Music/Lucid/_originals. Never deletes it.
  Future<StorageResult<void>> archiveOriginal(String fileName);
}

/// Android implementation over the `lucid/convert` channel (`ConvertChannel.kt`).
class AndroidWavConverter implements WavConverter {
  AndroidWavConverter({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('lucid/convert');

  final MethodChannel _ch;

  Future<Map<String, dynamic>> _call(String method, Map<String, dynamic> args) async {
    try {
      final r = await _ch.invokeMethod<Map<Object?, Object?>>(method, args);
      if (r == null) return {'ok': false, 'error': 'no_response'};
      return r.map((k, v) => MapEntry(k.toString(), v));
    } on PlatformException catch (e) {
      return {'ok': false, 'error': e.message ?? e.code};
    } on MissingPluginException {
      return {'ok': false, 'error': 'not_supported'};
    } catch (e) {
      return {'ok': false, 'error': e.toString()};
    }
  }

  @override
  Future<StorageResult<void>> stage(String fileName, String dstPath) async {
    final r = await _call('stage', {'fileName': fileName, 'dstPath': dstPath});
    return r['ok'] == true ? const StorageResult.ok(null) : StorageResult.fail(r['error'] as String?);
  }

  @override
  Future<StorageResult<int>> encode(String wavPath, String m4aPath) async {
    final r = await _call('encode', {'wavPath': wavPath, 'm4aPath': m4aPath});
    if (r['ok'] != true) return StorageResult.fail(r['error'] as String?);
    return StorageResult.ok((r['durationMs'] as num?)?.toInt() ?? 0);
  }

  @override
  Future<StorageResult<void>> archiveOriginal(String fileName) async {
    final r = await _call('archiveOriginal', {'fileName': fileName});
    return r['ok'] == true ? const StorageResult.ok(null) : StorageResult.fail(r['error'] as String?);
  }
}

/// What happened to one WAV entry.
enum ConvertOutcome {
  /// m4a verified and linked, original archived (or left, see [MigrationSummary.originalsKept]).
  converted,

  /// The WAV cannot be decoded or is gone: left as it is, entry flagged `audioMissing`.
  unplayable,

  /// Something temporary or a failed check: left untouched, tried again next run.
  skipped,
}

/// Live state of a run, shown in Settings.
class MigrationProgress {
  const MigrationProgress({
    this.running = false,
    this.total = 0,
    this.done = 0,
    this.converted = 0,
    this.unplayable = 0,
    this.skipped = 0,
    this.originalsKept = 0,
    this.pending,
  });

  final bool running;

  /// Entries this run works on, and how many are finished.
  final int total;
  final int done;
  final int converted;
  final int unplayable;
  final int skipped;

  /// Converted entries whose WAV could not be moved to `_originals` (it stays where it is).
  final int originalsKept;

  /// WAV entries left to convert, null until counted.
  final int? pending;

  MigrationProgress copyWith({
    bool? running,
    int? total,
    int? done,
    int? converted,
    int? unplayable,
    int? skipped,
    int? originalsKept,
    int? pending,
  }) =>
      MigrationProgress(
        running: running ?? this.running,
        total: total ?? this.total,
        done: done ?? this.done,
        converted: converted ?? this.converted,
        unplayable: unplayable ?? this.unplayable,
        skipped: skipped ?? this.skipped,
        originalsKept: originalsKept ?? this.originalsKept,
        pending: pending ?? this.pending,
      );
}

/// Converts the WAV recordings of imported entries to AAC m4a, one at a time.
///
/// The state lives in the database, so a crash needs no extra bookkeeping: an entry is
/// pending while its `audioFileName` ends in `.wav` and `audioMissing` is false. The
/// original WAV is moved (never deleted) only after the m4a is published, verified and
/// linked to the entry.
class WavMigration {
  WavMigration({
    required AppDatabase db,
    required AudioStorage audio,
    required WavConverter converter,
    Future<Directory> Function()? tempDir,
  })  : _db = db,
        _audio = audio,
        _converter = converter,
        _tempDir = tempDir ?? getTemporaryDirectory;

  final AppDatabase _db;
  final AudioStorage _audio;
  final WavConverter _converter;
  final Future<Directory> Function() _tempDir;

  bool _cancelled = false;

  /// Stops after the entry being converted now.
  void cancel() => _cancelled = true;

  Expression<bool> _isPending($EntriesTable e) =>
      e.audioFileName.like('%.wav') & e.audioMissing.equals(false);

  Future<int> pendingCount() async {
    final c = countAll();
    final row = await (_db.selectOnly(_db.entries)
          ..addColumns([c])
          ..where(_isPending(_db.entries)))
        .getSingle();
    return row.read(c) ?? 0;
  }

  /// Converts every pending entry. Never throws; a failing entry is counted and skipped.
  Future<MigrationProgress> run({void Function(MigrationProgress)? onProgress}) async {
    _cancelled = false;
    var progress = const MigrationProgress(running: true);
    void emit(MigrationProgress next) {
      progress = next;
      onProgress?.call(next);
    }

    try {
      final entries = await (_db.select(_db.entries)
            ..where(_isPending)
            ..orderBy([(e) => OrderingTerm.asc(e.id)]))
          .get();
      emit(progress.copyWith(total: entries.length, pending: entries.length));

      final tmp = await _tempDir();
      await tmp.create(recursive: true);

      for (final entry in entries) {
        if (_cancelled) break;
        ConvertOutcome outcome;
        var originalKept = false;
        try {
          final r = await _convertOne(entry, tmp);
          outcome = r.$1;
          originalKept = r.$2;
        } catch (e, s) {
          AppLog.error('WAVMIG', e, s);
          outcome = ConvertOutcome.skipped;
        }
        emit(progress.copyWith(
          done: progress.done + 1,
          converted: progress.converted + (outcome == ConvertOutcome.converted ? 1 : 0),
          unplayable: progress.unplayable + (outcome == ConvertOutcome.unplayable ? 1 : 0),
          skipped: progress.skipped + (outcome == ConvertOutcome.skipped ? 1 : 0),
          originalsKept: progress.originalsKept + (originalKept ? 1 : 0),
          pending: progress.pending! - (outcome == ConvertOutcome.skipped ? 0 : 1),
        ));
      }
    } catch (e, s) {
      AppLog.error('WAVMIG', e, s);
    }
    emit(progress.copyWith(running: false));
    return progress;
  }

  static bool _isPermanent(String? error) =>
      error != null && (error.startsWith('wav_') || error.startsWith('rate_'));

  Future<(ConvertOutcome, bool)> _convertOne(Entry entry, Directory tmp) async {
    final oldName = entry.audioFileName!;
    final stem = 'mig_${entry.id}_${DateTime.now().microsecondsSinceEpoch}';
    final wav = File(p.join(tmp.path, '$stem.wav'));
    final m4a = File(p.join(tmp.path, '$stem.m4a'));
    try {
      final staged = await _converter.stage(oldName, wav.path);
      if (!staged.isOk) {
        if (staged.error == 'file_missing') return (await _markUnplayable(entry), false);
        AppLog.info('WAVMIG', 'stage failed for $oldName: ${staged.error}');
        return (ConvertOutcome.skipped, false);
      }

      final WavScan scan;
      try {
        scan = await scanWav(wav);
      } on WavFormatException catch (e) {
        AppLog.info('WAVMIG', 'cannot read $oldName: ${e.message}');
        return (await _markUnplayable(entry), false);
      }

      final encoded = await _converter.encode(wav.path, m4a.path);
      if (!encoded.isOk) {
        AppLog.info('WAVMIG', 'encode failed for $oldName: ${encoded.error}');
        return (_isPermanent(encoded.error) ? await _markUnplayable(entry) : ConvertOutcome.skipped, false);
      }

      // Verify before touching anything: size and duration of the new file.
      final size = await m4a.exists() ? await m4a.length() : 0;
      if (size <= kMinConvertedBytes ||
          (encoded.value! - scan.durationMs).abs() > kMaxDurationDriftMs) {
        AppLog.info('WAVMIG',
            'verify failed for $oldName: size $size, ${encoded.value} ms vs ${scan.durationMs} ms');
        return (ConvertOutcome.skipped, false);
      }

      final newName = await _freeName(oldName);
      final published = await _audio.publish(m4a.path, newName);
      if (!published.isOk) {
        AppLog.info('WAVMIG', 'publish failed for $oldName: ${published.error}');
        return (ConvertOutcome.skipped, false);
      }

      // Link only if the entry still points at the WAV (it may have changed meanwhile).
      final changed = await (_db.update(_db.entries)
            ..where((e) => e.id.equals(entry.id) & e.audioFileName.equals(oldName)))
          .write(EntriesCompanion(
        audioFileName: Value(published.value!.fileName),
        peaks: Value(Uint8List.fromList(scan.peaks)),
        audioMissing: const Value(false),
        durationMs: entry.durationMs > 0 ? const Value.absent() : Value(scan.durationMs),
      ));
      if (changed == 0) return (ConvertOutcome.skipped, false);

      final moved = await _converter.archiveOriginal(oldName);
      if (!moved.isOk) AppLog.info('WAVMIG', 'original $oldName stays: ${moved.error}');
      return (ConvertOutcome.converted, !moved.isOk);
    } finally {
      for (final f in [wav, m4a]) {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  /// Keeps the WAV file and flags the entry so the card offers "Otwórz plik".
  Future<ConvertOutcome> _markUnplayable(Entry entry) async {
    await (_db.update(_db.entries)..where((e) => e.id.equals(entry.id)))
        .write(const EntriesCompanion(audioMissing: Value(true)));
    return ConvertOutcome.unplayable;
  }

  /// `<stem>.m4a`, or `<stem>_2.m4a`... when that name is already taken (never overwritten).
  Future<String> _freeName(String wavName) async {
    final dot = wavName.lastIndexOf('.');
    final stem = dot > 0 ? wavName.substring(0, dot) : wavName;
    var name = '$stem.m4a';
    var i = 2;
    while (await _audio.resolve(name) != null) {
      name = '${stem}_$i.m4a';
      i++;
    }
    return name;
  }
}

final wavMigrationProvider = Provider<WavMigration>((ref) => WavMigration(
      db: ref.watch(appDatabaseProvider),
      audio: ref.watch(audioStorageProvider),
      converter: AndroidWavConverter(),
    ));

/// Progress of the migration for the Settings tile; `run()` starts it.
class WavMigrationController extends Notifier<MigrationProgress> {
  @override
  MigrationProgress build() => const MigrationProgress();

  Future<void> refreshPending() async {
    if (state.running) return;
    try {
      final n = await ref.read(wavMigrationProvider).pendingCount();
      state = state.copyWith(pending: n);
    } catch (e, s) {
      AppLog.error('WAVMIG', e, s);
    }
  }

  Future<void> run() async {
    if (state.running) return;
    state = const MigrationProgress(running: true);
    await ref.read(wavMigrationProvider).run(onProgress: (p) => state = p);
  }

  void cancel() => ref.read(wavMigrationProvider).cancel();
}

final wavMigrationControllerProvider =
    NotifierProvider<WavMigrationController, MigrationProgress>(WavMigrationController.new);
