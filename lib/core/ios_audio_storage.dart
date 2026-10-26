import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'audio_storage.dart';

/// iOS implementation: recordings are plain files in `Documents/Lucid`.
/// `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` in Info.plist make
/// the folder visible in the Files app, so recordings stay reachable like
/// `Music/Lucid` on Android. The database stores relative names only.
class IosAudioStorage implements AudioStorage {
  IosAudioStorage({Future<Directory> Function()? documentsDir})
      : _documentsDir = documentsDir ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _documentsDir;

  Future<Directory> _dir() async {
    final d = Directory(p.join((await _documentsDir()).path, 'Lucid'));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<File> _file(String fileName) async =>
      File(p.join((await _dir()).path, p.basename(fileName)));

  @override
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName) async {
    try {
      final src = File(tempPath);
      final size = await src.length();
      final dst = await _file(displayName);
      if (await dst.exists()) return const StorageResult.fail('exists');
      try {
        await src.rename(dst.path);
      } on FileSystemException {
        await src.copy(dst.path);
      }
      final newSize = await dst.length();
      if (newSize != size) {
        await dst.delete();
        return StorageResult.fail('verify_size_mismatch ($newSize != $size)');
      }
      return StorageResult.ok(
          StoredAudio(fileName: p.basename(dst.path), uri: dst.uri.toString(), size: newSize));
    } catch (e) {
      return StorageResult.fail(e.toString());
    }
  }

  @override
  Future<String?> resolve(String fileName) async {
    final f = await _file(fileName);
    return await f.exists() ? f.path : null;
  }

  @override
  Future<StorageResult<bool>> delete(String fileName) async {
    try {
      final f = await _file(fileName);
      if (!await f.exists()) return const StorageResult.ok(false);
      await f.delete();
      return const StorageResult.ok(true);
    } catch (e) {
      return StorageResult.fail(e.toString());
    }
  }

  @override
  Future<StorageResult<List<StoredAudio>>> list() async {
    try {
      final out = <StoredAudio>[];
      await for (final e in (await _dir()).list()) {
        if (e is File && e.path.endsWith('.m4a')) {
          out.add(StoredAudio(
              fileName: p.basename(e.path), uri: e.uri.toString(), size: await e.length()));
        }
      }
      return StorageResult.ok(out);
    } catch (e) {
      return StorageResult.fail(e.toString());
    }
  }

  /// iOS has no "open with"; the share sheet offers the same ("Otwórz w...").
  @override
  Future<StorageResult<void>> openExternal(String fileName) => share(fileName);

  @override
  Future<StorageResult<void>> share(String fileName) async {
    final f = await _file(fileName);
    if (!await f.exists()) return const StorageResult.fail('file_missing');
    try {
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'audio/mp4')]));
      return const StorageResult.ok(null);
    } catch (e) {
      return StorageResult.fail(e.toString());
    }
  }

  @override
  Future<StorageResult<StoredAudio?>> pickAndLink() async {
    try {
      final r = await openFile(acceptedTypeGroups: const [
        XTypeGroup(label: 'audio', uniformTypeIdentifiers: ['public.audio']),
      ]);
      final path = r?.path;
      if (path == null) return const StorageResult.ok(null);
      final name = p.basename(path);
      final dst = await _file(name);
      if (!await dst.exists()) await File(path).copy(dst.path);
      return StorageResult.ok(StoredAudio(
          fileName: name, uri: dst.uri.toString(), size: await dst.length()));
    } catch (e) {
      return StorageResult.fail(e.toString());
    }
  }

  /// Shares many recordings in one sheet (used by [IosBulkShare]).
  Future<bool> shareMany(List<String> fileNames) async {
    final files = <XFile>[];
    for (final n in fileNames) {
      final f = await _file(n);
      if (await f.exists()) files.add(XFile(f.path, mimeType: 'audio/mp4'));
    }
    if (files.isEmpty) return false;
    await SharePlus.instance.share(ShareParams(files: files));
    return true;
  }
}
