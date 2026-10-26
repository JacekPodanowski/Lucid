import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ios_audio_storage.dart';

/// Result of an [AudioStorage] call that can fail. Never thrown, always returned.
class StorageResult<T> {
  const StorageResult.ok(this.value) : error = null;
  const StorageResult.fail(this.error) : value = null;

  final T? value;
  final String? error;
  bool get isOk => error == null;
}

/// A file stored in the public audio folder.
class StoredAudio {
  const StoredAudio({required this.fileName, this.uri, this.size});
  final String fileName;
  final String? uri;
  final int? size;
}

/// Where recordings live. The database stores only [StoredAudio.fileName].
/// Interface so another platform (iOS) can implement it later.
abstract class AudioStorage {
  /// Copies [tempPath] into the public folder as [displayName] and verifies it.
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName);

  /// A readable `content://` URI for [fileName], or null when it is missing.
  Future<String?> resolve(String fileName);

  Future<StorageResult<bool>> delete(String fileName);

  Future<StorageResult<List<StoredAudio>>> list();

  /// Opens the file in another app ("Otwórz plik").
  Future<StorageResult<void>> openExternal(String fileName);

  /// Shares the file ("Udostępnij").
  Future<StorageResult<void>> share(String fileName);

  /// Lets the user pick an audio file and copies it in. Value is null when cancelled.
  Future<StorageResult<StoredAudio?>> pickAndLink();
}

/// Builds `YYYY-MM-DD_HHMM_<slug>.m4a`; [taken] decides conflicts (adds `_2`, `_3`...).
String buildAudioFileName(
  DateTime when,
  String title, {
  bool Function(String name)? taken,
}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${when.year.toString().padLeft(4, '0')}-${two(when.month)}-${two(when.day)}_${two(when.hour)}${two(when.minute)}';
  final slug = slugify(title);
  final base = slug.isEmpty ? stamp : '${stamp}_$slug';
  var name = '$base.m4a';
  var i = 2;
  while (taken != null && taken(name)) {
    name = '${base}_$i.m4a';
    i++;
  }
  return name;
}

const _polish = {
  'ą': 'a', 'ć': 'c', 'ę': 'e', 'ł': 'l', 'ń': 'n',
  'ó': 'o', 'ś': 's', 'ź': 'z', 'ż': 'z',
};

/// Lowercase ASCII slug, Polish letters transliterated, max 40 chars.
String slugify(String title) {
  final b = StringBuffer();
  for (final r in title.toLowerCase().runes) {
    final ch = String.fromCharCode(r);
    final c = _polish[ch] ?? ch;
    if (RegExp(r'^[a-z0-9]$').hasMatch(c)) {
      b.write(c);
    } else {
      b.write('-');
    }
  }
  var s = b.toString().replaceAll(RegExp(r'-+'), '-');
  s = s.replaceAll(RegExp(r'^-|-$'), '');
  if (s.length > 40) s = s.substring(0, 40).replaceAll(RegExp(r'-$'), '');
  return s;
}

/// Android implementation over the `lucid/storage` channel (MediaStore, Music/Lucid).
class AndroidAudioStorage implements AudioStorage {
  AndroidAudioStorage({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('lucid/storage');

  final MethodChannel _ch;

  Future<Map<String, dynamic>> _call(String method, [Map<String, dynamic>? args]) async {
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

  StoredAudio _audio(Map<Object?, Object?> m) => StoredAudio(
        fileName: m['fileName'] as String,
        uri: m['uri'] as String?,
        size: (m['size'] as num?)?.toInt(),
      );

  @override
  Future<StorageResult<StoredAudio>> publish(String tempPath, String displayName) async {
    final size = await File(tempPath).length().catchError((_) => -1);
    final r = await _call('publish', {'tempPath': tempPath, 'displayName': displayName});
    if (r['ok'] != true) return StorageResult.fail(r['error'] as String?);
    final stored = _audio(r);
    // Verify: re-open through resolve and compare size.
    final check = await _call('resolve', {'fileName': stored.fileName});
    if (check['ok'] != true || check['uri'] == null) {
      return const StorageResult.fail('verify_missing');
    }
    final newSize = (check['size'] as num?)?.toInt() ?? -1;
    if (size > 0 && newSize != size) {
      await delete(stored.fileName);
      return StorageResult.fail('verify_size_mismatch ($newSize != $size)');
    }
    return StorageResult.ok(
        StoredAudio(fileName: stored.fileName, uri: check['uri'] as String?, size: newSize));
  }

  @override
  Future<String?> resolve(String fileName) async {
    final r = await _call('resolve', {'fileName': fileName});
    return r['ok'] == true ? r['uri'] as String? : null;
  }

  @override
  Future<StorageResult<bool>> delete(String fileName) async {
    final r = await _call('delete', {'fileName': fileName});
    return r['ok'] == true
        ? StorageResult.ok(r['deleted'] == true)
        : StorageResult.fail(r['error'] as String?);
  }

  @override
  Future<StorageResult<List<StoredAudio>>> list() async {
    final r = await _call('list');
    if (r['ok'] != true) return StorageResult.fail(r['error'] as String?);
    final files = (r['files'] as List? ?? const [])
        .map((e) => _audio((e as Map).cast<Object?, Object?>()))
        .toList();
    return StorageResult.ok(files);
  }

  @override
  Future<StorageResult<void>> openExternal(String fileName) async {
    final r = await _call('openExternal', {'fileName': fileName});
    return r['ok'] == true ? const StorageResult.ok(null) : StorageResult.fail(r['error'] as String?);
  }

  @override
  Future<StorageResult<void>> share(String fileName) async {
    final r = await _call('share', {'fileName': fileName});
    return r['ok'] == true ? const StorageResult.ok(null) : StorageResult.fail(r['error'] as String?);
  }

  @override
  Future<StorageResult<StoredAudio?>> pickAndLink() async {
    final r = await _call('pickAndLink');
    if (r['ok'] != true) return StorageResult.fail(r['error'] as String?);
    if (r['cancelled'] == true) return const StorageResult.ok(null);
    return StorageResult.ok(_audio(r));
  }
}

/// The audio storage of the app: MediaStore on Android, Documents/Lucid on iOS.
final audioStorageProvider = Provider<AudioStorage>(
  (ref) => Platform.isIOS ? IosAudioStorage() : AndroidAudioStorage(),
);
