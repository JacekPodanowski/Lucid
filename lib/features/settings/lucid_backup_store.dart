import 'dart:io';

import 'package:flutter/services.dart';

/// One backup file in the Lucid folder (Documents/Lucid).
class BackupFileInfo {
  const BackupFileInfo({
    required this.uri,
    required this.name,
    required this.size,
    required this.modified,
  });

  final String uri;
  final String name;
  final int size;
  final DateTime modified;
}

/// The Lucid backup folder (`Documents/Lucid`): written and listed without
/// any folder picker. Over the `lucid/transcription` channel of the
/// `lucid_native` plugin, so it also works in the WorkManager engine that
/// writes the auto-backup. Every call fails soft (false / empty / null).
class LucidBackupStore {
  LucidBackupStore({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('lucid/transcription');

  final MethodChannel _ch;

  Future<Map<Object?, Object?>?> _call(String m, [Map<String, Object?>? a]) async {
    try {
      return await _ch.invokeMethod<Map<Object?, Object?>>(m, a);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Copies [sourcePath] into the folder as [displayName] (same name = replaced).
  Future<bool> save(String sourcePath, String displayName) async {
    final r = await _call('backupSave', {'sourcePath': sourcePath, 'displayName': displayName});
    return r?['ok'] == true;
  }

  /// The backups this install can see, newest first.
  Future<List<BackupFileInfo>> list() async {
    final r = await _call('backupList');
    if (r?['ok'] != true) return const [];
    final files = (r!['files'] as List?) ?? const [];
    return [
      for (final f in files.cast<Map<Object?, Object?>>())
        BackupFileInfo(
          uri: f['uri'] as String,
          name: f['name'] as String,
          size: (f['size'] as num?)?.toInt() ?? 0,
          modified: DateTime.fromMillisecondsSinceEpoch((f['modified'] as num?)?.toInt() ?? 0),
        ),
    ];
  }

  /// A local cache copy of [info] (the caller deletes it), or null.
  Future<File?> fetch(BackupFileInfo info) async {
    final r = await _call('backupFetch', {'uri': info.uri});
    final path = r?['ok'] == true ? r!['path'] as String? : null;
    return path == null ? null : File(path);
  }
}
