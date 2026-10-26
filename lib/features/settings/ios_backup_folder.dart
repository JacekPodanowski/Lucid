import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:share_plus/share_plus.dart';

import 'backup_service.dart';

/// iOS has no folder tree like Android's SAF. "Choosing a folder" is a marker
/// and the copy opens the share sheet, where the user picks "Save to Files",
/// iCloud Drive, AirDrop and so on. Import uses the system file picker.
class IosBackupFolder implements BackupFolder {
  static const shareMarker = 'ios-share-sheet';

  @override
  Future<String?> pickFolder() async => shareMarker;

  @override
  Future<bool> copyToFolder(String treeUri, String sourcePath, String displayName,
      {String mimeType = 'application/json'}) async {
    try {
      final r = await SharePlus.instance.share(
        ShareParams(files: [XFile(sourcePath, mimeType: mimeType, name: displayName)]),
      );
      return r.status != ShareResultStatus.dismissed;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<File?> pickFile() async {
    final r = await openFile();
    final path = r?.path;
    return path == null ? null : File(path);
  }
}
