// ignore_for_file: avoid_print
/// Verifies the migration of the old Lucid data. Read only: it reads the old
/// zips and the new export and writes one CSV report (never into the zips folder).
///
///   dart run tools/verify_migration.dart ZIPS_DIR LUCID_DATA_JSON [--audio DIR] [--report CSV]
///
/// - `zips dir`: the old lucid*.zip backups, e.g. C:\Users\Jacek\Downloads\LucidBackups
/// - `lucid-data.json`: the new export (Settings > Backup > export) made right after the migration
/// - `--audio dir`: the Music/Lucid folder with the audio files named in the export (copied from
///   the phone); without it the audio is not checked and the verdict is INCOMPLETE
/// - `--report csv`: where migration_report.csv goes; default: the temp folder
///
/// Exit code: 0 = OK, 1 = PROBLEMS or INCOMPLETE, 2 = could not run.
/// The SQLite database is not read here (it needs drift/sqlite3 with Flutter); export the JSON instead.
library;

import 'dart:convert';
import 'dart:io';

import 'verify_migration_core.dart';

const _usage = 'usage: dart run tools/verify_migration.dart <zips dir> <lucid-data.json> '
    '[--audio <dir>] [--report <csv>]';

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  if (opts == null) {
    stderr.writeln(_usage);
    exitCode = 2;
    return;
  }

  final zipsDir = Directory(opts.zips);
  if (!await zipsDir.exists()) {
    stderr.writeln('zips folder not found: ${opts.zips}');
    exitCode = 2;
    return;
  }
  final reportPath = opts.report ??
      '${Directory.systemTemp.path}${Platform.pathSeparator}migration_report.csv';
  final reportAbs = File(reportPath).absolute.path.toLowerCase();
  final zipsAbs = zipsDir.absolute.path.toLowerCase();
  final jsonAbs = File(opts.json).absolute.path.toLowerCase();
  if (reportAbs.startsWith('$zipsAbs${Platform.pathSeparator}') || reportAbs == jsonAbs) {
    stderr.writeln('refusing to write the report over the zips or the export: $reportPath');
    exitCode = 2;
    return;
  }

  final old = await readOldZips(zipsDir);
  if (old.zips.isEmpty && old.zipErrors.isEmpty) {
    stderr.writeln('no lucid*.zip in ${opts.zips}');
    exitCode = 2;
    return;
  }

  final NewBackup neu;
  try {
    neu = parseNewBackup(jsonDecode(await File(opts.json).readAsString()));
  } on FileSystemException catch (e) {
    stderr.writeln('cannot read the export: ${e.message} ${e.path ?? ''}');
    exitCode = 2;
    return;
  } on FormatException catch (e) {
    stderr.writeln('not a lucid-backup export (format 4): ${e.message}');
    exitCode = 2;
    return;
  }

  final audioDir = opts.audio;
  final AudioChecker? checker = audioDir == null
      ? null
      : (name, ms) => inspectAudioFile(File('$audioDir${Platform.pathSeparator}$name'), ms);

  final result = await verifyMigration(old: old, neu: neu, checkAudio: checker);
  for (final err in result.zipErrors) {
    stderr.writeln('zip not read: $err');
  }
  await File(reportPath).parent.create(recursive: true);
  await File(reportPath).writeAsString(migrationCsv(result), encoding: utf8);
  print(summaryLine(result, reportPath: reportPath));
  exitCode = result.verdict == 'OK' ? 0 : 1;
}

class _Opts {
  const _Opts(this.zips, this.json, this.audio, this.report);
  final String zips;
  final String json;
  final String? audio;
  final String? report;
}

_Opts? _parseArgs(List<String> args) {
  final positional = <String>[];
  String? audio;
  String? report;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--audio' && i + 1 < args.length) {
      audio = args[++i];
    } else if (a == '--report' && i + 1 < args.length) {
      report = args[++i];
    } else if (a.startsWith('--')) {
      return null;
    } else {
      positional.add(a);
    }
  }
  if (positional.length != 2) return null;
  return _Opts(positional[0], positional[1], audio, report);
}
