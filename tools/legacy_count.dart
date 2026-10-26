// ignore_for_file: avoid_print
// Dev script, read only: counts what the legacy importer would take from the
// rescued zips. It writes nothing and touches no phone.
//
//   dart run tools/legacy_count.dart [C:\Users\Jacek\LucidRescue]
//
// Zips are visited newest first; an entry is "new" when its key (audio file
// name, else time + title) was not seen in an earlier zip.
import 'dart:convert';
import 'dart:io';

import 'package:lucid/data/v2/legacy_format.dart';

const _order = [
  'lucid_backup_2026_10_16_137', // newest, primary source
  'lucid_autobackup', // same data.json as the newest
  'lucid_backup_2026_4_9_847',
  'lucid_backup_2026_3_13_1451',
];

Future<void> main(List<String> args) async {
  final root = Directory(args.isEmpty ? r'C:\Users\Jacek\LucidRescue' : args.first);

  // report.csv: "Zip";"File";"Size";"Format";"Valid";"Reason" (BOM on the first line).
  final invalid = <String>{};
  final report = File('${root.path}${Platform.pathSeparator}report.csv');
  if (report.existsSync()) {
    var yes = 0, no = 0;
    for (final line in report.readAsLinesSync().skip(1)) {
      final cols = line.split(';').map((c) => c.replaceAll('"', '').trim()).toList();
      if (cols.length < 5) continue;
      if (cols[4] == 'yes') yes++;
      if (cols[4] == 'no') {
        no++;
        invalid.add('${cols[0]}/${cols[1]}');
      }
    }
    print('report.csv: valid $yes, invalid $no');
  }

  final seen = <String>{};
  var totalNew = 0;
  for (final zip in _order) {
    final dir = Directory('${root.path}${Platform.pathSeparator}$zip');
    final jsonFile = File('${dir.path}${Platform.pathSeparator}data.json');
    if (!jsonFile.existsSync()) {
      print('$zip: no data.json');
      continue;
    }
    final decoded = jsonDecode(await jsonFile.readAsString());
    final backup = parseLegacyBackup(decoded);

    // Raw JSON times next to the epoch times, to see the 5-6 h offset.
    var offsetOver1h = 0;
    var maxOffsetH = 0.0;
    for (final raw in (decoded as Map)['entries'] as List) {
      final m = raw as Map;
      final parsed = DateTime.tryParse(m['timestamp'] as String? ?? '');
      final name = m['audioPath'] == null ? null : baseNameOf(m['audioPath'] as String);
      final epoch = name == null ? null : epochFromAudioName(name);
      if (parsed == null || epoch == null) continue;
      final diffH = parsed.toUtc().difference(epoch).inMinutes / 60.0;
      if (diffH.abs() > 1) offsetOver1h++;
      if (diffH.abs() > maxOffsetH.abs()) maxOffsetH = diffH;
    }

    var noAudio = 0, transcribed = 0, fromEpoch = 0, newHere = 0, audioMissingFile = 0;
    var invalidHere = 0;
    for (final e in backup.entries) {
      if (e.audioName == null) noAudio++;
      if (e.isTranscribed) transcribed++;
      if (e.timeFromAudioName) fromEpoch++;
      if (e.audioName != null && !File('${dir.path}${Platform.pathSeparator}${e.audioName}').existsSync()) {
        audioMissingFile++;
      }
      if (e.audioName != null && invalid.contains('$zip/${e.audioName}')) invalidHere++;
      if (seen.add(e.dedupeKey)) newHere++;
    }
    totalNew += newHere;

    print(zip);
    print('  entries ${backup.entries.length}, bad ${backup.badEntries}, '
        'version ${backup.version}, categories ${backup.categories.length}, '
        'commands ${backup.commands.length}');
    print('  no audio $noAudio, audio file not in folder $audioMissingFile, '
        'invalid per report.csv $invalidHere');
    print('  time from file name $fromEpoch, JSON time off by >1 h in $offsetOver1h '
        '(largest ${maxOffsetH.toStringAsFixed(1)} h), isTranscribed $transcribed');
    print('  new distinct entries (not in an earlier zip): $newHere');
  }
  print('TOTAL distinct entries: ${seen.length} (new in the visited zips: $totalNew)');
}
