/// Pure Dart (no Flutter imports): the checks behind `tools/verify_migration.dart`.
///
/// Reads the old backup zips (format 1-3, read only, streamed one entry at a
/// time) and a new-format export (`lucid-data.json`, format 4), matches the
/// entries and checks the audio files the new export names. Nothing here
/// writes, moves or deletes anything; the CLI only writes the report CSV.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lucid/data/v2/legacy_format.dart';
import 'package:lucid/data/v2/legacy_zip.dart';

/// Format name and newest version of `lucid-data.json`. Same values as
/// `backupFormatName` / `backupFormatVersion` in lib/features/settings/backup_core.dart,
/// copied here because that file imports drift.
const newFormatName = 'lucid-backup';
const newFormatMaxVersion = 4;

/// Allowed difference between two lengths (stored duration, WAV header, AAC rounding).
const lengthToleranceMs = 1000;

final _zipName = RegExp(r'^lucid.*\.zip$', caseSensitive: false);

/// Audio statuses that count as problems for the migrated entries.
const _audioProblems = {'missing', 'damaged', 'length_off', 'unknown_format'};

// ---- new export (lucid-data.json) ------------------------------------------

/// One entry of the new export, times in UTC.
class NewRecord {
  const NewRecord({
    required this.title,
    required this.text,
    required this.audioFileName,
    required this.createdAt,
    required this.durationMs,
  });

  final String title;
  final String text;

  /// Null when the entry has no audio.
  final String? audioFileName;
  final DateTime createdAt;
  final int durationMs;
}

class NewBackup {
  const NewBackup({required this.version, required this.entries, required this.badEntries});

  final int version;
  final List<NewRecord> entries;

  /// Entries that were not maps or had no usable time.
  final int badEntries;
}

/// Parses decoded `lucid-data.json`. Throws [FormatException] when it is not a
/// new-format backup or it is newer than this tool knows.
NewBackup parseNewBackup(Object? decoded) {
  if (decoded is! Map ||
      decoded['format'] != newFormatName ||
      decoded['entries'] is! List) {
    throw const FormatException('not_a_lucid_backup');
  }
  final version = (decoded['version'] as num?)?.toInt() ?? 0;
  if (version > newFormatMaxVersion) {
    throw FormatException('newer_version_$version');
  }
  final entries = <NewRecord>[];
  var bad = 0;
  for (final raw in decoded['entries'] as List) {
    final record = raw is Map ? _newRecordFrom(raw) : null;
    if (record == null) {
      bad++;
    } else {
      entries.add(record);
    }
  }
  return NewBackup(version: version, entries: entries, badEntries: bad);
}

NewRecord? _newRecordFrom(Map raw) {
  try {
    final ms = raw['createdAt'];
    if (ms is! num) return null;
    final audio = raw['audioFileName'] as String?;
    return NewRecord(
      title: raw['title'] as String? ?? '',
      text: raw['text'] as String? ?? '',
      audioFileName: audio == null || audio.isEmpty ? null : audio,
      createdAt: DateTime.fromMillisecondsSinceEpoch(ms.toInt(), isUtc: true),
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
    );
  } on TypeError {
    return null;
  }
}

// ---- old zips ----------------------------------------------------------------

/// One old entry and the zip it was read from.
class OldRecord {
  const OldRecord({required this.zip, required this.entry, required this.audioInZip});

  final String zip;
  final LegacyEntry entry;

  /// This zip holds the audio file the entry names.
  final bool audioInZip;

  String get key => matchKey(entry.audioName, entry.createdAt, entry.title);
}

class OldSource {
  const OldSource({
    required this.records,
    required this.zips,
    required this.unreadable,
    required this.zipErrors,
  });

  /// Every entry of every readable zip, zips in name order.
  final List<OldRecord> records;

  /// File names of the zips that were read.
  final List<String> zips;

  /// Entries the old backups could not read (the largest count over the zips,
  /// since the same entries usually sit in several of them).
  final int unreadable;

  /// `name: reason` for each zip that could not be read.
  final List<String> zipErrors;
}

/// Reads every `lucid*.zip` in [dir] (read only). A zip that cannot be read is
/// listed in [OldSource.zipErrors]; the others are still read.
Future<OldSource> readOldZips(Directory dir) async {
  final files = <File>[];
  await for (final e in dir.list()) {
    if (e is File && _zipName.hasMatch(baseNameOf(e.path))) files.add(e);
  }
  files.sort((a, b) => baseNameOf(a.path).compareTo(baseNameOf(b.path)));

  final records = <OldRecord>[];
  final zips = <String>[];
  final errors = <String>[];
  var unreadable = 0;
  for (final f in files) {
    final name = baseNameOf(f.path);
    try {
      final reader = await LegacyZipReader.open(f);
      try {
        if (!reader.contains('data.json')) {
          throw const FormatException('no data.json');
        }
        final backup = parseLegacyBackup(jsonDecode(await reader.readText('data.json')));
        final namesInZip = {for (final n in reader.names) baseNameOf(n)};
        unreadable = max(unreadable, backup.badEntries);
        for (final e in backup.entries) {
          final audio = e.audioName;
          records.add(OldRecord(
            zip: name,
            entry: e,
            audioInZip: audio != null && namesInZip.contains(audio),
          ));
        }
        zips.add(name);
      } finally {
        await reader.close();
      }
    } on Object catch (err) {
      errors.add('$name: $err');
    }
  }
  return OldSource(records: records, zips: zips, unreadable: unreadable, zipErrors: errors);
}

// ---- matching ------------------------------------------------------------------

/// File name without its extension (`lucid_1744.wav` -> `lucid_1744`), so a
/// converted `.m4a` still matches the old `.wav` name.
String audioStem(String fileName) {
  // The migration names converted files `lucid_1744.wav.m4a`: strip every audio extension.
  final ext = RegExp(r'\.(wav|m4a|aac|mp3)$', caseSensitive: false);
  var name = fileName;
  while (ext.hasMatch(name)) {
    name = name.replaceFirst(ext, '');
  }
  return name;
}

/// Identity of an entry across the old and new data: the audio stem when it
/// has audio, else the time (whole seconds, the database precision) and title.
String matchKey(String? audioFileName, DateTime createdAt, String title) =>
    audioFileName != null
        ? 'a|${audioStem(audioFileName)}'
        : 't|${_sec(createdAt)}|$title';

int _sec(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

bool _sameContent(LegacyEntry a, LegacyEntry b) =>
    a.title == b.title &&
    a.text == b.text &&
    a.durationMs == b.durationMs &&
    _sec(a.createdAt) == _sec(b.createdAt);

// ---- audio ---------------------------------------------------------------------

/// Result of checking one audio file.
class AudioCheck {
  const AudioCheck(this.status, {this.seconds, this.note = ''});

  /// `ok`, `missing`, `damaged`, `length_off`, `unknown_format`, `no_audio`
  /// (entry without audio) or `not_checked` (no audio folder given).
  final String status;

  /// Length read from the file, when it could be read.
  final double? seconds;
  final String note;
}

/// Checks the audio file [fileName] that the new export names, against the
/// stored duration [expectedMs].
typedef AudioChecker = Future<AudioCheck> Function(String fileName, int expectedMs);

/// Checks one audio file on disk: it exists, has a valid header and body
/// (WAV: RIFF/WAVE, fmt and data chunks, data length within the file; M4A:
/// ftyp, moov with mvhd, mdat, no box past the end) and its length is within
/// [lengthToleranceMs] of [expectedMs]. Only reads the file.
Future<AudioCheck> inspectAudioFile(File file, int expectedMs) async {
  if (!await file.exists()) return const AudioCheck('missing');
  final size = await file.length();
  if (size <= 1024) return const AudioCheck('damaged', note: 'under 1 KB');
  final lower = baseNameOf(file.path).toLowerCase();
  if (!lower.endsWith('.wav') && !lower.endsWith('.m4a')) {
    return const AudioCheck('unknown_format', note: 'not .wav or .m4a');
  }
  final raf = await file.open();
  try {
    final probe = lower.endsWith('.wav')
        ? await _probeWav(raf, size)
        : await _probeM4a(raf, size);
    final secs = probe.seconds;
    if (probe.error != null || secs == null) {
      return AudioCheck('damaged', seconds: secs, note: probe.error ?? 'no duration');
    }
    if (expectedMs <= 0 || (secs * 1000 - expectedMs).abs() > lengthToleranceMs) {
      return AudioCheck(
        'length_off',
        seconds: secs,
        note: 'file ${secs.toStringAsFixed(1)} s, entry ${(expectedMs / 1000).toStringAsFixed(1)} s',
      );
    }
    return AudioCheck('ok', seconds: secs);
  } finally {
    await raf.close();
  }
}

class _Probe {
  const _Probe(this.seconds, [this.error]);
  final double? seconds;
  final String? error;
}

Future<_Probe> _probeWav(RandomAccessFile raf, int size) async {
  final head = await _read(raf, 0, 12);
  if (head.length < 12 || _ascii(head, 0) != 'RIFF' || _ascii(head, 8) != 'WAVE') {
    return const _Probe(null, 'no RIFF/WAVE header');
  }
  int? byteRate;
  int? dataLen;
  var dataStart = 0;
  var pos = 12;
  while (pos + 8 <= size && (byteRate == null || dataLen == null)) {
    final h = await _read(raf, pos, 8);
    if (h.length < 8) break;
    final id = _ascii(h, 0);
    final len = _u32le(h, 4);
    final body = pos + 8;
    if (id == 'fmt ' && len >= 12) {
      final f = await _read(raf, body, 12);
      if (f.length == 12) byteRate = _u32le(f, 8);
    } else if (id == 'data') {
      dataLen = len;
      dataStart = body;
    }
    pos = body + len + (len.isOdd ? 1 : 0);
  }
  if (dataLen == null) return const _Probe(null, 'no data chunk');
  if (byteRate == null || byteRate == 0) return const _Probe(null, 'no usable fmt chunk');
  final available = size - dataStart;
  final availableSecs = available / byteRate;
  if (dataLen == 0) {
    return _Probe(availableSecs, 'data length 0 in header (recording was not finished)');
  }
  if (dataLen > available) {
    return _Probe(availableSecs, 'truncated: header says $dataLen bytes, file has $available');
  }
  return _Probe(dataLen / byteRate);
}

Future<_Probe> _probeM4a(RandomAccessFile raf, int size) async {
  var pos = 0;
  var hasFtyp = false;
  var hasMdat = false;
  _Box? moov;
  while (pos + 8 <= size) {
    final box = await _box(raf, pos, size);
    if (box == null) return const _Probe(null, 'box header cut off');
    if (box.size < box.header || pos + box.size > size) {
      return const _Probe(null, 'truncated: a box runs past the end of the file');
    }
    if (box.type == 'ftyp') hasFtyp = true;
    if (box.type == 'mdat') hasMdat = true;
    if (box.type == 'moov') moov = box;
    pos += box.size;
  }
  if (!hasFtyp) return const _Probe(null, 'not an MP4/M4A file (no ftyp box)');
  if (moov == null) {
    return const _Probe(null, 'no moov box: file was cut off before it was finished');
  }
  if (!hasMdat) return const _Probe(null, 'no mdat box (no audio data)');
  var child = moov.start + moov.header;
  final end = moov.start + moov.size;
  while (child + 8 <= end) {
    final box = await _box(raf, child, end);
    if (box == null || box.size < box.header) break;
    if (box.type == 'mvhd') return _probeMvhd(raf, box);
    child += box.size;
  }
  return const _Probe(null, 'no mvhd box');
}

Future<_Probe> _probeMvhd(RandomAccessFile raf, _Box box) async {
  final body = await _read(raf, box.start + box.header, 32);
  if (body.isEmpty) return const _Probe(null, 'mvhd cut off');
  final int timescale;
  final int duration;
  if (body[0] == 0) {
    if (body.length < 20) return const _Probe(null, 'mvhd cut off');
    timescale = _u32be(body, 12);
    duration = _u32be(body, 16);
  } else {
    if (body.length < 32) return const _Probe(null, 'mvhd cut off');
    timescale = _u32be(body, 20);
    duration = _u64be(body, 24);
  }
  if (timescale == 0) return const _Probe(null, 'mvhd timescale is 0');
  return _Probe(duration / timescale);
}

class _Box {
  const _Box(this.type, this.start, this.size, this.header);
  final String type;
  final int start;
  final int size;
  final int header;
}

/// Box header at [at]; a size of 0 means "to [limit]".
Future<_Box?> _box(RandomAccessFile raf, int at, int limit) async {
  final h = await _read(raf, at, 8);
  if (h.length < 8) return null;
  var size = _u32be(h, 0);
  var header = 8;
  if (size == 1) {
    final big = await _read(raf, at + 8, 8);
    if (big.length < 8) return null;
    size = _u64be(big, 0);
    header = 16;
  } else if (size == 0) {
    size = limit - at;
  }
  return _Box(_ascii(h, 4), at, size, header);
}

Future<List<int>> _read(RandomAccessFile raf, int at, int n) async {
  await raf.setPosition(at);
  return raf.read(n);
}

String _ascii(List<int> b, int at) => String.fromCharCodes(b.sublist(at, at + 4));

int _u32le(List<int> b, int i) =>
    b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);

int _u32be(List<int> b, int i) =>
    (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];

int _u64be(List<int> b, int i) => (_u32be(b, i) << 32) | _u32be(b, i + 4);

Future<AudioCheck> _audioFor(NewRecord n, AudioChecker? check) async {
  final name = n.audioFileName;
  if (name == null) return const AudioCheck('no_audio');
  if (check == null) return const AudioCheck('not_checked');
  return check(name, n.durationMs);
}

// ---- comparison ----------------------------------------------------------------

/// One line of the report: an old entry, a new entry, or both.
class MigrationRow {
  const MigrationRow({
    required this.status,
    this.zip = '',
    this.oldTitle,
    this.newTitle,
    this.oldDate,
    this.newDate,
    this.oldDurationMs,
    this.newDurationMs,
    this.oldTextChars,
    this.newTextChars,
    this.audioFile,
    this.audio,
    this.audioInOldZip,
    this.problems = const [],
  });

  /// `ok`, `mismatch` (title, date, text or duration differ), `missing_in_new`
  /// (old entry not in the export) or `extra_in_new` (new entry not in the old zips).
  final String status;

  /// Zip the old entry was taken from (the first one holding it).
  final String zip;
  final String? oldTitle;
  final String? newTitle;
  final DateTime? oldDate;
  final DateTime? newDate;
  final int? oldDurationMs;
  final int? newDurationMs;
  final int? oldTextChars;
  final int? newTextChars;
  final String? audioFile;
  final AudioCheck? audio;
  final bool? audioInOldZip;
  final List<String> problems;
}

class MigrationResult {
  const MigrationResult({
    required this.rows,
    required this.oldDistinct,
    required this.duplicates,
    required this.unreadable,
    required this.zipCount,
    required this.zipErrors,
    required this.zipConflicts,
    required this.newCount,
    required this.newBad,
    required this.matched,
    required this.mismatched,
    required this.missingInNew,
    required this.extraInNew,
    required this.recoverable,
    required this.audioCounts,
    required this.extraAudioProblems,
    required this.audioChecked,
    required this.newWithAudio,
  });

  final List<MigrationRow> rows;

  /// Distinct old entries (the migration target).
  final int oldDistinct;

  /// Old entries seen again in a later zip (skipped, as the importer does).
  final int duplicates;
  final int unreadable;
  final int zipCount;
  final List<String> zipErrors;

  /// Distinct old entries whose copies in different zips disagree.
  final int zipConflicts;
  final int newCount;
  final int newBad;
  final int matched;

  /// Matched entries whose title, date, text or duration differ.
  final int mismatched;
  final int missingInNew;

  /// New entries with no old counterpart (for example recordings made after the migration).
  final int extraInNew;

  /// Migrated entries whose audio is missing in the folder but present in an old zip.
  final int recoverable;

  /// Audio status counts for the matched entries.
  final Map<String, int> audioCounts;

  /// Audio problems among the extra new entries (reported, not part of the verdict).
  final int extraAudioProblems;
  final bool audioChecked;
  final int newWithAudio;

  /// Audio problems of the migrated entries.
  int get audioProblems =>
      _audioProblems.fold(0, (sum, s) => sum + (audioCounts[s] ?? 0));

  bool get clean =>
      mismatched == 0 &&
      missingInNew == 0 &&
      unreadable == 0 &&
      newBad == 0 &&
      zipErrors.isEmpty &&
      audioProblems == 0;

  /// `OK`, `PROBLEMS`, or `INCOMPLETE` when the audio of the new entries was not checked.
  String get verdict {
    if (!clean) return 'PROBLEMS';
    if (!audioChecked && newWithAudio > 0) return 'INCOMPLETE';
    return 'OK';
  }
}

/// Matches the old entries with the new export and checks their audio.
/// [checkAudio] null means the audio folder was not given (audio not checked).
Future<MigrationResult> verifyMigration({
  required OldSource old,
  required NewBackup neu,
  AudioChecker? checkAudio,
}) async {
  // Old side: the first zip holding a key wins; later copies are duplicates.
  final oldFirst = <String, OldRecord>{};
  final conflicts = <String, List<String>>{};
  final inZipKeys = <String>{};
  var duplicates = 0;
  for (final r in old.records) {
    if (r.audioInZip) inZipKeys.add(r.key);
    final first = oldFirst[r.key];
    if (first == null) {
      oldFirst[r.key] = r;
    } else {
      duplicates++;
      if (!_sameContent(first.entry, r.entry)) {
        conflicts.putIfAbsent(r.key, () => []).add(r.zip);
      }
    }
  }

  // New side: the first entry with a key matches; any other one is extra.
  final newFirst = <String, NewRecord>{};
  final extra = <NewRecord>[];
  for (final n in neu.entries) {
    final key = matchKey(n.audioFileName, n.createdAt, n.title);
    if (newFirst.containsKey(key)) {
      extra.add(n);
    } else {
      newFirst[key] = n;
    }
  }

  final rows = <MigrationRow>[];
  final audioCounts = <String, int>{};
  var matched = 0, mismatched = 0, missing = 0, recoverable = 0;
  for (final o in oldFirst.values) {
    final key = o.key;
    final conflictZips = conflicts[key];
    final conflictNote = conflictZips == null
        ? const <String>[]
        : ['copies differ in ${conflictZips.join(', ')}'];
    final n = newFirst.remove(key);
    final oldAudioInZip = inZipKeys.contains(key);
    if (n == null) {
      missing++;
      rows.add(MigrationRow(
        status: 'missing_in_new',
        zip: o.zip,
        oldTitle: o.entry.title,
        oldDate: o.entry.createdAt,
        oldDurationMs: o.entry.durationMs,
        oldTextChars: o.entry.text.length,
        audioFile: o.entry.audioName,
        audioInOldZip: oldAudioInZip,
        problems: ['not in the new export', ...conflictNote],
      ));
      continue;
    }

    matched++;
    final fields = <String>[];
    if (o.entry.title != n.title) fields.add('title differs');
    if (_sec(o.entry.createdAt) != _sec(n.createdAt)) fields.add('date differs');
    if (o.entry.text != n.text) fields.add('text differs');
    if ((o.entry.durationMs - n.durationMs).abs() > lengthToleranceMs) {
      fields.add('duration differs');
    }
    if (fields.isNotEmpty) mismatched++;

    final audio = await _audioFor(n, checkAudio);
    audioCounts[audio.status] = (audioCounts[audio.status] ?? 0) + 1;
    if (audio.status == 'missing' && oldAudioInZip) recoverable++;
    final audioProblem = _audioProblems.contains(audio.status)
        ? ['audio ${audio.status}']
        : const <String>[];

    rows.add(MigrationRow(
      status: fields.isEmpty ? 'ok' : 'mismatch',
      zip: o.zip,
      oldTitle: o.entry.title,
      newTitle: n.title,
      oldDate: o.entry.createdAt,
      newDate: n.createdAt,
      oldDurationMs: o.entry.durationMs,
      newDurationMs: n.durationMs,
      oldTextChars: o.entry.text.length,
      newTextChars: n.text.length,
      audioFile: n.audioFileName,
      audio: audio,
      audioInOldZip: oldAudioInZip,
      problems: [...fields, ...audioProblem, ...conflictNote],
    ));
  }

  // Whatever is left in the export is not in the old zips.
  var extraAudioProblems = 0;
  for (final n in [...newFirst.values, ...extra]) {
    final audio = await _audioFor(n, checkAudio);
    if (_audioProblems.contains(audio.status)) extraAudioProblems++;
    rows.add(MigrationRow(
      status: 'extra_in_new',
      newTitle: n.title,
      newDate: n.createdAt,
      newDurationMs: n.durationMs,
      newTextChars: n.text.length,
      audioFile: n.audioFileName,
      audio: audio,
      problems: const ['not in the old zips'],
    ));
  }

  return MigrationResult(
    rows: rows,
    oldDistinct: oldFirst.length,
    duplicates: duplicates,
    unreadable: old.unreadable,
    zipCount: old.zips.length,
    zipErrors: old.zipErrors,
    zipConflicts: conflicts.length,
    newCount: neu.entries.length,
    newBad: neu.badEntries,
    matched: matched,
    mismatched: mismatched,
    missingInNew: missing,
    extraInNew: rows.where((r) => r.status == 'extra_in_new').length,
    recoverable: recoverable,
    audioCounts: audioCounts,
    extraAudioProblems: extraAudioProblems,
    audioChecked: checkAudio != null,
    newWithAudio: neu.entries.where((n) => n.audioFileName != null).length,
  );
}

// ---- output --------------------------------------------------------------------

/// The one-line summary printed by the CLI.
String summaryLine(MigrationResult r, {String? reportPath}) {
  final c = r.audioCounts;
  final audio = r.audioChecked
      ? 'audio of migrated entries: ${c['ok'] ?? 0} ok, ${c['missing'] ?? 0} missing '
          '(${r.recoverable} of them in an old zip), ${c['damaged'] ?? 0} damaged, '
          '${c['length_off'] ?? 0} length off, ${c['unknown_format'] ?? 0} unknown format'
      : 'audio not checked (no --audio folder)';
  final zips = r.zipErrors.isEmpty
      ? '${r.zipCount} zips'
      : '${r.zipCount} zips, ${r.zipErrors.length} zip errors';
  final report = reportPath == null ? '' : '; report: $reportPath';
  return '${r.verdict}: old ${r.oldDistinct} entries ($zips, ${r.duplicates} copies skipped, '
      '${r.unreadable} unreadable), new ${r.newCount} (${r.extraInNew} not in the old zips); '
      'matched ${r.matched}, mismatched ${r.mismatched}, missing in new ${r.missingInNew}; '
      '$audio$report';
}

const _csvHeader = [
  'row',
  'status',
  'old_zip',
  'old_title',
  'new_title',
  'old_date_utc',
  'new_date_utc',
  'old_duration_s',
  'new_duration_s',
  'old_text_chars',
  'new_text_chars',
  'audio_file',
  'audio_status',
  'audio_seconds',
  'audio_in_old_zip',
  'problems',
];

/// The report: `;`-separated, UTF-8 with BOM and CRLF, so Polish Excel opens it.
String migrationCsv(MigrationResult r) {
  final b = StringBuffer('﻿')..write(_csvLine(_csvHeader));
  var i = 0;
  for (final row in r.rows) {
    i++;
    b.write(_csvLine([
      i,
      row.status,
      row.zip,
      row.oldTitle,
      row.newTitle,
      row.oldDate?.toIso8601String(),
      row.newDate?.toIso8601String(),
      _secs(row.oldDurationMs),
      _secs(row.newDurationMs),
      row.oldTextChars,
      row.newTextChars,
      row.audioFile,
      row.audio?.status,
      row.audio?.seconds?.toStringAsFixed(2),
      row.audioInOldZip == null ? '' : (row.audioInOldZip! ? 'yes' : 'no'),
      row.problems.join(' | '),
    ]));
  }
  return b.toString();
}

String _secs(int? ms) => ms == null ? '' : (ms / 1000).toStringAsFixed(3);

String _csvLine(List<Object?> cells) => '${cells.map(_cell).join(';')}\r\n';

String _cell(Object? v) {
  final s = v == null ? '' : v.toString();
  if (s.contains(';') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}
