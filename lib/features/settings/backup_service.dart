import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/audio_storage.dart';
import '../../data/db/app_database.dart';
import '../../data/v2/legacy_importer.dart';
import '../../core/log.dart';
import 'auto_backup.dart';
import 'backup_core.dart';
import 'ios_backup_folder.dart';
import 'lucid_backup_store.dart';

/// The backup service on the new database (Settings uses it).
final backupServiceV2Provider = Provider<BackupService>((ref) => BackupService(
      core: BackupCore(ref.watch(appDatabaseProvider)),
      folder: Platform.isIOS ? IosBackupFolder() : AndroidBackupFolder(),
      audio: ref.watch(audioStorageProvider),
      legacyZip: ref.watch(legacyImporterProvider).importZip,
    ));

/// SAF side of backups (Kotlin `BackupChannel`, channel `lucid/backup`).
abstract class BackupFolder {
  /// Lets the user choose a folder; returns its tree URI, null when cancelled.
  Future<String?> pickFolder();

  /// Streams a local file into the chosen folder. Returns false on failure.
  Future<bool> copyToFolder(String treeUri, String sourcePath, String displayName,
      {String mimeType = 'application/json'});

  /// Lets the user choose a backup file; returns a local cache copy, null when cancelled.
  Future<File?> pickFile();
}

class AndroidBackupFolder implements BackupFolder {
  AndroidBackupFolder({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('lucid/backup');
  final MethodChannel _ch;

  Future<Map<Object?, Object?>> _call(String m, [Map<String, dynamic>? a]) async {
    try {
      return await _ch.invokeMethod<Map<Object?, Object?>>(m, a) ??
          {'ok': false, 'error': 'no_response'};
    } on PlatformException catch (e) {
      return {'ok': false, 'error': e.message ?? e.code};
    } on MissingPluginException {
      return {'ok': false, 'error': 'not_supported'};
    }
  }

  @override
  Future<String?> pickFolder() async {
    final r = await _call('pickFolder');
    return r['ok'] == true && r['cancelled'] != true ? r['treeUri'] as String? : null;
  }

  @override
  Future<bool> copyToFolder(String treeUri, String sourcePath, String displayName,
      {String mimeType = 'application/json'}) async {
    final r = await _call('copyToFolder', {
      'treeUri': treeUri,
      'sourcePath': sourcePath,
      'displayName': displayName,
      'mimeType': mimeType,
    });
    return r['ok'] == true;
  }

  @override
  Future<File?> pickFile() async {
    final r = await _call('pickFile');
    if (r['ok'] != true || r['cancelled'] == true) return null;
    final path = r['path'] as String?;
    return path == null ? null : File(path);
  }
}

/// A listed backup and how many entries it holds (null = unreadable).
class LucidBackup {
  const LucidBackup(this.info, this.entries);
  final BackupFileInfo info;
  final int? entries;
}

/// What the screens call: export to a user-chosen folder, import from a picked
/// file, and the optional small auto-backup.
class BackupService {
  BackupService({
    required this.core,
    required this.folder,
    required this.audio,
    this.legacyZip,
    LucidBackupStore? lucid,
    Future<Directory> Function()? tempDir,
    Future<Directory> Function()? docsDir,
    AutoBackupScheduler? scheduler,
  })  : lucid = lucid ?? LucidBackupStore(),
        _tempDir = tempDir ?? getTemporaryDirectory,
        _docsDir = docsDir ?? getApplicationDocumentsDirectory,
        _scheduler = scheduler ?? WorkmanagerAutoBackupScheduler();

  final BackupCore core;
  final BackupFolder folder;
  final LucidBackupStore lucid;
  final AudioStorage audio;

  /// Set when T-9's legacy importer exists; lets the picker accept old zips.
  final LegacyZipImporter? legacyZip;
  final Future<Directory> Function() _tempDir;
  final Future<Directory> Function() _docsDir;
  final AutoBackupScheduler _scheduler;

  static const _prefFolder = kPrefBackupFolder;

  /// `lucid-data_2026-10-16_1432.json`
  static String exportName(DateTime t) => timestampedBackupName(t);

  /// Saves a backup straight into Documents/Lucid (no picker). Returns the
  /// number of exported entries, or null when the folder could not be written.
  Future<int?> exportToLucid({DateTime? now}) async {
    final when = now ?? DateTime.now();
    final tmp = File(p.join((await _tempDir()).path, exportName(when)));
    try {
      final n = await core.exportToFile(tmp, now: when);
      final ok = await lucid.save(tmp.path, p.basename(tmp.path));
      return ok ? n : null;
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  /// The backups in the Lucid folder with their entry counts, newest first.
  Future<List<LucidBackup>> listBackups() async {
    final out = <LucidBackup>[];
    for (final info in await lucid.list()) {
      int? count;
      final f = await lucid.fetch(info);
      if (f != null) {
        try {
          final j = jsonDecode(await f.readAsString());
          if (j is Map && j['entries'] is List) count = (j['entries'] as List).length;
        } catch (_) {}
        if (await f.exists()) await f.delete();
      }
      out.add(LucidBackup(info, count));
    }
    return out;
  }

  /// Imports one listed backup. Null when it could not be read.
  Future<ImportReport?> importBackup(BackupFileInfo info) async {
    final f = await lucid.fetch(info);
    if (f == null) return null;
    try {
      return await importFile(f);
    } finally {
      if (await f.exists()) await f.delete();
    }
  }

  /// Asks for a folder (or reuses [useSavedFolder]), writes the JSON there.
  /// Returns the number of exported entries, or null if the user cancelled.
  Future<int?> exportToFolder({bool useSavedFolder = false, DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    var tree = useSavedFolder ? prefs.getString(_prefFolder) : null;
    tree ??= await folder.pickFolder();
    if (tree == null) return null;
    final when = now ?? DateTime.now();
    final tmp = File(p.join((await _tempDir()).path, exportName(when)));
    try {
      final n = await core.exportToFile(tmp, now: when);
      final ok = await folder.copyToFolder(tree, tmp.path, p.basename(tmp.path));
      if (!ok) throw BackupException('copy_to_folder_failed');
      await prefs.setString(_prefFolder, tree);
      return n;
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  /// Asks for a backup file (`lucid-data*.json`, or a legacy zip) and imports it.
  /// Null when cancelled. Audio presence is checked against Music/Lucid.
  Future<ImportReport?> importFromPicked() async {
    final file = await folder.pickFile();
    if (file == null) return null;
    try {
      return await importFile(file);
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  Future<ImportReport> importFile(File file) async {
    Set<String>? names;
    final listed = await audio.list();
    if (listed.isOk) names = {for (final a in listed.value!) a.fileName};
    return core.importFromFile(file, availableAudio: names, legacyZip: legacyZip);
  }

  // ---- optional auto-backup (metadata only, small) ----------------------------

  Future<bool> get autoEnabled async =>
      (await SharedPreferences.getInstance()).getBool(kPrefAutoBackupOn) ?? true; // always on (owner, 2026-10-16); no Settings switch

  Future<void> setAutoEnabled(bool on) async =>
      (await SharedPreferences.getInstance()).setBool(kPrefAutoBackupOn, on);

  /// Call after every change that matters (new entry saved, quality text written,
  /// title/text/category edited). Always on (no Settings switch).
  /// Queues ONE unique WorkManager job that runs 5 minutes after the last call,
  /// even when the app is closed; only when it cannot be queued does it write at
  /// once. Never throws and never blocks the caller for long.
  Future<void> scheduleAutoBackup({DateTime? now}) async {
    try {
      if (!await autoEnabled) return;
      if (await _scheduler.schedule()) return;
      await runAutoBackupNow(now: now);
    } catch (e, s) {
      AppLog.error('AUTOBACKUP', e, s);
    }
  }

  /// Writes one auto-backup right now (the job body does the same in its own
  /// isolate). Returns true when a new file was written.
  Future<bool> runAutoBackupNow({DateTime? now}) async {
    final dir = Directory(p.join((await _docsDir()).path, 'auto_backup'));
    return AutoBackupWriter(
      core: core,
      backupDir: dir,
      copyToFolder: folder.copyToFolder,
      saveToLucid: lucid.save,
    ).run(now: now);
  }

  /// Call right after the owner deletes entries on purpose: the next auto-backup
  /// may then have fewer entries than the previous one.
  Future<void> markDeletionOnPurpose() async =>
      (await SharedPreferences.getInstance()).setBool(kPrefAutoAllowSmaller, true);
}

