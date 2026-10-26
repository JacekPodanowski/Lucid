import 'dart:io';

import 'package:lucid/core/background_jobs.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/log.dart';
import '../../data/db/app_database.dart';
import 'backup_core.dart';

/// Preference keys shared by the UI isolate and the WorkManager isolate.
const kPrefBackupFolder = 'backup_folder_uri';
const kPrefAutoBackupOn = 'backup_auto_enabled';
const kPrefAutoLastCount = 'backup_auto_last_count';
const kPrefAutoAllowSmaller = 'backup_auto_allow_smaller';

/// `lucid-data_2026-10-16_1432.json`
String timestampedBackupName(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'lucid-data_${t.year}-${two(t.month)}-${two(t.day)}_${two(t.hour)}${two(t.minute)}.json';
}

/// Copies a finished backup file to the folder the owner chose (SAF). Kept as a
/// plain function so the background isolate needs no Riverpod or UI.
typedef FolderCopy = Future<bool> Function(
    String treeUri, String sourcePath, String displayName);

/// Saves a finished backup into the Lucid folder (Documents/Lucid), no picker.
typedef LucidSave = Future<bool> Function(String sourcePath, String displayName);

/// Writes the small metadata backup safely: temp file then rename, newest
/// [keep] files kept, never replaced by a backup with fewer entries.
class AutoBackupWriter {
  AutoBackupWriter({
    required this.core,
    required this.backupDir,
    this.copyToFolder,
    this.saveToLucid,
    this.keep = 10,
  });

  final BackupCore core;
  final Directory backupDir;
  final FolderCopy? copyToFolder;
  final LucidSave? saveToLucid;
  final int keep;

  /// Returns true when a new backup file was written. Never throws.
  Future<bool> run({DateTime? now}) async {
    File? tmp;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload(); // the UI isolate may have changed it
      final when = now ?? DateTime.now();
      await backupDir.create(recursive: true);
      final target = File(p.join(backupDir.path, timestampedBackupName(when)));
      tmp = File('${target.path}.tmp');
      final count = await core.exportToFile(tmp, now: when);

      final last = prefs.getInt(kPrefAutoLastCount);
      final allowSmaller = prefs.getBool(kPrefAutoAllowSmaller) ?? false;
      if (last != null && count < last && !allowSmaller) {
        // Fewer entries than the newest backup: keep the older file.
        await tmp.delete();
        return false;
      }
      await tmp.rename(target.path); // atomic on the same volume
      tmp = null;
      await prefs.setInt(kPrefAutoLastCount, count);
      if (allowSmaller) await prefs.setBool(kPrefAutoAllowSmaller, false);

      // The Lucid folder first: every auto-backup lands there, no picker.
      if (saveToLucid != null) {
        try {
          await saveToLucid!(target.path, p.basename(target.path));
        } catch (e, s) {
          AppLog.error('AUTOBACKUP', e, s);
        }
      }
      final tree = prefs.getString(kPrefBackupFolder);
      if (tree != null && copyToFolder != null) {
        await copyToFolder!(tree, target.path, p.basename(target.path));
      }
      await _rotate();
      return true;
    } catch (e, s) {
      AppLog.error('AUTOBACKUP', e, s);
      return false; // the old files stay; WorkManager retries or the next change does
    } finally {
      try {
        if (tmp != null && await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  Future<void> _rotate() async {
    final files = (await backupDir.list().toList())
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('lucid-data_') && f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (var i = 0; i < files.length - keep; i++) {
      await files[i].delete();
    }
  }
}

/// Queues the one pending auto-backup job. Replaceable in tests.
abstract class AutoBackupScheduler {
  /// Returns false when the job could not be queued.
  Future<bool> schedule();
}

const kAutoBackupUniqueName = 'lucid_auto_backup';
const kAutoBackupTask = 'lucid_auto_backup_task';
const kAutoBackupDelay = Duration(minutes: 5);

class WorkmanagerAutoBackupScheduler implements AutoBackupScheduler {
  @override
  Future<bool> schedule() async {
    try {
      if (!kBackgroundJobsSupported) return false;
      final wm = Workmanager();
      // NOTE Opus 1: changed for T-11: one shared dispatcher for every job
      // (WorkManager keeps only the last one initialized).
      await ensureBackgroundJobsInitialized();
      // One unique job; REPLACE restarts the 5 minutes on every new change.
      await wm.registerOneOffTask(
        kAutoBackupUniqueName,
        kAutoBackupTask,
        initialDelay: kAutoBackupDelay,
        constraints: Constraints(
          networkType: NetworkType.notRequired,
          requiresBatteryNotLow: true,
        ),
        existingWorkPolicy: ExistingWorkPolicy.replace,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
      );
      return true;
    } catch (e, s) {
      AppLog.error('AUTOBACKUP', e, s);
      return false;
    }
  }
}

/// Body of the job, separate from the plugin so it can be tested: opens the
/// database itself, writes one backup, closes it. Returns false to be retried.
Future<bool> runAutoBackupJob({
  AppDatabase? db,
  Directory? backupDir,
  FolderCopy? copyToFolder,
  LucidSave? saveToLucid,
}) async {
  final database = db ?? AppDatabase.open();
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(kPrefAutoBackupOn) == false) return true; // only off when set explicitly
    final dir = backupDir ??
        Directory(p.join((await getApplicationDocumentsDirectory()).path, 'auto_backup'));
    final writer = AutoBackupWriter(
      core: BackupCore(database),
      backupDir: dir,
      copyToFolder: copyToFolder,
      saveToLucid: saveToLucid,
    );
    await writer.run();
    return true; // the writer logs its own failures; a skipped run is not an error
  } catch (e, s) {
    AppLog.error('AUTOBACKUP', e, s);
    return false;
  } finally {
    await database.close();
  }
}

/// Old WorkManager entry point, kept for jobs queued before T-11: it now hands
/// over to the shared dispatcher in `lib/core/background_jobs.dart`.
@pragma('vm:entry-point')
void autoBackupCallbackDispatcher() => lucidBackgroundDispatcher();
