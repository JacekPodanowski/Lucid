import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A tiny file that tells every Flutter engine of the app (UI, WorkManager
/// background engines) that a recording is in progress. Transcription must
/// never run then, and a background job cannot see the recorder object.
///
/// The recorder refreshes the file every [heartbeat]; a file older than
/// [staleAfter] is a leftover of a crash and counts as "not recording".
/// Every method is best effort and never throws.
class RecordingFlag {
  RecordingFlag({Future<Directory> Function()? dir})
      : _dir = dir ?? getApplicationSupportDirectory;

  static const heartbeat = Duration(seconds: 5);
  static const staleAfter = Duration(seconds: 20);

  final Future<Directory> Function() _dir;
  Timer? _timer;

  Future<File> _file() async => File(p.join((await _dir()).path, 'recording.flag'));

  /// Marks a recording as running and keeps the mark fresh.
  Future<void> raise() async {
    _timer?.cancel();
    await _touch();
    _timer = Timer.periodic(heartbeat, (_) => unawaited(_touch()));
  }

  /// Removes the mark (recording stopped, cancelled or failed to start).
  Future<void> lower() async {
    _timer?.cancel();
    _timer = null;
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _touch() async {
    try {
      final f = await _file();
      await f.writeAsString(DateTime.now().millisecondsSinceEpoch.toString(), flush: true);
    } catch (_) {}
  }

  /// True when a recording is in progress somewhere in the app. If the flag
  /// cannot be read the answer is false (the in-process check of the UI
  /// engine still applies).
  static Future<bool> isRaised({Future<Directory> Function()? dir, DateTime? now}) async {
    try {
      final d = await (dir ?? getApplicationSupportDirectory)();
      final f = File(p.join(d.path, 'recording.flag'));
      if (!await f.exists()) return false;
      final age = (now ?? DateTime.now()).difference(await f.lastModified());
      return age < staleAfter;
    } catch (_) {
      return false;
    }
  }
}
