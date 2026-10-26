import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import 'package:lucid/core/log.dart';
import 'package:lucid/features/settings/auto_backup.dart';
import 'package:lucid/features/settings/backup_service.dart' show AndroidBackupFolder;
import 'package:lucid/features/settings/lucid_backup_store.dart';
import 'package:lucid/features/transcription/fast_job.dart';
import 'package:lucid/features/transcription/quality_job.dart';

/// WorkManager keeps ONE callback dispatcher per app (the last `initialize`
/// wins), so every background job goes through this one and is routed by its
/// task name: the metadata auto-backup (T-25) and the quality transcription
/// (T-11, only while charging).
@pragma('vm:entry-point')
void lucidBackgroundDispatcher() {
  Workmanager().executeTask(
    (task, input) async {
      WidgetsFlutterBinding.ensureInitialized();
      switch (task) {
        case kAutoBackupTask:
          // The folder copy needs the app's Kotlin channel; on a background
          // engine without it the call fails quietly and only the local file
          // is written.
          return runAutoBackupJob(
            copyToFolder: AndroidBackupFolder().copyToFolder,
            saveToLucid: LucidBackupStore().save,
          );
        case kQualityTask:
          try {
            await AppLog.init();
          } catch (_) {}
          return runQualityJobInBackground();
        case kFastTask:
          try {
            await AppLog.init();
          } catch (_) {}
          return runFastJobInBackground();
        default:
          return true;
      }
    },
    onTaskStopped: (task, reason) async {
      if (task == kQualityTask) await stopQualityJob();
      if (task == kFastTask) await stopFastJob();
    },
  );
}

/// WorkManager jobs exist on Android only. On iOS the fast transcription runs
/// while the app is open and the backup is written on pause (no BGTaskScheduler).
final bool kBackgroundJobsSupported = Platform.isAndroid;

bool _initialized = false;

/// Initializes WorkManager with [lucidBackgroundDispatcher], once per isolate.
Future<void> ensureBackgroundJobsInitialized() async {
  if (_initialized) return;
  await Workmanager().initialize(lucidBackgroundDispatcher);
  _initialized = true;
}
