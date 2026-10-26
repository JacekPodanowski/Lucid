import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Local error log, no cloud: `lucid.log` in the app documents directory.
///
/// The file rolls over at [maxBytes]: the previous file is kept as
/// `lucid.log.1` (only one old file is kept). Writes are queued and never
/// block the UI isolate for longer than the append itself, and a failure to
/// write is swallowed, so logging can never crash the app.
class AppLog {
  AppLog._(File file, File crashFile)
    : _main = _RollingFile(file, maxBytes),
      _crash = _RollingFile(crashFile, crashMaxBytes);

  static const String fileName = 'lucid.log';
  static const int maxBytes = 1024 * 1024;

  /// Second file for AI tools and bug reports: only errors, crashes and the
  /// exit reason of the previous run. Read with
  /// `adb exec-out run-as com.lucid.lucid cat app_flutter/lucid_crash.log`.
  static const String crashFileName = 'lucid_crash.log';
  static const int crashMaxBytes = 1024 * 1024;

  static AppLog? _instance;
  static FlutterExceptionHandler? _previousFlutterHandler;

  final _RollingFile _main;
  final _RollingFile _crash;

  /// The opened log, or null before [open] / [init] ran.
  static AppLog? get instance => _instance;

  /// Path of the current log file.
  String get path => _main.file.path;

  /// Path of the crash log (`lucid_crash.log`).
  String get crashPath => _crash.file.path;

  /// Opens the log in [directory] (defaults to the app documents directory).
  static Future<AppLog> open({Directory? directory}) async {
    final dir = directory ?? await getApplicationDocumentsDirectory();
    final sep = Platform.pathSeparator;
    final log = AppLog._(
      File('${dir.path}$sep$fileName'),
      File('${dir.path}$sep$crashFileName'),
    );
    _instance = log;
    return log;
  }

  /// Opens the log in the documents directory and installs the global error
  /// handlers. Call once, after `WidgetsFlutterBinding.ensureInitialized()`.
  static Future<void> init() async {
    try {
      await open();
      installErrorHandlers();
    } catch (e) {
      debugPrint('AppLog init failed: $e');
    }
  }

  /// Routes Flutter framework errors and uncaught platform errors to the log.
  /// The default console output (`FlutterError.presentError`) is kept.
  static void installErrorHandlers() {
    _previousFlutterHandler = FlutterError.onError;
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      error('FLUTTER', details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      AppLog.error('PLATFORM', error, stack);
      return true;
    };
  }

  /// Restores the Flutter error handler that was active before
  /// [installErrorHandlers]. Used by tests.
  static void uninstallErrorHandlers() {
    if (_previousFlutterHandler != null) {
      FlutterError.onError = _previousFlutterHandler;
      _previousFlutterHandler = null;
    }
  }

  /// Writes an error line. Safe to call from anywhere, before or after init.
  static void error(String tag, Object cause, [StackTrace? stack]) {
    final log = _instance;
    if (log == null) {
      debugPrint('[$tag] $cause');
      return;
    }
    log._enqueue('ERROR', tag, cause, stack);
  }

  /// Writes an informational line.
  static void info(String tag, String message) {
    final log = _instance;
    if (log == null) {
      debugPrint('[$tag] $message');
      return;
    }
    log._enqueue('INFO', tag, message, null);
  }

  /// Writes a line to the crash log only: used for the exit reason of the
  /// previous run.
  static void crash(String tag, String message) {
    final log = _instance;
    if (log == null) {
      debugPrint('[$tag] $message');
      return;
    }
    log._crash.append(_format('CRASH', tag, message, null));
  }

  /// Completes when every line written so far is on disk.
  Future<void> flush() async {
    await _main.queue;
    await _crash.queue;
  }

  static String _format(
    String level,
    String tag,
    Object cause,
    StackTrace? stack,
  ) {
    final buffer = StringBuffer()
      ..write(DateTime.now().toIso8601String())
      ..write(' [$level] $tag: $cause\n');
    if (stack != null) {
      buffer.write(stack.toString());
      if (!stack.toString().endsWith('\n')) buffer.write('\n');
    }
    return buffer.toString();
  }

  void _enqueue(String level, String tag, Object cause, StackTrace? stack) {
    final line = _format(level, tag, cause, stack);
    _main.append(line);
    // Every error also goes to the crash log.
    if (level == 'ERROR') _crash.append(line);
  }
}

/// An append-only file that rolls to `<name>.1` at [maxBytes]. Writes are
/// queued; a failed write is swallowed.
class _RollingFile {
  _RollingFile(this.file, this.maxBytes);

  final File file;
  final int maxBytes;
  int? _size;
  Future<void> queue = Future<void>.value();

  void append(String text) {
    queue = queue.then((_) => _append(text)).catchError((_) {});
  }

  Future<void> _append(String text) async {
    try {
      final bytes = utf8.encode(text);
      _size ??= await file.exists() ? await file.length() : 0;
      if (_size! + bytes.length > maxBytes) {
        await _rotate();
      }
      await file.writeAsBytes(bytes, mode: FileMode.append, flush: true);
      _size = _size! + bytes.length;
    } catch (_) {
      // Logging must never throw.
    }
  }

  Future<void> _rotate() async {
    final old = File('${file.path}.1');
    if (await old.exists()) await old.delete();
    if (await file.exists()) await file.rename(old.path);
    _size = 0;
  }
}
